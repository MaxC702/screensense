import Foundation
import FoundationModels
import os
import Vision
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// An activity found in a photo or in what the user typed.
struct FoundActivity: Equatable {
    var title: String
    /// Minutes since midnight.
    var start: Int
    /// `nil` if it was not written.
    var end: Int?
    /// `Calendar` weekdays, for one that repeats every week. Empty for once.
    var weekdays: Set<Int> = []
    /// Day stamp, for one that is on a single day.
    var day: String?
}

// MARK: - Times

/// Reads times as people write them. Kept out of the AI's hands because it gets
/// some of them wrong.
enum ScheduleTime {
    struct Range: Equatable {
        var start: Int
        var end: Int?
    }

    private static let noon = 12 * 60, day = 24 * 60
    private static let clock = #"(\d{1,2})(?:[:.](\d{2}))?(?:\s*([ap])(?:\.?m)?\b\.?)?"#
    private static let rangePattern = try? NSRegularExpression(
        pattern: #"(?<![\d:.])"# + clock + #"\s*(?:-|–|—|−|~|to|until)\s*"# + clock + #"(?![\d:])"#,
        options: .caseInsensitive
    )
    private static let singlePattern = try? NSRegularExpression(
        pattern: #"(?<![\d:.])(?:(\d{1,2})[:.](\d{2})(?:\s*([ap])(?:\.?m)?\b\.?)?|(\d{1,2})\s*([ap])\.?m\b\.?)(?![\d:])"#,
        options: .caseInsensitive
    )

    private struct Clock {
        let hour: Int, minute: Int
        /// "a", "p", or nothing.
        let half: String?
        /// "08" and "14" can only be one time of day.
        let isExact: Bool

        init?(hour: String?, minute: String?, half: String?) {
            guard let hour, let number = Int(hour), number <= 24 else { return nil }
            let minutes = minute.flatMap(Int.init) ?? 0
            guard minutes < 60 else { return nil }
            self.hour = number % 24
            self.minute = minutes
            self.half = number > 12 ? nil : half?.lowercased()
            isExact = number > 12 || number == 0 || hour.hasPrefix("0")
        }

        /// The times of day it could be.
        var choices: [Int] {
            if isExact, half == nil { return [hour * 60 + minute] }
            let morning = (hour % 12) * 60 + minute
            switch half {
            case "a": return [morning]
            case "p": return [morning + noon]
            default: return [morning, morning + noon]
            }
        }

        /// With nothing to go on, 7 to 11 is the morning and 12 to 6 the afternoon.
        var likely: Int {
            choices.count == 1 ? choices[0] : choices[(7...11).contains(hour) ? 0 : 1]
        }
    }

    /// The first time or range of times in the text, and the text without it.
    /// `after` is the time of the row above, for times that say no AM or PM.
    static func find(in text: String, after previous: Int? = nil) -> (range: Range, rest: String)? {
        let whole = NSRange(text.startIndex..., in: text)
        func group(_ match: NSTextCheckingResult, _ index: Int) -> String? {
            Swift.Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        func without(_ match: NSTextCheckingResult) -> String {
            guard let found = Swift.Range(match.range, in: text) else { return text }
            return clean(text.replacingCharacters(in: found, with: " "))
        }
        func pick(_ clock: Clock) -> Int {
            guard let previous, clock.choices.count > 1 else { return clock.likely }
            return clock.choices.first { $0 > previous } ?? clock.likely
        }
        if let match = rangePattern?.firstMatch(in: text, range: whole),
           let first = Clock(hour: group(match, 1), minute: group(match, 2), half: group(match, 3)),
           let second = Clock(hour: group(match, 4), minute: group(match, 5), half: group(match, 6)) {
            // "9 - 10am" says it once for both. The shortest range that fits is
            // the one that was meant.
            func length(_ start: Int, _ end: Int) -> Int { (end - start + day - 1) % day + 1 }
            let start: Int
            if first.choices.count > 1, second.choices.count == 1 {
                start = first.choices.min { length($0, second.choices[0]) < length($1, second.choices[0]) } ?? first.likely
            } else {
                start = pick(first)
            }
            let end = second.choices.min { length(start, $0) < length(start, $1) }
            return (Range(start: start, end: end), without(match))
        }
        if let match = singlePattern?.firstMatch(in: text, range: whole),
           let clock = Clock(
               hour: group(match, 1) ?? group(match, 4), minute: group(match, 2), half: group(match, 3) ?? group(match, 5)
           ) {
            return (Range(start: pick(clock), end: nil), without(match))
        }
        return nil
    }

    /// "HH:mm", as the AI is asked to write it.
    static func exact(_ text: String) -> Int? {
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, (0...24).contains(parts[0]), (0..<60).contains(parts[1]) else { return nil }
        return (parts[0] * 60 + parts[1]) % day
    }

    static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—|()[]•·"))
    }
}

// MARK: - Photos

/// A word or line found in a photo. The box is 0 to 1, from the top left.
struct PhotoText: Equatable {
    var text: String
    var box: CGRect
}

/// Reads a timetable with a column for each weekday. Which day something is on
/// comes from where it is, which is more reliable than asking an AI.
struct WeekGrid {
    private struct Column {
        let weekday: Int
        let x: CGFloat
    }
    private struct Label {
        let y: CGFloat
        let range: ScheduleTime.Range
    }

    /// The hours down the side of a calendar, as a straight line through them, so
    /// that one that was misread does no harm.
    private struct Hours {
        let first: Double, perHeight: Double

        init?(_ texts: [PhotoText]) {
            let points = texts.flatMap { text in Self.minutes(text.text).map { (y: Double(text.box.midY), minute: Double($0)) } }
            var best: (fit: Int, first: Double, perHeight: Double)?
            for a in points {
                for b in points where b.y > a.y + 0.01 && b.minute > a.minute {
                    let slope = (b.minute - a.minute) / (b.y - a.y), first = a.minute - slope * a.y
                    let fit = Set(points.filter { abs(first + slope * $0.y - $0.minute) < 6 }.map(\.y)).count
                    if fit > best?.fit ?? 2 { best = (fit, first, slope) }
                }
            }
            // Most of them have to agree.
            guard let best, best.fit * 2 > Set(points.map(\.y)).count else { return nil }
            first = best.first
            perHeight = best.perHeight
        }

        func minute(at y: CGFloat) -> Double { first + perHeight * Double(y) }

        /// "9 AM", "09:00", "9" and "Noon". Without AM or PM it can be either.
        static func minutes(_ text: String) -> [Int] {
            let text = text.lowercased().filter { !$0.isWhitespace && $0 != "." }
            if text == "noon" { return [12 * 60] }
            let number = String(text.prefix { $0.isNumber })
            guard let hour = Int(number), hour <= 24 else { return [] }
            switch text.dropFirst(number.count) {
            case "am", "a": return hour <= 12 ? [hour % 12 * 60] : []
            case "pm", "p": return hour <= 12 ? [(hour % 12 + 12) * 60] : []
            case "", ":00": return hour < 12 ? [hour * 60, (hour + 12) * 60] : [hour % 24 * 60] + (hour == 12 ? [0] : [])
            default: return []
            }
        }
    }

    private let columns: [Column]
    private let labels: [Label]
    private let hours: Hours?
    private let cells: [[PhotoText]]

    /// `nil` if the photo has no row of weekdays. Each line is given as its words.
    init?(lines: [[PhotoText]]) {
        guard let (columns, header) = Self.header(in: lines.flatMap { $0 }) ?? Self.singleDay(in: lines) else { return nil }
        let gap = columns.count > 1 ? (columns[columns.count - 1].x - columns[0].x) / CGFloat(columns.count - 1) : 0.727
        // -1 is the times on the left.
        func zone(_ x: CGFloat) -> Int? {
            if x < columns[0].x - gap * 0.55 { return -1 }
            return columns.indices.min { abs(columns[$0].x - x) < abs(columns[$1].x - x) }
                .flatMap { abs(columns[$0].x - x) < gap * 0.65 ? $0 : nil }
        }

        var cells = Array(repeating: [PhotoText](), count: columns.count)
        var left: [PhotoText] = []
        for words in lines {
            let words = words.filter { $0.box.midY > header.maxY }
            guard let whole = Self.join(words) else { continue }
            // Text from columns side by side can be read as one line.
            let parts = whole.box.width > gap * 0.95
                ? Dictionary(grouping: words) { zone($0.box.midX) }.values.compactMap(Self.join)
                : [whole]
            for part in parts {
                guard let zone = zone(part.box.midX) else { continue }
                if zone < 0 { left.append(part) } else { cells[zone].append(part) }
            }
        }

        left.sort { $0.box.midY < $1.box.midY }
        var labels: [Label] = []
        for item in left {
            guard let range = ScheduleTime.find(in: item.text, after: labels.last?.range.start)?.range else { continue }
            labels.append(Label(y: item.box.midY, range: range))
        }
        hours = labels.contains { $0.range.end != nil } ? nil : Hours(left)
        self.columns = columns
        self.labels = labels
        self.cells = cells.map { $0.sorted { $0.box.minY < $1.box.minY } }
    }

    private static func join(_ words: [PhotoText]) -> PhotoText? {
        guard let first = words.first else { return nil }
        return PhotoText(
            text: words.map(\.text).joined(separator: " "),
            box: words.dropFirst().reduce(first.box) { $0.union($1.box) }
        )
    }

    /// The topmost row with at least three different weekdays in it.
    private static func header(in words: [PhotoText]) -> (columns: [Column], box: CGRect)? {
        func row(_ items: [PhotoText], around word: PhotoText) -> [PhotoText] {
            items.filter { abs($0.box.midY - word.box.midY) < max(word.box.height, 0.01) }.sorted { $0.box.midX < $1.box.midX }
        }
        /// The place of each word in an evenly spaced row, since one in the
        /// middle may not have been read.
        func places(_ row: [PhotoText]) -> [Int]? {
            let x = row.map(\.box.midX)
            guard row.count >= 3, let gap = zip(x.dropFirst(), x).map(-).min(), gap > 0 else { return nil }
            let places = x.map { Int((($0 - x[0]) / gap).rounded()) }
            return places[places.count - 1] < 7 && Set(places).count == places.count ? places : nil
        }
        func result(_ row: [PhotoText], _ places: [Int], first: Int) -> (columns: [Column], box: CGRect)? {
            guard let box = join(row)?.box, let last = places.last else { return nil }
            let start = row[0].box.midX, gap = (row[row.count - 1].box.midX - start) / CGFloat(last)
            return ((0...last).map { place in
                let x = places.firstIndex(of: place).map { row[$0].box.midX } ?? start + gap * CGFloat(place)
                return Column(weekday: (first - 1 + place) % 7 + 1, x: x)
            }, box)
        }
        let named = words.filter { weekday($0.text) != nil }.sorted { $0.box.midY < $1.box.midY }
        for word in named {
            let row = row(named, around: word)
            let days = row.compactMap { weekday($0.text) }
            guard let places = places(row), zip(days, places).allSatisfy({ ($0 - days[0] + 7) % 7 == $1 }) else { continue }
            if let found = result(row, places, first: days[0]) { return found }
        }
        // "M T W T F"
        let letters = words.filter { $0.text.count == 1 && "SMTWF".contains($0.text) }.sorted { $0.box.midY < $1.box.midY }
        let week = Array("SMTWTFSSMTWTFS")
        for word in letters {
            let row = row(letters, around: word)
            guard row.count >= 4, let places = places(row) else { continue }
            let text = row.compactMap(\.text.first)
            let fits = (0..<7).filter { offset in zip(text, places).allSatisfy { week[offset + $1] == $0 } }
            if fits.count == 1, let found = result(row, places, first: fits[0] + 1) { return found }
        }
        return nil
    }

    /// A calendar showing one day, with the hours down the left.
    private static func singleDay(in lines: [[PhotoText]]) -> (columns: [Column], box: CGRect)? {
        let left = lines.compactMap(join).filter { $0.box.midX < 0.2 }
        guard Hours(left) != nil,
              let name = lines.flatMap({ $0 }).first(where: { weekday($0.text) != nil && $0.text.count > 2 }),
              let day = weekday(name.text), name.box.midY < 0.35 else { return nil }
        // So that the column starts where the hours end.
        let edge = left.filter { !Hours.minutes($0.text).isEmpty }.map(\.box.maxX).max() ?? 0.15
        return ([Column(weekday: day, x: edge + 0.4)], name.box)
    }

    private static let weekdayNames: [[String]] = {
        var english = Calendar(identifier: .gregorian)
        english.locale = Locale(identifier: "en_US")
        return [english, .current].map { $0.standaloneWeekdaySymbols.map { $0.lowercased() } }
    }()

    /// "Mon", "Tues" or "WEDNESDAY".
    static func weekday(_ word: String) -> Int? {
        let word = word.lowercased().trimmingCharacters(in: .letters.inverted)
        guard word.count >= 2 else { return nil }
        for names in weekdayNames {
            let found = names.indices.filter { names[$0].hasPrefix(word) }
            if found.count == 1 { return found[0] + 1 }
        }
        return nil
    }

    // MARK: Activities

    private struct Cell {
        var lines: [PhotoText]
        var range: ScheduleTime.Range?
        /// The lines up to the one with the time.
        var beforeTime: [String]
        var others: [String]
    }

    func activities(in pixels: PhotoPixels?) -> [FoundActivity] {
        let block = { (box: CGRect) in pixels?.block(around: box) }
        var found: [FoundActivity] = []
        for (column, texts) in zip(columns, cells) {
            for cell in Self.group(texts, rowOf: row, block: block) {
                let names = cell.beforeTime.isEmpty ? Self.withoutPlace(cell.others) : cell.beforeTime
                var title = names.isEmpty ? cell.others.first ?? "" : SplitWords.join(names)
                // A single letter on the last line is often not read at all.
                if let last = cell.lines.last, cell.range == nil, pixels?.hasText(below: last.box) == true {
                    title = SplitWords.finish(title)
                }
                // A page number, or the day of the month under a weekday.
                // One letter is a speck, or part of something else.
                guard title.filter(\.isLetter).count > 1, let range = cell.range ?? time(beside: cell.lines, block: block) else { continue }
                if let index = found.firstIndex(where: {
                    $0.title.lowercased() == title.lowercased() && $0.start == range.start && $0.end == range.end
                }) {
                    found[index].weekdays.insert(column.weekday)
                } else {
                    found.append(FoundActivity(title: title, start: range.start, end: range.end, weekdays: [column.weekday]))
                }
            }
        }
        return found.sorted { ($0.start, $0.title) < ($1.start, $1.title) }
    }

    /// Leaves out lines such as "Room 204", but not the number in "MATH 201".
    private static func withoutPlace(_ lines: [String]) -> [String] {
        lines.enumerated().filter { index, line in
            index == 0 || !line.contains(where: \.isNumber)
                || index == 1 && line.allSatisfy(\.isNumber) && lines[0].allSatisfy(\.isLetter)
        }.map(\.element)
    }

    /// Lines close together are one activity.
    private static func group(
        _ texts: [PhotoText], rowOf: (PhotoText) -> Int?, block: (CGRect) -> (top: CGFloat, bottom: CGFloat)?
    ) -> [Cell] {
        var cells: [Cell] = []
        /// The block that the last cell is in.
        var inside: (top: CGFloat, bottom: CGFloat)?
        for text in texts {
            let time = ScheduleTime.find(in: text.text)
            let rest = ScheduleTime.clean(time?.rest ?? text.text)
            var joins = false
            if let last = cells.last, let line = last.lines.last {
                // A line of only "e" is lower than the others.
                let isNear = inside.map { text.box.midY < $0.bottom }
                    ?? (text.box.minY - line.box.maxY < 0.8 * min(line.box.height, text.box.height))
                joins = isNear
                    && (time == nil || last.range == nil) && rowOf(line) == rowOf(text)
            }
            if !joins {
                cells.append(Cell(lines: [], range: nil, beforeTime: [], others: []))
                inside = rowOf(text) == nil ? block(text.box) : nil
            }
            var cell = cells.removeLast()
            cell.lines.append(text)
            if let time {
                cell.beforeTime = cell.others + (rest.isEmpty ? [] : [rest])
                cell.range = time.range
            } else if !rest.isEmpty {
                cell.others.append(rest)
            }
            cells.append(cell)
        }
        return cells
    }

    /// The row of a table it is in, if the times on the left are ranges.
    private func row(_ text: PhotoText) -> Int? {
        guard labels.contains(where: { $0.range.end != nil }) else { return nil }
        return labels.indices.min { abs(labels[$0].y - text.box.midY) < abs(labels[$1].y - text.box.midY) }
    }

    private func time(beside lines: [PhotoText], block: (CGRect) -> (top: CGFloat, bottom: CGFloat)?) -> ScheduleTime.Range? {
        guard let first = lines.first else { return nil }
        if let row = row(first) { return labels[row].range }
        if let hours {
            if let block = block(first.box), let start = Self.round(hours.minute(at: block.top)),
               let end = Self.round(hours.minute(at: block.bottom)), end - start >= 10 {
                return ScheduleTime.Range(start: start, end: end % (24 * 60))
            }
            // The name is a little below the start.
            guard let minute = Self.round(hours.minute(at: first.box.minY)) else { return nil }
            return ScheduleTime.Range(start: minute / 15 * 15, end: nil)
        }
        // A table with the start of each row on the left.
        return labels.min { abs($0.y - first.box.midY) < abs($1.y - first.box.midY) }?.range
    }

    /// To 5 minutes. Blocks are drawn a little short, so close to the half hour
    /// means it.
    private static func round(_ minutes: Double) -> Int? {
        let half = Int((minutes / 30).rounded()) * 30
        let rounded = abs(minutes - Double(half)) < 4.5 ? half : Int((minutes / 5).rounded()) * 5
        return (0...(24 * 60)).contains(rounded) ? rounded : nil
    }
}

/// The colours of a photo, for finding the block that some text is in.
struct PhotoPixels {
    private let width: Int, height: Int
    private let bytes: [UInt8]
    private let page: [Int]

    init?(_ photo: CGImage) {
        let scale = min(1, 2600 / Double(max(photo.width, photo.height)))
        let width = Int(Double(photo.width) * scale), height = Int(Double(photo.height) * scale)
        guard width > 10, height > 10 else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(photo, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // The most common colour is the page's.
        var counts: [Int: [Int]] = [:]
        for index in stride(from: 0, to: width * height, by: 37) {
            let (red, green, blue) = (Int(bytes[index * 4]) / 16, Int(bytes[index * 4 + 1]) / 16, Int(bytes[index * 4 + 2]) / 16)
            counts[red * 256 + green * 16 + blue, default: []].append(index)
        }
        let common = counts.values.max { $0.count < $1.count } ?? []
        page = (0..<3).map { part in common.reduce(0) { $0 + Int(bytes[$1 * 4 + part]) } / max(1, common.count) }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    private func colour(_ x: Int, _ y: Int) -> [Int] {
        let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return (0..<3).map { Int(bytes[index + $0]) }
    }

    private static func distance(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max() ?? 0 }

    /// The colour behind some text, which is the most common one in its box, and
    /// the places across the text to look at.
    private func background(of box: CGRect) -> (colour: [Int], columns: [Int])? {
        let left = Int(box.minX * CGFloat(width)), right = Int(box.maxX * CGFloat(width))
        guard right - left > 4 else { return nil }
        let columns = Array(stride(from: left, through: right, by: max(1, (right - left) / 40)))
        var counts: [[Int]: (count: Int, sum: [Int])] = [:]
        for y in stride(from: Int(box.minY * CGFloat(height)), through: Int(box.maxY * CGFloat(height)), by: 2) {
            for x in columns {
                let colour = colour(x, y)
                var entry = counts[colour.map { $0 / 12 }] ?? (0, [0, 0, 0])
                entry.count += 1
                entry.sum = zip(entry.sum, colour).map(+)
                counts[colour.map { $0 / 12 }] = entry
            }
        }
        return counts.values.max { $0.count < $1.count }.map { most in (most.sum.map { $0 / most.count }, columns) }
    }

    /// Whether there is another line of text under this one, in the same block.
    func hasText(below box: CGRect) -> Bool {
        guard let (inside, _) = background(of: box), Self.distance(inside, page) > 8 else { return false }
        let line = box.height * CGFloat(height), left = Int(box.minX * CGFloat(width)), start = Int(box.maxY * CGFloat(height))
        var marks = 0
        for y in (start + Int(line * 0.1))...(start + Int(line * 1.1)) {
            let row = (left...(left + Int(line * 0.8))).map { Self.distance(colour($0, y), inside) }
            // Past the end of the block.
            if row.filter({ $0 > 24 }).count * 10 > row.count * 9 { break }
            marks += row.filter { $0 > 60 }.count
        }
        return Double(marks) > Double(line * line) * 0.03
    }

    /// The top and bottom, 0 to 1, of the block that the text is written at the
    /// top of. `nil` if there is none.
    func block(around box: CGRect) -> (top: CGFloat, bottom: CGFloat)? {
        let line = box.height * CGFloat(height)
        let top = Int(box.minY * CGFloat(height)), bottom = Int(box.maxY * CGFloat(height))
        guard line > 4, let (inside, columns) = background(of: box) else { return nil }
        // Straight on the page, which would measure most of the day.
        guard Self.distance(inside, page) > 8 else { return nil }

        // Just left of the text there are no letters, which can be the same
        // colour as the page.
        let side = max(0, (columns.first ?? 0) - max(2, Int(line * 0.12)))
        let hasSide = Self.distance(colour(side, (top + bottom) / 2), inside) < 10
        func isInside(_ y: Int) -> Bool {
            hasSide && Self.distance(colour(side, y), inside) < 10 || columns.filter { Self.distance(colour($0, y), inside) < 10 }.count * 10 >= columns.count * 3
        }
        func isPage(_ y: Int) -> Bool {
            columns.filter { Self.distance(colour($0, y), page) < 14 }.count * 2 > columns.count
        }
        /// To the last row of the block. The line for the time now can cross it.
        func edge(from start: Int, _ step: Int) -> Int {
            var last = start, y = start + step
            while y > 0, y < height, abs(y - last) <= max(2, Int(line * 0.4)) {
                if isInside(y) { last = y } else if isPage(y) { break }
                y += step
            }
            return last
        }
        let first = edge(from: top, -1), last = edge(from: bottom, 1)
        // Names are at the top of a block. Anything else is the page behind it.
        guard CGFloat(top - first) < line * 1.5, last < height - 2, CGFloat(last - first) > line * 1.05 else { return nil }
        return (CGFloat(first) / CGFloat(height), CGFloat(last + 1) / CGFloat(height))
    }
}

// MARK: - Words

/// Puts back together words that a narrow block cut in two, such as "semin" and
/// "ar". Two words on two lines stay two.
enum SplitWords {
    static func join(_ lines: [String]) -> String {
        var result: [String] = []
        for line in lines {
            let words = line.split(separator: " ").map(String.init)
            guard let next = words.first else { continue }
            if let last = result.last, isOne(last, next) {
                let start = last.hasSuffix("-") && isWord(last.dropLast() + next) ? String(last.dropLast()) : last
                result[result.count - 1] = start + next
                result += words.dropFirst()
            } else {
                result += words
            }
        }
        return result.joined(separator: " ")
    }

    /// "lectur" as "lecture", when the end of it was not read.
    static func finish(_ title: String) -> String {
        var words = title.split(separator: " ").map(String.init)
        guard let last = words.last, last.count > 3, last.allSatisfy(\.isLetter), !isWord(last) else { return title }
        let endings = completions(of: last).filter {
            $0.count > last.count && $0.count <= last.count + 2 && $0.lowercased().hasPrefix(last.lowercased())
        }
        guard let whole = endings.min(by: { $0.count < $1.count }) else { return title }
        words[words.count - 1] = last + whole.dropFirst(last.count)
        return words.joined(separator: " ")
    }

    private static func isOne(_ first: String, _ second: String) -> Bool {
        // The rest of a word does not start with a capital, unless all of it is.
        guard let end = first.last, let start = second.first, end.isLetter || end == "-", start.isLetter,
              start.isLowercase || (first.count > 1 && first == first.uppercased()) else { return false }
        if end == "-" { return true }
        if isWord(first + second) { return true }
        // A name or a shortened word that the dictionary does not have.
        return !isWord(first) && !isWord(second) && start.isLowercase || second.count == 1 && !["a", "&"].contains(second)
    }

    #if canImport(UIKit)
    private static let checker = UITextChecker()
    private static let languages: [String] = {
        let known = UITextChecker.availableLanguages
        let own = Locale.preferredLanguages.compactMap { language in
            known.first { $0 == language.replacingOccurrences(of: "-", with: "_") } ?? known.first { $0 == language.prefix(2) }
        }
        return Array(NSOrderedSet(array: own.prefix(2) + ["en_US"])) as? [String] ?? ["en_US"]
    }()

    private static func isWord(_ word: String) -> Bool {
        let word = word.lowercased(), range = NSRange(location: 0, length: word.utf16.count)
        return languages.contains {
            checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: $0).location == NSNotFound
        }
    }

    private static func completions(of word: String) -> [String] {
        let word = word.lowercased(), range = NSRange(location: 0, length: word.utf16.count)
        return languages.flatMap { checker.completions(forPartialWordRange: range, in: word, language: $0) ?? [] }
    }
    #else
    private static func isWord(_ word: String) -> Bool {
        NSSpellChecker.shared.checkSpelling(of: word.lowercased(), startingAt: 0, language: "en_US", wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
    }

    private static func completions(of word: String) -> [String] {
        NSSpellChecker.shared.completions(forPartialWordRange: NSRange(location: 0, length: word.utf16.count), in: word.lowercased(), language: "en_US", inSpellDocumentWithTag: 0) ?? []
    }
    #endif
}

// MARK: - Lists

/// Reads a list with the days and the time on each line, such as
/// "MATH 101 MWF 9:05-9:55", or with the day as a heading above its lines.
enum WeekList {
    /// `nil` if a line with a time has no day, or there are fewer than two.
    static func activities(in lines: [String]) -> [FoundActivity]? {
        var found: [FoundActivity] = []
        var heading: Set<Int> = []
        for line in lines {
            let (days, rest) = weekdays(in: line)
            guard let time = ScheduleTime.find(in: rest) else {
                if !days.isEmpty, !rest.contains(where: \.isLetter) { heading = days }
                continue
            }
            // Two times with a name each need reading, not matching.
            guard ScheduleTime.find(in: time.rest) == nil else { return nil }
            let on = days.isEmpty ? heading : days
            guard !on.isEmpty, time.rest.contains(where: \.isLetter) else { return nil }
            if let index = found.firstIndex(where: {
                $0.title.lowercased() == time.rest.lowercased() && $0.start == time.range.start && $0.end == time.range.end
            }) {
                found[index].weekdays.formUnion(on)
            } else {
                found.append(FoundActivity(title: time.rest, start: time.range.start, end: time.range.end, weekdays: on))
            }
        }
        return found.count > 1 ? found : nil
    }

    private static let initials = ["Su": 1, "M": 2, "Tu": 3, "T": 3, "W": 4, "Th": 5, "R": 5, "F": 6, "Sa": 7]

    /// The weekdays in a line, and the line without them.
    private static func weekdays(in line: String) -> (days: Set<Int>, rest: String) {
        var days: Set<Int> = []
        var rest: [Substring] = []
        for word in line.split(separator: " ") {
            // "Mon-Fri" is every day between, and "Tue/Thu" is both.
            let parts = word.split { !$0.isLetter }
            let named = parts.compactMap { weekday(String($0)) }
            if !parts.isEmpty, named.count == parts.count, !word.contains(where: \.isNumber) {
                if named.count == 2, word.contains(where: "-–—".contains) {
                    days.formUnion((0..<7).map { (named[0] - 1 + $0) % 7 + 1 }.prefix { $0 != named[1] } + [named[1]])
                } else {
                    days.formUnion(named)
                }
            } else if let several = letters(String(word)) {
                days.formUnion(several)
            } else {
                rest.append(word)
            }
        }
        return (days, rest.joined(separator: " "))
    }

    /// "mwf" as "monday wednesday friday".
    static func spellingOutDays(in text: String) -> String {
        let names = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
        let forms = ["mwf": [2, 4, 6], "mw": [2, 4], "wf": [4, 6], "tth": [3, 5], "tuth": [3, 5], "tr": [3, 5], "mtwthf": [2, 3, 4, 5, 6]]
        return text.split(separator: " ").map { word in
            let days = letters(String(word)).map { $0.sorted() } ?? forms[word.lowercased()]
            return days.map { $0.map { names[$0 - 1] }.joined(separator: ", ") } ?? String(word)
        }.joined(separator: " ")
    }

    private static func weekday(_ word: String) -> Int? {
        // "we" is also a word, and "We" is not.
        guard word.count > 2 || word.first?.isUppercase == true else { return nil }
        let singular = word.count > 5 && word.lowercased().hasSuffix("days") ? String(word.dropLast()) : word
        return WeekGrid.weekday(singular)
    }

    /// "MWF" or "TTh".
    private static func letters(_ word: String) -> Set<Int>? {
        var left = Substring(word.trimmingCharacters(in: .punctuationCharacters))
        var days: [Int] = []
        guard left.count > 1, left.count < 9 else { return nil }
        while !left.isEmpty {
            guard let length = [2, 1].first(where: { initials[String(left.prefix($0))] != nil && left.count >= $0 }),
                  let day = initials[String(left.prefix(length))], day > days.last ?? 0 else { return nil }
            days.append(day)
            left = left.dropFirst(length)
        }
        return Set(days)
    }
}

// MARK: - Reader

/// Finds activities in a photo or in text. Everything is done on the iPhone.
enum ScheduleReader {
    enum Problem: Error {
        /// No text, or nothing in it with a time.
        case nothingFound
        /// This needs Apple Intelligence, and the iPhone does not have it.
        case notSupported
        case turnedOff
        case notReady
        case failed
    }

    static let textLimit = 1500

    static func read(photo: CGImage) async throws -> [FoundActivity] {
        let lines = try await Task.detached(priority: .userInitiated) { try words(in: photo) }.value
        if let grid = WeekGrid(lines: lines) {
            let pixels = PhotoPixels(photo)
            let found = grid.activities(in: pixels)
            if !found.isEmpty { return found }
        }
        return try await read(text: rows(lines).joined(separator: "\n"), isPhoto: true)
    }

    static func read(text: String, isPhoto: Bool = false, now: Date = .now) async throws -> [FoundActivity] {
        let text = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(textLimit))
        guard text.contains(where: \.isNumber) || text.localizedCaseInsensitiveContains("noon") else { throw Problem.nothingFound }
        if let list = WeekList.activities(in: text.components(separatedBy: .newlines)) { return list }
        guard #available(iOS 26, macOS 26, *) else { throw Problem.notSupported }
        let found = try await ScheduleAI.read(text, isPhoto: isPhoto, now: now)
        guard !found.isEmpty else { throw Problem.nothingFound }
        return found
    }

    /// Text side by side as one line, since columns are read separately.
    private static func rows(_ lines: [[PhotoText]]) -> [String] {
        var rows: [[PhotoText]] = []
        for line in lines {
            guard let first = line.first else { continue }
            if let last = rows.last?.first, abs(last.box.midY - first.box.midY) < min(last.box.height, first.box.height) * 0.5 {
                rows[rows.count - 1] += line
            } else {
                rows.append(line)
            }
        }
        return rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
    }

    /// Lines from top to bottom, each as its words.
    private static func words(in photo: CGImage) throws -> [[PhotoText]] {
        // A tall screenshot is shrunk before it is read, and small names are
        // misread. So it is read in parts that overlap.
        let full = CGFloat(photo.height), part = min(full, CGFloat(photo.width) * 1.1)
        let count = part < full ? Int(((full - part) / (part * 0.85)).rounded(.up)) + 1 : 1
        var found: [[PhotoText]] = []
        for index in 0..<count {
            let top = count > 1 ? (full - part) * CGFloat(index) / CGFloat(count - 1) : 0
            guard let image = photo.cropping(to: CGRect(x: 0, y: top, width: CGFloat(photo.width), height: part)) else { continue }
            for line in try lines(in: image) {
                let box = line.dropFirst().reduce(line[0].box) { $0.union($1.box) }
                // Cut through by the edge. The next part has all of it.
                if index > 0, box.minY < 0.004 { continue }
                if index < count - 1, box.maxY > 0.996 { continue }
                let words = line.map { word -> PhotoText in
                    var word = word
                    word.box.origin.y = (word.box.minY * part + top) / full
                    word.box.size.height *= part / full
                    return word
                }
                let isRepeat = found.contains { other in
                    other.contains { $0.box.contains(CGPoint(x: words[0].box.midX, y: words[0].box.midY)) }
                }
                if !isRepeat { found.append(words) }
            }
        }
        return found.sorted { $0[0].box.midY < $1[0].box.midY }
    }

    private static func lines(in image: CGImage) throws -> [[PhotoText]] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        // Finding the language by itself can turn "Work" into "YIOM".
        request.automaticallyDetectsLanguage = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).compactMap { line -> [PhotoText]? in
            guard let text = line.topCandidates(1).first else { return nil }
            var words: [PhotoText] = []
            var start = text.string.startIndex
            for part in text.string.split(separator: " ") {
                guard let range = text.string.range(of: part, range: start..<text.string.endIndex) else { continue }
                start = range.upperBound
                let box = (try? text.boundingBox(for: range))??.boundingBox ?? line.boundingBox
                words.append(PhotoText(
                    text: String(part), box: CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height)
                ))
            }
            return words.isEmpty ? nil : words
        }
    }
}

// MARK: - Apple Intelligence

@available(iOS 26, macOS 26, *)
private enum ScheduleAI {
    @Generable enum Day: String, CaseIterable {
        case sunday, monday, tuesday, wednesday, thursday, friday, saturday
        var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
    }

    @Generable enum Repeats { case everyWeek, once }

    @Generable struct Item {
        @Guide(description: "Short name of the activity") var title: String
        @Guide(description: "everyWeek for a routine, once for a single date") var repeats: Repeats
        @Guide(description: "All the weekdays it is on. Every day means all seven") var days: [Day]
        @Guide(description: "The letter of its date, if it says date A or date B. Otherwise empty") var date: String
        @Guide(description: "Start time as 24-hour HH:mm. Empty if it was not given") var start: String
        @Guide(description: "End time as 24-hour HH:mm. Empty if it was not given") var end: String
        @Guide(description: "Length in minutes, only if a length such as an hour was given. Otherwise 0") var minutes: Int
    }

    @Generable struct Plan {
        @Guide(description: "Each different activity once, with all its days together") var items: [Item]
    }

    static func read(_ text: String, isPhoto: Bool, now: Date) async throws -> [FoundActivity] {
        switch SystemLanguageModel.default.availability {
        case .available: break
        case .unavailable(.appleIntelligenceNotEnabled): throw ScheduleReader.Problem.turnedOff
        case .unavailable(.modelNotReady): throw ScheduleReader.Problem.notReady
        default: throw ScheduleReader.Problem.notSupported
        }
        var found: [FoundActivity] = []
        do {
            for part in parts(of: text) {
                let (lettered, dates) = withLetters(WeekList.spellingOutDays(in: part), now: now)
                // Most of what is in a photo is not an activity, and the model
                // makes something up for a line such as "9 AM".
                if isPhoto, dates.isEmpty, !namesDay(part) { continue }
                // A new session each time, so that one activity's days don't end
                // up on another.
                let plan = try await LanguageModelSession(instructions: instructions).respond(
                    to: lettered, generating: Plan.self, options: GenerationOptions(samplingMode: .greedy)
                ).content
                var items = plan.items.compactMap { check($0, in: part, dates: dates, now: now) }
                if items.count == 1 { items[0] = withWrittenTime(items[0], from: part) }
                for item in takingOutGap(part, from: items) where !found.contains(item) { found.append(item) }
            }
        } catch {
            Logger(subsystem: "com.chernobayev.screenblock", category: "schedule").error("\(String(describing: error))")
            throw ScheduleReader.Problem.failed
        }
        return found
    }

    /// The text cut at commas, "and" and new lines, where both sides have a time.
    private static func parts(of text: String) -> [String] {
        let breaks = text.replacingOccurrences(
            of: #"\s*(?:[,;\n]+|\.\s|\band\b|\bthen\b)\s*"#, with: "\u{0}$0\u{0}", options: [.regularExpression, .caseInsensitive]
        ).components(separatedBy: "\u{0}")
        var parts = [""]
        for (index, piece) in breaks.enumerated() {
            // Every other piece is what it was cut at.
            guard index % 2 == 0, index > 0 else {
                parts[parts.count - 1] += piece
                continue
            }
            let isGap = piece.range(of: gapWords, options: [.regularExpression, .caseInsensitive])?.lowerBound == piece.startIndex
            // A name here belongs to the time after it, and a day on its own to
            // the time before.
            if hasTime(parts[parts.count - 1]), !isGap, hasTime(piece) || !isOnlyDays(piece) {
                parts.append(piece)
            } else {
                parts[parts.count - 1] += piece
            }
        }
        if parts.count > 1, let last = parts.last, !hasTime(last) {
            parts.removeLast()
            parts[parts.count - 1] += " " + last
        }
        return parts.map(ScheduleTime.clean)
    }

    private static func namesDay(_ text: String) -> Bool {
        let other: Set = ["weekday", "weekdays", "weekend", "weekends", "daily", "everyday"]
        let words = WeekList.spellingOutDays(in: text).lowercased().split { !$0.isLetter }.map(String.init)
        return words.contains { other.contains($0) || $0.count > 2 && WeekGrid.weekday($0) != nil } || text.localizedCaseInsensitiveContains("every day")
    }

    private static func isOnlyDays(_ text: String) -> Bool {
        let small: Set = ["on", "to", "every", "day", "the", "weekdays", "weekends", "week", "through", "each"]
        return text.lowercased().split { !$0.isLetter }.allSatisfy { small.contains(String($0)) || WeekGrid.weekday(String($0)) != nil }
    }

    /// "Jan 9" is a date and not a time.
    private static func hasTime(_ text: String) -> Bool {
        let text = withLetters(text, now: .now).text
        return text.contains(where: \.isNumber) || text.localizedCaseInsensitiveContains("noon")
    }

    /// The time as the app reads it, if it is written in a way the app knows.
    private static func withWrittenTime(_ item: FoundActivity, from text: String) -> FoundActivity {
        let timed = withLetters(text, now: .now).text.replacingOccurrences(of: gapWords + ".*", with: "", options: [.regularExpression, .caseInsensitive])
        // "530" is for the model.
        guard timed.range(of: #"\d{3}"#, options: .regularExpression) == nil,
              let found = ScheduleTime.find(in: timed), ScheduleTime.find(in: found.rest) == nil,
              found.range.end != nil || !found.rest.contains(where: \.isNumber) else { return item }
        var item = item
        item.start = found.range.start
        if let end = found.range.end { item.end = end }
        func says(_ pattern: String) -> Bool { timed.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let half = 12 * 60
        let shift = says(#"\bmorning\b"#) && item.start >= half && !says(#"\d\s*p\.?m"#) ? -half
            : says(#"\b(afternoon|evening)\b"#) && item.start < half && !says(#"\d\s*a\.?m"#) ? half : 0
        item.start += shift
        if let end = item.end, found.range.end != nil { item.end = (end + shift + 2 * half) % (2 * half) }
        return item
    }

    private static let gapWords = #"\b(except|excluding|but not|apart from|minus)\b"#

    private static let instructions = """
        You turn a person's schedule into calendar items. Only include activities that are in it. \
        Never invent an activity or a time. A weekday on its own, such as "wed", means every week.
        """

    /// Replaces "tomorrow", "next Tuesday" and "Jan 9" with a letter each, and
    /// gives their day stamps. The model gets dates wrong, even ones it only has
    /// to copy.
    private static func withLetters(_ text: String, now: Date) -> (text: String, dates: [String: String]) {
        let calendar = Calendar.current
        var english = Calendar(identifier: .gregorian)
        english.locale = Locale(identifier: "en_US")
        let today = calendar.startOfDay(for: now)
        func replace(_ pattern: String, _ date: ([String]) -> Date?) {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return }
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: result).map { String(result[$0]) } ?? "" }
                guard let range = Range(match.range, in: result), let date = date(groups) else { continue }
                let key = BreakState.dayKey(for: date)
                let isEvening = ["tonight", "this evening"].contains(groups[0].lowercased())
                let letter = dates.first { $0.value == key }?.key ?? String(UnicodeScalar(UInt8(65 + dates.count % 26)))
                dates[letter] = key
                result.replaceSubrange(range, with: "once on date \(letter)" + (isEvening ? " in the evening" : ""))
            }
        }
        var result = text
        var dates: [String: String] = [:]
        replace(#"\btomorrow\b"#) { _ in calendar.date(byAdding: .day, value: 1, to: today) }
        replace(#"\b(today|tonight|this (morning|afternoon|evening))\b"#) { _ in today }
        replace(#"\b(?:this|next)(?: coming)? ([a-z]{3,})\b"#) { groups in
            guard let weekday = WeekGrid.weekday(groups[1]) else { return nil }
            return calendar.nextDate(after: today, matching: DateComponents(weekday: weekday), matchingPolicy: .nextTime)
        }
        let months = english.shortStandaloneMonthSymbols.map { $0.lowercased() }
        func date(_ month: String, _ day: String) -> Date? {
            guard let month = months.firstIndex(of: month.lowercased()), let day = Int(day), (1...31).contains(day) else { return nil }
            let wanted = DateComponents(month: month + 1, day: day)
            return calendar.nextDate(after: today.addingTimeInterval(-1), matching: wanted, matchingPolicy: .strict)
        }
        let names = "(" + months.joined(separator: "|") + ")[a-z]*"
        replace(#"\b(?:on )?"# + names + #"\.? (\d{1,2})(?:st|nd|rd|th)?\b(?![:\d])"#) { date($0[1], $0[2]) }
        replace(#"\b(?:on )?(\d{1,2})(?:st|nd|rd|th)? (?:of )?"# + names + #"\b"#) { date($0[2], $0[1]) }
        return (result, dates)
    }

    /// Makes two activities of "9 to 5 except lunch 12 to 1".
    private static func takingOutGap(_ text: String, from found: [FoundActivity]) -> [FoundActivity] {
        guard let word = text.range(of: gapWords, options: [.regularExpression, .caseInsensitive]),
              let gap = ScheduleTime.find(in: String(text[word.upperBound...]))?.range, let gapEnd = gap.end else { return found }
        func hasGap(_ item: FoundActivity) -> Bool {
            guard let end = item.end else { return false }
            return item.start < gap.start && gap.start < gapEnd && gapEnd < end
        }
        guard found.filter(hasGap).count == 1 else { return found }
        return found.filter { $0.start != gap.start || $0.end != gapEnd }.flatMap { item -> [FoundActivity] in
            guard hasGap(item) else { return [item] }
            var before = item, after = item
            before.end = gap.start
            after.start = gapEnd
            return [before, after]
        }
    }

    /// Puts right what the model is known to get wrong, and leaves out an
    /// activity whose time it made up.
    private static func check(_ item: Item, in text: String, dates: [String: String], now: Date) -> FoundActivity? {
        guard let start = ScheduleTime.exact(item.start), isWritten(start, in: text) else { return nil }
        let words = item.title.lowercased().split { !$0.isLetter }.filter { $0.count > 2 }
        guard words.isEmpty || words.contains(where: { text.lowercased().contains($0) }) else { return nil }
        var end = ScheduleTime.exact(item.end).flatMap { isWritten($0, in: text) ? $0 : nil }
        if item.minutes > 0, item.minutes < 24 * 60, end == nil { end = (start + item.minutes) % (24 * 60) }
        if end == start { end = nil }
        var activity = FoundActivity(title: ScheduleTime.clean(item.title), start: start, end: end)

        let calendar = Calendar.current
        let days = Set(item.days.map(\.number))
        let today = BreakState.dayKey(for: now)
        let date = dates[item.date.uppercased().replacingOccurrences(of: "DATE", with: "").trimmingCharacters(in: .whitespaces)]
        let isOnDay = date.flatMap(day).map { days.isEmpty || days.contains(calendar.component(.weekday, from: $0)) } ?? false
        if case .everyWeek = item.repeats, !isOnDay, !days.isEmpty {
            activity.weekdays = days
            return activity
        }
        if let date {
            activity.day = date
            return activity
        }
        // No date, so the next such day.
        let next = (0..<8).compactMap { calendar.date(byAdding: .day, value: $0, to: now) }.first { date in
            (days.isEmpty || days.contains(calendar.component(.weekday, from: date)))
                && (!calendar.isDate(date, inSameDayAs: now) || start > minute(of: now))
        }
        activity.day = next.map { BreakState.dayKey(for: $0) } ?? today
        return activity
    }

    private static func minute(of date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private static func day(_ key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard key.count == 10, parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// Whether the hour is in the text, so a made-up time can be left out.
    private static func isWritten(_ minute: Int, in text: String) -> Bool {
        let hour = minute / 60, half = hour % 12 == 0 ? 12 : hour % 12
        let word = hour == 12 ? "noon" : hour == 0 ? "midnight" : nil
        if let word, text.localizedCaseInsensitiveContains(word) { return true }
        let past = String(format: "%02d", minute % 60)
        let forms = Set(["\(hour)", String(format: "%02d", hour), "\(half)"].flatMap { [$0, $0 + past] })
        return text.split { !$0.isNumber }.contains { forms.contains(String($0)) }
    }
}
