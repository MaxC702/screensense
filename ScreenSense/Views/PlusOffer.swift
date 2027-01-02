import SwiftUI

/// A part of the app that needs Plus, and how it is explained.
enum PlusFeature: Equatable {
    case calendar, journal

    struct Point: Identifiable {
        let symbol: String
        let title: String
        let text: String
        var id: String { title }
    }

    /// One screenshot in "See how it works".
    struct Step: Identifiable {
        let image: String
        let text: String
        var id: String { image }
    }

    func title(_ wording: SessionWording) -> String {
        self == .calendar ? "Calendar" : wording.logName
    }

    var summary: String {
        switch self {
        case .calendar: return "Add the times you don't want to be on your phone. You can't take breaks during them."
        case .journal: return "ScreenSense asks what you did instead of using your blocked apps, and saves your answers here."
        }
    }

    var points: [Point] {
        switch self {
        case .calendar:
            return [
                Point(symbol: "hourglass", title: "No breaks during a block", text: "Add work, studying or sleep. Your apps stay blocked until it ends."),
                Point(symbol: "text.viewfinder", title: "Add your whole schedule at once", text: "From a photo, a typed sentence, Google Calendar or iPhone Calendar."),
                Point(symbol: "repeat", title: "Repeats every week", text: "Add something once and it is there every week."),
            ]
        case .journal:
            return [
                Point(symbol: "bell", title: "Asks you once a day", text: "You get a notification at a time you pick."),
                Point(symbol: "hand.tap", title: "Answer with a tap", text: "Pick things you often do, like Gym or Reading, or type your own."),
                Point(symbol: "text.book.closed", title: "Look back on your days", text: "Every answer is saved by day, and you can export them."),
            ]
        }
    }

    func steps(_ wording: SessionWording) -> [Step] {
        switch self {
        case .calendar:
            return [
                Step(image: "demo-calendar-1", text: "Add a photo of your schedule, or type it."),
                Step(image: "demo-calendar-2", text: "Check the blocks ScreenSense found."),
                Step(image: "demo-calendar-3", text: "Your week is in the calendar."),
                Step(image: "demo-calendar-4", text: "During a block, you can't take a break."),
            ]
        case .journal:
            return [
                Step(image: "demo-journal-1", text: "Once a day, you are asked what you did."),
                Step(image: "demo-journal-2", text: "Tap what you did, or type it."),
                Step(image: wording.isStudent ? "demo-journal-3-log" : "demo-journal-3", text: "Look back on your answers."),
            ]
        }
    }
}

/// What is open about Plus: the prices, or how one part of it works.
enum PlusPage: Equatable {
    case offer
    case demo(PlusFeature)
}

/// Shown in place of a screen that needs Plus.
struct PlusOffer: View {
    let feature: PlusFeature
    @EnvironmentObject private var model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle(feature.title(model.wording)).padding(.bottom, -10)

                Label("You don't have ScreenSense Plus", systemImage: "lock.fill")
                    .font(.system(size: 14, weight: .medium))
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Theme.raised, in: Capsule())

                Text(feature.summary)
                    .font(.system(size: 17))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 20)

                RuledList {
                    ForEach(feature.points) { point in
                        PlusPoint(symbol: point.symbol, title: point.title, text: point.text)
                    }
                }
                .padding(.top, 24)

                VStack(spacing: 10) {
                    Button("Get ScreenSense Plus") { model.plusPage = .offer }
                        .buttonStyle(PillButtonStyle())
                    Button("See how it works") { model.plusPage = .demo(feature) }
                        .buttonStyle(PillButtonStyle(kind: .secondary))
                }
                .padding(.top, 28)

                saved.padding(.top, 28)
            }
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
    }

    /// What the user already has here, from when they had Plus.
    @ViewBuilder
    private var saved: some View {
        switch feature {
        case .calendar:
            let count = BreakStore.loadCalendar().count
            if count > 0 {
                Text(count == 1
                     ? "The block you added is saved, but it is off without ScreenSense Plus."
                     : "The \(count) blocks you added are saved, but they are off without ScreenSense Plus.")
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .journal:
            if !model.journal.isEmpty {
                RuledList {
                    NavigationLink {
                        JournalView(onlyOldEntries: true).pushedScreen("Your entries")
                    } label: {
                        HStack {
                            Text("Read or export your old entries").font(.system(size: 15))
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundColor(Theme.faint)
                        }
                        .contentShape(Rectangle())
                        .ruledRow(padding: 14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// One thing Plus does, on the page for one part of it and on the prices.
struct PlusPoint: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18))
                .foregroundColor(Theme.muted)
                .frame(width: 26)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 16, weight: .medium))
                Text(text)
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .ruledRow(padding: 14)
        .accessibilityElement(children: .combine)
    }
}

/// Screenshots of one part of Plus, moving on by themselves like a short video.
/// They can be swiped too.
struct PlusDemo: View {
    let feature: PlusFeature
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var page = 0

    private static let seconds: UInt64 = 4

    var body: some View {
        let steps = feature.steps(model.wording)

        VStack(spacing: 0) {
            TabView(selection: $page) {
                ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
                    VStack(spacing: 18) {
                        Text(step.text)
                            .font(Theme.display(24))
                            .multilineTextAlignment(.center)
                            .lineLimit(2, reservesSpace: true)
                            .minimumScaleFactor(0.8)
                        Image(step.image)
                            .resizable()
                            .scaledToFit()
                            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Theme.faint, lineWidth: 1.5))
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 24)
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            HStack(spacing: 8) {
                ForEach(steps.indices, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Theme.foreground : Theme.hairline)
                        .frame(width: index == page ? 20 : 7, height: 7)
                }
            }
            .padding(.vertical, 18)
            .accessibilityHidden(true)

            Button("Get ScreenSense Plus") { withAnimation { model.plusPage = .offer } }
                .buttonStyle(PillButtonStyle())
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
        // Starts over with each page, so one that was swiped to gets its full time.
        .task(id: page) {
            guard !reduceMotion, !voiceOver else { return }
            try? await Task.sleep(nanoseconds: Self.seconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.5)) { page = (page + 1) % steps.count }
        }
    }
}
