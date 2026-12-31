import SwiftUI

/// What the editor was opened on.
struct BlockDraft: Identifiable {
    let id = UUID()
    var block: CalendarBlock
    /// The day that was tapped, for taking a repeating block off just that day.
    let day: String
    let isNew: Bool

    /// An hour long, from `minute`.
    static func new(on date: Date, minute: Int) -> BlockDraft {
        let day = BreakState.dayKey(for: date)
        let end = (minute + 60) % (24 * 60)
        return BlockDraft(block: CalendarBlock(day: day, startMinute: minute, endMinute: end), day: day, isNew: true)
    }
}

/// Adds or changes one calendar block.
struct BlockEditor: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private let draft: BlockDraft
    @State private var block: CalendarBlock
    @State private var confirmingDelete = false

    init(draft: BlockDraft) {
        self.draft = draft
        _block = State(initialValue: draft.block)
    }

    private var calendar: Calendar { .current }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle(draft.isNew ? "New block" : "Edit block")
                    fields
                    actions.padding(.top, 32)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .pushedScreen("Calendar")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundColor(Theme.muted)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
    }

    // MARK: - Fields

    private var fields: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField(
                "Name",
                text: $block.title,
                prompt: Text("Class, work, sleep…").foregroundColor(Theme.faint)
            )
            .font(.system(size: 17))
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rule() }
            .padding(.bottom, 32)

            RuledList {
                pickerRow(block.weekdays.isEmpty ? "Date" : "First day", components: .date, selection: dayBinding)
                pickerRow("Starts", components: .hourAndMinute, selection: startBinding)
                pickerRow("Ends", components: .hourAndMinute, selection: minuteBinding(\.endMinute))
            }
            .padding(.bottom, 32)

            SectionLabel("Repeat every week on")
            HStack(spacing: 6) {
                ForEach(orderedWeekdays, id: \.self) { weekday in
                    ChoiceChip(
                        title: calendar.veryShortStandaloneWeekdaySymbols[weekday - 1],
                        selected: block.weekdays.contains(weekday),
                        height: 40
                    ) {
                        if block.weekdays.remove(weekday) == nil { block.weekdays.insert(weekday) }
                    }
                    .accessibilityLabel(calendar.standaloneWeekdaySymbols[weekday - 1])
                }
            }
            Text(footnote)
                .font(.system(size: 13))
                .foregroundColor(block.endsBeforeStart ? Theme.foreground : Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
        }
    }

    private func pickerRow(
        _ title: String,
        components: DatePickerComponents,
        selection: Binding<Date>
    ) -> some View {
        DatePicker(title, selection: selection, displayedComponents: components)
            .font(.system(size: 15))
            .foregroundColor(Theme.muted)
            .datePickerStyle(.compact)
            .ruledRow(padding: 10)
    }

    /// From the calendar's first day of the week.
    private var orderedWeekdays: [Int] {
        (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
    }

    private var footnote: String {
        if block.endsBeforeStart {
            return (block.startMinute == block.endMinute ? "The end is the same as the start." : "The end is before the start.")
                + " Change one of them to save. A block that runs past midnight can be up to 12 hours long."
        }
        var text = summary(of: block) + "."
        let covers = BlockCalendar(blocks: [block])
        if covers.occurrences(from: .now, to: .now.addingTimeInterval(1)).first != nil {
            if draft.isNew { text += " This starts as soon as you save it." }
        } else if hasPassed {
            text += " This time has already passed."
        }
        return text
    }

    private var hasPassed: Bool {
        guard block.weekdays.isEmpty, let day = Self.date(from: block.day) else { return false }
        let last = calendar.date(byAdding: .day, value: 2, to: day) ?? day
        return BlockCalendar(blocks: [block]).occurrences(from: day, to: last).allSatisfy { $0.end <= .now }
    }

    /// "3:00 PM to 6:00 PM every Mon, Wed" and so on.
    private func summary(of block: CalendarBlock) -> String {
        let end = Self.time(block.endMinute).formatted(date: .omitted, time: .shortened)
        var text = "\(Self.time(block.startMinute).formatted(date: .omitted, time: .shortened)) to \(end)"
        if block.endsNextDay { text += " the next day" }
        if block.weekdays.count == 7 {
            text += ", every day"
        } else if !block.weekdays.isEmpty {
            let names = orderedWeekdays.filter(block.weekdays.contains).map { calendar.shortStandaloneWeekdaySymbols[$0 - 1] }
            text += ", every " + names.formatted(.list(type: .and, width: .narrow))
        }
        return text
    }

    // MARK: - Dates

    private static func date(from key: String) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// On a fixed day without a clock change, since only the time is used.
    private static func time(_ minute: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: minute / 60, minute: minute % 60)) ?? .now
    }

    private static func minute(of date: Date) -> Int {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }

    private var dayBinding: Binding<Date> {
        Binding(
            get: { Self.date(from: block.day) ?? .now },
            set: { block.day = BreakState.dayKey(for: $0) }
        )
    }

    private func minuteBinding(_ path: WritableKeyPath<CalendarBlock, Int>) -> Binding<Date> {
        Binding(
            get: { Self.time(block[keyPath: path]) },
            set: { block[keyPath: path] = Self.minute(of: $0) }
        )
    }

    /// The end stays where it is, unless the start is moved past it. That would
    /// turn a morning block into one that runs until the next day, so the end
    /// goes to an hour after the start instead.
    private var startBinding: Binding<Date> {
        Binding(
            get: { Self.time(block.startMinute) },
            set: { date in
                let old = block
                block.startMinute = Self.minute(of: date)
                if (block.endsNextDay && !old.endsNextDay) || (block.endsBeforeStart && !old.endsBeforeStart) {
                    block.endMinute = (block.startMinute + 60) % (24 * 60)
                }
            }
        )
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 12) {
            Button("Save") {
                // Days taken off belong to the old times.
                if !draft.isNew, block.day != draft.block.day || block.weekdays != draft.block.weekdays {
                    block.skippedDays = []
                }
                model.saveBlock(block)
                dismiss()
            }
            .buttonStyle(PillButtonStyle())
            .disabled(hasPassed || block.endsBeforeStart)

            if !draft.isNew {
                Button("Delete") {
                    if draft.block.weekdays.isEmpty {
                        model.deleteBlock(draft.block)
                        dismiss()
                    } else {
                        confirmingDelete = true
                    }
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
                .confirmationDialog("Delete this repeating block?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete only \(tappedDayText)") {
                        model.skipBlock(draft.block, on: draft.day)
                        dismiss()
                    }
                    Button("Delete every day", role: .destructive) {
                        model.deleteBlock(draft.block)
                        dismiss()
                    }
                }
            }
        }
    }

    private var tappedDayText: String {
        Self.date(from: draft.day)?.formatted(.dateTime.weekday(.wide).month().day()) ?? "this day"
    }
}
