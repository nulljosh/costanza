import StoreKit
import SwiftUI

/// What one app sells. Everything app-specific is here; the rest of this file is the same in every app.
@MainActor
struct ProPlan {
    let name: String              // "Nimble Pro"
    let base: String              // "com.nulljosh.nimble.ios.pro", then .yearly and .monthly
    let firstVersion: String      // first version that sells Pro, what Apple records on the Mac
    let firstBuild: String        // first build that sells Pro, what Apple records on iPhone
    let symbol: String
    let points: [(text: LocalizedStringResource, symbol: String)]
    let alwaysFree: LocalizedStringResource
    let privacy: URL

    var ids: [String] { [base + ".yearly", base + ".monthly"] }

    /// True for someone who first got the app before it had plans. The Mac gives a version ("3.1.0") and iPhone a build
    /// ("114"), and one purchase covers both, so the form decides. The floor for iPhone is its build number.
    func hadItBefore(_ original: String) -> Bool {
        original.compare(original.contains(".") ? firstVersion : firstBuild, options: .numeric) == .orderedAscending
    }
}

/// No account and no server: the App Store on this device is the only thing asked.
@MainActor
final class ProStore: ObservableObject {
    static let shared = ProStore(plan: .app)
    private static let earlyKey = "pro.early", lastKey = "pro.last"

    let plan: ProPlan
    @Published private(set) var isPro = false
    /// Had the app before it had plans, so nothing is ever locked.
    @Published private(set) var isEarly = UserDefaults.standard.bool(forKey: earlyKey)
    @Published var showingPlans = false
    private var updates: Task<Void, Never>?

    /// The last answer, for code that can't wait for the main actor.
    nonisolated static var lastKnown: Bool { UserDefaults.standard.bool(forKey: "pro.last") }

    /// A Mac copy from GitHub, Homebrew or Xcode has no App Store to buy from, so everything in it is on. So is
    /// everything before iOS 17 and macOS 14, where Apple's plans screen does not exist.
    static let canSell: Bool = {
        guard #available(iOS 17, macOS 14, *) else { return false }
        #if os(macOS)
        return Bundle.main.appStoreReceiptURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        #else
        return true
        #endif
    }()

    private init(plan: ProPlan) {
        self.plan = plan
        guard Self.canSell else { isPro = true; UserDefaults.standard.set(true, forKey: Self.lastKey); return }
        isPro = isEarly || UserDefaults.standard.bool(forKey: Self.lastKey) // the last answer, until the App Store's is in
        updates = Task { [weak self] in
            await self?.refresh()
            for await update in StoreKit.Transaction.updates {
                if case .verified(let tx) = update { await tx.finish() }
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        guard Self.canSell else { return }
        if !isEarly, case .verified(let app)? = try? await AppTransaction.shared, app.environment == .production,
           plan.hadItBefore(app.originalAppVersion) {
            UserDefaults.standard.set(true, forKey: Self.earlyKey) // kept, so being offline later can't lock it
            isEarly = true
        }
        var owned = isEarly
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let tx) = result, plan.ids.contains(tx.productID), tx.revocationDate == nil { owned = true }
        }
        isPro = owned
        UserDefaults.standard.set(owned, forKey: Self.lastKey)
    }

    /// True when a Pro feature may run. Otherwise it opens the plans.
    func allows() async -> Bool {
        if !isPro { await refresh() }
        if !isPro { showingPlans = true }
        return isPro
    }
}

/// Apple draws the plans, the trial line, Restore and the terms.
@available(iOS 17, macOS 14, *)
struct ProPlansView: View {
    @ObservedObject var pro = ProStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SubscriptionStoreView(productIDs: pro.plan.ids) {
            VStack(spacing: 16) {
                Image(systemName: pro.plan.symbol)
                    .font(.system(size: 52, weight: .semibold))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(verbatim: pro.plan.name).font(.largeTitle.bold())
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(pro.plan.points, id: \.symbol) { point in
                        HStack(spacing: 12) {
                            Image(systemName: point.symbol).frame(width: 28).accessibilityHidden(true)
                            Text(point.text).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Text(pro.plan.alwaysFree)
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)   // or a tall list of points cuts it to one line
            }
            .padding(24)
        }
        .subscriptionStoreControlStyle(.picker)
        .subscriptionStoreButtonLabel(.multiline)
        .subscriptionStorePolicyDestination(url: pro.plan.privacy, for: .privacyPolicy)
        .subscriptionStorePolicyDestination(url: URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/")!, for: .termsOfService)
        .storeButton(.visible, for: .restorePurchases)
        .storeButton(.visible, for: .cancellation)
        .onInAppPurchaseCompletion { _, result in
            guard case .success(.success(let purchase)) = result, case .verified(let tx) = purchase else { return }
            await tx.finish()
            await pro.refresh()
            dismiss()
        }
        .onChange(of: pro.isPro) { _, now in if now { dismiss() } } // Restore
        #if os(macOS)
        .frame(width: 460, height: 660)
        #endif
    }
}

/// The Settings row: get Pro, or that you have it. Put it in a Section of your own with `ProFooter` under it.
struct ProRow: View {
    @ObservedObject var pro = ProStore.shared
    @State private var showingPlans = false

    var body: some View {
        if !ProStore.canSell {
            EmptyView()
        } else if pro.isPro {
            Label("You have \(pro.plan.name)", systemImage: "checkmark.seal.fill")
        } else {
            Button("Get \(pro.plan.name)") { showingPlans = true }
                .accessibilityIdentifier("get-pro")
                .proPlans($showingPlans)   // on the button: on a Section it closes itself
        }
    }
}

extension View {
    /// The plans as a sheet.
    func proPlans(_ shown: Binding<Bool>) -> some View {
        sheet(isPresented: shown) { if #available(iOS 17, macOS 14, *) { ProPlansView().foregroundStyle(Color.primary) } }   // or a white button label makes the whole sheet white
    }
}

struct ProFooter: View {
    @ObservedObject var pro = ProStore.shared
    var body: some View {
        if !ProStore.canSell {
            EmptyView()
        } else if pro.isEarly {
            Text("You had this app before it had plans, so you keep everything.")
        } else {
            Text(pro.plan.alwaysFree)
        }
    }
}
