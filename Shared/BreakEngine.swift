import DeviceActivity
import FamilyControls
import Foundation
import ManagedSettings

/// The decision logic for starting, ending, and repairing breaks.
///
/// This deliberately lives in `Shared/` and takes no UI dependencies, because
/// three different processes call it: the app (user taps "Start break"), the
/// shield-action extension (user taps the button on the block screen), and the
/// monitor extension (a break's time or usage ran out).
enum BreakEngine {

    enum BreakError: LocalizedError {
        case noAppsSelected
        case noBreaksLeft(limit: Int)
        case alreadyOnBreak
        case coolingDown(secondsRemaining: TimeInterval)
        case studying(secondsRemaining: TimeInterval)
        case inCalendarBlock(until: Date)
        case blockingOff
        case schedulingFailed(String)

        var errorDescription: String? {
            switch self {
            case .noAppsSelected:
                return "Choose at least one app to block first."
            case .noBreaksLeft(let limit):
                return "You've used all \(limit) break\(limit == 1 ? "" : "s") today. They reset at midnight."
            case .alreadyOnBreak:
                return "A break is already running."
            case .coolingDown(let seconds):
                let minutes = BreakState.minutesRoundedUp(from: seconds)
                return "Cooling down. You can start another break in \(minutes) minute\(minutes == 1 ? "" : "s")."
            case .studying(let seconds):
                let minutes = BreakState.minutesRoundedUp(from: seconds)
                return "You're in a \(SessionWording.current.sessionNameLower). Breaks are back in \(minutes) minute\(minutes == 1 ? "" : "s")."
            case .inCalendarBlock(let end):
                return "There's a block in your calendar. You can take a break at \(end.blockTimeText())."
            case .blockingOff:
                return "Turn blocking on in Settings first — a \(SessionWording.current.sessionNameLower) keeps your blocked apps blocked."
            case .schedulingFailed(let reason):
                return "Couldn't schedule the break: \(reason)"
            }
        }
    }

    // MARK: - Start

    /// Spends one of the day's breaks and lifts the shield for the configured
    /// break length.
    ///
    /// Duration and allowance both come from `BreakSettings` rather than from
    /// the caller, so the app and the shield-action extension cannot disagree
    /// about how long a break lasts or how many are left.
    ///
    /// The shield is only cleared *after* monitoring is successfully armed. If
    /// arming failed and we had cleared first, the apps would be unblocked with
    /// nothing scheduled to ever block them again.
    ///
    /// `liftShield: false` leaves the shield up for the caller to lift — the
    /// block screen does, so iOS can redraw it first. See `ShieldActionExtension`.
    @discardableResult
    static func startBreak(now: Date = .now, liftShield: Bool = true) throws -> BreakState {
        var state = BreakStore.loadState(now: now)
        let settings = BreakStore.loadSettings()

        guard !state.isOnBreak(now: now) else { throw BreakError.alreadyOnBreak }
        guard !state.isStudying(now: now) else {
            throw BreakError.studying(secondsRemaining: state.remainingStudySeconds(now: now))
        }
        let calendar = BlockCalendar.load()
        if let period = calendar.period(at: now) {
            throw BreakError.inCalendarBlock(until: period.end)
        }
        guard !state.isCoolingDown(now: now) else {
            throw BreakError.coolingDown(secondsRemaining: state.remainingCooldownSeconds(now: now))
        }
        guard state.breaksRemaining(limit: settings.breaksPerDay) > 0 else {
            throw BreakError.noBreaksLeft(limit: settings.breaksPerDay)
        }

        let selection = BreakStore.loadSelection()
        guard !selection.isEmpty || PreviewEnvironment.isSimulator else {
            throw BreakError.noAppsSelected
        }

        let duration = BreakRules.clampMinutes(settings.breakMinutes)
        // Ends when the next calendar block starts, if that comes first.
        let end = calendar.breakEnd(from: now, minutes: duration)
            ?? now.addingTimeInterval(TimeInterval(duration * 60))
        try armMonitoring(until: end, selection: selection, now: now)

        state.breaksUsed += 1
        state.breakStartedAt = now
        state.breakEndsAt = end
        BreakStore.save(state)

        if liftShield { ShieldController.clearShield() }
        BreakLog.record(
            "break started, ends \(Self.clock(state.breakEndsAt ?? now))",
            source: "app"
        )
        return state
    }

    // MARK: - End

    /// Re-applies the shield, starts the cooldown, and tears down monitoring.
    ///
    /// Idempotent, because it can be called by the usage threshold, the interval
    /// backstop, and the app's foreground check — potentially all three for the
    /// same break.
    ///
    /// `allowEarly` is for the one caller entitled to cut a break short: the user
    /// tapping "End break now". Every other caller is a trigger *reporting* that
    /// a break is over, and a trigger that reports that before the break's own
    /// deadline is simply wrong.
    static func endBreak(now: Date = .now, source: String = "app", allowEarly: Bool = false) {
        let existing = BreakStore.loadState(now: now)

        // Nothing running: don't re-apply, and above all don't tear down again.
        // `stopMonitoring` delivers `intervalDidEnd` for the activity it stops,
        // which calls straight back into here — so without this guard one expiry
        // ran the whole slow path twice.
        guard let scheduledEnd = existing.breakEndsAt else {
            BreakLog.record("endBreak (\(source)): no break was running", source: source)
            return
        }

        // A trigger that arrives early is discarded, and this is what stops a
        // break dying seconds after it began.
        //
        // Two things fire early. The usage threshold is registered under the same
        // activity and event names on every break, and iOS will report a
        // threshold it considers already met the moment it is re-registered —
        // instantly, for a budget spent earlier in the day. And `armMonitoring`
        // calls `stopMonitoring` before the new break's state is written, so the
        // `intervalDidEnd` that teardown provokes can be delivered to the monitor
        // process *after* the new deadline has been saved, whereupon it reads as
        // a live break to cancel.
        //
        // Discarding is safe because it happens before the teardown at the bottom
        // of this function: the resume interval stays armed and still fires at
        // the right moment. And it is what the app promises anyway — a break runs
        // on the clock, and comes back when the clock says so.
        if !allowEarly, existing.endTriggerIsEarly(now: now) {
            let early = Int(scheduledEnd.timeIntervalSince(now).rounded())
            BreakLog.record(
                "endBreak (\(source)): fired \(early)s early — ignored, break runs to \(Self.clock(scheduledEnd))",
                source: source
            )
            return
        }

        let settings = BreakStore.loadSettings()

        // The cooldown is recorded BEFORE the shield goes up, because putting the
        // shield up is what makes the system ask `ShieldConfig` to draw the block
        // screen — and the system caches that answer for as long as the shield
        // stands. Applying first meant the block screen was always drawn from a
        // state where the cooldown did not exist yet, so it offered "Take a
        // 5-minute break" for the whole cooldown and never said how long the wait
        // was.
        //
        // This also clears `breakEndsAt` ahead of `stopMonitoring` below, so the
        // re-entrant call that teardown provokes hits the guard at the top and
        // returns immediately.
        BreakStore.mutate(now: now) { state in
            guard let scheduledEnd = state.breakEndsAt else { return }

            // Anchor the cooldown to when the break *actually* ended, not to the
            // moment we noticed. Ending early makes `now` the real end; noticing
            // late (a reconcile hours after the fact) makes `scheduledEnd` the
            // real end. Using `now` unconditionally would silently extend the
            // cooldown by however long the app stayed closed.
            let actualEnd = min(scheduledEnd, now)
            state.cooldownUntil = actualEnd
                .addingTimeInterval(TimeInterval(settings.cooldownMinutes * 60))

            // Charge the time actually taken. Breaks written by a build that
            // predates `breakStartedAt` have no start to measure from, so they
            // fall back to the length that was scheduled — the same number the
            // old build would have implied.
            let startedAt = state.breakStartedAt
                ?? scheduledEnd.addingTimeInterval(-TimeInterval(settings.breakMinutes * 60))
            let elapsed = max(0, actualEnd.timeIntervalSince(startedAt))
            state.recordUnblocked(
                minutes: Int((elapsed / 60).rounded()),
                startedOn: BreakState.dayKey(for: startedAt)
            )

            state.breakStartedAt = nil
            state.breakEndsAt = nil
        }

        // Now the shield, which is the only step the user is waiting for. What
        // must stay below it is `stopMonitoring`: tearing down two DeviceActivity
        // registrations measured 31 seconds inside the monitor extension, and
        // doing that first is what once made a 1-minute break run for a minute
        // and a half. The write above is a single defaults round trip.
        //
        // Being killed between the write and this line would leave the apps open
        // with the state saying the break is over. `reconcile` re-applies on the
        // next foreground, which is the same net that covers a missed trigger.
        if existing.blockingEnabled {
            ShieldController.applyShield(source: source)
        } else {
            BreakLog.record("endBreak (\(source)): blocking is off, nothing to re-apply", source: source)
        }

        DeviceActivityCenter().stopMonitoring([.breakWindow, .breakEnd])
    }

    // MARK: - Study

    /// Starts a study session: breaks are off until it ends.
    ///
    /// The shield is already up — blocking has to be on to get here — so nothing
    /// is unblocked or re-blocked. What changes is what the block screen says,
    /// and the shield is moved between stores so iOS draws it again.
    @discardableResult
    static func startStudy(minutes: Int, now: Date = .now) throws -> BreakState {
        let state = BreakStore.loadState(now: now)
        guard state.blockingEnabled else { throw BreakError.blockingOff }
        guard !state.isOnBreak(now: now) else { throw BreakError.alreadyOnBreak }
        guard !state.isStudying(now: now) else {
            throw BreakError.studying(secondsRemaining: state.remainingStudySeconds(now: now))
        }
        guard !BreakStore.loadSelection().isEmpty || PreviewEnvironment.isSimulator else {
            throw BreakError.noAppsSelected
        }

        let minutes = BreakRules.validStudyMinutes(minutes)
        let end = now.addingTimeInterval(TimeInterval(minutes * 60))
        try armStudyEnd(at: end)

        let saved = BreakStore.mutate(now: now) { state in
            state.studyStartedAt = now
            state.studyEndsAt = end
        }
        ShieldController.applyShield(source: "app/study", log: false, redraw: true)
        BreakLog.record("study session started, \(minutes)m, ends \(Self.clock(end))", source: "app")
        return saved
    }

    /// Idempotent for the same reason `endBreak` is: the monitor, the app's
    /// reconcile and the user can all report the same session over.
    ///
    /// `forfeitStreak` is the price of quitting early, charged in the same write
    /// that ends the session so the two can't come apart.
    static func endStudy(
        now: Date = .now,
        source: String = "app",
        allowEarly: Bool = false,
        forfeitStreak: Bool = false
    ) {
        let existing = BreakStore.loadState(now: now)
        guard existing.studyEndsAt != nil else { return }
        if !allowEarly, existing.studyEndTriggerIsEarly(now: now) {
            BreakLog.record("endStudy (\(source)): fired early — ignored", source: source)
            return
        }

        BreakStore.mutate(now: now) { state in
            // Lost exactly as switching blocking off loses it — the count is
            // held at zero for the rest of the day and a long run takes a rung
            // with it — except that blocking stays on, so the next run is
            // already under way and reads 1 tomorrow.
            if forfeitStreak, state.isStudying(now: now), state.blockingEnabled {
                state.endStreak(now: now)
                state.beginStreakIfNeeded(now: now)
                BreakLog.record("study session ended early — streak lost", source: source)
            }
            state.studyStartedAt = nil
            state.studyEndsAt = nil
        }
        // Leave it for the app to ask about: what got done goes in the log or
        // the journal. Ended at the scheduled time unless it was cut short, so
        // a session the monitor closes late still counts its real length.
        if let started = existing.studyStartedAt, let end = existing.studyEndsAt {
            let early = now < end
            JournalStore.recordFinished(
                FinishedSession(startedAt: started, endedAt: early ? now : end, endedEarly: early)
            )
        }
        // Back to the ordinary block screen, with a break on offer again.
        if existing.blockingEnabled {
            ShieldController.applyShield(source: source, log: false, redraw: true)
        }
        BreakLog.record("study session over", source: source)

        if !PreviewEnvironment.isSimulator {
            DeviceActivityCenter().stopMonitoring([.studyEnd])
        }
    }

    /// An interval that begins when the session does, so the monitor extension
    /// can hand the block screen back its break button even if ScreenSense is
    /// never reopened. Same shape as the break's resume interval.
    private static func armStudyEnd(at end: Date) throws {
        guard !PreviewEnvironment.isSimulator else { return }

        let center = DeviceActivityCenter()
        center.stopMonitoring([.studyEnd])

        let calendar = Calendar.current
        let components: (Date) -> DateComponents = {
            calendar.dateComponents([.hour, .minute, .second], from: $0)
        }
        let schedule = DeviceActivitySchedule(
            intervalStart: components(end),
            intervalEnd: components(end.addingTimeInterval(TimeInterval(BreakRules.minimumScheduleMinutes * 60))),
            repeats: false
        )
        do {
            try center.startMonitoring(.studyEnd, during: schedule)
        } catch {
            BreakLog.record("study end interval FAILED: \(error.localizedDescription)", source: "app")
            throw BreakError.schedulingFailed(error.localizedDescription)
        }
    }

    /// `HH:mm:ss`, which is the only part of a timestamp that matters when you are
    /// checking whether something fired on time.
    static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }

    /// Cheap consistency check to run whenever the app comes to the foreground.
    ///
    /// It exists because the two out-of-process triggers can both miss: the
    /// usage threshold only fires if the user actually opens the blocked apps,
    /// and the interval backstop is padded to iOS's 15-minute floor. This closes
    /// a short break on wall-clock time the next time the user opens ScreenSense.
    static func reconcile(now: Date = .now) {
        let state = BreakStore.loadState(now: now)
        armCalendarEdge(now: now)

        guard state.blockingEnabled else {
            ShieldController.clearShield()
            return
        }

        // Blocking is on, so a run is in progress by definition. It won't be
        // recorded yet for anyone upgrading from a build that predates streaks,
        // and a switch that is plainly on next to a streak of zero reads as a
        // bug — so start the count from the first foreground instead.
        if state.streakStartedOn == nil {
            BreakStore.mutate(now: now) { $0.beginStreakIfNeeded(now: now) }
        }

        // A paid-off penalty is only ever *computed* as spent; clear the record
        // too, so the stored state stops claiming a debt that no longer exists.
        if state.levelPenaltyRungs > 0, state.activeLevelPenalty(now: now) == 0 {
            BreakStore.mutate(now: now) { $0.levelPenaltyRungs = 0 }
        }

        if state.studyEndsAt != nil, !state.isStudying(now: now) {
            endStudy(source: "app/reconcile")
        }

        if state.breakEndsAt != nil, !state.isOnBreak(now: now) {
            // Already past its deadline — checked on the line above — so this
            // needs no dispensation from the early-trigger guard.
            BreakLog.record("reconcile: found an expired break still open", source: "app/reconcile")
            endBreak(source: "app/reconcile")
        } else if state.breakEndsAt == nil {
            ShieldController.applyShield(source: "app/reconcile", log: false)
        } else {
            // On a break. One started from the block screen has its shield lifted
            // only after iOS has redrawn that screen; if the lift never ran, the
            // shield is still up and this is where it comes down.
            ShieldController.clearShield()
        }
    }

    // MARK: - Calendar

    /// Called after the calendar is edited. A running break that now runs into
    /// a block ends when the block starts, or at once if it already has.
    static func calendarChanged(now: Date = .now) {
        let state = BreakStore.loadState(now: now)
        if let end = state.breakEndsAt, end > now,
           let start = BlockCalendar.load().occurrences(from: now, to: end).first?.start {
            if start.timeIntervalSince(now) < BlockCalendar.shortestBreak {
                endBreak(now: now, source: "app/calendar", allowEarly: true)
            } else {
                do {
                    try armMonitoring(until: start, selection: BreakStore.loadSelection(), now: now)
                    BreakStore.mutate(now: now) { $0.breakEndsAt = start }
                } catch {
                    endBreak(now: now, source: "app/calendar", allowEarly: true)
                }
            }
        }
        redrawForCalendar(source: "app/calendar", now: now)
        armCalendarEdge(now: now)
    }

    /// A block started or ended, so what the block screen says has changed.
    /// Nothing is blocked or unblocked here: `startBreak` checks the calendar
    /// itself, so a missed trigger costs an out-of-date screen and nothing more.
    static func calendarEdgeReached(now: Date = .now) {
        BreakLog.record("calendar block started or ended", source: "monitor/calendar")
        redrawForCalendar(source: "monitor/calendar", now: now)
        armCalendarEdge(now: now)
    }

    private static func redrawForCalendar(source: String, now: Date) {
        let state = BreakStore.loadState(now: now)
        guard state.blockingEnabled, state.breakEndsAt == nil else { return }
        ShieldController.applyShield(source: source, log: false, redraw: true)
    }

    /// Only ever the next one; each arms the one after it, and so does every
    /// time the app is opened.
    static func armCalendarEdge(now: Date = .now) {
        guard !PreviewEnvironment.isSimulator else { return }
        let center = DeviceActivityCenter()
        // A second's grace, so a trigger that is slightly early does not arm
        // the edge it was sent for again.
        guard let edge = BlockCalendar.load().nextEdge(after: now.addingTimeInterval(1)) else {
            if center.activities.contains(.calendarEdge) { center.stopMonitoring([.calendarEdge]) }
            return
        }
        // With the date, unlike a break's: this can be days away.
        let components: (Date) -> DateComponents = {
            Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: $0)
        }
        let schedule = DeviceActivitySchedule(
            intervalStart: components(edge),
            intervalEnd: components(edge.addingTimeInterval(TimeInterval(BreakRules.minimumScheduleMinutes * 60))),
            repeats: false
        )
        // Already waiting for this one. Re-registering on every foreground
        // would only risk a trigger being lost in between.
        if center.schedule(for: .calendarEdge)?.intervalStart == schedule.intervalStart { return }
        do {
            try center.startMonitoring(.calendarEdge, during: schedule)
            BreakLog.record("armed calendar change for \(edge.formatted(date: .abbreviated, time: .shortened))", source: "calendar")
        } catch {
            BreakLog.record("calendar change FAILED to arm: \(error.localizedDescription)", source: "calendar")
        }
    }

    // MARK: - Scheduling

    private static func armMonitoring(
        until breakEnd: Date,
        selection: FamilyActivitySelection,
        now: Date
    ) throws {
        // DeviceActivity refuses to schedule in the Simulator. Skipping it there
        // leaves the break running on wall clock alone, closed by the in-app
        // reconcile — enough to exercise the UI, and never reached on device.
        guard !PreviewEnvironment.isSimulator else { return }

        let center = DeviceActivityCenter()
        center.stopMonitoring([.breakWindow, .breakEnd])

        let calendar = Calendar.current
        let components: (Date) -> DateComponents = {
            calendar.dateComponents([.hour, .minute, .second], from: $0)
        }

        // Primary trigger: an interval that *begins* when the break's wall clock
        // expires. `intervalDidStart` then fires at that moment, whatever the
        // user happens to be doing.
        //
        // This exists because the usage threshold below cannot be trusted to be
        // punctual. iOS accounts usage in coarse batches, so a 1-minute
        // threshold can land minutes late or, if the user never opens a blocked
        // app, never at all — leaving the break open until the padded window
        // closed it a quarter of an hour later.
        let resumeSchedule = DeviceActivitySchedule(
            intervalStart: components(breakEnd),
            intervalEnd: components(
                breakEnd.addingTimeInterval(TimeInterval(BreakRules.minimumScheduleMinutes * 60))
            ),
            repeats: false
        )

        do {
            try center.startMonitoring(.breakEnd, during: resumeSchedule)
            BreakLog.record("armed resume interval for \(Self.clock(breakEnd))", source: "app")
        } catch {
            BreakLog.record("resume interval FAILED: \(error.localizedDescription)", source: "app")
            throw BreakError.schedulingFailed(error.localizedDescription)
        }

        // Secondary trigger: usage threshold, plus the padded interval as a
        // backstop that fires `intervalDidEnd`. Both now only matter if the
        // resume interval above fails to fire; `endBreak` is idempotent, so
        // whichever arrives first wins and the rest are no-ops.
        let minutes = max(1, Int((breakEnd.timeIntervalSince(now) / 60).rounded(.up)))
        let windowMinutes = max(minutes, BreakRules.minimumScheduleMinutes) + 1
        let windowEnd = now.addingTimeInterval(TimeInterval(windowMinutes * 60))

        let schedule = DeviceActivitySchedule(
            intervalStart: components(now),
            intervalEnd: components(windowEnd),
            repeats: false
        )

        let event = DeviceActivityEvent(
            applications: selection.applicationTokens,
            categories: selection.categoryTokens,
            webDomains: selection.webDomainTokens,
            threshold: DateComponents(minute: minutes)
        )

        do {
            try center.startMonitoring(
                .breakWindow,
                during: schedule,
                events: [.breakUsage: event]
            )
        } catch {
            // Don't leave the resume trigger armed for a break that never began.
            center.stopMonitoring([.breakEnd])
            throw BreakError.schedulingFailed(error.localizedDescription)
        }
    }
}
