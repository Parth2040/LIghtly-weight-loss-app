//
//  ProfileCache.swift
//  Light: Weight Loss Tracker
//
//  Onboarding collects height, birth date and a goal date, posts all of it to
//  `/auth/signup`, and then **throws it away on the device** — those fields are
//  `@State` in `OnboardingView` and never reach UserDefaults. So the app can't
//  compute a BMI (no height), can't show an age, and — the expensive one —
//  can't compare the user's actual pace against the goal date they committed to
//  at step 9 and saw a month-by-month plan for at step 11. The app asked for a
//  commitment and then never mentioned it again.
//
//  All of it is already in the `GET /me` response (`public_user()` returns every
//  onboarding field), so recovering it is a client-side decode plus a cache —
//  no backend change.
//
//  Deliberately not reusing `SyncManager.identifyIfNeeded()`: that is gated on
//  `AuthUserID.value == nil`, so it fires once ever and would never pick up a
//  goal date the user changed later.
//

import Foundation

/// Locally cached slices of the server profile, refreshed on each sync.
enum ProfileCache {

    private static let d = UserDefaults.standard

    private enum Key {
        static let heightCm  = "profileHeightCm"
        static let goalDate  = "profileGoalDate"    // "yyyy-MM-dd"
        static let birthDate = "profileBirthDate"   // "yyyy-MM-dd"
        static let startDate = "profileStartDate"   // ISO-8601, account created_at
    }

    // MARK: - Values

    /// Height in centimetres. `nil` until the first successful `/me`.
    static var heightCm: Double? {
        let v = d.double(forKey: Key.heightCm)
        return v > 0 ? v : nil
    }

    /// The goal date the user picked during onboarding.
    static var goalDate: Date? {
        guard let s = d.string(forKey: Key.goalDate) else { return nil }
        return WeightHistory.date(fromKey: s)
    }

    static var birthDate: Date? {
        guard let s = d.string(forKey: Key.birthDate) else { return nil }
        return WeightHistory.date(fromKey: s)
    }

    /// When the account was created — the honest "day 1", even if the user
    /// didn't log on it.
    static var startDate: Date? {
        guard let s = d.string(forKey: Key.startDate) else { return nil }
        return SyncManager.parseServerDate(s)
    }

    /// Whole years, or `nil` outside a sane range.
    static var age: Int? {
        guard let birth = birthDate else { return nil }
        let years = Calendar.current.dateComponents([.year], from: birth, to: Date()).year
        guard let years, (0...120).contains(years) else { return nil }
        return years
    }

    // MARK: - Population

    /// Store whatever the profile response gave us. Fields stay untouched when
    /// absent, so a partially-populated account never clears a good cached value.
    static func update(from user: UserDTO) {
        if let h = user.heightCm, h > 0 { d.set(h, forKey: Key.heightCm) }
        if let g = user.goalDate, !g.isEmpty { d.set(g, forKey: Key.goalDate) }
        if let b = user.birthDate, !b.isEmpty { d.set(b, forKey: Key.birthDate) }
        if let c = user.createdAt, !c.isEmpty { d.set(c, forKey: Key.startDate) }
    }

    /// Cleared by `resetApp()` / `deleteAccount()` along with everything else —
    /// these live in the UserDefaults domain, so `removePersistentDomain` covers
    /// them. Kept explicit for the same reason `PendingSignup.clear()` is.
    static func clear() {
        [Key.heightCm, Key.goalDate, Key.birthDate, Key.startDate].forEach {
            d.removeObject(forKey: $0)
        }
    }
}

// MARK: - BMI

/// BMI and its category. Worth surfacing for one reason: crossing a category
/// boundary — obese to overweight, overweight to normal — is a genuinely large
/// emotional event that the app currently lets pass in silence.
enum BMI {

    enum Category: String, CaseIterable {
        case underweight = "Underweight"
        case normal      = "Normal"
        case overweight  = "Overweight"
        case obese       = "Obese"

        /// Ordered best-to-worst, so "improved" is a simple index comparison.
        var rank: Int {
            switch self {
            case .normal:      return 0
            case .underweight: return 1
            case .overweight:  return 2
            case .obese:       return 3
            }
        }
    }

    /// `nil` without a cached height — the UI shows a locked state rather than
    /// inventing one.
    static func value(weightKg: Double, heightCm: Double?) -> Double? {
        guard let heightCm, heightCm > 0, weightKg > 0 else { return nil }
        let metres = heightCm / 100
        return weightKg / (metres * metres)
    }

    static func category(_ bmi: Double) -> Category {
        switch bmi {
        case ..<18.5:     return .underweight
        case 18.5..<25:   return .normal
        case 25..<30:     return .overweight
        default:          return .obese
        }
    }

    static func category(weightKg: Double, heightCm: Double?) -> Category? {
        value(weightKg: weightKg, heightCm: heightCm).map(category)
    }
}
