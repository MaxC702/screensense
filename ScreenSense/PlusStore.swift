import Foundation
import StoreKit

/// Buying ScreenSense Plus, and finding out from the App Store whether the
/// user has it. The answer goes into `PlusAccess`, which the rest of the app
/// and the extensions read.
@MainActor
final class PlusStore: ObservableObject {
    static let shared = PlusStore()

    enum Plan: String, CaseIterable {
        case yearly, monthly

        var productID: String { "com.chernobayev.screenblock.plus.\(rawValue)" }
        var title: String { self == .yearly ? "Yearly" : "Monthly" }
        var period: String { self == .yearly ? "year" : "month" }
    }

    /// One plan as it is shown, with the prices already in words.
    struct Offer: Identifiable, Equatable {
        let plan: Plan
        let price: String
        /// What the yearly plan comes to for each month.
        var perMonth: String?
        /// Only set if this user can still have the free trial.
        var trialDays: Int?
        /// `nil` for the sample plans in a debug build.
        var product: Product?

        var id: Plan { plan }
    }

    /// The subscription the user has now.
    struct Subscription: Equatable {
        let plan: Plan
        let endsOn: Date
        let renews: Bool
    }

    @Published private(set) var offers: [Offer] = []
    @Published private(set) var isLoading = false
    @Published private(set) var subscription: Subscription?
    @Published private(set) var isBuying = false
    /// Something to tell the user about the last purchase or restore.
    @Published var message: String?

    /// Called when Plus starts or stops.
    var onChange: (() -> Void)?

    private var updates: Task<Void, Never>?

    /// Renewals, refunds, and purchases approved by a parent arrive here
    /// whenever they happen, so this has to be running from launch.
    func start() {
        #if DEBUG
        if isTestPlus { save(PlusAccess(activeUntil: .distantFuture)) }
        #endif
        guard updates == nil else { return }
        updates = Task { [weak self] in
            for await update in Transaction.updates {
                if case .verified(let transaction) = update { await transaction.finish() }
                await self?.refresh()
            }
        }
    }

    // MARK: - What the user has

    func refresh() async {
        var found: (plan: Plan, ends: Date)?
        for await entitlement in Transaction.currentEntitlements {
            guard case .verified(let transaction) = entitlement,
                  transaction.revocationDate == nil,
                  let plan = Plan.allCases.first(where: { $0.productID == transaction.productID }),
                  let ends = transaction.expirationDate
            else { continue }
            if ends > found?.ends ?? .distantPast { found = (plan, ends) }
        }

        var access = PlusAccess()
        if let found {
            let renews = await willRenew(found.plan)
            subscription = Subscription(plan: found.plan, endsOn: found.ends, renews: renews)
            // Apple goes on listing a subscription as current while it retries a
            // failed payment, which can be after its date.
            let ends = max(found.ends, .now.addingTimeInterval(24 * 60 * 60))
            access.activeUntil = renews ? ends.addingTimeInterval(PlusAccess.renewalAllowance) : ends
        } else {
            subscription = nil
        }
        #if DEBUG
        if isTestPlus { access.activeUntil = .distantFuture }
        #endif
        save(access)
    }

    /// Taken as yes when the App Store can't be reached.
    private func willRenew(_ plan: Plan) async -> Bool {
        guard let product = try? await Product.products(for: [plan.productID]).first,
              let statuses = try? await product.subscription?.status,
              let status = statuses.first(where: { $0.state == .subscribed || $0.state == .inGracePeriod }),
              case .verified(let renewal) = status.renewalInfo
        else { return true }
        return renewal.willAutoRenew
    }

    private func save(_ access: PlusAccess) {
        let before = BreakStore.loadPlus()
        guard access != before else { return }
        BreakStore.savePlus(access)
        if access.isActive() != before.isActive() { onChange?() }
    }

    // MARK: - Buying

    func loadOffers() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        let products = (try? await Product.products(for: Plan.allCases.map(\.productID))) ?? []
        var loaded: [Offer] = []
        for plan in Plan.allCases {
            guard let product = products.first(where: { $0.id == plan.productID }) else { continue }
            var offer = Offer(plan: plan, price: product.displayPrice, product: product)
            if plan == .yearly { offer.perMonth = (product.price / 12).formatted(product.priceFormatStyle) }
            if let subscription = product.subscription,
               let intro = subscription.introductoryOffer, intro.paymentMode == .freeTrial,
               await subscription.isEligibleForIntroOffer {
                offer.trialDays = Self.days(intro.period)
            }
            loaded.append(offer)
        }
        #if DEBUG
        if loaded.isEmpty { loaded = Self.sampleOffers }
        #endif
        offers = loaded
    }

    func buy(_ offer: Offer) async {
        guard !isBuying else { return }
        isBuying = true
        defer { isBuying = false }

        guard let product = offer.product else {
            #if DEBUG
            setTestPlus(true)
            #endif
            return
        }
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                await transaction.finish()
                await refresh()
            case .success(.unverified):
                message = "The App Store could not confirm this purchase. Try Restore purchases in a moment."
            case .pending:
                message = "This purchase is waiting for approval. ScreenSense Plus turns on once it is approved."
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            message = "The purchase did not go through. \(error.localizedDescription)"
        }
    }

    func restore() async {
        guard !isBuying else { return }
        isBuying = true
        defer { isBuying = false }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return
        } catch {
            message = "Your purchases could not be restored. \(error.localizedDescription)"
            return
        }
        await refresh()
        if !PlusAccess.isActive() { message = "No ScreenSense Plus subscription was found for your Apple Account." }
    }

    private static func days(_ period: Product.SubscriptionPeriod) -> Int {
        switch period.unit {
        case .day: return period.value
        case .week: return period.value * 7
        case .month: return period.value * 30
        case .year: return period.value * 365
        @unknown default: return period.value
        }
    }

    // MARK: - Testing

    #if DEBUG
    /// The plans do not exist in the App Store yet, so a debug build shows
    /// these, and "buying" one only turns Plus on in the app.
    private static let sampleOffers = [
        Offer(plan: .yearly, price: "$24.99", perMonth: "$2.08", trialDays: 7),
        Offer(plan: .monthly, price: "$4.99"),
    ]

    private static let testKey = "plus.test"

    /// On until turned off in Diagnostics, so installing a debug build never
    /// stops the calendar on the phone it is tested on.
    var isTestPlus: Bool { UserDefaults.standard.object(forKey: Self.testKey) == nil || UserDefaults.standard.bool(forKey: Self.testKey) }

    func setTestPlus(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.testKey)
        objectWillChange.send()
        if on { save(PlusAccess(activeUntil: .distantFuture)) } else { Task { await refresh() } }
    }
    #endif
}
