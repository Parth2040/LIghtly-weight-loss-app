import SwiftUI
import PostHog
import RevenueCat
import RevenueCatUI

@main
struct Weight_Loss_appApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @AppStorage("hasCompletedOnboarding") private var hasCompletedOnboarding = false

    init() {
        // Before any view reads the cache: Xcode runs (Debug + `-DemoData YES`)
        // open on sample data. No-op in Release.
        DemoData.seedIfNeeded()
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                if hasCompletedOnboarding {
                    RootGate().transition(.opacity)
                } else {
                    OnboardingView().transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.4), value: hasCompletedOnboarding)
        }
    }
}

// MARK: - Paywall configuration

enum PaywallConfig {
    /// The RevenueCat **Offering identifier** whose paywall is shown when the
    /// user tries to back out of the main paywall.
    ///
    /// Must match the identifier in RevenueCat → Offerings exactly — it's the
    /// identifier, not the display name. Confirmed against the live account:
    /// `default` is the current offering (3-month + weekly) and `discounted` is
    /// the weekly-only second chance.
    static let exitOfferingID = "discounted"
}

// MARK: - Root Gate (subscription wall)

struct RootGate: View {
    private let sub = SubscriptionManager.shared
    private let net = NetworkMonitor.shared

    /// The second-chance paywall, resolved once from RevenueCat's offerings.
    @State private var exitOffering: Offering?

    /// The offer currently on screen.
    ///
    /// Driving the cover with `item:` rather than `isPresented:` is load-bearing,
    /// not style. With `isPresented:` the content closure has to read `exitOffering`
    /// out of captured state, and SwiftUI can evaluate that closure against a copy
    /// where it is still `nil` — the `if let` fails, the ViewBuilder returns
    /// nothing, and you get a blank white screen instead of a paywall. `item:`
    /// hands the offering *into* the closure, so there is nothing to go stale.
    /// RevenueCat's own exit-offer implementation uses `.sheet(item:)` for exactly
    /// this reason.
    @State private var presentedExitOffer: Offering?

    /// The home-swipe offer fires once per launch. Without this, every swipe
    /// re-presents the paywall and the user genuinely cannot leave.
    @State private var didOfferOnHomeSwipe = false

    var body: some View {
        // Crossfade between launch / app / paywall / offline instead of hard cuts.
        ZStack {
            if sub.isLoading {
                loadingView
                    .transition(.opacity)
            } else if sub.isPro {
                ContentView()
                    .transition(.opacity)
            } else if !net.isConnected {
                // The RevenueCat paywall needs the network to load offerings; show a
                // proper offline screen instead of a blank paywall.
                NoInternetView(onRetry: { Task { await sub.refresh() } })
                    .transition(.opacity)
            } else {
                primaryPaywall
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: sub.isLoading)
        .animation(.easeInOut(duration: 0.35), value: sub.isPro)
        .animation(.easeInOut(duration: 0.35), value: net.isConnected)
        // Presented from the ZStack rather than from the paywall itself, so the
        // exit offer doesn't inherit the primary paywall's dismissal handler
        // through the environment and dismiss itself straight back.
        .fullScreenCover(item: $presentedExitOffer) { offering in
            exitOfferPaywall(offering)
        }
        .task { await loadExitOffering() }
    }

    // MARK: Paywalls

    /// The main paywall — and the reason its close button used to do nothing.
    ///
    /// This view *is* the gate: nothing presented it, so there is no presentation
    /// for the SDK's dismissal to unwind. Both "Navigate back" and "Close paywall"
    /// therefore landed on a no-op. `onRequestedDismissal` is the hook for exactly
    /// this case — it hands the intent to us instead of relying on `dismiss()`.
    private var primaryPaywall: some View {
        GeometryReader { geo in
            paywallView(for: activeOffering)
                .frame(width: geo.size.width, height: geo.size.height)
                .onPurchaseCompleted { customerInfo in
                    sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                }
                .onRestoreCompleted { customerInfo in
                    sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                }
                .onRequestedDismissal {
                    // This fires on a completed purchase too, not just the close
                    // button. Without this guard, buying on the main paywall would
                    // pop the exit offer over the app the user just paid for.
                    showExitOffer(trigger: "close_button")
                }
                // Absorb the *first* swipe from the bottom edge so it reveals the
                // home indicator instead of leaving immediately. A second swipe
                // always works — that is the API's own behaviour, and it is what
                // keeps this a second chance rather than a trap.
                .defersSystemGestures(on: .bottom)
                // Simultaneous, so it never steals touches from the paywall's own
                // buttons or scrolling — it only observes.
                .simultaneousGesture(homeSwipeGesture(containerHeight: geo.size.height))
        }
        // Bottom only. The view has to reach the home-indicator strip to receive
        // the deferred swipe, but extending under the status bar would push the
        // paywall's own header into the Dynamic Island.
        .ignoresSafeArea(edges: .bottom)
    }

    /// The offering the main paywall shows.
    ///
    /// A user who applied a referral code sees the **discounted** offering as
    /// their paywall — that *is* their side of the referral. (The referrer's side
    /// is the 7 bonus days, granted server-side once this user subscribes.)
    ///
    /// Driven from the local `ReferralStore` rather than a server round-trip on
    /// purpose: the paywall is the very next screen after signup, and the
    /// `/referrals/apply` call may still be in flight. Waiting on the network
    /// here would show the wrong price to exactly the people we promised a
    /// better one. The *reward* stays server-authoritative; only which paywall to
    /// draw is decided locally.
    private var activeOffering: Offering? {
        ReferralStore.hasCodeApplied ? exitOffering : nil
    }

    /// `nil` means "whatever RevenueCat's current offering is".
    @ViewBuilder
    private func paywallView(for offering: Offering?) -> some View {
        if let offering {
            PaywallView(offering: offering)
        } else {
            PaywallView()
        }
    }

    /// Detects the "I'm leaving" swipe: a drag that starts in the home-indicator
    /// strip and moves upward.
    ///
    /// Deliberately narrow, because a false positive shows a sales screen to
    /// someone who was only scrolling. It requires the drag to begin within
    /// `edgeBand` of the bottom, to travel far enough to be intentional, and to be
    /// predominantly vertical rather than a horizontal swipe.
    private func homeSwipeGesture(containerHeight: CGFloat) -> some Gesture {
        let edgeBand: CGFloat = 28      // the home-indicator hit area
        let minRise: CGFloat = 24       // enough travel to mean it

        return DragGesture(minimumDistance: 10, coordinateSpace: .local)
            .onEnded { value in
                guard value.startLocation.y >= containerHeight - edgeBand else { return }
                guard value.translation.height <= -minRise else { return }
                guard abs(value.translation.height) > abs(value.translation.width) else { return }
                showExitOffer(trigger: "home_swipe")
            }
    }

    /// The single place the exit offer is presented from, so the close button and
    /// the home swipe can't fight over it.
    ///
    /// The home-swipe path fires at most once per launch. Re-presenting on every
    /// swipe would make the paywall genuinely inescapable, which is both hostile
    /// and a good way to fail review — the point is one second chance, not a wall.
    private func showExitOffer(trigger: String) {
        guard !sub.isPro else { return }          // they bought; let the gate switch
        guard presentedExitOffer == nil else { return }
        if trigger == "home_swipe" {
            guard !didOfferOnHomeSwipe else { return }
            didOfferOnHomeSwipe = true
        }
        guard let exitOffering else {
            NSLog("Light: no exit offer configured, ignoring paywall dismissal (\(trigger))")
            return
        }
        // A referred user is already looking at the discounted offering. Showing
        // it again as a "second chance" would just re-present the same screen.
        guard activeOffering?.identifier != exitOffering.identifier else {
            NSLog("Light: discounted offering is already the main paywall, no exit offer")
            return
        }
        PostHogSDK.shared.capture("paywall_exit_offer_shown", properties: ["trigger": trigger])
        presentedExitOffer = exitOffering
    }

    /// The second-chance offer. Dismissing it returns to the main paywall, because
    /// the app is hard-gated — there is no unsubscribed state to fall back to.
    ///
    /// Takes the offering as a parameter rather than reading it from state: that
    /// is what guarantees there is always something to render here.
    private func exitOfferPaywall(_ offering: Offering) -> some View {
        PaywallView(offering: offering)
            .onPurchaseCompleted { customerInfo in
                sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                presentedExitOffer = nil
            }
            .onRestoreCompleted { customerInfo in
                sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                presentedExitOffer = nil
            }
            // Set explicitly so it overrides the value inherited from the
            // presenting view — otherwise this paywall would re-trigger the
            // primary paywall's handler and re-present itself.
            .onRequestedDismissal { presentedExitOffer = nil }
    }

    /// Resolve the exit offering once, up front, so the close button never has to
    /// wait on the network to know whether it has somewhere to go.
    ///
    /// The fallback exists because a wrong identifier here fails *silently* — the
    /// close button simply does nothing, which is indistinguishable from the SDK
    /// bug it looks like. If the configured name is missing but exactly one other
    /// offering exists, use that: unambiguous, and it survives a rename. With two
    /// or more candidates it stays nil rather than guessing which is the offer.
    private func loadExitOffering() async {
        guard exitOffering == nil else { return }
        do {
            let offerings = try await Purchases.shared.offerings()

            if let match = offerings.offering(identifier: PaywallConfig.exitOfferingID) {
                exitOffering = match
                return
            }

            let others = offerings.all.values.filter { $0.identifier != offerings.current?.identifier }
            if others.count == 1 {
                exitOffering = others.first
                NSLog("""
                      Light: no offering '\(PaywallConfig.exitOfferingID)'; \
                      falling back to the only other one, '\(others[0].identifier)'. \
                      Update PaywallConfig.exitOfferingID.
                      """)
            } else {
                NSLog("""
                      Light: no offering '\(PaywallConfig.exitOfferingID)' and \
                      \(others.count) candidates, so no exit offer. \
                      Available: \(offerings.all.keys.sorted().joined(separator: ", "))
                      """)
            }
        } catch {
            NSLog("Light: could not load offerings for the exit offer: \(error.localizedDescription)")
        }
    }

    private var loadingView: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 20) {
                Image("AppLogo")
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 90, height: 90)
                    .clipShape(RoundedRectangle(cornerRadius: 20))
                ProgressView()
                    .tint(.white)
            }
        }
    }
}

// MARK: - App Delegate

class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // Start watching connectivity early so reconnects trigger a sync app-wide.
        _ = NetworkMonitor.shared

        // RevenueCat
        Purchases.configure(withAPIKey: "appl_SNOxQxisoCiAKJpNbwuCCfruBZb")

        // PostHog
        let config = PostHogConfig(
            projectToken: "phc_vB9tFqAkAkYYmeYRqC6oc6wPQctyPp6yuao9QncrG2JG",
            host: "https://us.i.posthog.com"
        )

        config.captureApplicationLifecycleEvents = true

        // Session replay
        config.sessionReplay = true
        config.sessionReplayConfig.screenshotMode = true      // required for SwiftUI
        config.sessionReplayConfig.maskAllTextInputs = true   // hide typed health data (weight, email, etc.)
        config.sessionReplayConfig.maskAllImages = true       // hide progress photos
        config.sessionReplayConfig.captureLogs = false
        config.sessionReplayConfig.captureNetworkTelemetry = true
        config.sessionReplayConfig.sampleRate = nil

        PostHogSDK.shared.setup(config)
        return true
    }

    func application(_ application: UIApplication,
                     supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        return .portrait
    }
}

// MARK: - RevenueCat identity

/// Ties the RevenueCat customer to the backend account.
///
/// The app configured RevenueCat with no app user id, so every customer was
/// anonymous — `$RCAnonymousID:8f3a…`. That was invisible for as long as the only
/// question asked was "is the entitlement active?", which an anonymous customer
/// answers perfectly well. It stops working the moment a *server* has to act on a
/// purchase: a `INITIAL_PURCHASE` webhook for an anonymous id can't be traced back
/// to an account, so nothing server-side can ever be keyed on a purchase.
///
/// `logIn` fixes that, and it is deliberately safe for people who already
/// subscribed: RevenueCat transfers an anonymous customer's purchases to the
/// identified id and keeps the old id as an alias. The backend matches on aliases
/// too, so an install that bought before this shipped still resolves either way.
///
/// **Deployment note:** confirm *Transfer purchases* behaviour in the RevenueCat
/// dashboard (Project Settings → Transfer Behavior) before shipping. See
/// REFERRALS.md.
enum RevenueCatIdentity {

    /// Identify the customer and return the app user id RevenueCat settled on,
    /// or `nil` if the SDK isn't usable yet.
    ///
    /// Returns RevenueCat's own `appUserID` rather than the id we passed in,
    /// because those can differ — that's exactly the mismatch the backend needs
    /// to be told about.
    @discardableResult
    static func identify(as backendUserID: String) async -> String? {
        guard !backendUserID.isEmpty else { return nil }

        if Purchases.shared.appUserID != backendUserID {
            do {
                let (info, _) = try await Purchases.shared.logIn(backendUserID)
                // Entitlement state can change as part of the transfer, so adopt
                // the fresh CustomerInfo rather than letting the cached one go
                // stale until the next refresh.
                await MainActor.run {
                    SubscriptionManager.shared.adopt(info)
                }
            } catch {
                // Non-fatal: the user keeps whatever access they had, and the
                // next sync retries. Never block the app on this.
                NSLog("Light: RevenueCat logIn failed: \(error.localizedDescription)")
            }
        }
        return Purchases.shared.appUserID
    }
}

// MARK: - Subscription Manager

@Observable
final class SubscriptionManager {
    static let shared = SubscriptionManager()

    /// Whether the user gets the full app. Every writer below (and in RootGate /
    /// HomeView) sets this from RevenueCat; reads also honour `skipsPaywall`.
    var isPro: Bool {
        get { Self.skipsPaywall || entitled }
        set { entitled = newValue }
    }
    private var entitled = false

    /// Debug builds (run from Xcode / the simulator) skip the paywall entirely,
    /// so testing never hits an App Store purchase sheet asking for an Apple
    /// Account. Release builds — the App Store and TestFlight — are unaffected
    /// and still require a real "Weight Loss App Pro" entitlement.
    #if DEBUG
    static let skipsPaywall = true
    #else
    static let skipsPaywall = false
    #endif

    var isLoading = true
    var customerInfo: CustomerInfo?

    /// App Store review account. Reviewers can't hold a real auto-renewable
    /// subscription, so this account is always treated as Pro (never expires),
    /// letting them access the full app without a purchase.
    private static let reviewEmail = "review@example.com"

    private var isReviewAccount: Bool {
        (UserDefaults.standard.string(forKey: "userEmail") ?? "")
            .trimmingCharacters(in: .whitespaces)
            .lowercased() == Self.reviewEmail
    }

    private init() {
        Task { await refresh() }
    }

    /// Adopt a `CustomerInfo` we already have in hand, instead of asking
    /// RevenueCat for it again. Used after `logIn` and after a purchase, where the
    /// SDK has just handed us the authoritative copy.
    @MainActor
    func adopt(_ info: CustomerInfo) {
        customerInfo = info
        // The review-account override still wins — a reviewer has no real
        // entitlement and must not be logged out of Pro by a fresh CustomerInfo.
        isPro = isReviewAccount || info.entitlements["Weight Loss App Pro"]?.isActive == true
        isLoading = false
    }

    func refresh() async {
        // The review account bypasses RevenueCat entirely and stays subscribed.
        if isReviewAccount {
            isPro = true
            isLoading = false
            return
        }
        do {
            let info = try await Purchases.shared.customerInfo()
            customerInfo = info
            isPro = info.entitlements["Weight Loss App Pro"]?.isActive == true
        } catch {
            // silently fail — user stays on free tier
        }
        isLoading = false
    }

    func restorePurchases() async {
        if isReviewAccount {
            isPro = true
            return
        }
        do {
            let info = try await Purchases.shared.restorePurchases()
            customerInfo = info
            isPro = info.entitlements["Weight Loss App Pro"]?.isActive == true
        } catch {
            // silently fail
        }
    }
}
