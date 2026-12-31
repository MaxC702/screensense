import WidgetKit

/// What the widget shows at one moment, worked out from the saved state.
struct BreaksEntry: TimelineEntry {
    enum Status: Equatable {
        case ready
        case onBreak(until: Date)
        case coolingDown(until: Date)
        case inSession(until: Date)
        /// A calendar block, and when a break is next possible.
        case inBlock(until: Date)
        case usedUp
        case blockingOff
    }

    let date: Date
    let status: Status
    let breaksLeft: Int
    let breaksPerDay: Int
    let breakMinutes: Int
    /// How much of the ring is drawn, 0...1. Breaks left, or time left while a
    /// break or a session is running — the same as the ring on Home.
    let ringFraction: Double
    let streakDays: Int
    let level: StreakLevel
    let sessionName: String

    init(state saved: BreakState, settings: BreakSettings, blocks: BlockCalendar, sessionName: String, date: Date) {
        let state = saved.predicted(at: date, cooldownMinutes: settings.cooldownMinutes)
        let left = state.breaksRemaining(limit: settings.breaksPerDay)

        self.date = date
        self.breaksLeft = left
        self.breaksPerDay = settings.breaksPerDay
        self.breakMinutes = settings.breakMinutes
        self.streakDays = state.streakDays(now: date)
        self.level = StreakLevel.current(state: state, settings: settings, now: date)
        self.sessionName = sessionName

        var fraction = Double(left) / Double(max(settings.breaksPerDay, 1))
        if !state.blockingEnabled {
            status = .blockingOff
            fraction = 0
        } else if let end = state.studyEndsAt {
            status = .inSession(until: end)
            fraction = Self.timeLeft(from: state.studyStartedAt, to: end, at: date)
        } else if let end = state.breakEndsAt {
            status = .onBreak(until: end)
            fraction = Self.timeLeft(from: state.breakStartedAt, to: end, at: date)
        } else if left == 0 {
            // Before the cooldown: the last break starts one too, and it would
            // count down to a break that does not exist.
            status = .usedUp
        } else if let period = blocks.period(at: date) {
            status = .inBlock(until: blocks.firstFreeTime(from: max(period.end, state.cooldownUntil ?? period.end)))
        } else if state.isCoolingDown(now: date), let end = state.cooldownUntil {
            let free = blocks.firstFreeTime(from: end)
            status = free > end ? .inBlock(until: free) : .coolingDown(until: end)
        } else {
            status = .ready
        }
        ringFraction = fraction
    }

    private static func timeLeft(from start: Date?, to end: Date, at date: Date) -> Double {
        guard let start, end > start else { return 1 }
        return min(1, max(0, end.timeIntervalSince(date) / end.timeIntervalSince(start)))
    }

    /// For the widget gallery, before there is anything to read.
    static let sample = BreaksEntry(
        state: BreakState(
            breaksUsed: 1,
            blockingEnabled: true,
            streakStartedOn: Calendar.current.date(byAdding: .day, value: -11, to: .now)
        ),
        settings: BreakSettings(),
        blocks: BlockCalendar(blocks: []),
        sessionName: "Focus period",
        date: .now
    )
}

extension BreakState {
    /// The state as it will be at `date` if nobody touches the app before then:
    /// a break that has run out has become a cooldown, a finished session is
    /// over, and midnight has given the breaks back.
    ///
    /// This is what lets the widget be right without being told. Every one of
    /// those moments is known in advance, so the Monitor extension, which has
    /// very little memory to work in, does not have to wake it.
    func predicted(at date: Date, cooldownMinutes: Int) -> BreakState {
        var state = self
        if let end = state.breakEndsAt, end <= date {
            if let start = state.breakStartedAt {
                state.recordUnblocked(
                    minutes: Int((end.timeIntervalSince(start) / 60).rounded()),
                    startedOn: BreakState.dayKey(for: start)
                )
            }
            state.cooldownUntil = end.addingTimeInterval(TimeInterval(cooldownMinutes * 60))
            state.breakStartedAt = nil
            state.breakEndsAt = nil
        }
        if let end = state.studyEndsAt, end <= date {
            state.studyStartedAt = nil
            state.studyEndsAt = nil
        }
        state.rollDayIfNeeded(now: date)
        return state
    }
}

struct BreaksProvider: TimelineProvider {
    func placeholder(in context: Context) -> BreaksEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (BreaksEntry) -> Void) {
        completion(context.isPreview ? .sample : Self.entries(now: .now)[0])
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BreaksEntry>) -> Void) {
        completion(Timeline(entries: Self.entries(now: .now), policy: .atEnd))
    }

    /// One entry now and one at each moment the picture changes, up to midnight.
    private static func entries(now: Date) -> [BreaksEntry] {
        let state = BreakStore.peekState()
        let settings = BreakStore.loadSettings()
        let blocks = BlockCalendar.load()
        let sessionName = SessionWording.current.sessionName
        return changeDates(state: state, settings: settings, blocks: blocks, now: now).map {
            BreaksEntry(state: state, settings: settings, blocks: blocks, sessionName: sessionName, date: $0)
        }
    }

    static func changeDates(
        state: BreakState,
        settings: BreakSettings,
        blocks: BlockCalendar,
        now: Date,
        calendar: Calendar = .current
    ) -> [Date] {
        var dates: Set<Date> = [now]

        if let end = state.breakEndsAt {
            dates.formUnion(steps(from: now, to: end))
            dates.insert(end.addingTimeInterval(TimeInterval(settings.cooldownMinutes * 60)))
        }
        if let end = state.studyEndsAt { dates.formUnion(steps(from: now, to: end)) }
        if let end = state.cooldownUntil { dates.insert(end) }
        if let midnight = calendar.date(
            byAdding: .day, value: 1, to: calendar.startOfDay(for: now)
        ) {
            dates.insert(midnight)
            for item in blocks.occurrences(from: now, to: midnight) {
                // Breaks stop a minute before a block does.
                dates.insert(item.start.addingTimeInterval(1 - BlockCalendar.shortestBreak))
                dates.insert(item.end)
            }
        }
        // Nothing past midnight: the timeline is worked out again there.
        let last = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? .distantFuture
        return dates.filter { $0 >= now && $0 <= max(last, state.breakEndsAt ?? last, state.studyEndsAt ?? last) }.sorted()
    }

    /// The clock in the ring counts down by itself, but the ring only moves
    /// when there is an entry for it: thirty at most, and at least a minute apart.
    private static func steps(from now: Date, to end: Date) -> [Date] {
        let length = end.timeIntervalSince(now)
        guard length > 0 else { return [] }
        let step = max(60, length / 30)
        return Array(stride(from: step, to: length, by: step)).map { now.addingTimeInterval($0) } + [end]
    }
}
