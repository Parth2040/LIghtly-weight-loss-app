//
//  WeightFormat.swift
//  Light: Weight Loss Tracker
//
//  The single place that converts a stored kilogram value into something the
//  user sees.
//
//  Two problems this fixes. First, `2.20462` was inlined about fifteen times
//  across `ContentView.swift` with no shared constant. Second — and worse — the
//  `weightUnit` setting was only ever read inside `SettingsView`, so a user who
//  switched to kg saw exactly one row change and every other screen kept saying
//  "lbs". Routing every display through here makes the toggle real.
//
//  The invariant is unchanged and non-negotiable: **everything stored is kg**,
//  in the local cache and on the server. This file converts at the view
//  boundary and nowhere else.
//

import Foundation
import SwiftUI

enum WeightFormat {

    /// Kilograms to pounds. The one definition.
    static let kgToLbs = 2.20462

    // MARK: - Preference

    /// The user's display preference.
    ///
    /// Imperial is the fallback when the key is unset — it's the initial state
    /// of the onboarding toggles too, so the two agree. Onboarding writes the
    /// user's actual choice into `weightUnit` on completion, which means a user
    /// who picks kg at the weight step gets kg everywhere from first launch
    /// without ever visiting Settings.
    static var isImperial: Bool {
        (UserDefaults.standard.string(forKey: "weightUnit") ?? "lbs") != "kg"
    }

    /// `"lb"` or `"kg"` — the short symbol used next to a big number.
    static var unitLabel: String { L(isImperial ? "lb" : "kg") }

    // MARK: - Conversion

    /// A stored kg value in whichever unit the user reads in.
    static func display(_ kg: Double) -> Double {
        isImperial ? kg * kgToLbs : kg
    }

    /// A value the user typed, back into the kg we store.
    static func toKg(_ displayValue: Double) -> Double {
        isImperial ? displayValue / kgToLbs : displayValue
    }

    // MARK: - Strings

    /// A weight with its unit: "143.2 lbs" / "65,0 kg".
    ///
    /// Two separate catalogue keys rather than one `%@ %@`, because the unit
    /// isn't always a trailing token — and `LFormat` gives us the locale's
    /// decimal separator for free.
    static func string(_ kg: Double, fractionDigits: Int = 1) -> String {
        let value = display(kg)
        if fractionDigits == 0 {
            return LFormat(isImperial ? "%.0f lbs" : "%.0f kg", value)
        }
        return LFormat(isImperial ? "%.1f lbs" : "%.1f kg", value)
    }

    /// Just the number, no unit — for big hero displays that draw the unit
    /// separately at a smaller size.
    static func number(_ kg: Double, fractionDigits: Int = 1) -> String {
        decimalString(display(kg), fractionDigits: fractionDigits)
    }

    /// A signed change described in words: "2.4 lbs lost" / "0.8 kg gained".
    ///
    /// `deltaKg` is positive for weight **lost** — the convention the rest of
    /// the app already uses (`periodChange`, `todayChangeLbs`). Lost and gained
    /// are separate keys, never one format with a `%@` verb, because word order
    /// differs per language.
    static func deltaString(_ deltaKg: Double) -> String {
        let magnitude = display(abs(deltaKg))
        let lost = deltaKg >= 0
        if isImperial {
            return LFormat(lost ? "%.1f lbs lost" : "%.1f lbs gained", magnitude)
        }
        return LFormat(lost ? "%.1f kg lost" : "%.1f kg gained", magnitude)
    }

    /// A rate: "1.4 lbs per week".
    static func rateString(perWeekKg: Double) -> String {
        LFormat(isImperial ? "%.1f lbs per week" : "%.1f kg per week",
                display(abs(perWeekKg)))
    }
}

// MARK: - Height

/// Height is stored in centimetres (the backend field is `height_cm`) and shown
/// as feet + inches or centimetres. Same rule as weight: imperial is the
/// fallback, and onboarding persists what the user actually chose.
enum HeightFormat {

    static let cmPerInch = 2.54

    static var isImperial: Bool {
        (UserDefaults.standard.string(forKey: "heightUnit") ?? "ft") != "cm"
    }

    /// `"5'11""` or `"180 cm"`.
    static func string(_ cm: Double) -> String {
        guard isImperial else { return LFormat("%.0f cm", cm) }
        let totalInches = (cm / cmPerInch).rounded()
        let feet = Int(totalInches) / 12
        let inches = Int(totalInches) % 12
        return LFormat("%1$lld' %2$lld\"", feet, inches)
    }
}
