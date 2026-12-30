import SwiftUI

/// Writes one entry in the log or the journal: straight after a
/// session, from the "New entry" button, or to change one already written.
struct JournalEntrySheet: View {
    enum Mode {
        /// Asked when a session ends. Has to be saved or skipped, so it can't
        /// be swiped away and asked again later by accident.
        case finished(FinishedSession)
        /// The end-of-day question. Saved or skipped, like `.finished`.
        case daily
        /// Opened from the notification sent after the block screen.
        case instead
        case new
        case edit(JournalEntry)
    }

    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    let mode: Mode
    @State private var entry: JournalEntry
    @State private var confirmingDelete = false
    @State private var isEditingShortcuts = false
    @FocusState private var focused: Field?

    private enum Field { case subject, text }

    init(mode: Mode) {
        self.mode = mode
        switch mode {
        case .finished(let session):
            _entry = State(initialValue: JournalEntry(
                date: session.endedAt, minutes: session.minutes, endedEarly: session.endedEarly
            ))
        case .daily:
            _entry = State(initialValue: JournalEntry(date: .now, minutes: 0, kind: .daily))
        case .instead:
            _entry = State(initialValue: JournalEntry(date: .now, minutes: 0, kind: .instead))
        case .new:
            _entry = State(initialValue: JournalEntry(date: .now, minutes: 0))
        case .edit(let existing):
            _entry = State(initialValue: existing)
        }
    }

    private var wording: SessionWording { model.wording }

    private var isFinished: Bool {
        if case .finished = mode { return true }
        return false
    }

    private var isDaily: Bool {
        if case .daily = mode { return true }
        return false
    }

    private var isInstead: Bool {
        if case .instead = mode { return true }
        return false
    }

    private var hasShortcuts: Bool { isDaily || isInstead }

    /// Asked by the app rather than opened by you: has to be saved or skipped.
    private var mustAnswer: Bool { isFinished || isDaily || isInstead }

    private var title: String {
        if isEditing { return "Edit entry" }
        if isInstead { return BlockScreenNudge.question }
        return isDaily ? DailyQuestion.question : wording.entryQuestion
    }

    private var isEditing: Bool {
        if case .edit = mode { return true }
        return false
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle(title)
                    if let meta {
                        Text(meta)
                            .font(.system(size: 15))
                            .foregroundColor(Theme.muted)
                            .padding(.top, -12)
                            .padding(.bottom, 24)
                    }

                    if (wording.isStudent && entry.kind == nil) || !entry.subject.isEmpty {
                        subjectField
                    }
                    textField

                    actions.padding(.top, 32)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .pushedScreen(wording.logName)
            // Pushed rather than a sheet of its own, so what has been written
            // so far is still there on the way back.
            .navigationDestination(isPresented: $isEditingShortcuts) { ShortcutsView() }
            .toolbar {
                if !mustAnswer {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }.foregroundColor(Theme.muted)
                    }
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
        .interactiveDismissDisabled(mustAnswer)
        .onAppear {
            // After the block screen a tap on a shortcut is the quick answer, so
            // the keyboard stays down until it is wanted.
            if !isEditing, !isInstead { focused = wording.isStudent && entry.subject.isEmpty ? .subject : .text }
        }
    }

    /// "25 min · ended 4:30 PM", or the date alone for an entry added by hand.
    private var meta: String? {
        if isDaily || isInstead { return entry.date.formatted(.dateTime.weekday(.wide).month().day()) }
        let time = entry.date.formatted(date: .omitted, time: .shortened)
        guard entry.minutes > 0 else {
            return isEditing ? entry.date.formatted(date: .abbreviated, time: .shortened) : nil
        }
        let length = BreakRules.studyLengthText(entry.minutes)
        let day = Calendar.current.isDateInToday(entry.date) ? "" : entry.date.formatted(.dateTime.month().day()) + ", "
        return "\(length) \(wording.sessionNameLower), \(entry.endedEarly ? "ended early" : "ended") \(day)\(time)"
    }

    // MARK: - Fields

    private var subjectField: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel("Class")
            underlined(
                TextField("", text: $entry.subject, prompt: Text("Biology, Calc II…").foregroundColor(Theme.faint))
                    .font(.system(size: 17))
                    .focused($focused, equals: .subject)
                    .submitLabel(.next)
                    .onSubmit { focused = .text },
                active: focused == .subject
            )

            let recent = model.recentSubjects.prefix(8)
            if !recent.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(recent), id: \.self) { subject in
                            subjectChip(subject)
                        }
                    }
                }
                .padding(.top, 12)
            }
        }
        .padding(.bottom, 28)
    }

    private func subjectChip(_ subject: String) -> some View {
        let selected = entry.subject.caseInsensitiveCompare(subject) == .orderedSame
        return chip(subject, selected: selected) {
            entry.subject = selected ? "" : subject
        }
    }

    /// Common activities, to tap instead of type. A tap only changes the text,
    /// so several can be added before saving. Above the field, so they stay in
    /// place as the text grows.
    private var shortcuts: some View {
        WrappingRow(spacing: 8) {
            ForEach(isInstead ? model.dailyShortcuts.map(\.asTitle) : model.dailyShortcuts) { shortcut in
                chip(shortcut.title, selected: shortcut.isIn(entry.text)) {
                    entry.text = shortcut.toggled(in: entry.text)
                }
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    /// On the heading's line rather than after the last shortcut, so it is in
    /// the same place however many there are.
    private var editShortcutsButton: some View {
        Button { isEditingShortcuts = true } label: {
            Label("Edit shortcuts", systemImage: "pencil")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.foreground)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .foregroundColor(selected ? Theme.background : Theme.muted)
                .background(selected ? Theme.foreground : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(selected ? Theme.foreground : Theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var textField: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                SectionLabel(textLabel)
                    .padding(.bottom, hasShortcuts ? -8 : 0)
                if hasShortcuts { editShortcutsButton }
            }
            if hasShortcuts { shortcuts }
            underlined(
                TextField("", text: $entry.text, prompt: Text(placeholder).foregroundColor(Theme.faint), axis: .vertical)
                    .font(.system(size: 17))
                    .lineLimit(1...12)
                    .focused($focused, equals: .text),
                active: focused == .text
            )
        }
    }

    private var textLabel: String {
        if isInstead { return "What you're doing" }
        return wording.isStudent || entry.kind != nil ? "What you did" : "Notes"
    }

    private var placeholder: String {
        switch entry.kind {
        case .daily: return DailyQuestion.placeholder
        case .instead: return BlockScreenNudge.placeholder
        case nil: return wording.entryPlaceholder
        }
    }

    private func underlined(_ field: some View, active: Bool) -> some View {
        field
            .padding(.vertical, 10)
            .overlay(alignment: .bottom) {
                Rectangle().fill(active ? Theme.foreground : Theme.hairline).frame(height: 1)
            }
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 8) {
            Button("Save") {
                model.saveEntry(entry)
                if isFinished { model.dismissFinishedSession() }
                if mustAnswer { model.showSavedBanner() }
                if isDaily { model.finishDailyQuestion() }
                if isInstead { model.finishInstead() }
                dismiss()
            }
            .buttonStyle(PillButtonStyle())
            .disabled(entry.isEmpty)

            if mustAnswer {
                Button("Skip") {
                    if isFinished { model.dismissFinishedSession() }
                    if isDaily { model.finishDailyQuestion() }
                    if isInstead { model.finishInstead() }
                    dismiss()
                }
                .buttonStyle(PillButtonStyle(kind: .secondary))
            }

            if isEditing {
                Button("Delete entry") { confirmingDelete = true }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .confirmationDialog("Delete this entry?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            model.deleteEntry(entry)
                            dismiss()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
    }
}
