//
//  ReferralView.swift
//  Light: Weight Loss Tracker
//
//  The Invite Friends screen, reached from Settings.
//
//  Two rules shape the copy here, and both come from the same place: the reward
//  is granted by RevenueCat, asynchronously, after a purchase this screen can't
//  see.
//
//  **Never promise days that haven't been granted.** A referral sits PENDING from
//  the moment a friend applies the code until they actually subscribe, and
//  QUALIFIED for the moment in between the purchase and RevenueCat confirming the
//  extension. Only `REWARDED` says "earned". Counting a pending invite as days in
//  the bank would be a lie the user notices the first time they check their
//  subscription date.
//
//  **The server owns every number.** Nothing on this screen is computed locally
//  from a cached count — it renders `GET /referrals/me` and nothing else, because
//  the reward ledger lives next to the RevenueCat calls that produced it.
//

import SwiftUI

struct ReferralView: View {
    @State private var info: ReferralInfo?
    @State private var isLoading = true
    @State private var loadFailed = false
    @State private var didCopy = false

    // Friend code entry — redeeming someone else's code from this screen.
    @State private var friendCode = ""
    @State private var isApplyingFriendCode = false
    @State private var friendCodeError: String?
    @State private var friendCodeApplied = ReferralStore.hasCodeApplied
    @FocusState private var friendCodeFocused: Bool

    /// Stand-in for the user's own code when the real one can't load (signed
    /// out, offline). Debug builds only, so the feature can be seen and tried in
    /// the simulator — a Release build must never hand out a code that doesn't
    /// exist on the server, so there it keeps the "couldn't load" card.
    #if DEBUG
    static let showsSampleCode = true
    #else
    static let showsSampleCode = false
    #endif
    @State private var sampleCode = ReferralView.makeSampleCode()

    private let net = NetworkMonitor.shared

    private var realCode: String? {
        guard let c = info?.referralCode, !c.isEmpty else { return nil }
        return c
    }
    private var code: String { realCode ?? (Self.showsSampleCode ? sampleCode : "") }

    /// Same alphabet the server generates from: no 0/O or 1/I, which
    /// `ReferralStore.normalize` deliberately never folds.
    private static func makeSampleCode() -> String {
        let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        return String((0..<6).map { _ in alphabet.randomElement()! })
    }
    private var rewardDays: Int { info?.rewardDays ?? 7 }

    /// The text a share sheet sends. Deliberately plain text with the code in it
    /// — no link, so it survives being pasted anywhere.
    private var shareMessage: String {
        LFormat("I'm using Lightly to track my weight and progress. Use my referral code %@ when you sign up and you'll get a special discounted price.",
                code)
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                if let banner = redeemedBanner { banner }

                heroCard

                if isLoading && info == nil {
                    loadingCard
                } else if let info, info.referralCode?.isEmpty == false {
                    codeCard
                    statsCard(info)
                    if !info.referrals.isEmpty {
                        historySection(info)
                    }
                } else if Self.showsSampleCode {
                    codeCard
                } else {
                    unavailableCard
                }

                // Hidden once the server reports a redeemed code: the banner at
                // the top already tells that story.
                if (info?.appliedCode ?? "").isEmpty {
                    friendCodeCard
                }

                footnote
            }
            .padding(.horizontal, Spacing.md)
            .padding(.top, Spacing.sm)
            .padding(.bottom, Spacing.xxl)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("Invite Friends")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load(force: true) }
        .onChange(of: net.isConnected) { _, connected in
            if connected && info == nil { Task { await load(force: true) } }
        }
    }

    // MARK: Redeemed banner

    /// The other half of the story: what happened to the code *this* user
    /// redeemed. Without it the referred person has nowhere to see that their own
    /// bonus landed — the history list below is framed around invites they sent.
    @ViewBuilder
    private var redeemedBanner: (some View)? {
        if let state = info?.appliedStatus.flatMap(ReferralState.init(rawValue:)),
           state == .rewarded || state == .qualified || state == .pending {
            VStack(alignment: .leading, spacing: 3) {
                Text(state == .rewarded ? "Referral completed 🎉" : "Referral applied 🎉")
                    .font(.system(size: 15, weight: .semibold))
                Text(bannerBody(for: state))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.md)
            .background(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color.appAccentSoft)
            )
        }
    }

    private func bannerBody(for state: ReferralState) -> String {
        switch state {
        case .rewarded:
            return LFormat("Your discount was applied, and your friend earned %lld extra days.",
                           rewardDays)
        case .qualified:
            return L("Finishing up…")
        default:
            return L("You'll get a special discounted price when you subscribe.")
        }
    }

    // MARK: Hero

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            ZStack {
                Circle().fill(Color.appAccentSoft).frame(width: 44, height: 44)
                Text(verbatim: "🎁").font(.system(size: 22))
            }
            Text(LFormat("Give a discount. Get %lld days.", rewardDays))
                .font(.system(size: 22, weight: .bold))
            Text(LFormat("Your friend subscribes at a discounted price, and you get %lld extra days.", rewardDays))
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    // MARK: Code

    private var codeCard: some View {
        VStack(spacing: Spacing.md) {
            Text("Your referral code")
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(.secondary)

            // Monospaced with wide tracking: this is a string someone reads off a
            // screen and types into another device, so character separation
            // matters more than typographic polish.
            Text(verbatim: code)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .tracking(6)
                .padding(.leading, 6)          // offset the trailing letter-space
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.md)
                .background(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(Color.appAccentSoft)
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your referral code")
                // Spelled out, or VoiceOver reads "ABC123" as a word.
                .accessibilityValue(code.map(String.init).joined(separator: " "))

            HStack(spacing: Spacing.xs) {
                Button(action: copyCode) {
                    Label(didCopy ? "Copied" : "Copy Code",
                          systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.appInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .strokeBorder(Color(.systemGray4), lineWidth: 1)
                        )
                }
                .animation(Motion.snap, value: didCopy)

                ShareLink(item: shareMessage) {
                    Label("Share Code", systemImage: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .fill(Color.appInk)
                        )
                }
                .simultaneousGesture(TapGesture().onEnded { Haptics.impact(.light) })
            }

            if realCode == nil {
                Text("Sample code: your real code appears once you're signed in.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .cardStyle()
    }

    // MARK: Friend code

    private var normalizedFriendCode: String { ReferralStore.normalize(friendCode) }
    private var canApplyFriendCode: Bool { normalizedFriendCode.count >= 4 && !isApplyingFriendCode }

    private var friendCodeCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Friend code")
                .font(.system(size: 17, weight: .bold))

            if friendCodeApplied {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 17))
                        .foregroundColor(.appAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Referral applied 🎉")
                            .font(.system(size: 15, weight: .semibold))
                        Text("You'll get a special discounted price when you subscribe.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .padding(Spacing.sm)
                .background(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .fill(Color.appAccentSoft)
                )
                .transition(.opacity)
            } else {
                Text("Got a code from a friend? Enter it to get a special discounted price.")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 10) {
                    // A sample code, not prose — same catalogue entry as onboarding.
                    TextField("ABC123", text: $friendCode)
                        .font(.system(size: 16, weight: .medium, design: .monospaced))
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .focused($friendCodeFocused)
                        .submitLabel(.done)
                        .onSubmit { if canApplyFriendCode { applyFriendCode() } }
                        .onChange(of: friendCode) { _, _ in friendCodeError = nil }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip)
                                .stroke(friendCodeError != nil ? Color.red
                                        : (friendCodeFocused ? Color.appInk : Color(.systemGray4)),
                                        lineWidth: 1)
                        )
                        .accessibilityLabel("Friend code")

                    Button(action: applyFriendCode) {
                        Group {
                            if isApplyingFriendCode {
                                ProgressView().tint(.appOnInk)
                            } else {
                                Text("Apply").font(.system(size: 15, weight: .semibold))
                            }
                        }
                        .foregroundColor(.appOnInk)
                        .frame(width: 78)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip)
                                .fill(canApplyFriendCode ? Color.appInk : Color.appInk.opacity(0.25))
                        )
                    }
                    .disabled(!canApplyFriendCode)
                }

                if let friendCodeError {
                    Label(friendCodeError, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
        .animation(Motion.spring, value: friendCodeApplied)
    }

    /// Signed in: bind the code now via `/referrals/apply`, which is the real
    /// gate. Signed out: validate and queue it in `ReferralStore` exactly as
    /// onboarding does — `SyncManager` binds it as soon as there's a token.
    private func applyFriendCode() {
        let candidate = normalizedFriendCode
        guard candidate.count >= 4 else { return }
        friendCodeFocused = false
        friendCodeError = nil

        if candidate == code {
            fail(String(localized: "You can't use your own code."))
            return
        }

        isApplyingFriendCode = true
        Task {
            defer { isApplyingFriendCode = false }

            guard AuthToken.isAuthenticated else {
                // An offline lookup (nil) is accepted, like onboarding: the
                // server rejects a bad code at bind time and it's simply dropped.
                if (try? await LightAPI.shared.validateReferral(code: candidate)) == false {
                    fail(String(localized: "Invalid referral code."))
                    return
                }
                ReferralStore.pendingCode = candidate
                succeed(candidate)
                return
            }

            do {
                let status = try await LightAPI.shared.applyReferral(code: candidate)
                ReferralStore.pendingCode = nil
                ReferralStore.appliedCode = candidate
                ReferralStore.appliedStatus = ReferralState(rawValue: status) ?? .pending
                succeed(candidate)
                await load(force: true)
            } catch LightAPI.APIError.reason(let reason, let message) {
                switch ReferralApplyFailure(reason: reason) {
                case .invalid:           fail(String(localized: "Invalid referral code."))
                case .alreadyUsed:       fail(String(localized: "You've already used a referral code."))
                case .selfReferral:      fail(String(localized: "You can't use your own code."))
                case .alreadySubscribed: fail(String(localized: "Referral codes are for new subscribers."))
                case .unknown:           fail(message)
                }
            } catch {
                fail(String(localized: "Couldn't apply the code. Check your connection and try again."))
            }
        }
    }

    private func succeed(_ candidate: String) {
        friendCode = candidate
        Haptics.success()
        withAnimation(Motion.spring) { friendCodeApplied = true }
    }

    private func fail(_ message: String) {
        Haptics.warning()
        withAnimation(Motion.snap) { friendCodeError = message }
    }

    private func copyCode() {
        UIPasteboard.general.string = code
        Haptics.success()
        withAnimation(Motion.snap) { didCopy = true }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation(Motion.snap) { didCopy = false }
        }
    }

    // MARK: Stats

    private func statsCard(_ info: ReferralInfo) -> some View {
        HStack(spacing: 0) {
            statColumn(
                value: "\(info.totalReferrals)",
                label: LFormat("%lld friends joined", info.totalReferrals)
            )
            Rectangle().fill(Color(.systemGray4)).frame(width: 1, height: 40)
            statColumn(
                value: "\(info.totalDaysEarned)",
                label: LFormat("%lld days earned", info.totalDaysEarned)
            )
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .cardStyle(padding: nil)
    }

    private func statColumn(value: String, label: String) -> some View {
        VStack(spacing: 3) {
            Text(verbatim: value)
                .font(.system(size: 24, weight: .bold))
                .contentTransition(.numericText())
            Text(label)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: History

    private func historySection(_ info: ReferralInfo) -> some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Your referrals")
                .font(.system(size: 17, weight: .bold))

            VStack(spacing: 0) {
                ForEach(Array(info.referrals.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider().padding(.leading, 34) }
                    referralRow(row)
                }
            }
            .cardStyle(padding: nil)
        }
    }

    private func referralRow(_ row: ReferralRow) -> some View {
        HStack(spacing: Spacing.sm) {
            Image(systemName: row.state.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(row.state.tint)
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(row.displayName)
                    .font(.system(size: 15, weight: .medium))
                Text(row.state.caption(isIncoming: row.isIncoming))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            Spacer(minLength: Spacing.xs)

            if row.rewardGranted {
                Text(LFormat("+%lld days", row.daysEarned))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.appAccent)
            }
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .accessibilityElement(children: .combine)
    }

    // MARK: Placeholder states

    private var loadingCard: some View {
        HStack(spacing: Spacing.sm) {
            ProgressView()
            Text("Loading your code…")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
            Spacer()
        }
        .cardStyle()
    }

    /// Offline, or the backend couldn't allocate a code. Deliberately not an
    /// error dialog — there is nothing broken on the user's side and nothing for
    /// them to fix beyond reconnecting.
    private var unavailableCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Label(net.isConnected ? "Couldn't load your referral code"
                                  : "You're offline",
                  systemImage: net.isConnected ? "exclamationmark.circle" : "wifi.slash")
                .font(.system(size: 15, weight: .semibold))
            Text("Your referral code lives with your account, so this needs a connection.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Haptics.impact(.light)
                Task { await load(force: true) }
            } label: {
                Text("Try Again")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.appInk))
            }
            .padding(.top, Spacing.xxs)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var footnote: some View {
        Text(LFormat("Your friend subscribes at a discounted price, and you get %lld extra days added to your subscription automatically — nothing to redeem.", rewardDays))
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Spacing.xxs)
    }

    // MARK: Load

    private func load(force: Bool = false) async {
        if info != nil && !force { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let fetched = try await LightAPI.shared.referralInfo()
            info = fetched
            ReferralStore.cache(fetched)
            loadFailed = false
        } catch {
            loadFailed = true
            NSLog("Light referral info failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Copy

/// Words for each state, kept in the view layer so every English source string
/// stays a compile-time literal the string catalogue can extract — the same rule
/// `MilestoneEvent`'s copy follows.
private extension ReferralState {
    var symbol: String {
        switch self {
        case .rewarded:  return "checkmark.circle.fill"
        case .qualified: return "clock.badge.checkmark"
        case .pending:   return "circle.dotted"
        case .invalid:   return "xmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .rewarded:  return .appAccent
        case .qualified: return .appAccent
        case .pending:   return Color(.systemGray3)
        case .invalid:   return .appNeutral
        }
    }

    /// `isIncoming` flips the sentence: the referred user reads about their own
    /// subscription, the referrer reads about their friend's.
    func caption(isIncoming: Bool) -> String {
        switch self {
        case .rewarded:
            return isIncoming ? L("Discount used") : L("Rewarded")
        case .qualified:
            // The purchase landed; RevenueCat hasn't confirmed the extension yet.
            // Says "adding", never "added".
            return isIncoming ? L("Finishing up…") : L("Adding your days…")
        case .pending:
            return isIncoming ? L("Subscribe to use your discounted price")
                              : L("Pending — waiting for them to subscribe")
        case .invalid:
            return L("Not eligible")
        }
    }
}

private extension ReferralRow {
    /// A first name when the server sent one, otherwise a neutral placeholder —
    /// never a blank row.
    var displayName: String {
        if let name, !name.isEmpty { return name }
        return isIncoming ? L("The friend who invited you") : L("A friend")
    }
}

#Preview {
    NavigationStack { ReferralView() }
}
