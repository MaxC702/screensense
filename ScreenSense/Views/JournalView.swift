import SwiftUI

/// The log for students, the journal for everyone else: every entry,
/// newest first, with how much time went in this week. For students the week
/// is also split by class, which is the reason to tag entries with one.
struct JournalView: View {
    @EnvironmentObject private var model: AppModel

    @State private var editing: JournalEntry?
    @State private var isWriting = false

    private var wording: SessionWording { model.wording }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle(wording.logName)
                if model.journal.isEmpty {
                    Text(wording.emptyLog)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .foregroundColor(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    weekSection
                    entriesSection
                }

                buttons.padding(.top, 32)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(item: $editing) { entry in
            JournalEntrySheet(mode: .edit(entry)).environmentObject(model)
        }
        .sheet(isPresented: $isWriting) {
            JournalEntrySheet(mode: .new).environmentObject(model)
        }
    }

    // MARK: - This week

    private var thisWeek: [JournalEntry] {
        guard let start = Calendar.current.date(byAdding: .day, value: -6, to: Calendar.current.startOfDay(for: .now))
        else { return [] }
        return model.journal.filter { $0.date >= start }
    }

    private var weekSection: some View {
        let week = thisWeek
        let sessions = week.filter { $0.minutes > 0 }
        let total = sessions.reduce(0) { $0 + $1.minutes }
        let byClass = Dictionary(grouping: sessions.filter { !$0.subject.isEmpty }) { $0.subject.lowercased() }
            .map { (name: $0.value[0].subject, minutes: $0.value.reduce(0) { $0 + $1.minutes }) }
            .sorted { $0.minutes > $1.minutes }

        return VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Last 7 days")
            RuledList {
                row(wording.isStudent ? "Time studied" : "Time focused",
                    total == 0 ? "None" : BreakRules.studyLengthText(total))
                row("Sessions", "\(sessions.count)")
                if wording.isStudent {
                    ForEach(byClass, id: \.name) { item in
                        row(item.name, BreakRules.studyLengthText(item.minutes))
                    }
                }
            }
        }
        .padding(.bottom, 40)
    }

    private func row(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).foregroundColor(Theme.muted)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.system(size: 15))
        .ruledRow(padding: 14)
    }

    // MARK: - Entries

    /// Grouped by day, newest day first.
    private var days: [(day: Date, entries: [JournalEntry])] {
        Dictionary(grouping: model.journal) { Calendar.current.startOfDay(for: $0.date) }
            .map { (day: $0.key, entries: $0.value.sorted { $0.date > $1.date }) }
            .sorted { $0.day > $1.day }
    }

    private var entriesSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(days, id: \.day) { group in
                SectionLabel(Self.dayTitle(group.day))
                RuledList {
                    ForEach(group.entries) { entry in
                        entryRow(entry)
                    }
                }
                .padding(.bottom, 28)
            }
        }
    }

    private func entryRow(_ entry: JournalEntry) -> some View {
        Button { editing = entry } label: {
            VStack(alignment: .leading, spacing: 4) {
                if !entry.subject.isEmpty {
                    Text(entry.subject)
                        .font(.system(size: 16, weight: .medium))
                }
                if !entry.text.isEmpty {
                    Text(entry.text)
                        .font(.system(size: 15))
                        .foregroundColor(entry.subject.isEmpty ? Theme.foreground : Theme.muted)
                        .lineSpacing(2)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                }
                Text(Self.meta(entry))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundColor(Theme.faint)
                    .padding(.top, 2)
            }
            .contentShape(Rectangle())
            .ruledRow(padding: 14)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Edit") { editing = entry }
            Button("Delete", role: .destructive) { model.deleteEntry(entry) }
        }
    }

    private static func meta(_ entry: JournalEntry) -> String {
        if entry.isDaily { return "End of day · " + entry.date.formatted(date: .omitted, time: .shortened) }
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        guard entry.minutes > 0 else { return time }
        return "\(time) · \(BreakRules.studyLengthText(entry.minutes))\(entry.endedEarly ? " · ended early" : "")"
    }

    private static func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }

    // MARK: - Buttons

    private var buttons: some View {
        VStack(spacing: 8) {
            Button("New entry") { isWriting = true }
                .buttonStyle(PillButtonStyle(kind: .secondary))
            if !model.journal.isEmpty {
                ShareLink(item: exportText, subject: Text(wording.logName)) {
                    Text("Export as text")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                Text("Entries are kept on this phone and in its backups. Deleting ScreenSense deletes them, so export them first if you want to keep them.")
                    .font(.system(size: 12))
                    .lineSpacing(2)
                    .foregroundColor(Theme.faint)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }

    /// Plain text, oldest first, so it reads in order wherever it is pasted.
    private var exportText: String {
        var lines = ["\(wording.logName), exported \(Date.now.formatted(date: .abbreviated, time: .omitted))", ""]
        for entry in model.journal.reversed() {
            var head = entry.date.formatted(date: .abbreviated, time: .shortened)
            if entry.minutes > 0 { head += " · \(BreakRules.studyLengthText(entry.minutes))" }
            if !entry.subject.isEmpty { head += " · \(entry.subject)" }
            lines.append(head)
            if !entry.text.isEmpty { lines.append(entry.text) }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}
