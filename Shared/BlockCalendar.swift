import Foundation

/// A stretch of time in the calendar when no break can be taken. Apps are
/// blocked outside it too; what it adds is that breaks are off.
///
/// Stored as a day and minutes rather than as dates, so 3 PM stays 3 PM when
/// the clocks change or the phone changes time zone.
struct CalendarBlock: Codable, Equatable, Identifiable {
    var id = UUID()
    var title = ""
    /// Day stamp (`BreakState.dayKey`) of the only day it is on, or the first
    /// day it may be on if it repeats.
    var day: String
    var startMinute: Int
    /// At or before `startMinute` means the next day, so 10 PM to 7 AM works.
    var endMinute: Int
    /// `Calendar` weekdays (1 is Sunday) it repeats on every week. Empty for once.
    var weekdays: Set<Int> = []
    /// Days it was taken off, by deleting one day or ending it early.
    var skippedDays: Set<String> = []
    /// Day stamp of the last day it repeats on. `nil` for no end.
    var lastDay: String?
    /// The event in the iPhone's Calendar it was imported from.
    var sourceID: String?

    var endsNextDay: Bool { endMinute <= startMinute }

    /// The longest a block that runs past midnight can be.
    static let longestOvernight = 12 * 60

    /// The end was set before the start by mistake. 11 PM to 7 AM is a night,
    /// but 3 PM to 2 PM would be 23 hours. Midnight is the end of the same day.
    var endsBeforeStart: Bool {
        if startMinute == endMinute { return true }
        guard endsNextDay, endMinute != 0 else { return false }
        return endMinute + 24 * 60 - startMinute > Self.longestOvernight
    }

    static let titleLimit = 40
    static let untitled = "Blocked time"
    var name: String { title.isEmpty ? Self.untitled : title }
}

/// One time a block happens.
struct BlockOccurrence: Equatable, Identifiable {
    let block: CalendarBlock
    /// The day it starts on.
    let day: String
    let start: Date
    let end: Date

    var id: String { "\(block.id.uuidString)-\(day)" }
    func contains(_ date: Date) -> Bool { start <= date && date < end }
}

/// The user's blocks, and the questions the rest of the app asks of them.
struct BlockCalendar: Equatable {
    var blocks: [CalendarBlock]
    var calendar: Calendar = .current

    /// Empty without Plus. The blocks stay saved, and apply again with it.
    static func load() -> BlockCalendar {
        BlockCalendar(blocks: PlusAccess.isActive() ? BreakStore.loadCalendar() : [])
    }

    /// A break shorter than this is not worth spending one on, so breaks stop
    /// this long before a block starts.
    static let shortestBreak: TimeInterval = 60
    /// How far ahead to look for where a run of blocks ends. Past a week,
    /// weekly blocks only repeat themselves.
    private static let lookahead: TimeInterval = 8 * 24 * 60 * 60

    // MARK: - Occurrences

    /// Everything that overlaps the time between the two dates, earliest first.
    func occurrences(from start: Date, to end: Date) -> [BlockOccurrence] {
        guard !blocks.isEmpty, start < end else { return [] }
        var found: [BlockOccurrence] = []
        // From the day before, for one that runs past midnight.
        var day = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: start)) ?? start
        while day < end {
            for block in blocks {
                if let item = occurrence(of: block, on: day), item.start < end, item.end > start {
                    found.append(item)
                }
            }
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        return found.sorted { ($0.start, $0.end, $0.id) < ($1.start, $1.end, $1.id) }
    }

    private func occurrence(of block: CalendarBlock, on day: Date) -> BlockOccurrence? {
        let key = BreakState.dayKey(for: day, calendar: calendar)
        guard !block.skippedDays.contains(key) else { return nil }
        if block.weekdays.isEmpty {
            guard key == block.day else { return nil }
        } else {
            // Day stamps sort as dates.
            guard key >= block.day, key <= block.lastDay ?? key,
                  block.weekdays.contains(calendar.component(.weekday, from: day)) else { return nil }
        }
        guard let endDay = block.endsNextDay ? calendar.date(byAdding: .day, value: 1, to: day) : day,
              let start = time(block.startMinute, on: day),
              let end = time(block.endMinute, on: endDay), start < end else { return nil }
        return BlockOccurrence(block: block, day: key, start: start, end: end)
    }

    private func time(_ minute: Int, on day: Date) -> Date? {
        calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0, of: day)
    }

    // MARK: - Breaks

    /// The time without breaks around a moment. Blocks that touch or overlap
    /// count as one, so `end` is when a break is really possible again.
    struct Period: Equatable {
        let name: String
        let end: Date
    }

    /// The period stopping a break from starting at `date`, if any. Includes
    /// one that is about to start.
    func period(at date: Date) -> Period? {
        guard !blocks.isEmpty else { return nil }
        let soon = date.addingTimeInterval(Self.shortestBreak)
        let items = occurrences(from: date, to: date.addingTimeInterval(Self.lookahead))
        guard let first = items.first, first.start < soon else { return nil }
        var end = first.end
        var used = 1
        for item in items.dropFirst() where item.start <= end.addingTimeInterval(Self.shortestBreak - 1) {
            used += 1
            end = max(end, item.end)
        }
        return Period(name: used == 1 ? first.block.name : CalendarBlock.untitled, end: end)
    }

    /// The first moment from `date` on that no block covers.
    func firstFreeTime(from date: Date) -> Date { period(at: date)?.end ?? date }

    /// When a break started at `date` ends: after its full length, or when the
    /// next block starts. `nil` if none can be started.
    func breakEnd(from date: Date, minutes: Int) -> Date? {
        guard period(at: date) == nil else { return nil }
        let full = date.addingTimeInterval(TimeInterval(minutes * 60))
        return occurrences(from: date, to: full).first?.start ?? full
    }

    /// The next time a block starts or ends, which is when the screens change.
    func nextEdge(after date: Date) -> Date? {
        occurrences(from: date, to: date.addingTimeInterval(Self.lookahead))
            .flatMap { [$0.start, $0.end] }
            .filter { $0 > date }
            .min()
    }
}

extension Date {
    /// "6:00 PM", with the day in front once the time alone could be mistaken
    /// for today's.
    func blockTimeText(now: Date = .now) -> String {
        let time = formatted(date: .omitted, time: .shortened)
        guard timeIntervalSince(now) >= 24 * 60 * 60 else { return time }
        return "\(formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }
}
