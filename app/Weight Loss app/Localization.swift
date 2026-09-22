//
//  Localization.swift
//  Light: Weight Loss Tracker
//
//  The app ships English, German, French, Japanese and Korean. iOS picks the
//  best match for the device language automatically and falls back to the
//  development region (English) for anything else — see `Localizable.xcstrings`
//  and `knownRegions` in the project file. There is no in-app language switch;
//  iOS exposes a per-app language picker in Settings on its own.
//
//  Two rules keep this consistent:
//
//  1. Every user-visible literal uses the **English source text as its key**.
//     SwiftUI localizes `Text("…")` / `Button("…")` / `.navigationTitle("…")`
//     literals for free, so most views needed no change at all.
//  2. Strings that are *also data* — onboarding answers, which are stored and
//     posted to the backend so the AI coach's prompt can be built from them —
//     stay English everywhere except the moment they're drawn. `L(_:)` does
//     that last-mile lookup.
//

import Foundation
import SwiftUI

// MARK: - Runtime lookup

/// Localized text for a key that isn't a compile-time literal.
///
/// Used where the English string is carried around as a value (onboarding
/// options, row labels passed into shared row builders, ternaries) and only
/// translated when it's drawn. Unknown keys fall back to the key itself, so the
/// worst case is English rather than a blank or a raw identifier.
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// `L(_:)` plus `String(format:locale:)`, so `%@` / `%.1f` / `%lld` arguments
/// are formatted for the current locale (comma decimal separators in German and
/// French) and plural variations in the string catalog resolve correctly.
func LFormat(_ key: String, _ arguments: CVarArg...) -> String {
    String(format: L(key), locale: .current, arguments: arguments)
}

// MARK: - Number formatting

/// A number with a fixed number of decimals, using the locale's separators.
/// `String(format: "%.1f", …)` alone would always print `68.5`, never `68,5`.
func decimalString(_ value: Double, fractionDigits: Int = 1) -> String {
    value.formatted(.number.precision(.fractionLength(fractionDigits)))
}

/// A 0…1 fraction as a localized percentage, truncated (not rounded) the way
/// the progress rings have always displayed it.
func percentString(_ fraction: Double) -> String {
    let clamped = max(0, min(1, fraction))
    return (Double(Int(clamped * 100)) / 100).formatted(.percent.precision(.fractionLength(0)))
}

// MARK: - Greeting

/// The time-of-day greeting shown at the top of Home, Analytics and Calendar.
/// The name is part of the localized sentence so translators can move it (and
/// Japanese/Korean can drop the space before it).
enum Greeting {
    static func line(name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let display = trimmed.isEmpty ? L("Let's go!") : trimmed
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12:  return LFormat("Good morning, %@", display)
        case 12..<17: return LFormat("Good afternoon, %@", display)
        case 17..<21: return LFormat("Good evening, %@", display)
        default:      return LFormat("Good night, %@", display)
        }
    }
}

// MARK: - Locale-aware calendar text

enum LocalizedCalendar {
    /// Weekday initials, index 0 = Sunday (matches `Calendar.component(.weekday:)`
    /// minus one). Japanese gives 日月火…, German S M D M D F S, and so on.
    static var veryShortWeekdaySymbols: [String] {
        Calendar.current.veryShortWeekdaySymbols
    }

    /// Initial for a specific date, for grids that don't start on Sunday.
    static func weekdaySymbol(for date: Date, calendar: Calendar = .current) -> String {
        let index = calendar.component(.weekday, from: date) - 1
        let symbols = calendar.veryShortWeekdaySymbols
        return symbols.indices.contains(index) ? symbols[index] : ""
    }

    /// Abbreviated month names for the birthday / goal-date wheels.
    static var shortMonthSymbols: [String] {
        DateFormatter().shortMonthSymbols ?? []
    }

    /// "Monday, 5 August 2026" — ordered and spelled for the current locale.
    static func longDate(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }

    /// "August 2026" — the month headers in the calendar tab.
    static func monthAndYear(_ date: Date) -> String {
        date.formatted(.dateTime.month(.wide).year())
    }

    /// "Aug 5" — the progress-photo captions.
    static func shortMonthDay(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day())
    }

    /// "8/5" — the compact chart axis labels.
    static func numericMonthDay(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day())
    }
}

// MARK: - Durations

enum LocalizedDuration {
    /// "3 days" / "2 months" / "2 months 3 days", each part pluralized on its own
    /// so languages with different plural rules stay correct.
    static func monthsAndDays(months: Int, days: Int) -> String {
        if months == 0 { return LFormat("%lld days", days) }
        if days == 0 { return LFormat("%lld months", months) }
        return LFormat("%1$@ %2$@", LFormat("%lld months", months), LFormat("%lld days", days))
    }
}
