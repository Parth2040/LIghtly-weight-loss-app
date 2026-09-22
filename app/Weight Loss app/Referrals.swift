//
//  Referrals.swift
//  Light: Weight Loss Tracker
//
//  The referral feature's data layer: what the server says about a referral, and
//  the one piece of local state the flow needs.
//
//  That local state exists because of an ordering problem. The referral code is
//  typed on the account-creation screen, which is the last thing that happens
//  *before* the account exists — there is no auth token yet, so `POST
//  /referrals/apply` cannot be called. And onboarding can finish offline, in which
//  case signup itself is deferred to the Keychain (see `PendingSignup`) and may
//  not complete for hours.
//
//  So the code is validated immediately (an unauthenticated lookup, purely for
//  instant feedback) and then *queued*, exactly like a weigh-in: `SyncManager`
//  applies it the moment there's a token, and retries on every sync until the
//  server gives a terminal answer. The server remains the only authority on
//  whether the referral is real — the client never decides that.
//

import Foundation

// MARK: - Wire types

/// `GET /referrals/me`.
struct ReferralInfo: Decodable {
    let referralCode: String?
    let rewardDays: Int
    let totalReferrals: Int
    let completedReferrals: Int
    let totalDaysEarned: Int
    /// The code *this* user redeemed, if any — the referred side of the story.
    let appliedCode: String?
    let appliedStatus: String?
    let referrals: [ReferralRow]

    static let empty = ReferralInfo(
        referralCode: nil, rewardDays: 7, totalReferrals: 0, completedReferrals: 0,
        totalDaysEarned: 0, appliedCode: nil, appliedStatus: nil, referrals: []
    )
}

/// One row of the referral history.
struct ReferralRow: Decodable, Identifiable {
    let id: String
    /// `"referrer"` when this user invited the other party, `"referred"` when they
    /// were the one who redeemed a code.
    let role: String
    /// First name only — the server deliberately doesn't send more than that.
    let name: String?
    let status: String
    let rewardGranted: Bool
    let daysEarned: Int
    let createdAt: String?
    let rewardedAt: String?

    var state: ReferralState { ReferralState(rawValue: status) ?? .pending }
    var isIncoming: Bool { role == "referred" }
}

/// Mirrors the backend's status values.
///
/// `qualified` means the purchase landed but at least one subscription extension
/// hasn't been confirmed by RevenueCat yet. It's shown as in-progress rather than
/// complete, because promising the days before RevenueCat has actually granted
/// them is the one thing this feature must never do.
enum ReferralState: String {
    case pending   = "PENDING"
    case qualified = "QUALIFIED"
    case rewarded  = "REWARDED"
    case invalid   = "INVALID"
}

/// `POST /referrals/apply` — the failure modes the UI branches on. Raw values
/// match the `reason` the backend sends, so a new server reason degrades to
/// `.unknown` and shows the server's own message rather than crashing.
enum ReferralApplyFailure: String {
    case invalid           = "invalid"
    case alreadyUsed       = "already_used"
    case selfReferral      = "self"
    case alreadySubscribed = "already_subscribed"
    case unknown           = "-"

    /// Whether retrying could ever succeed. Everything here is a settled answer
    /// about the code itself, so none of them are worth queueing — unlike a
    /// timeout or a 5xx, which aren't in this enum at all.
    var isTerminal: Bool { self != .unknown }

    init(reason: String) {
        self = ReferralApplyFailure(rawValue: reason) ?? .unknown
    }
}

// MARK: - Local state

/// The referral code waiting to be applied, plus what we know about the one that
/// already was.
///
/// Deliberately UserDefaults and not the Keychain: a referral code is public by
/// design — people post them on the internet — so it isn't a secret the way the
/// pending signup password is.
enum ReferralStore {

    private static let d = UserDefaults.standard

    private enum Key {
        static let pending       = "pendingReferralCode"
        static let applied       = "appliedReferralCode"
        static let appliedStatus = "appliedReferralStatus"
        static let linkedRC      = "linkedRevenueCatAppUserID"
    }

    /// Validated on the account-creation screen, not yet sent to the server.
    static var pendingCode: String? {
        get { d.string(forKey: Key.pending) }
        set { d.set(newValue, forKey: Key.pending) }
    }

    /// Confirmed by the server as bound to this account. Permanent once set —
    /// the backend refuses to change it, and so does this.
    static var appliedCode: String? {
        get { d.string(forKey: Key.applied) }
        set { d.set(newValue, forKey: Key.applied) }
    }

    static var appliedStatus: ReferralState? {
        get { d.string(forKey: Key.appliedStatus).flatMap(ReferralState.init(rawValue:)) }
        set { d.set(newValue?.rawValue, forKey: Key.appliedStatus) }
    }

    /// The RevenueCat app user id we last reported to the backend, so the link
    /// call only fires when it actually changes rather than on every sync.
    static var linkedRevenueCatID: String? {
        get { d.string(forKey: Key.linkedRC) }
        set { d.set(newValue, forKey: Key.linkedRC) }
    }

    /// Whether a code is spoken for on this device, queued or confirmed. Drives
    /// the "already applied" state on the account-creation screen.
    static var hasCodeApplied: Bool {
        !(pendingCode ?? appliedCode ?? "").isEmpty
    }

    /// Cache what `/referrals/me` reported, so the confirmation copy is right
    /// immediately on next launch instead of after a network round trip.
    static func cache(_ info: ReferralInfo) {
        if let code = info.appliedCode, !code.isEmpty {
            appliedCode = code
            pendingCode = nil
        }
        appliedStatus = info.appliedStatus.flatMap(ReferralState.init(rawValue:))
    }

    /// Sign-out / account deletion. `resetApp()` wipes the whole UserDefaults
    /// domain so this is belt-and-braces — but a referral code surviving a reset
    /// would attach the next account on this device to a stranger's referrer.
    static func clear() {
        [Key.pending, Key.applied, Key.appliedStatus, Key.linkedRC]
            .forEach { d.removeObject(forKey: $0) }
    }

    // MARK: Formatting

    /// The canonical form, matching `normalize_referral_code` on the server:
    /// uppercase, separators stripped.
    ///
    /// Note it does **not** fold `0`→`O` or `1`→`I`. Those characters are never
    /// generated, so a code containing one is simply wrong — and rejecting it is
    /// safer than a "helpful" fold, which could silently rewrite a typo into a
    /// different real user's code.
    static func normalize(_ raw: String) -> String {
        String(raw.uppercased().filter(\.isLetterOrDigit).prefix(16))
    }
}

private extension Character {
    var isLetterOrDigit: Bool { isLetter || isNumber }
}
