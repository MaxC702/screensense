import EventKit
import SwiftUI

/// Picks events from the iPhone's Calendar to add as blocks. For Google it shows
/// only Google's calendars, or how to add the account if there is none.
struct ImportView: View {
    enum From: String, Identifiable {
        case iPhone = "iPhone Calendar"
        case google = "Google Calendar"
        var id: String { rawValue }
    }

    @State var from: From
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var phone = PhoneCalendar()

    private struct Row: Identifiable {
        let event: PhoneEvent
        let blocks: [CalendarBlock]
        let status: PhoneEvent.Status
        var id: String { event.id }
    }

    @State private var rows: [Row] = []
    @State private var picked: Set<String> = []
    @State private var hiddenCalendars: Set<String> = []
    /// The calendars turned off last time, one per line.
    @AppStorage("import.hiddenCalendars") private var savedHidden = ""
    @AppStorage("import.used") private var usedBefore = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ScreenTitle("Import from \(from.rawValue)")
                    switch phone.phase {
                    case .loading: ProgressView().frame(maxWidth: .infinity).padding(.top, 48)
                    case .denied: denied
                    case .ready:
                        if needsGoogle { googleSteps } else { ready }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 32)
            }
            .background(Theme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { if phone.phase == .ready, !needsGoogle { addButton } }
            .pushedScreen("Import")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.foregroundColor(Theme.muted)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
        .task { await load() }
        // Back from adding the account, or its events have arrived.
        .onChange(of: scenePhase) { phase in
            if phase == .active, isWaitingForGoogle { Task { await load() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged).receive(on: DispatchQueue.main)) { _ in
            if isWaitingForGoogle { Task { await load() } }
        }
    }

    private func load() async {
        await phone.load()
        if phone.phase == .ready { prepare() }
    }

    // MARK: - Google

    private var needsGoogle: Bool { from == .google && !phone.hasGoogle }
    private var isWaitingForGoogle: Bool { from == .google && phone.phase == .ready && inSource.isEmpty }

    private var googleSteps: some View {
        VStack(alignment: .leading, spacing: 24) {
            text("ScreenSense can't read the Google Calendar app. Add your Google account to your iPhone, and your events will show here. You only do this once.")
            RuledList {
                ForEach(Array(Self.steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 14) {
                        Text("\(index + 1)").monospacedDigit().foregroundColor(Theme.faint)
                        Text(step).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 15))
                    .ruledRow(padding: 12)
                    .accessibilityElement(children: .combine)
                }
            }
            Button("Check again") { Task { await load() } }
                .buttonStyle(PillButtonStyle())
            VStack(alignment: .leading, spacing: 12) {
                text("If you already added your account and it isn't found, pick from all the calendars on your iPhone.")
                Button("Show all calendars") { from = .iPhone }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
            }
        }
    }

    private static var steps: [String] {
        let path: [String]
        if #available(iOS 18, *) {
            path = ["Open the Settings app and tap Apps, then Calendar.", "Tap Add Account. If you don't see it, tap Calendar Accounts first."]
        } else {
            path = ["Open the Settings app and tap Calendar.", "Tap Accounts, then Add Account."]
        }
        return path + ["Tap Google and sign in.", "Keep Calendars turned on and tap Save.", "Come back to ScreenSense."]
    }

    // MARK: - No access

    private var denied: some View {
        VStack(alignment: .leading, spacing: 24) {
            text("ScreenSense isn't allowed to read your calendar. In Settings, tap Calendars and choose Full Access.")
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
            .buttonStyle(PillButtonStyle())
        }
    }

    // MARK: - Events

    @ViewBuilder private var ready: some View {
        text("Pick the events when you don't want to take breaks. Your calendar is not changed.")
            .padding(.bottom, 32)

        if !sources.isEmpty {
            SectionLabel("Calendars")
            RuledList {
                ForEach(sources) { source in
                    let on = !hiddenCalendars.contains(source.id)
                    TickRow(on: on) {
                        if on { hiddenCalendars.insert(source.id) } else { hiddenCalendars.remove(source.id) }
                        savedHidden = hiddenCalendars.sorted().joined(separator: "\n")
                        usedBefore = true
                    } label: {
                        HStack(spacing: 10) {
                            Circle().fill(source.color).frame(width: 10, height: 10)
                            Text(source.title).font(.system(size: 15)).lineLimit(1)
                            Text(source.account).font(.system(size: 13)).foregroundColor(Theme.faint).lineLimit(1)
                        }
                    }
                }
            }
            .padding(.bottom, 32)
        }

        if shown.isEmpty {
            text(addedCount > 0
                 ? "Every event in these calendars is already added."
                 : "There are no events in the next \(PhoneCalendar.daysAhead) days.")
            if isWaitingForGoogle {
                text("If you just added your Google account, its events can take a few minutes to arrive.")
                    .padding(.top, 12)
                Button("Check again") { Task { await load() } }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
                    .padding(.top, 24)
            }
        } else {
            HStack {
                SectionLabel("Events in the next \(PhoneCalendar.daysAhead) days")
                Spacer()
                Button(pickedShown.count == shown.count ? "Clear all" : "Select all") {
                    if pickedShown.count == shown.count {
                        picked.subtract(shown.map(\.id))
                    } else {
                        picked.formUnion(shown.map(\.id))
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.foreground)
            }
            RuledList {
                ForEach(shown) { row in
                    let on = picked.contains(row.id)
                    TickRow(on: on) {
                        if on { picked.remove(row.id) } else { picked.insert(row.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.blocks[0].name).font(.system(size: 15))
                            Text(Self.summary(of: row.blocks)).font(.system(size: 13)).foregroundColor(Theme.muted)
                            if row.status == .changed {
                                Text("Different from the block you have. Adding it replaces that block.")
                                    .font(.system(size: 13)).foregroundColor(Theme.streak)
                            }
                        }
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            if addedCount > 0, !shown.isEmpty {
                Text(addedCount == 1 ? "1 event is already added and not shown." : "\(addedCount) events are already added and not shown.")
            }
            Text("All-day events, events you declined, and overnight events longer than 12 hours are not shown.")
            Text("If an event changes later, import again to update its block.")
        }
        .font(.system(size: 13))
        .foregroundColor(Theme.faint)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 24)
    }

    private func text(_ string: String) -> some View {
        Text(string)
            .font(.system(size: 15))
            .foregroundColor(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var addButton: some View {
        let count = pickedShown.count
        return Button(count == 0 ? "Add events" : count == 1 ? "Add 1 event" : "Add \(count) events") {
            model.importBlocks(pickedShown.flatMap(\.blocks))
            dismiss()
        }
        .buttonStyle(PillButtonStyle())
        .disabled(count == 0)
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .background(Theme.background)
    }

    // MARK: - Data

    private var sources: [PhoneCalendar.Source] { phone.sources.filter { from == .iPhone || $0.isGoogle } }
    private var inSource: [Row] {
        let ids = Set(sources.map(\.id))
        return rows.filter { ids.contains($0.event.calendarID) }
    }
    private var visible: [Row] { inSource.filter { !hiddenCalendars.contains($0.event.calendarID) } }
    private var shown: [Row] { visible.filter { $0.status != .added } }
    private var pickedShown: [Row] { shown.filter { picked.contains($0.id) } }
    private var addedCount: Int { visible.count - shown.count }

    private func prepare() {
        let now = Date.now
        let existing = Dictionary(grouping: model.blockCalendar.blocks.filter { $0.sourceID != nil }) { $0.sourceID ?? "" }
        rows = phone.events.compactMap { event in
            let blocks = event.blocks(now: now, until: phone.readUntil)
            guard !blocks.isEmpty else { return nil }
            let status = PhoneEvent.status(of: blocks, existing: existing[event.id] ?? [], today: BreakState.dayKey(for: now))
            return Row(event: event, blocks: blocks, status: status)
        }
        // A changed one may have been changed here on purpose, so it is left
        // for the user to pick.
        picked = Set(rows.filter { $0.status == .new && !$0.event.isFree }.map(\.id))
        hiddenCalendars = usedBefore
            ? Set(savedHidden.split(separator: "\n").map(String.init))
            : Set(phone.sources.filter(\.isPublic).map(\.id))
    }

    /// "9:00 AM to 10:00 AM, every Mon, Wed" or "Tue, Jan 5, 3:00 PM to 4:00 PM".
    private static func summary(of blocks: [CalendarBlock]) -> String {
        let first = blocks[0]
        if !first.weekdays.isEmpty {
            let others = blocks.count - 1
            return first.timeSummary + (others == 0 ? "" : others == 1 ? ", and 1 other time" : ", and \(others) other times")
        }
        let day = first.dayText(first.day)
        guard blocks.count > 1, let last = blocks.last else { return "\(day), \(first.timeSummary)" }
        return "\(blocks.count) times, \(day) to \(last.dayText(last.day))"
    }
}

/// A row that can be ticked.
struct TickRow<Label: View>: View {
    let on: Bool
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20))
                    .foregroundColor(on ? Theme.foreground : Theme.faint)
                label
                Spacer(minLength: 0)
            }
            .ruledRow(padding: 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
