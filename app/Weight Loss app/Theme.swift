//
//  Theme.swift
//  Light: Weight Loss Tracker
//
//  The app was written light-only: `Color.black` for filled controls and ink,
//  `Color.white` for the surface behind them. Those are literals, so switching
//  the device to dark did *not* move them — while `Text` with no explicit colour
//  follows `.primary` and flipped to white. That mismatch is what made onboarding
//  unreadable: white text on a still-white background.
//
//  These four roles replace the literals. They're deliberately thin wrappers over
//  system colours, so they track the OS appearance — and Increase Contrast, and
//  Smart Invert — with no theme engine and no state to keep in sync.
//
//  Screens that are *meant* to be dark in both appearances keep their literal
//  `Color.black` / `.white` and are intentionally not covered here: the new-low
//  celebration, the welcome screen, the three onboarding "fact" steps, and the
//  launch splash. If you add another always-dark screen, use literals there too.
//

import SwiftUI

extension Color {
    /// Filled primary controls (buttons, selected rows) and high-contrast ink.
    /// Black on light, white on dark — always the inverse of the surface.
    static var appInk: Color { .primary }

    /// Content drawn *on top of* `appInk`. The inverse again, so a label on a
    /// filled button stays legible in both appearances.
    static var appOnInk: Color { Color(.systemBackground) }

    /// A plain full-page surface.
    static var appSurface: Color { Color(.systemBackground) }

    /// A raised card sitting on a grouped background.
    ///
    /// Not `systemBackground`: in dark mode that is the same near-black as the
    /// page behind it, and the card's black drop shadow is invisible too, so the
    /// card would disappear entirely. `secondarySystemGroupedBackground` is white
    /// on light and a lifted grey on dark, which reads as raised in both.
    static var appCard: Color { Color(.secondarySystemGroupedBackground) }
}
