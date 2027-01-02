import Combine
import FamilyControls
import Foundation
import SwiftUI
import UserNotifications
import WidgetKit

/// View-facing state for the container app.
///
/// The app is intentionally *not* the source of truth — `BreakStore` is, because
/// extensions mutate it while the app isn't running. This model reloads from the
/// store on every foreground rather than trusting what it last held in memory.
@MainActor
final class AppModel: ObservableObject {

    // The widget draws from these two, so a change to either redraws it.
    @Published private(set) var state: BreakState {
        didSet { if state != oldValue { WidgetCenter.shared.reloadAllTimelines() } }
    }
    @Published private(set) var settings: BreakSettings {
        didSet { if settings != oldValue { WidgetCenter.shared.reloadAllTimelines() } }
    }
    @Published private(set) var profile: UserProfile
    @Published private(set) var authorizationStatus: AuthorizationStatus {
        didSet { rememberApproval() }
    }
    /// True for the first few seconds after launch, if access was granted last
    /// time. iOS can report "not determined" at launch before it reports the
    /// real status, and showing the permission screen for that made it appear
    /// for a moment on the way into the app.
    @Published private var isWaitingForStatus = false
    private var statusUpdates: AnyCancellable?
    private static let wasApprovedKey = "authorization.wasApproved"
    @Published var selection: FamilyActivitySelection
    @Published var isPickerPresented = false
    @Published var errorMessage: String?
    /// Whether the user has ScreenSense Plus: the calendar and the journal.
    @Published private(set) var hasPlus = PlusAccess.isActive()
    /// What is open about Plus, if anything. Shown by `RootView` and not by the screens
    /// with a button for it: some of those are replaced as soon as Plus turns
    /// on, and a page whose screen is gone can't be closed.
    @Published var plusPage: PlusPage?
    /// Newest first.
    @Published private(set) var journal: [JournalEntry]
    /// A session that ended and has not been written up or skipped. The app
    /// asks about it as soon as it is on screen.
    @Published private(set) var finishedSession: FinishedSession?
    /// True while the end-of-day question is on screen, or due to be.
    @Published private(set) var isAskingDailyQuestion = false
    /// True from tapping the notification sent after the block screen until its
    /// question is answered or skipped. Never set any other way: ignoring that
    /// notification is fine.
    @Published private(set) var isAskingInstead = false
    /// Set for a few seconds after a prompted entry is saved, to show the
    /// "Saved" banner at the top of the screen.
    @Published private(set) var savedBanner: UUID?
    /// The settings for that question, mirrored here so Settings redraws.
    @Published private(set) var dailyQuestionOn = DailyQuestion.isEnabled
    @Published private(set) var dailyQuestionMinute = DailyQuestion.minuteOfDay

    /// Drives the countdown label. Republished every second only while a break
    /// is actually running.
    @Published private(set) var now: Date = .now

    private var ticker: AnyCancellable?
    private var edgeTimer: Timer?
    @Published private(set) var blockCalendar = BlockCalendar.load()

    init() {
        state = BreakStore.loadState()
        settings = BreakStore.loadSettings()
        profile = BreakStore.loadProfileIfSaved() ?? Self.migrateOnboardingAnswers()
        selection = BreakStore.loadSelection()
        authorizationStatus = AuthorizationCenter.shared.authorizationStatus
        journal = JournalStore.loadEntries()
        finishedSession = PlusAccess.isActive() ? JournalStore.loadPending() : nil

        NotificationRouter.shared.onTap = { [weak self] category in
            switch category {
            case DailyQuestion.notificationCategory: self?.askDailyQuestion()
            case BlockScreenNudge.category: self?.isAskingInstead = PlusAccess.isActive()
            default: break
            }
        }
        watchAuthorization()
        PlusStore.shared.onChange = { [weak self] in
            BreakEngine.calendarChanged()
            self?.refresh()
        }
    }

    private func watchAuthorization() {
        let defaults = UserDefaults.standard
        // Versions before this one did not save the approval. Finishing
        // onboarding stands in for it.
        let wasApproved = defaults.object(forKey: Self.wasApprovedKey) as? Bool
            ?? defaults.bool(forKey: OnboardingKeys.completed)
        if authorizationStatus != .approved, wasApproved {
            isWaitingForStatus = true
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { return }
                self.authorizationStatus = AuthorizationCenter.shared.authorizationStatus
                self.isWaitingForStatus = false
                self.rememberApproval()
            }
        }
        statusUpdates = AuthorizationCenter.shared.$authorizationStatus
            .receive(on: DispatchQueue.main)
            .removeDuplicates()
            .sink { [weak self] in self?.authorizationStatus = $0 }
    }

    /// Saves whether access is granted, for the next launch. A status that is
    /// not "approved" is only saved once the wait after launch is over.
    private func rememberApproval() {
        let approved = authorizationStatus == .approved
        guard approved || !isWaitingForStatus else { return }
        UserDefaults.standard.set(approved, forKey: Self.wasApprovedKey)
    }

    /// The first onboarding build kept its answers in the app's own defaults,
    /// where the extensions cannot see them. Moves them into the App Group once
    /// and clears the old keys.
    private static func migrateOnboardingAnswers() -> UserProfile {
        let defaults = UserDefaults.standard
        let ids = { (key: String) in
            (defaults.string(forKey: key) ?? "").split(separator: ",").map(String.init)
        }
        var profile = UserProfile()
        profile.name = defaults.string(forKey: OnboardingKeys.legacyName) ?? ""
        profile.reasons = ids(OnboardingKeys.legacyReasons).compactMap(UserProfile.Reason.init(rawValue:))
        profile.role = defaults.string(forKey: OnboardingKeys.legacyRole).flatMap(UserProfile.Role.init(rawValue:))
        profile.activities = ids(OnboardingKeys.legacyActivities)
        BreakStore.saveProfile(profile)
        for key in [OnboardingKeys.legacyName, OnboardingKeys.legacyReasons,
                    OnboardingKeys.legacyRole, OnboardingKeys.legacyActivities] {
            defaults.removeObject(forKey: key)
        }
        return profile
    }

    /// Writes straight through to the App Group, like settings, so the shield
    /// extension reads the new answers the next time it draws.
    func updateProfile(_ body: (inout UserProfile) -> Void) {
        var updated = profile
        body(&updated)
        updated.otherReason = String(updated.otherReason.prefix(UserProfile.otherReasonLimit))
        guard updated != profile else { return }
        profile = updated
        BreakStore.saveProfile(updated)
    }

    // MARK: - Journal

    /// Study session and log, or focus period and journal.
    var wording: SessionWording { SessionWording(role: profile.role) }

    /// Adds the entry, or replaces the one with the same id.
    func saveEntry(_ entry: JournalEntry) {
        var entry = entry
        entry.subject = entry.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        var entries = journal.filter { $0.id != entry.id }
        entries.append(entry)
        entries.sort { $0.date > $1.date }
        journal = entries
        JournalStore.saveEntries(entries)
    }

    func deleteEntry(_ entry: JournalEntry) {
        journal.removeAll { $0.id == entry.id }
        JournalStore.saveEntries(journal)
    }

    /// Answered or skipped, the session is not asked about again.
    func dismissFinishedSession() {
        finishedSession = nil
        JournalStore.clearPending()
        if DailyQuestion.isDue() { isAskingDailyQuestion = true }
    }

    /// Shows the banner, and hides it again after a few seconds unless a
    /// newer one has replaced it.
    func showSavedBanner() {
        let id = UUID()
        savedBanner = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self?.savedBanner == id { self?.savedBanner = nil }
        }
    }

    func hideSavedBanner() { savedBanner = nil }

    // MARK: - End-of-day question

    /// Opened from the notification. Asked even if today was already
    /// answered, because tapping it is asking to write.
    func askDailyQuestion() {
        guard hasPlus, finishedSession == nil else { return }
        isAskingDailyQuestion = true
    }

    /// Saved or skipped: not asked again today, and today's notification, if
    /// it has not gone off yet, is taken back.
    func finishDailyQuestion() {
        isAskingDailyQuestion = false
        DailyQuestion.doneOn = .now
        Task { await DailyQuestion.reschedule() }
    }

    func finishInstead() { isAskingInstead = false }

    func setAsksAfterBlockScreen(_ on: Bool) {
        updateSettings { $0.asksAfterBlockScreen = on }
        if on { Task { await DailyQuestion.requestPermissionIfNeeded(wanted: true) } }
    }

    func setDailyQuestion(on: Bool) {
        DailyQuestion.isEnabled = on
        dailyQuestionOn = on
        if !on { isAskingDailyQuestion = false }
        Task {
            await DailyQuestion.requestPermissionIfNeeded()
            await DailyQuestion.reschedule()
        }
    }

    func setDailyQuestion(minuteOfDay: Int) {
        DailyQuestion.minuteOfDay = minuteOfDay
        dailyQuestionMinute = DailyQuestion.minuteOfDay
        Task { await DailyQuestion.reschedule() }
    }

    /// Classes already used, most recent first, for one-tap picking.
    var recentSubjects: [String] {
        var seen = Set<String>()
        return journal.compactMap { entry in
            let key = entry.subject.lowercased()
            guard !entry.subject.isEmpty, seen.insert(key).inserted else { return nil }
            return entry.subject
        }
    }

    /// The activities offered on the end-of-day question: the user's own list
    /// if they have made one, and otherwise the app's picks.
    var dailyShortcuts: [DailyShortcut] {
        if let titles = profile.shortcuts { return titles.map(DailyShortcut.named) }
        return DailyShortcut.suggested(
            activities: profile.activities,
            pastAnswers: journal.filter { $0.kind != nil }.map(\.text)
        )
    }

    /// `nil` goes back to the app's picks.
    func setDailyShortcuts(_ shortcuts: [DailyShortcut]?) {
        updateProfile { $0.shortcuts = shortcuts?.map(\.title) }
    }

    // MARK: - Derived

    var isAuthorized: Bool {
        authorizationStatus == .approved || isWaitingForStatus || PreviewEnvironment.isSimulator
    }

    var blockedCount: Int {
        if PreviewEnvironment.isSimulator, selection.isEmpty {
            return PreviewEnvironment.stubBlockedItemCount
        }
        return selection.blockedItemCount
    }
    var isOnBreak: Bool { state.isOnBreak(now: now) }

    /// Days blocking has been left switched on, counting today.
    var streakDays: Int { state.streakDays(now: now) }
    /// The stored best is only written when a run ends, so the run going now has
    /// to be counted in.
    var bestStreak: Int { max(state.bestStreak, streakDays) }

    /// True for the rest of a day a run was lost on, whether or not blocking has
    /// since gone back on. The count is held at zero and the flame is out for
    /// all of it — this is what lets the screens say so rather than looking as
    /// though the badge has simply failed to light.
    var streakBrokenToday: Bool { state.streakBrokenToday(now: now) }

    /// Minutes a day these apps used to take, which is what the ladder's rungs
    /// are cut from. Falls back to the middle band until the question is put.
    var baselineMinutes: Int { settings.effectiveBaselineMinutes }
    var baselineBand: ScreenTimeBand { ScreenTimeBand.band(forBaselineMinutes: baselineMinutes) }
    /// Whether the user has actually answered, as opposed to being carried by
    /// the fallback. The Streak tab asks the first time this is false.
    var hasChosenBaseline: Bool { settings.baselineMinutes != nil }

    /// Changes the ladder for today and every day after it, and leaves the days
    /// already behind on the one they were earned on.
    ///
    /// The very first answer is the exception. Until then the ladder was a
    /// placeholder rather than anything chosen, so the answer is allowed to
    /// re-rate what came before it — that is the correction it exists to make.
    func chooseBaseline(_ band: ScreenTimeBand) {
        let previous = settings.effectiveBaselineMinutes
        if hasChosenBaseline, band != baselineBand {
            state = BreakStore.mutate { $0.recordBaselineChange(from: previous) }
        }
        updateSettings { $0.baselineMinutes = band.baselineMinutes }
    }

    /// The harder ladder to move to, once this one has been beaten; `nil` while
    /// there is still climbing to do, or at the hardest band already.
    ///
    /// This is the mechanic that keeps the bands honest. A generous ladder for
    /// somebody coming off six hours a day is the right thing to hand them and
    /// the wrong thing to leave them on: the summit there is 55 minutes a day,
    /// which is an enormous drop the first time and a formality by the second
    /// month. Reaching Blue flame is not the end of the ladder, it is the cue to
    /// pick up the next one.
    /// Finished days at the top rung of *this* ladder, counting back from
    /// yesterday and stopping at the first day that was not one.
    ///
    /// Today is deliberately not counted. It is only partly spent, so every
    /// morning starts at zero minutes and reads as Blue flame before anything
    /// has been earned — including it would let the suggestion fire at breakfast
    /// on the strength of two days and an empty clock.
    ///
    /// A day earned on another band ends the count. Past days keep the level
    /// they were given, so the Blue flames that prompted a step up are still
    /// Blue flames afterwards — and counting them would offer the next band the
    /// moment this one was picked, before a single day had been spent on it.
    var daysAtSummit: Int {
        let finished = dailyLevels(days: BreakRules.usageWindowDays + 1).dropLast()
        var days = 0
        for point in finished.reversed() {
            guard point.level == .blueFlame, point.band == baselineBand else { break }
            days += 1
        }
        return days
    }

    /// Walks down until it finds a ladder with something left to climb, rather
    /// than simply offering the next one. Stepping down one band at a time is
    /// self-correcting but slow: someone at thirty minutes a day is above Blue
    /// flame on neither the six-hour ladder nor the one under it, and offering
    /// a move that leaves them exactly where they are wastes the moment. Stops
    /// at the hardest band, which is the one place worth sitting on top of.
    var harderBand: ScreenTimeBand? {
        guard hasChosenBaseline, earnedStreakLevel == .blueFlame else { return nil }
        // Held, not touched. One day at the summit is a day; three is a habit,
        // and only a habit is evidence the ladder has stopped asking anything.
        guard daysAtSummit >= StreakLevel.daysAtSummitBeforeStepUp else { return nil }
        guard let average = ratedAverageMinutes else { return baselineBand.harder }

        var candidate = baselineBand.harder
        while let band = candidate {
            if let summit = StreakLevel.blueFlame.ceiling(band: band), average > Double(summit) {
                return band
            }
            guard let next = band.harder else { return band }
            candidate = next
        }
        return nil
    }

    /// What the budget on its own is worth — the level of someone who spends
    /// every minute they allow themselves. Settings shows this, because that is
    /// the screen that sets it, and it moves under the sliders as they drag.
    var configuredStreakLevel: StreakLevel { StreakLevel.level(for: settings) }

    /// What the last week of finished days actually came to.
    ///
    /// This is the number the flame is really about. A generous budget spent
    /// sparingly outranks a tight one spent to the last minute, because a budget
    /// is a promise and this is the record.
    ///
    /// Falls back to the budget until a day has finished — with nothing on the
    /// board, what you set for yourself is the only evidence there is.
    var earnedStreakLevel: StreakLevel {
        StreakLevel.earned(state: state, settings: settings, now: now)
    }

    /// Unblocked minutes a day across the finished days of this run; `nil` while
    /// the run is still on its first day. What is shown as "min a day".
    var averageUnblockedMinutes: Double? { state.averageUnblockedMinutes(now: now) }

    /// The same, with days earned on an earlier band moved onto this one — what
    /// the level is judged on. Equal to the plain average whenever the band has
    /// not changed inside the week.
    var ratedAverageMinutes: Double? {
        state.ratedAverageMinutes(currentBaseline: baselineMinutes, now: now)
    }

    /// True while the week being averaged still holds days from before the band
    /// was changed, so the screens can say why the level and the minutes beside
    /// it are not on the same ladder.
    var weekSpansBaselineChange: Bool {
        state.runWindowSpansBaselineChange(currentBaseline: baselineMinutes, now: now)
    }

    /// What the flame shows: what was earned, less whatever is still owed for a
    /// lost run.
    var streakLevel: StreakLevel {
        StreakLevel.current(state: state, settings: settings, now: now)
    }

    /// How full the current rung is, 0...1; `nil` when no run is going and there
    /// are no minutes to place.
    ///
    /// Measured against the level actually on show, so during a relight — when
    /// the flame sits a rung below what the minutes earn — it reads full, which
    /// is true: those minutes are comfortably inside that band.
    var levelCharge: Double? {
        guard let average = ratedAverageMinutes else { return nil }
        return streakLevel.chargeFraction(atDailyMinutes: average, baseline: baselineMinutes)
    }

    /// Minutes a day still available before the flame drops a rung; `nil` at the
    /// bottom of the ladder, or with no run going.
    ///
    /// On the rated average, so it stays true after a band change: every extra
    /// minute from here on is spent on this ladder, where it counts one for one.
    var levelHeadroom: Double? {
        guard let average = ratedAverageMinutes else { return nil }
        return streakLevel.headroom(atDailyMinutes: average, baseline: baselineMinutes)
    }

    /// True only while the penalty is really costing a rung. At the bottom of
    /// the ladder there is nothing left to dock, and announcing a demotion the
    /// badge cannot show would be a lie.
    var isRelighting: Bool { streakLevel < earnedStreakLevel }
    var daysToRelight: Int { state.daysToRelight(now: now) }

    /// One point per day for the graph, oldest first. A `nil` level is a day the
    /// app cannot speak for, and the line breaks across it rather than guessing.
    func dailyLevels(days: Int) -> [DayPoint] {
        let calendar = Calendar.current
        return stride(from: days - 1, through: 0, by: -1).compactMap { back -> DayPoint? in
            guard let date = calendar.date(byAdding: .day, value: -back, to: now) else { return nil }
            let key = BreakState.dayKey(for: date, calendar: calendar)
            // Each day on the ladder it was earned on, so changing band moves
            // today's point and leaves the rest of the week where it was.
            let earnedOn = state.baseline(on: key, current: baselineMinutes)
            let band = ScreenTimeBand.band(forBaselineMinutes: earnedOn)
            guard state.hasRecord(for: date, now: now, calendar: calendar) else {
                return DayPoint(date: date, key: key, minutes: nil, level: nil, band: band)
            }
            let minutes = state.unblocked(on: key)
            return DayPoint(
                date: date,
                key: key,
                minutes: minutes,
                level: StreakLevel.level(forDailyMinutes: Double(minutes), baseline: earnedOn),
                band: band
            )
        }
    }

    /// Average minutes a day over each of the last `count` weeks, oldest
    /// first, the current week last and still going. Weeks start on the
    /// calendar's first weekday.
    func weeklyAverages(count: Int) -> [PeriodPoint] {
        let calendar = Calendar.current
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: now) else { return [] }
        return stride(from: count - 1, through: 0, by: -1).compactMap { back in
            guard let start = calendar.date(byAdding: .weekOfYear, value: -back, to: thisWeek.start),
                  let end = calendar.date(byAdding: .day, value: 7, to: start) else { return nil }
            return period(from: start, to: end, isCurrent: back == 0, calendar: calendar)
        }
    }

    /// Average minutes a day over each of the last `count` calendar months,
    /// oldest first, the current month last.
    func monthlyAverages(count: Int) -> [PeriodPoint] {
        let calendar = Calendar.current
        guard let thisMonth = calendar.dateInterval(of: .month, for: now) else { return [] }
        return stride(from: count - 1, through: 0, by: -1).compactMap { back in
            guard let start = calendar.date(byAdding: .month, value: -back, to: thisMonth.start),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else { return nil }
            return period(from: start, to: end, isCurrent: back == 0, calendar: calendar)
        }
    }

    /// Only days the app was watching count, and today counts as it goes, the
    /// same as the flame's own average. The level is read on the ladder in
    /// force on the period's last recorded day.
    private func period(from start: Date, to end: Date, isCurrent: Bool, calendar: Calendar) -> PeriodPoint {
        var day = start
        var total = 0
        var counted = 0
        var lastKey: String?
        while day < end, day <= now {
            if state.hasRecord(for: day, now: now, calendar: calendar) {
                let key = BreakState.dayKey(for: day, calendar: calendar)
                total += state.unblocked(on: key)
                counted += 1
                lastKey = key
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        guard counted > 0, let lastKey else {
            return PeriodPoint(start: start, days: 0, minutes: nil, level: nil, isCurrent: isCurrent)
        }
        let average = Double(total) / Double(counted)
        let baseline = state.baseline(on: lastKey, current: baselineMinutes)
        return PeriodPoint(
            start: start,
            days: counted,
            minutes: average,
            level: StreakLevel.level(forDailyMinutes: average, baseline: baseline),
            isCurrent: isCurrent
        )
    }

    /// Average minutes a day over every recorded day in `points`, weighted by
    /// days so a half-recorded week does not count as much as a full one.
    func overallAverage(_ points: [PeriodPoint]) -> (minutes: Double, days: Int, level: StreakLevel)? {
        let days = points.reduce(0) { $0 + $1.days }
        guard days > 0 else { return nil }
        let total = points.reduce(0.0) { $0 + ($1.minutes ?? 0) * Double($1.days) }
        let average = total / Double(days)
        return (average, days, StreakLevel.level(forDailyMinutes: average, baseline: baselineMinutes))
    }

    /// A week or a month on the Month and Year graphs.
    struct PeriodPoint: Identifiable {
        let start: Date
        /// Days in it the app has a record for.
        let days: Int
        /// Average a day; `nil` when no day in it was recorded.
        let minutes: Double?
        let level: StreakLevel?
        let isCurrent: Bool

        var id: Date { start }
    }

    /// One day on the streak graph.
    struct DayPoint: Identifiable {
        let date: Date
        let key: String
        /// `nil` on a day the app was not watching.
        let minutes: Int?
        let level: StreakLevel?
        /// The ladder `level` was read from.
        let band: ScreenTimeBand

        var id: String { key }
    }
    var dailyUnblockedMinutes: Int { StreakLevel.dailyMinutes(for: settings) }
    var minutesToNextLevel: Int? { StreakLevel.minutesToNextLevel(from: settings) }
    var isCoolingDown: Bool { state.isCoolingDown(now: now) }
    var breaksRemaining: Int { state.breaksRemaining(limit: settings.breaksPerDay) }
    var canStartBreak: Bool { breaksRemaining > 0 && !isCoolingDown && !isStudying && blockPeriod == nil && state.blockingEnabled }

    var isStudying: Bool { state.isStudying(now: now) }

    /// A session needs the shield up to mean anything, and can't begin inside a
    /// break — the apps are open, so it would start by promising something
    /// that isn't true.
    var canStartStudy: Bool {
        state.blockingEnabled && blockedCount > 0 && !isOnBreak && !isStudying
    }

    var studyCountdownText: String {
        BreakState.countdown(from: state.remainingStudySeconds(now: now))
    }

    /// How much of the session is left, 0...1, for the ring.
    var studyProgress: Double {
        guard let start = state.studyStartedAt, let end = state.studyEndsAt else { return 0 }
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        return min(1, max(0, state.remainingStudySeconds(now: now) / total))
    }

    var countdownText: String {
        BreakState.countdown(from: state.remainingBreakSeconds(now: now))
    }

    var cooldownText: String {
        BreakState.countdown(from: state.remainingCooldownSeconds(now: now))
    }

    /// How much of the running break is left, 0...1, for the ring on the home
    /// screen. Zero when no break is running, which draws no arc at all.
    var breakProgress: Double {
        // From its real start: a calendar block can make a break shorter.
        let total = state.breakStartedAt.flatMap { start in
            state.breakEndsAt?.timeIntervalSince(start)
        } ?? Double(settings.breakMinutes * 60)
        guard total > 0 else { return 0 }
        return min(1, max(0, state.remainingBreakSeconds(now: now) / total))
    }

    // MARK: - Authorization

    /// `.individual` asks the current user to authorize restricting *their own*
    /// device. The `.child` variant would require a parent's Apple ID and is not
    /// what a self-control app wants.
    func requestAuthorization() async {
        do {
            try await AuthorizationCenter.shared.requestAuthorization(for: .individual)
        } catch {
            errorMessage = "Screen Time access was denied. Enable it in Settings › Screen Time, then reopen ScreenSense."
        }
        authorizationStatus = AuthorizationCenter.shared.authorizationStatus
    }

    // MARK: - Lifecycle

    /// Called on launch and every foreground. Repairs any break that expired
    /// while the app was closed, then re-reads whatever the extensions wrote.
    func refresh() {
        BreakEngine.reconcile()
        state = BreakStore.loadState()
        settings = BreakStore.loadSettings()
        profile = BreakStore.loadProfile()
        selection = BreakStore.loadSelection()
        authorizationStatus = AuthorizationCenter.shared.authorizationStatus
        hasPlus = PlusAccess.isActive()
        if hasPlus { plusPage = nil }
        // Without the journal there is nowhere to write it up.
        if !hasPlus {
            JournalStore.clearPending()
            isAskingDailyQuestion = false
            isAskingInstead = false
        }
        finishedSession = JournalStore.loadPending()
        blockCalendar = BlockCalendar.load()
        now = .now
        // A finished session is asked about first; the end-of-day question
        // waits until that sheet is gone.
        if finishedSession == nil, DailyQuestion.isDue(now: now) {
            isAskingDailyQuestion = true
        }
        if UserDefaults.standard.bool(forKey: OnboardingKeys.completed) {
            Task {
                await DailyQuestion.requestPermissionIfNeeded(wanted: hasPlus && settings.asksAfterBlockScreen)
                await DailyQuestion.reschedule()
            }
        }
        updateTicker()
        watchCalendar()
        // Even if nothing changed here: a break started from the block screen
        // may not have reached the widget, and a fresh launch has no older
        // state to compare against.
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Redraws around the next calendar block's start or end with the app open.
    private func watchCalendar() {
        edgeTimer?.invalidate()
        edgeTimer = nil
        guard let edge = blockCalendar.nextEdge(after: .now) else { return }
        // Before a block starts, too: when a break would first be cut short by
        // it, and when it is too late to start one.
        let moments = [TimeInterval(settings.breakMinutes * 60), BlockCalendar.shortestBreak, 0]
            .map { edge.addingTimeInterval(0.5 - $0) }
        guard let fire = moments.first(where: { $0 > .now }) else { return }
        let timer = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeTimer = timer
    }

    /// Runs while either countdown is live — the break, or the cooldown that
    /// follows it.
    private func updateTicker() {
        let needsTicking = state.isOnBreak(now: .now)
            || state.isCoolingDown(now: .now)
            || state.isStudying(now: .now)
        guard needsTicking else {
            ticker = nil
            return
        }
        guard ticker == nil else { return }

        ticker = Timer.publish(every: 1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] date in
                guard let self else { return }
                self.now = date

                // The in-app countdown hitting zero is a display concern; the
                // authoritative re-block comes from the monitor extension.
                // Reconciling here turns the finished break into a cooldown so
                // the UI doesn't briefly offer a break it would then refuse.
                if self.state.breakEndsAt != nil, !self.state.isOnBreak(now: date) {
                    self.refresh()
                    return
                }
                if self.state.studyEndsAt != nil, !self.state.isStudying(now: date) {
                    self.refresh()
                    return
                }

                if !self.state.isOnBreak(now: date),
                   !self.state.isCoolingDown(now: date),
                   !self.state.isStudying(now: date) {
                    self.ticker = nil
                }
            }
    }

    // MARK: - Calendar

    /// The calendar block stopping breaks right now.
    var blockPeriod: BlockCalendar.Period? { blockCalendar.period(at: now) }

    /// When a break is next possible, counting the wait and the calendar.
    var nextBreakTime: Date {
        blockCalendar.firstFreeTime(from: max(blockPeriod?.end ?? now, state.cooldownUntil ?? now))
    }

    /// When a break started now would be cut short by a block; `nil` if it
    /// would run its full length.
    var shortenedBreakEnd: Date? {
        let full = now.addingTimeInterval(TimeInterval(settings.breakMinutes * 60))
        guard let end = blockCalendar.breakEnd(from: now, minutes: settings.breakMinutes), end < full else { return nil }
        return end
    }

    /// Adds the block, or replaces the one with the same id.
    func saveBlock(_ block: CalendarBlock) {
        var block = block
        block.title = String(block.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(CalendarBlock.titleLimit))
        changeBlocks { blocks in
            if let index = blocks.firstIndex(where: { $0.id == block.id }) {
                blocks[index] = block
            } else {
                blocks.append(block)
            }
        }
    }

    /// Adds blocks from the iPhone's Calendar, in place of any from the same
    /// events. Days the user took off a block stay off.
    func importBlocks(_ new: [CalendarBlock]) {
        let sources = Set(new.compactMap(\.sourceID))
        changeBlocks { blocks in
            let old = blocks.filter { $0.sourceID.map(sources.contains) ?? false }
            blocks.removeAll { $0.sourceID.map(sources.contains) ?? false }
            blocks += new.map { block in
                var block = block
                block.title = String(block.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(CalendarBlock.titleLimit))
                if !block.weekdays.isEmpty {
                    for item in old where item.sourceID == block.sourceID { block.skippedDays.formUnion(item.skippedDays) }
                }
                return block
            }
        }
    }

    func clearCalendar() {
        changeBlocks { $0.removeAll() }
    }

    func deleteBlock(_ block: CalendarBlock) {
        changeBlocks { $0.removeAll { $0.id == block.id } }
    }

    /// Takes a block off one day. One that is only on that day is deleted.
    func skipBlock(_ block: CalendarBlock, on day: String) {
        changeBlocks { blocks in
            guard let index = blocks.firstIndex(where: { $0.id == block.id }) else { return }
            if blocks[index].weekdays.isEmpty {
                blocks.remove(at: index)
            } else {
                blocks[index].skippedDays.insert(day)
            }
        }
    }

    private func changeBlocks(_ body: (inout [CalendarBlock]) -> Void) {
        var blocks = BreakStore.loadCalendar()
        body(&blocks)
        BreakStore.saveCalendar(blocks)
        BreakEngine.calendarChanged()
        refresh()
    }

    // MARK: - Actions

    func commitSelection() {
        BreakStore.saveSelection(selection)
        // Re-apply immediately so newly added apps are blocked without waiting
        // for a toggle, but never while a break is in flight.
        if state.blockingEnabled, !state.isOnBreak(now: .now) {
            ShieldController.applyShield()
        }
        state = BreakStore.loadState()
    }

    func setBlocking(_ enabled: Bool) {
        // Settings disables the switch for the session; this is the same rule
        // for any other path that gets here.
        guard enabled || !isStudying else {
            errorMessage = "Blocking stays on until your \(wording.sessionNameLower) ends."
            return
        }
        guard !(enabled && selection.isEmpty && !PreviewEnvironment.isSimulator) else {
            errorMessage = BreakEngine.BreakError.noAppsSelected.errorDescription
            return
        }

        // The streak moves in the same read-modify-write as the switch itself,
        // so there is no instant where the two disagree about whether a run is
        // in progress.
        state = BreakStore.mutate { state in
            state.blockingEnabled = enabled
            if enabled {
                state.beginStreakIfNeeded()
            } else {
                state.endStreak()
            }
        }

        if enabled {
            if !state.isOnBreak(now: .now) { ShieldController.applyShield() }
        } else {
            ShieldController.clearShield()
        }
    }

    func startStudy(minutes: Int) {
        updateSettings { $0.studyMinutes = minutes }
        do {
            state = try BreakEngine.startStudy(minutes: minutes)
            now = .now
            updateTicker()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// There is always a way out of a session, but it costs the streak — the
    /// same price as switching blocking off, which a session otherwise forbids.
    func endStudyEarly() {
        BreakEngine.endStudy(source: "app/user", allowEarly: true, forfeitStreak: streakDays > 0)
        refresh()
    }

    func startBreak() {
        do {
            state = try BreakEngine.startBreak()
            now = .now
            updateTicker()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Settings

    /// Writes through to the shared container immediately, so the shield
    /// extension picks the change up on its very next launch — there is no
    /// "apply" step and no window where the two disagree.
    func updateSettings(_ body: (inout BreakSettings) -> Void) {
        var updated = settings
        body(&updated)
        updated.breaksPerDay = BreakRules.clampBreaksPerDay(updated.breaksPerDay)
        updated.breakMinutes = BreakRules.clampMinutes(updated.breakMinutes)
        updated.baselineMinutes = updated.baselineMinutes.map(BreakRules.clampBaselineMinutes)
        updated.studyMinutes = BreakRules.validStudyMinutes(updated.studyMinutes)
        updated.studyPresets = BreakRules.validStudyPresets(updated.studyPresets)
        guard updated != settings else { return }
        settings = updated
        BreakStore.saveSettings(updated)
    }

    /// Ending early does **not** refund the break — that's the point of a budget.
    ///
    /// The only call site allowed past `endBreak`'s early-trigger guard, because
    /// it is the only one that is a decision rather than a report.
    func endBreakEarly() {
        BreakEngine.endBreak(source: "app/user", allowEarly: true)
        refresh()
    }
}
