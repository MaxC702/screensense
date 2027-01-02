import StoreKit
import SwiftUI

/// What ScreenSense Plus includes, what it costs, and the button to buy it.
struct PlusSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = PlusStore.shared
    @State private var plan: PlusStore.Plan = .yearly

    private var offer: PlusStore.Offer? { store.offers.first { $0.plan == plan } ?? store.offers.first }

    var body: some View {
        NavigationStack {
            Group {
                // One sheet for both, so going from the demo to the prices does
                // not close one and open another.
                if case .demo(let feature) = model.plusPage {
                    PlusDemo(feature: feature)
                } else {
                    offerPage
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background.ignoresSafeArea())
            .pushedScreen("ScreenSense Plus")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close") { model.plusPage = nil }
                        .foregroundColor(Theme.muted)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
        .task { await store.loadOffers() }
        .alert(
            "ScreenSense Plus",
            isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } }),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(store.message ?? "") }
        )
    }

    private var offerPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ScreenTitle("ScreenSense Plus")
                features
                Text("Blocking, breaks, \(model.wording.sessionNameLower)s and streaks stay free.")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.muted)
                    .padding(.top, 16)
                plans.padding(.top, 32)
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    // MARK: - What is in it

    private var features: some View {
        RuledList {
            PlusPoint(symbol: "calendar", title: "Calendar", text: "Add times when you can't take breaks, like work, studying or sleep.")
            PlusPoint(symbol: "text.viewfinder", title: "Add your schedule quickly", text: "From a photo, a typed sentence, Google Calendar or iPhone Calendar.")
            PlusPoint(symbol: model.wording.tabSymbol, title: model.wording.logName, text: "Write down what you did instead of using your blocked apps, and look back on it.")
            PlusPoint(symbol: "bell", title: "Reminders to write", text: "A question at the end of the day, and one after you close the block screen.")
        }
    }

    // MARK: - Plans

    @ViewBuilder
    private var plans: some View {
        if let offer {
            VStack(spacing: 10) {
                ForEach(store.offers) { planButton($0) }

                Button(store.isBuying ? "One moment…" : buyTitle(offer)) {
                    Task { await store.buy(offer) }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(store.isBuying)
                .padding(.top, 14)

                Text(terms(offer))
                    .font(.system(size: 13))
                    .lineSpacing(2)
                    .foregroundColor(Theme.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)

                #if DEBUG
                if offer.product == nil {
                    Text("Test version: nothing is charged.")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.streak)
                }
                #endif

                HStack(spacing: 24) {
                    Button("Restore purchases") { Task { await store.restore() } }
                        .disabled(store.isBuying)
                    Link("Terms of Use", destination: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!)
                }
                .font(.system(size: 14))
                .foregroundColor(Theme.muted)
                .padding(.top, 12)
            }
            .frame(maxWidth: .infinity)
        } else if store.isLoading {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                Text("The prices could not be loaded. Check your internet connection and try again.")
                    .font(.system(size: 15))
                    .foregroundColor(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await store.loadOffers() } }
                    .buttonStyle(PillButtonStyle(kind: .secondary))
            }
        }
    }

    private func planButton(_ item: PlusStore.Offer) -> some View {
        let chosen = item == offer
        return Button { plan = item.plan } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.plan.title).font(.system(size: 16, weight: .medium))
                    if let days = item.trialDays {
                        Text("\(days) days free first")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.muted)
                    }
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 3) {
                    Text("\(item.price) a \(item.plan.period)").font(.system(size: 16))
                    if let perMonth = item.perMonth {
                        Text("\(perMonth) a month")
                            .font(.system(size: 13))
                            .foregroundColor(Theme.muted)
                    }
                }
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 68)
            .background(chosen ? Theme.raised : Color.clear, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(chosen ? Theme.foreground : Theme.hairline, lineWidth: chosen ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }

    private func buyTitle(_ offer: PlusStore.Offer) -> String {
        if let days = offer.trialDays { return "Start \(days) days free" }
        return "Subscribe for \(offer.price) a \(offer.plan.period)"
    }

    private func terms(_ offer: PlusStore.Offer) -> String {
        let price = "\(offer.price) a \(offer.plan.period)"
        let start = offer.trialDays.map { "Free for \($0) days, then \(price)." } ?? "\(price)."
        return "\(start) It renews by itself until you cancel. You can cancel in your iPhone's Settings up to a day before it renews."
    }
}

/// The card at the top of Settings: what the user has, or the way to get it.
/// Light without Plus, so it is the first thing seen on a dark page, and dark
/// like everything else once there is nothing to offer.
struct PlusRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = PlusStore.shared
    @State private var isManaging = false

    var body: some View {
        Button {
            if store.subscription != nil { isManaging = true } else if !model.hasPlus { model.plusPage = .offer }
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(Theme.display(22))
                        .foregroundColor(model.hasPlus ? Theme.foreground : Theme.background)
                    Text(detail)
                        .font(.system(size: 14))
                        .foregroundColor(model.hasPlus ? Theme.muted : Theme.background.opacity(0.7))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if store.subscription != nil || !model.hasPlus {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(model.hasPlus ? Theme.faint : Theme.background)
                }
            }
            .padding(18)
            .background(model.hasPlus ? Theme.surface : Theme.foreground, in: card)
            .overlay(card.strokeBorder(Theme.hairline, lineWidth: model.hasPlus ? 1 : 0))
            .contentShape(card)
        }
        .buttonStyle(.plain)
        .manageSubscriptionsSheet(isPresented: $isManaging)
    }

    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: 20, style: .continuous) }

    private var title: String {
        if store.subscription != nil { return "Manage subscription" }
        return model.hasPlus ? "You have ScreenSense Plus" : "Get ScreenSense Plus"
    }

    private var detail: String {
        if let subscription = store.subscription {
            let day = subscription.endsOn.formatted(date: .abbreviated, time: .omitted)
            return "\(subscription.plan.title) plan. \(subscription.renews ? "Renews" : "Ends") on \(day)."
        }
        return model.hasPlus ? "The calendar and \(model.wording.logName.lowercased()) are on." : "Adds the calendar and \(model.wording.logName.lowercased())"
    }
}
