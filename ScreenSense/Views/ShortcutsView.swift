import SwiftUI

/// The activities offered when ScreenSense asks what you did, to add to, remove from
/// and put in order. Opened from the questions themselves and from Settings.
///
/// Every change is saved as it is made. Until the first one the app does the
/// picking, and the list shows what it picked.
struct ShortcutsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var draft = ""
    @FocusState private var typing: Bool

    private var shown: [DailyShortcut] { model.dailyShortcuts }

    private var others: [DailyShortcut] {
        DailyShortcut.all.filter { !shown.contains($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, 24)
            list
        }
        .background(Theme.background.ignoresSafeArea())
        .foregroundColor(Theme.foreground)
        .pushedScreen("Shortcuts")
    }

    /// Above the list rather than in it: a list that can always be reordered
    /// does not let a text field inside it take the keyboard. It also keeps the
    /// field in reach however long the list gets.
    private var header: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScreenTitle("Shortcuts")
            Text("Tap one when ScreenSense asks what you did, and it's added to your answer.")
                .font(.system(size: 15))
                .foregroundColor(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, -12)
                .padding(.bottom, 20)
            addField
        }
    }

    /// A `List` because it brings dragging to reorder with it.
    private var list: some View {
        List {
            Group {
                heading("Your shortcuts", detail: shown.count > 1 ? "Drag to change the order" : nil)
                if shown.isEmpty {
                    Text("None. Add your own above, or pick from the list below.")
                        .font(.system(size: 15))
                        .foregroundColor(Theme.muted)
                        .ruledRow()
                }
                ForEach(shown) { shortcut in
                    row(shortcut, symbol: "minus.circle.fill", label: "Remove \(shortcut.title)") {
                        model.setDailyShortcuts(shown.filter { $0 != shortcut })
                    }
                }
                .onMove { from, to in
                    var moved = shown
                    moved.move(fromOffsets: from, toOffset: to)
                    model.setDailyShortcuts(moved)
                }

                if !others.isEmpty {
                    heading("More to add")
                    // Its own ids, so that a row added from here arrives above as
                    // a new one. Kept as the same row, it had no drag handle.
                    ForEach(others, id: \.addID) { shortcut in
                        row(shortcut, symbol: "plus.circle.fill", label: "Add \(shortcut.title)") {
                            model.setDailyShortcuts(shown + [shortcut])
                        }
                    }
                }

                if model.profile.shortcuts != nil {
                    VStack(spacing: 8) {
                        Button("Let the app choose") {
                            withAnimation { model.setDailyShortcuts(nil) }
                        }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                        Text("Replaces your list with the three activities you write about most.")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.faint)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 32)
                    .padding(.bottom, 32)
                }
            }
            .listRowInsets(EdgeInsets(top: 0, leading: 24, bottom: 0, trailing: 24))
            .listRowSeparator(.hidden)
            .listRowBackground(Theme.background)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        // Always on, so the drag handles show without an Edit button to find.
        .environment(\.editMode, .constant(.active))
        .environment(\.defaultMinListRowHeight, 0)
        .scrollDismissesKeyboard(.interactively)
    }

    // MARK: - Adding

    private var addField: some View {
        HStack(spacing: 12) {
            TextField("", text: $draft, prompt: Text("Add your own, like Guitar").foregroundColor(Theme.muted))
                .font(.system(size: 17))
                .focused($typing)
                .submitLabel(.done)
                .onSubmit(add)
                .onChange(of: draft) { value in
                    if value.count > DailyShortcut.titleLimit {
                        draft = String(value.prefix(DailyShortcut.titleLimit))
                    }
                }
            Button("Add", action: add)
                .buttonStyle(.plain)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(canAdd ? Theme.background : Theme.faint)
                .padding(.horizontal, 16)
                .frame(height: 34)
                .background(canAdd ? Theme.foreground : Theme.surface, in: Capsule())
                .disabled(!canAdd)
        }
        .frame(minHeight: 52)
        .overlay(alignment: .bottom) {
            Rectangle().fill(typing ? Theme.foreground : Theme.hairline).frame(height: 1)
        }
    }

    private var canAdd: Bool { DailyShortcut.typed(draft) != nil }

    /// At the top of the list, where it can be seen to have arrived.
    private func add() {
        guard let new = DailyShortcut.typed(draft) else { return }
        draft = ""
        withAnimation {
            model.setDailyShortcuts([new] + shown.filter {
                $0.phrase.caseInsensitiveCompare(new.phrase) != .orderedSame
            })
        }
    }

    // MARK: - Rows

    private func heading(_ title: String, detail: String? = nil) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(title)
                if let detail {
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.faint)
                        .fixedSize()
                }
            }
            Rule()
        }
        .padding(.top, 32)
    }

    private func row(
        _ shortcut: DailyShortcut,
        symbol: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 4) {
            Button { withAnimation { action() } } label: {
                Image(systemName: symbol)
                    .font(.system(size: 21))
                    .symbolRenderingMode(.hierarchical)
                    .foregroundColor(Theme.foreground)
                    .frame(width: 44, height: 56, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(label)

            VStack(alignment: .leading, spacing: 2) {
                Text(shortcut.title)
                    .font(.system(size: 16))
                    .lineLimit(1)
                if shortcut.phrase != shortcut.title {
                    Text("Adds “\(shortcut.phrase)”")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 56)
        .overlay(alignment: .bottom) { Rule() }
    }
}

private extension DailyShortcut {
    var addID: String { "add-\(id)" }
}

/// Lays its views out in a row and starts a new one when the next does not fit,
/// so nothing is hidden off the side of the screen.
struct WrappingRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let frames = frames(width: width, subviews: subviews)
        return CGSize(
            width: proposal.width ?? frames.map(\.maxX).max() ?? 0,
            height: frames.map(\.maxY).max() ?? 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            view.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        return subviews.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            defer {
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}
