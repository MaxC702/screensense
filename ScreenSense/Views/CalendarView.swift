import SwiftUI

/// The calendar: blocks of time when no break can be taken. Tap an empty time
/// to add one, tap a block to change it.
struct CalendarView: View {
    @EnvironmentObject private var model: AppModel

    enum Span: String, CaseIterable, Identifiable {
        case day, threeDays, week, month
        var id: String { rawValue }

        var title: String {
            switch self {
            case .day: return "Day"
            case .threeDays: return "3 days"
            case .week: return "Week"
            case .month: return "Month"
            }
        }
    }

    @AppStorage("calendar.span") private var span: Span = .threeDays
    /// Any time on the first day shown, or in the week or month shown.
    @State private var anchor = Date.now
    @State private var editing: BlockDraft?
    @State private var importing: ImportView.From?
    @State private var reading = false
    @State private var confirmingClear = false

    private var calendar: Calendar { .current }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            spanPicker
            if let note { noteText(note) }
            if model.blockCalendar.blocks.isEmpty {
                VStack(spacing: 8) {
                    Button("Add from a photo or text") { reading = true }
                    Button("Import from Google Calendar") { importing = .google }
                    Button("Import from iPhone Calendar") { importing = .iPhone }
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            if span == .month {
                MonthGrid(month: anchor, blocks: model.blockCalendar) { day in
                    anchor = day
                    span = .day
                }
            } else {
                TimeGrid(
                    days: days,
                    blocks: model.blockCalendar,
                    onPickDay: { day in
                        anchor = day
                        span = .day
                    },
                    onAdd: { editing = .new(on: $0, minute: $1) },
                    onOpen: { editing = BlockDraft(block: $0.block, day: $0.day, isNew: false) }
                )
            }
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(item: $editing) { draft in
            BlockEditor(draft: draft).environmentObject(model)
        }
        .alert("Clear calendar?", isPresented: $confirmingClear) {
            Button("Delete all blocks", role: .destructive) { model.clearCalendar() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes every block in ScreenSense. Your iPhone and Google calendars are not changed.")
        }
        .sheet(isPresented: $reading) { ScheduleView().environmentObject(model) }
        .sheet(item: $importing) { ImportView(from: $0).environmentObject(model) }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 4) {
            Text(title)
                .font(Theme.display(28))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if !isShowingToday {
                Button("Today") { anchor = .now }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(Theme.foreground)
                    .padding(.horizontal, 6)
                    .frame(height: 40)
            }
            iconButton("chevron.left", "Earlier") { move(-1) }
            iconButton("chevron.right", "Later") { move(1) }
            Menu {
                Button("New block", systemImage: "plus", action: addBlock)
                Button("Add from a photo or text", systemImage: "text.viewfinder") { reading = true }
                Button("Import from Google Calendar", systemImage: "calendar") { importing = .google }
                Button("Import from iPhone Calendar", systemImage: "calendar") { importing = .iPhone }
                if !model.blockCalendar.blocks.isEmpty {
                    Divider()
                    Button("Clear calendar", systemImage: "trash", role: .destructive) { confirmingClear = true }
                }
            } label: {
                icon("plus")
            }
            .accessibilityLabel("Add")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
        .padding(.top, 12)
        .padding(.bottom, 12)
    }

    private func iconButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { icon(symbol) }
            .accessibilityLabel(label)
    }

    private func icon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 17))
            .foregroundColor(Theme.muted)
            .frame(width: 36, height: 40)
            .contentShape(Rectangle())
    }

    private func addBlock() {
        // The next full hour today, or 9 AM on another day.
        let day = isShowingToday ? Date.now : (days.first ?? anchor)
        let hour = isShowingToday ? min(calendar.component(.hour, from: .now) + 1, 23) : 9
        editing = .new(on: day, minute: hour * 60)
    }

    private var title: String {
        if span == .day { return anchor.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
        let shown = span == .month ? anchor : (days.first ?? anchor)
        return shown.formatted(.dateTime.month(.wide).year())
    }

    private var spanPicker: some View {
        HStack(spacing: 8) {
            ForEach(Span.allCases) { item in
                ChoiceChip(title: item.title, selected: item == span, height: 34) { span = item }
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
    }

    private var note: String? {
        if !model.state.blockingEnabled { return "Blocking is off, so these blocks do nothing until you turn it on in Settings." }
        if model.blockCalendar.blocks.isEmpty {
            return span == .month
                ? "Tap a day, then tap or hold a time, to add a block. You can't take breaks during a block."
                : "Tap or hold a time to add a block. You can't take breaks during a block."
        }
        return nil
    }

    private func noteText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundColor(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .padding(.bottom, 12)
    }

    // MARK: - Dates

    private var days: [Date] {
        let first: Date
        let count: Int
        switch span {
        case .day, .month: (first, count) = (calendar.startOfDay(for: anchor), 1)
        case .threeDays: (first, count) = (calendar.startOfDay(for: anchor), 3)
        case .week:
            (first, count) = (calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? calendar.startOfDay(for: anchor), 7)
        }
        return (0..<count).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    private var isShowingToday: Bool {
        span == .month
            ? calendar.isDate(anchor, equalTo: .now, toGranularity: .month)
            : days.contains(where: calendar.isDateInToday)
    }

    private func move(_ direction: Int) {
        let (unit, count): (Calendar.Component, Int)
        switch span {
        case .day: (unit, count) = (.day, 1)
        case .threeDays: (unit, count) = (.day, 3)
        case .week: (unit, count) = (.day, 7)
        case .month: (unit, count) = (.month, 1)
        }
        anchor = calendar.date(byAdding: unit, value: direction * count, to: anchor) ?? anchor
    }
}

// MARK: - Day, 3 days, week

/// Hours down the side and a column for each day.
private struct TimeGrid: View {
    let days: [Date]
    let blocks: BlockCalendar
    let onPickDay: (Date) -> Void
    let onAdd: (Date, Int) -> Void
    let onOpen: (BlockOccurrence) -> Void

    @State private var lastCount = 0
    private let hourHeight: CGFloat = 52
    private let gutter: CGFloat = 52
    private var calendar: Calendar { .current }

    var body: some View {
        VStack(spacing: 0) {
            if days.count > 1 { dayHeaders }
            Rule()
            ScrollViewReader { proxy in
                ScrollView {
                    HStack(alignment: .top, spacing: 0) {
                        hourLabels
                        ForEach(days, id: \.self) { column($0) }
                    }
                    .padding(.trailing, 12)
                    .padding(.vertical, 10)
                }
                .onAppear {
                    lastCount = blocks.blocks.count
                    proxy.scrollTo(firstHour(blocks), anchor: .top)
                }
                .onChange(of: days) { _ in proxy.scrollTo(firstHour(blocks), anchor: .top) }
                .onChange(of: blocks.blocks.count) { count in
                    // Several at once were imported. One was added where the
                    // user is already looking.
                    if count > lastCount + 1 { proxy.scrollTo(firstHour(.load()), anchor: .top) }
                    lastCount = count
                }
            }
        }
    }

    /// The hour at the top of the screen: just above the earliest block on the
    /// days shown, or a little before now if there is none.
    private func firstHour(_ blocks: BlockCalendar) -> Int {
        let starts = days.flatMap { day -> [Date] in
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
            // One still going from the night before starts on the day before.
            return blocks.occurrences(from: day, to: next).map(\.start).filter { $0 >= day }
        }
        if let hour = starts.map({ calendar.component(.hour, from: $0) }).min() { return max(0, hour - 1) }
        return max(0, min(calendar.component(.hour, from: .now) - 2, 14))
    }

    private var dayHeaders: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: gutter, height: 1)
            ForEach(days, id: \.self) { day in
                let today = calendar.isDateInToday(day)
                Button { onPickDay(day) } label: {
                    VStack(spacing: 4) {
                        Text(day.formatted(days.count > 3 ? .dateTime.weekday(.narrow) : .dateTime.weekday(.abbreviated)))
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(Theme.faint)
                        Text(day.formatted(.dateTime.day()))
                            .font(.system(size: 15, weight: .medium))
                            .monospacedDigit()
                            .foregroundColor(today ? Theme.background : Theme.foreground)
                            .frame(width: 28, height: 28)
                            .background(today ? Theme.foreground : .clear, in: Circle())
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month().day()))
            }
        }
        .padding(.trailing, 12)
        .padding(.bottom, 8)
    }

    private var hourLabels: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                Text(hourText(hour))
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundColor(Theme.faint)
                    .offset(y: -6)
                    .frame(width: gutter - 8, height: hourHeight, alignment: .topTrailing)
                    .padding(.trailing, 8)
                    .id(hour)
            }
        }
    }

    private func hourText(_ hour: Int) -> String {
        let date = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: days.first ?? .now) ?? .now
        return date.formatted(.dateTime.hour())
    }

    // MARK: Column

    private func column(_ day: Date) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // Behind the blocks, so a tap on one never also adds another.
                grid
                    .overlay(PressArea { point in
                        onAdd(day, min(23, max(0, Int(point.y / hourHeight))) * 60)
                    })
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onAdd(day, 9 * 60) }
                    .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month().day()))
                    .accessibilityHint("Adds a block")
                ForEach(placed(on: day)) { item in
                    blockView(item, columnWidth: geo.size.width)
                }
                if calendar.isDateInToday(day) { nowLine }
            }
        }
        .frame(height: hourHeight * 24)
    }

    private var grid: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { _ in
                Rectangle().fill(.clear)
                    .frame(height: hourHeight)
                    .overlay(alignment: .top) { Rule() }
            }
        }
        .overlay(alignment: .leading) { Rectangle().fill(Theme.hairline).frame(width: 1) }
    }

    private var nowLine: some View {
        TimelineView(.everyMinute) { context in
            HStack(spacing: 0) {
                Circle().frame(width: 7, height: 7)
                Rectangle().frame(height: 1)
            }
            .foregroundColor(Theme.ok)
            .offset(x: -3, y: y(context.date) - 3.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func y(_ date: Date) -> CGFloat {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return CGFloat((parts.hour ?? 0) * 60 + (parts.minute ?? 0)) / 60 * hourHeight
    }

    private func blockView(_ item: Placed, columnWidth: CGFloat) -> some View {
        let occurrence = item.occurrence
        let running = occurrence.contains(.now)
        let past = occurrence.end <= .now
        let height = max(18, item.bottom - item.top)
        let width = max(0, (columnWidth - 3) / CGFloat(item.lanes) - 1)
        let time = "\(occurrence.start.blockTimeText(now: occurrence.start)) to \(occurrence.end.blockTimeText(now: occurrence.start))"

        // The whole name, over as many lines as it needs. If the block is too
        // short for that, it stops at the last line that fits.
        let side: CGFloat = days.count > 3 ? 2 : 6
        let textWidth = max(1, width - side * 2), room = height - 7
        let font = Self.font(for: occurrence.block.name, size: days.count > 3 ? 10 : 12, width: textWidth)
        let lines = max(1, (room / font.lineHeight).rounded(.down))
        let needed = (occurrence.block.name as NSString).boundingRect(
            with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
        ).height
        let nameHeight = min(needed.rounded(.up), lines * font.lineHeight)

        return Button { onOpen(occurrence) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(occurrence.block.name)
                    .font(Font(font))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: textWidth, height: nameHeight, alignment: .topLeading)
                    .clipped()
                if days.count <= 3, room - nameHeight >= 13 {
                    Text(time)
                        .font(.system(size: 10))
                        .opacity(0.7)
                        .lineLimit(room - nameHeight >= 26 ? 2 : 1)
                }
            }
            .foregroundColor(running ? Theme.background : (past ? Theme.faint : Theme.foreground))
            .padding(.horizontal, side)
            .padding(.vertical, 3)
            .frame(width: width, height: height - 1, alignment: .topLeading)
            .background(running ? Theme.foreground : (past ? Theme.surface : Theme.raised), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .offset(x: 2 + CGFloat(item.lane) * (width + 1), y: item.top)
        .accessibilityLabel("\(occurrence.block.name), \(time)")
    }

    /// A little smaller if that keeps the longest word on one line.
    private static func font(for name: String, size: CGFloat, width: CGFloat) -> UIFont {
        let words = name.split(whereSeparator: \.isWhitespace).map { String($0) as NSString }
        for size in stride(from: size, through: 7.5, by: -0.5) {
            let font = UIFont.systemFont(ofSize: size, weight: .medium)
            if words.allSatisfy({ $0.size(withAttributes: [.font: font]).width <= width }) { return font }
        }
        return .systemFont(ofSize: size, weight: .medium)
    }

    // MARK: Layout

    private struct Placed: Identifiable {
        let occurrence: BlockOccurrence
        let top: CGFloat
        let bottom: CGFloat
        var lane = 0
        var lanes = 1
        var id: String { occurrence.id }
    }

    /// Overlapping blocks sit side by side, in the fewest lanes that fit.
    private func placed(on day: Date) -> [Placed] {
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { return [] }
        var result: [Placed] = []
        var group: [Placed] = []
        var groupEnd: CGFloat = 0

        func close() {
            let lanes = (group.map(\.lane).max() ?? 0) + 1
            result += group.map { item in
                var item = item
                item.lanes = lanes
                return item
            }
            group = []
        }

        for occurrence in blocks.occurrences(from: day, to: next) {
            // One that runs past midnight is cut at the edge of each day.
            let top = occurrence.start <= day ? 0 : y(occurrence.start)
            let bottom = occurrence.end >= next ? hourHeight * 24 : y(occurrence.end)
            if !group.isEmpty, top >= groupEnd { close() }
            let taken = Set(group.filter { $0.bottom > top }.map(\.lane))
            let lane = (0...group.count).first { !taken.contains($0) } ?? 0
            groupEnd = group.isEmpty ? bottom : max(groupEnd, bottom)
            group.append(Placed(occurrence: occurrence, top: top, bottom: bottom, lane: lane))
        }
        close()
        return result
    }
}

/// Reports where it was tapped, or pressed and held.
///
/// UIKit's recognizers, because SwiftUI's long press does not say where it was,
/// and working around that stops the hours from scrolling.
private struct PressArea: UIViewRepresentable {
    let action: (CGPoint) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped)))
        view.addGestureRecognizer(UILongPressGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.held)))
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { context.coordinator.action = action }
    func makeCoordinator() -> Coordinator { Coordinator(action: action) }

    final class Coordinator: NSObject {
        var action: (CGPoint) -> Void
        init(action: @escaping (CGPoint) -> Void) { self.action = action }

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            action(recognizer.location(in: recognizer.view))
        }

        /// As soon as it has been held long enough, without waiting for the
        /// finger to lift, so the vibration says when that is.
        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            guard recognizer.state == .began else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action(recognizer.location(in: recognizer.view))
        }
    }
}

// MARK: - Month

/// Weeks down the page, with the names of the blocks on each day.
private struct MonthGrid: View {
    let month: Date
    let blocks: BlockCalendar
    let onPick: (Date) -> Void

    private var calendar: Calendar { .current }

    private var weeks: [[Date]] {
        guard let interval = calendar.dateInterval(of: .month, for: month),
              var week = calendar.dateInterval(of: .weekOfYear, for: interval.start)?.start else { return [] }
        var weeks: [[Date]] = []
        while week < interval.end {
            weeks.append((0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: week) })
            guard let next = calendar.date(byAdding: .day, value: 7, to: week) else { break }
            week = next
        }
        return weeks
    }

    var body: some View {
        let weeks = weeks
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(weeks.first ?? [], id: \.self) { day in
                    Text(day.formatted(.dateTime.weekday(.narrow)))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.faint)
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(.bottom, 8)
            .accessibilityHidden(true)

            ForEach(weeks, id: \.self) { week in
                Rule()
                HStack(alignment: .top, spacing: 0) {
                    ForEach(week, id: \.self) { cell($0) }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 12)
    }

    private func cell(_ day: Date) -> some View {
        let today = calendar.isDateInToday(day)
        let inMonth = calendar.isDate(day, equalTo: month, toGranularity: .month)
        let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day
        // Each on the day it starts, so a night is not listed twice.
        let items = blocks.occurrences(from: day, to: next).filter { $0.start >= day }

        return Button { onPick(day) } label: {
            VStack(spacing: 2) {
                Text(day.formatted(.dateTime.day()))
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(today ? Theme.background : (inMonth ? Theme.foreground : Theme.faint))
                    .frame(width: 26, height: 26)
                    .background(today ? Theme.foreground : .clear, in: Circle())
                ForEach(items.prefix(3)) { item in
                    Text(item.block.name)
                        .font(.system(size: 9))
                        .lineLimit(1)
                        .foregroundColor(Theme.foreground)
                        .padding(.horizontal, 3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 14)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 3, style: .continuous))
                }
                if items.count > 3 {
                    Text("+\(items.count - 3)")
                        .font(.system(size: 9))
                        .foregroundColor(Theme.muted)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 4)
            .padding(.horizontal, 1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .opacity(inMonth ? 1 : 0.5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide).month().day())), \(items.count) block\(items.count == 1 ? "" : "s")")
    }
}
