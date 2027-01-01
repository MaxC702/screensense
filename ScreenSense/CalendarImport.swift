import EventKit
import SwiftUI

/// One event from the iPhone's Calendar, with every time it happens in the
/// range that was read.
struct PhoneEvent: Identifiable, Equatable {
    /// Stays the same between imports, so an event is recognised the next time.
    let id: String
    let title: String
    let calendarID: String
    /// Marked "free" in the calendar, so it probably should not stop breaks.
    let isFree: Bool
    let times: [DateInterval]
    /// `Calendar` weekdays, if it repeats every week on them. Empty if it does
    /// not repeat, or repeats in a way a block cannot, such as once a month.
    let weekdays: Set<Int>
    /// Day stamp of the last day it repeats on, if that is known.
    let lastDay: String?

    /// The blocks that cover it: one that repeats for a weekly event, plus one
    /// for each time that does not fit the pattern. Empty if there are none left
    /// or it is too long to be a block.
    func blocks(now: Date, until end: Date, calendar: Calendar = .current) -> [CalendarBlock] {
        let once = times.filter { $0.end > now }.sorted { $0.start < $1.start }
            .compactMap { block(for: $0, calendar: calendar) }
        guard !weekdays.isEmpty, let weekly = weeklyBlock(from: once, until: end, calendar: calendar) else { return once }
        return [weekly] + once.filter { !Self.fits($0, weekly, calendar) }
    }

    private func block(for time: DateInterval, calendar: Calendar) -> CalendarBlock? {
        guard time.duration > 0, time.duration < 24 * 60 * 60 else { return nil }
        func minute(_ date: Date) -> Int {
            let parts = calendar.dateComponents([.hour, .minute], from: date)
            return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
        let block = CalendarBlock(
            title: title,
            day: BreakState.dayKey(for: time.start, calendar: calendar),
            startMinute: minute(time.start),
            endMinute: minute(time.end),
            sourceID: id
        )
        return block.endsBeforeStart ? nil : block
    }

    /// The usual time, on the usual days. Days it was moved or cancelled on are
    /// taken off.
    private func weeklyBlock(from once: [CalendarBlock], until end: Date, calendar: Calendar) -> CalendarBlock? {
        let usual = once.filter { weekdays.contains(Self.weekday($0.day, calendar)) }
        let groups = Dictionary(grouping: usual) { [$0.startMinute, $0.endMinute] }
        guard let group = groups.values.max(by: { ($0.count, $1[0].day) < ($1.count, $0[0].day) }),
              group.count > 1, var weekly = group.first, var day = Self.date(weekly.day, calendar)
        else { return nil }
        weekly.id = UUID()
        weekly.weekdays = weekdays
        weekly.lastDay = lastDay
        let days = Set(group.map(\.day))
        while day < end {
            let key = BreakState.dayKey(for: day, calendar: calendar)
            if let lastDay, key > lastDay { break }
            if weekdays.contains(calendar.component(.weekday, from: day)), !days.contains(key) {
                weekly.skippedDays.insert(key)
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return weekly
    }

    private static func fits(_ block: CalendarBlock, _ weekly: CalendarBlock, _ calendar: Calendar) -> Bool {
        block.startMinute == weekly.startMinute && block.endMinute == weekly.endMinute
            && weekly.weekdays.contains(weekday(block.day, calendar))
    }

    private static func date(_ key: String, _ calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    private static func weekday(_ key: String, _ calendar: Calendar) -> Int {
        date(key, calendar).map { calendar.component(.weekday, from: $0) } ?? 0
    }

    // MARK: - Importing again

    enum Status { case new, added, changed }

    /// Whether the blocks from an earlier import still match. Days the user has
    /// deleted since do not count as a difference.
    static func status(of blocks: [CalendarBlock], existing: [CalendarBlock], today: String) -> Status {
        guard !existing.isEmpty else { return .new }
        func times(_ blocks: [CalendarBlock]) -> Set<String> {
            Set(blocks.filter { !$0.weekdays.isEmpty || $0.day >= today }.map {
                "\($0.weekdays.isEmpty ? $0.day : "\($0.weekdays.sorted())\($0.lastDay ?? "")") \($0.startMinute) \($0.endMinute)"
            })
        }
        let cancelled = Set(blocks.flatMap(\.skippedDays))
        let known = Set(existing.flatMap(\.skippedDays))
        return times(blocks) == times(existing) && cancelled.isSubset(of: known) ? .added : .changed
    }
}

/// Reads the iPhone's Calendar. Nothing is ever written to it.
@MainActor
final class PhoneCalendar: ObservableObject {
    struct Source: Identifiable, Equatable {
        let id: String
        let title: String
        let account: String
        let color: Color
        /// Birthdays, and calendars someone else publishes, such as holidays.
        let isPublic: Bool
        let isGoogle: Bool
    }

    enum Phase { case loading, denied, ready }

    static let daysAhead = 90

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var sources: [Source] = []
    @Published private(set) var events: [PhoneEvent] = []
    /// Whether a Google account is on the iPhone, even one with no events.
    @Published private(set) var hasGoogle = false
    private(set) var readUntil = Date.now
    private let store = EKEventStore()

    func load() async {
        guard await hasAccess() else {
            phase = .denied
            return
        }
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: .now)
        let end = calendar.date(byAdding: .day, value: Self.daysAhead, to: start) ?? start
        let store = store
        let found = await Task.detached { Self.read(store, from: start, to: end) }.value
        readUntil = end
        sources = found.sources
        events = found.events
        hasGoogle = found.hasGoogle
        phase = .ready
    }

    private func hasAccess() async -> Bool {
        if #available(iOS 17, *) {
            if EKEventStore.authorizationStatus(for: .event) == .fullAccess { return true }
            return (try? await store.requestFullAccessToEvents()) ?? false
        }
        return (try? await store.requestAccess(to: .event)) ?? false
    }

    nonisolated private static func read(
        _ store: EKEventStore, from start: Date, to end: Date
    ) -> (sources: [Source], events: [PhoneEvent], hasGoogle: Bool) {
        let all = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { event in
                !event.isAllDay && event.status != .canceled && event.calendar != nil
                    && !(event.attendees ?? []).contains { $0.isCurrentUser && $0.participantStatus == .declined }
            }
        let groups = Dictionary(grouping: all, by: key)
        let events = groups.map { id, items -> PhoneEvent in
            let items = items.sorted { $0.startDate < $1.startDate }
            let rules = items.lazy.compactMap(\.recurrenceRules).first { !$0.isEmpty } ?? []
            let days = weekdays(rules, items)
            return PhoneEvent(
                id: id,
                title: items[0].title ?? "",
                calendarID: items[0].calendar.calendarIdentifier,
                isFree: items[0].availability == .free,
                times: items.map { DateInterval(start: $0.startDate, end: max($0.startDate, $0.endDate)) },
                weekdays: days,
                lastDay: days.isEmpty ? nil : lastDay(rules[0], id, items[0].calendar, store, from: start)
            )
        }
        let used = Set(events.map(\.calendarID))
        let google = Set(store.sources.filter { source in
            isGoogle(
                syncs: source.sourceType == .calDAV,
                account: source.title,
                calendars: source.calendars(for: .event).map(\.title)
            )
        }.map(\.sourceIdentifier))
        let sources = store.calendars(for: .event).filter { used.contains($0.calendarIdentifier) }.map {
            Source(
                id: $0.calendarIdentifier,
                title: $0.title,
                account: $0.source?.title ?? "",
                color: Color(cgColor: $0.cgColor),
                isPublic: $0.type == .birthday || $0.type == .subscription,
                isGoogle: google.contains($0.source?.sourceIdentifier ?? "")
            )
        }
        return (
            sources.sorted { ($0.account, $0.title) < ($1.account, $1.title) },
            events.sorted { ($0.times[0].start, $0.title) < ($1.times[0].start, $1.title) },
            !google.isEmpty
        )
    }

    /// iOS does not say which accounts are Google's, so this goes by the names.
    /// An account is called "Gmail" or its address unless the user renames it,
    /// and its main calendar is named after the address. One with its own domain
    /// can be missed, so the import screen also offers every calendar.
    nonisolated static func isGoogle(syncs: Bool, account: String, calendars: [String]) -> Bool {
        // An account with Calendars turned off has none.
        guard syncs, !calendars.isEmpty else { return false }
        return ([account] + calendars).contains { name in
            ["gmail", "google"].contains { name.localizedCaseInsensitiveContains($0) }
        }
    }

    /// The same for every time a repeating event happens, moved ones included.
    nonisolated private static func key(_ event: EKEvent) -> String {
        "\(event.calendar.calendarIdentifier)|\(event.calendarItemExternalIdentifier ?? event.calendarItemIdentifier)"
    }

    /// The weekdays of an event that repeats every week, or every day.
    nonisolated private static func weekdays(_ rules: [EKRecurrenceRule], _ items: [EKEvent]) -> Set<Int> {
        guard rules.count == 1, let rule = rules.first, rule.interval == 1,
              rule.frequency == .weekly || rule.frequency == .daily else { return [] }
        let seen = Dictionary(grouping: items) { Calendar.current.component(.weekday, from: $0.startDate) }
        if let days = rule.daysOfTheWeek, !days.isEmpty {
            let named = Set(days.map(\.dayOfTheWeek.rawValue))
            // They are in the event's own time zone, which can be a day off.
            return named.isSubset(of: Set(seen.keys)) ? named : Set(seen.keys)
        }
        if rule.frequency == .daily { return Set(1...7) }
        return seen.max { $0.value.count < $1.value.count }.map { [$0.key] } ?? []
    }

    nonisolated private static func lastDay(
        _ rule: EKRecurrenceRule, _ id: String, _ calendar: EKCalendar, _ store: EKEventStore, from start: Date
    ) -> String? {
        guard let end = rule.recurrenceEnd else { return nil }
        if let date = end.endDate { return BreakState.dayKey(for: date) }
        // Set to stop after a number of times, so the last one has to be looked
        // for. Three years, because EventKit reads at most four at once.
        let far = Calendar.current.date(byAdding: .year, value: 3, to: start) ?? start
        return store.events(matching: store.predicateForEvents(withStart: start, end: far, calendars: [calendar]))
            .filter { key($0) == id }.map(\.startDate).max().map { BreakState.dayKey(for: $0) }
    }
}
