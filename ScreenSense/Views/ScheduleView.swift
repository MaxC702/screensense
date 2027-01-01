import PhotosUI
import SwiftUI

/// Turns a photo of a schedule, or a typed one, into blocks. Nothing is added
/// until the user has seen what was found.
struct ScheduleView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    private struct Row: Identifiable {
        var block: CalendarBlock
        var picked = true
        /// The end was not written, so it was set to an hour after the start.
        var endIsGuess: Bool
        var id: UUID { block.id }
    }

    @State private var text = ""
    @State private var photo: PhotosPickerItem?
    @State private var reading: Task<Void, Never>?
    @State private var problem: String?
    @State private var rows: [Row] = []
    @State private var editing: BlockDraft?
    @FocusState private var typing: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle(rows.isEmpty ? "Add from a photo or text" : "Check your blocks")
                    if reading != nil {
                        VStack(spacing: 16) {
                            ProgressView()
                            note("Reading your schedule…")
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.top, 48)
                    } else if rows.isEmpty {
                        entry
                    } else {
                        results
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Theme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { if !rows.isEmpty { addButton } }
            .pushedScreen("Add")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundColor(Theme.muted)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
        .onChange(of: photo) { item in
            guard let item else { return }
            photo = nil
            start { try await Self.read(item) }
        }
        .onDisappear { reading?.cancel() }
        .sheet(item: $editing) { draft in
            BlockEditor(draft: draft) { block in
                guard let index = rows.firstIndex(where: { $0.id == block.id }) else { return }
                rows[index] = Row(block: block, endIsGuess: false)
            }
            .environmentObject(model)
        }
    }

    // MARK: - Asking

    private var entry: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem {
                Text(problem)
                    .font(.system(size: 15))
                    .foregroundColor(Theme.streak)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 24)
            }

            SectionLabel("Photo")
            note("Use a photo or screenshot of your timetable or calendar.")
                .padding(.bottom, 16)
            PhotosPicker(selection: $photo, matching: .images) { Text("Choose a photo") }
                .buttonStyle(PillButtonStyle())
                .padding(.bottom, 40)

            SectionLabel("Text")
            TextField(
                "Your schedule",
                text: $text,
                prompt: Text("Class Monday and Wednesday 10 to 12, homework every day 7 to 9 pm").foregroundColor(Theme.faint),
                axis: .vertical
            )
            .font(.system(size: 17))
            .lineLimit(3...10)
            .focused($typing)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Rule() }
            .padding(.bottom, 16)
            Button("Make blocks") {
                typing = false
                let text = text
                start { try await ScheduleReader.read(text: text) }
            }
            .buttonStyle(PillButtonStyle(kind: .secondary))
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            Text("You check the blocks before they are added. Your photo and text stay on your iPhone.")
                .font(.system(size: 13))
                .foregroundColor(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 24)
        }
    }

    private func note(_ string: String) -> some View {
        Text(string)
            .font(.system(size: 15))
            .foregroundColor(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: - Checking

    private var results: some View {
        VStack(alignment: .leading, spacing: 0) {
            note("Make sure the days and times are right. You can't take breaks during these.")
                .padding(.bottom, 24)
            RuledList {
                ForEach($rows) { $row in
                    ZStack(alignment: .trailing) {
                        TickRow(on: row.picked) { row.picked.toggle() } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.block.name).font(.system(size: 15))
                                Text(summary(of: row.block)).font(.system(size: 13)).foregroundColor(Theme.muted)
                                if row.endIsGuess {
                                    Text("No end time found, so it is set to 1 hour.")
                                        .font(.system(size: 13)).foregroundColor(Theme.streak)
                                }
                                if isAdded(row.block) {
                                    Text("You already have this block.")
                                        .font(.system(size: 13)).foregroundColor(Theme.streak)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.trailing, 52)
                        }
                        Button("Edit") {
                            editing = BlockDraft(block: row.block, day: row.block.day, isNew: true)
                        }
                        .font(.system(size: 14, weight: .medium))
                        .frame(width: 52, height: 44, alignment: .trailing)
                        .contentShape(Rectangle())
                        .buttonStyle(.plain)
                        .accessibilityLabel("Edit \(row.block.name)")
                    }
                }
            }
            Button("Start over") {
                rows = []
                problem = nil
            }
            .buttonStyle(PillButtonStyle(kind: .secondary))
            .padding(.top, 24)
        }
    }

    private func summary(of block: CalendarBlock) -> String {
        block.weekdays.isEmpty ? "\(block.dayText(block.day)), \(block.timeSummary)" : block.timeSummary
    }

    private func isAdded(_ block: CalendarBlock) -> Bool {
        model.blockCalendar.blocks.contains {
            $0.title.lowercased() == block.title.lowercased() && $0.weekdays == block.weekdays
                && $0.startMinute == block.startMinute && $0.endMinute == block.endMinute
                && (!block.weekdays.isEmpty || $0.day == block.day)
        }
    }

    private var addButton: some View {
        let picked = rows.filter(\.picked).map(\.block)
        return Button(picked.isEmpty ? "Add blocks" : picked.count == 1 ? "Add 1 block" : "Add \(picked.count) blocks") {
            model.importBlocks(picked)
            dismiss()
        }
        .buttonStyle(PillButtonStyle())
        .disabled(picked.isEmpty)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(Theme.background)
    }

    // MARK: - Reading

    private func start(_ read: @escaping () async throws -> [FoundActivity]) {
        problem = nil
        reading = Task {
            do {
                let found = try await read()
                if !Task.isCancelled { show(found) }
            } catch {
                problem = Self.message(for: error as? ScheduleReader.Problem ?? .failed)
            }
            reading = nil
        }
    }

    private func show(_ found: [FoundActivity]) {
        let today = BreakState.dayKey(for: .now)
        rows = found.map { item in
            let day = 24 * 60
            var block = CalendarBlock(
                title: String(item.title.prefix(CalendarBlock.titleLimit)),
                day: item.day ?? today,
                startMinute: item.start,
                endMinute: item.end ?? (item.start + 60) % day,
                weekdays: item.weekdays
            )
            // Too long to be a block, so the end was read wrong.
            let isWrong = block.endsBeforeStart
            if isWrong { block.endMinute = (item.start + 60) % day }
            return Row(block: block, picked: !isAdded(block), endIsGuess: item.end == nil || isWrong)
        }
    }

    private static func read(_ item: PhotosPickerItem) async throws -> [FoundActivity] {
        guard let data = try await item.loadTransferable(type: Data.self), let photo = upright(data) else {
            throw ScheduleReader.Problem.failed
        }
        return try await ScheduleReader.read(photo: photo)
    }

    /// Turned the right way up, and small enough to read quickly.
    private static func upright(_ data: Data) -> CGImage? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let pixels = max(image.size.width, image.size.height) * image.scale
        let part = min(1, 3000 / pixels) * image.scale
        let size = CGSize(width: image.size.width * part, height: image.size.height * part)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    private static func message(for problem: ScheduleReader.Problem) -> String {
        switch problem {
        case .nothingFound:
            return "No activities with a day and time were found. Try a clearer photo, or type your schedule with the times."
        case .notSupported:
            return "This schedule can only be read on an iPhone with Apple Intelligence. Without it, use a photo that has the weekdays in a row, or type one activity on each line, such as \"Math Mon Wed 9:00-10:00\"."
        case .turnedOff:
            return "This schedule needs Apple Intelligence, which is turned off. You can turn it on in Settings, under Apple Intelligence & Siri."
        case .notReady:
            return "Apple Intelligence is still downloading on this iPhone. Try again later."
        case .failed:
            return "The schedule couldn't be read. Try again, or type it with one activity on each line, such as \"Math Mon Wed 9:00-10:00\"."
        }
    }
}
