import SwiftUI

/// The log for students, the journal for everyone else: every entry,
/// newest first, with how much time went in this week. For students the week
/// is also split by class, which is the reason to tag entries with one.
struct JournalView: View {
    @EnvironmentObject private var model: AppModel

    @State private var editing: JournalEntry?
    @State private var isWriting = false
    @State private var isShowingPlus = false
    /// Which folders are open. Today starts open.
    @State private var openFolders: Set<String> = ["today"]

    private var wording: SessionWording { model.wording }

    var body: some View {
        if model.hasPlus || !model.journal.isEmpty {
            entries
        } else {
            PlusOffer(
                title: wording.logName,
                text: "Write down what you did instead of using your blocked apps, and look back on it. ScreenSense asks you once a day, so you don't have to remember."
            )
        }
    }

    /// Without Plus, entries already written can be read, deleted and exported.
    private var entries: some View {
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
        .sheet(isPresented: $isShowingPlus) { PlusSheet().environmentObject(model) }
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

    /// One of the time ranges the entries are filed under. Each entry is in
    /// exactly one: "This week" means earlier this week, not counting today,
    /// and so on down to the years before this one.
    private struct Folder: Identifiable {
        let id: String
        let title: String
        let entries: [JournalEntry]

        /// Grouped by day, newest day first.
        var days: [(day: Date, entries: [JournalEntry])] {
            Dictionary(grouping: entries) { Calendar.current.startOfDay(for: $0.date) }
                .map { (day: $0.key, entries: $0.value.sorted { $0.date > $1.date }) }
                .sorted { $0.day > $1.day }
        }
    }

    private var folders: [Folder] {
        let calendar = Calendar.current
        let now = Date.now
        let startOfToday = calendar.startOfDay(for: now)
        let startOfWeek = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? startOfToday
        let startOfMonth = calendar.dateInterval(of: .month, for: now)?.start ?? startOfToday
        let startOfYear = calendar.dateInterval(of: .year, for: now)?.start ?? startOfToday

        var today: [JournalEntry] = []
        var week: [JournalEntry] = []
        var month: [JournalEntry] = []
        var year: [JournalEntry] = []
        var past: [Int: [JournalEntry]] = [:]

        for entry in model.journal {
            if entry.date >= startOfToday {
                today.append(entry)
            } else if entry.date >= startOfWeek {
                week.append(entry)
            } else if entry.date >= startOfMonth {
                month.append(entry)
            } else if entry.date >= startOfYear {
                year.append(entry)
            } else {
                past[calendar.component(.year, from: entry.date), default: []].append(entry)
            }
        }

        var result = [
            Folder(id: "today", title: "Today", entries: today),
            Folder(id: "week", title: "This week", entries: week),
            Folder(id: "month", title: "This month", entries: month),
            Folder(id: "year", title: "This year", entries: year),
        ]
        for key in past.keys.sorted(by: >) {
            result.append(Folder(id: "year-\(key)", title: String(key), entries: past[key] ?? []))
        }
        return result.filter { !$0.entries.isEmpty }
    }

    private var entriesSection: some View {
        RuledList {
            ForEach(folders) { folder in
                folderView(folder)
            }
        }
    }

    private func folderView(_ folder: Folder) -> some View {
        let isOpen = openFolders.contains(folder.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isOpen { openFolders.remove(folder.id) } else { openFolders.insert(folder.id) }
                }
            } label: {
                HStack(spacing: 10) {
                    Text(folder.title)
                        .font(.system(size: 17, weight: .medium))
                    Spacer()
                    Text("\(folder.entries.count) entr\(folder.entries.count == 1 ? "y" : "ies")")
                        .font(.system(size: 14).monospacedDigit())
                        .foregroundColor(Theme.muted)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.faint)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
                .ruledRow()
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Open" : "Closed")

            if isOpen {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(folder.days, id: \.day) { group in
                        // Inside Today the heading would only say "Today" again.
                        if folder.id != "today" { SectionLabel(Self.dayTitle(group.day)) }
                        RuledList {
                            ForEach(group.entries) { entry in
                                entryRow(entry)
                            }
                        }
                        .padding(.bottom, 20)
                    }
                }
                .padding(.top, 20)
                .padding(.leading, 12)
                .overlay(alignment: .bottom) { Rule() }
            }
        }
    }

    private func entryRow(_ entry: JournalEntry) -> some View {
        Button { if model.hasPlus { editing = entry } } label: {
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
                        // Without Plus the entry can't be opened to read the rest.
                        .lineLimit(model.hasPlus ? 4 : nil)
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
            if model.hasPlus { Button("Edit") { editing = entry } }
            Button("Delete", role: .destructive) { model.deleteEntry(entry) }
        }
    }

    private static func meta(_ entry: JournalEntry) -> String {
        if entry.isDaily { return "End of day · " + entry.date.formatted(date: .omitted, time: .shortened) }
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        if entry.kind == .instead { return "Instead of a blocked app · " + time }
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
            if model.hasPlus {
                Button("New entry") { isWriting = true }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
            } else {
                Text("You can still read and export your entries. Writing new ones is part of ScreenSense Plus.")
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .foregroundColor(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
                Button("See ScreenSense Plus") { isShowingPlus = true }
                    .buttonStyle(PillButtonStyle())
            }
            if !model.journal.isEmpty {
                ShareLink(item: exportText, subject: Text(wording.logName)) {
                    Text("Export as text")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.muted)
                        .frame(maxWidth: .infinity)
                        .frame(height: 44)
                }
                Text("If you delete ScreenSense from your phone, your entries are deleted too. Export them first to keep them.")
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
