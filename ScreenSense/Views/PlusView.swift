import StoreKit
import SwiftUI

/// What ScreenSense Plus includes, what it costs, and the button to buy it.
struct PlusSheet: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = PlusStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var plan: PlusStore.Plan = .yearly

    private var offer: PlusStore.Offer? { store.offers.first { $0.plan == plan } ?? store.offers.first }

    var body: some View {
        NavigationStack {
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
            .background(Theme.background.ignoresSafeArea())
            .pushedScreen("ScreenSense Plus")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Close") { dismiss() }
                        .foregroundColor(Theme.muted)
                }
            }
        }
        .foregroundColor(Theme.foreground)
        .tint(Theme.muted)
        .task { await store.loadOffers() }
        .onChange(of: model.hasPlus) { if $0 { dismiss() } }
        .alert(
            "ScreenSense Plus",
            isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } }),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(store.message ?? "") }
        )
    }

    // MARK: - What is in it

    private var features: some View {
        RuledList {
            feature("calendar", "Calendar", "Add times when you can't take breaks, like class, studying or sleep.")
            feature("text.viewfinder", "Add your schedule quickly", "From a photo, a typed sentence, Google Calendar or iPhone Calendar.")
            feature(model.wording.tabSymbol, model.wording.logName, "Write down what you did instead of using your blocked apps, and look back on it.")
            feature("bell", "Reminders to write", "A question at the end of the day, and one after you close the block screen.")
        }
    }

    private func feature(_ symbol: String, _ title: String, _ text: String) -> some View {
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

/// Shown in place of a screen that needs Plus.
struct PlusOffer: View {
    let title: String
    let text: String
    /// What happened to things the user already has there.
    var kept: String?
    @EnvironmentObject private var model: AppModel
    @State private var isShowingPlus = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ScreenTitle(title).padding(.bottom, -16)
                    .foregroundColor(Theme.foreground)
                Text(text)
                if let kept { Text(kept) }
                Text("The \(title.lowercased()) is part of ScreenSense Plus.")
                    .foregroundColor(Theme.foreground)
                Button("See ScreenSense Plus") { isShowingPlus = true }
                    .buttonStyle(PillButtonStyle())
                    .padding(.top, 12)
            }
            .font(.system(size: 15))
            .lineSpacing(3)
            .foregroundColor(Theme.muted)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Theme.background.ignoresSafeArea())
        .sheet(isPresented: $isShowingPlus) { PlusSheet().environmentObject(model) }
    }
}

/// The row in Settings: what the user has, or the way to get it.
struct PlusRow: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var store = PlusStore.shared
    @State private var isShowingPlus = false
    @State private var isManaging = false

    var body: some View {
        Button {
            if store.subscription != nil { isManaging = true } else if !model.hasPlus { isShowingPlus = true }
        } label: {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 16))
                        .foregroundColor(Theme.foreground)
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundColor(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if store.subscription != nil || !model.hasPlus {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(Theme.faint)
                }
            }
            .contentShape(Rectangle())
            .ruledRow()
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $isShowingPlus) { PlusSheet().environmentObject(model) }
        .manageSubscriptionsSheet(isPresented: $isManaging)
    }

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
