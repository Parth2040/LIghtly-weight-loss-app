//
//  DesignSystem.swift
//  Light: Weight Loss Tracker
//
//  The shared token layer. Before this file every card in the app repeated the
//  same `RoundedRectangle(cornerRadius: 16).fill(.appCard).shadow(...)` block
//  verbatim, every spacing value was a literal, and there were no haptics at
//  all. That's what made the app read as "fine" rather than "expensive".
//
//  This is deliberately *tokens*, not a theme engine: plain statics that the
//  existing inline-literal style can adopt one view at a time. `Theme.swift`
//  still owns the four adaptive colour roles; this file adds the accent, the
//  semantic loss/gain pair, and everything non-colour.
//

import SwiftUI
import UIKit

// MARK: - Spacing

/// The 4-pt spacing ramp. Use these instead of bare numbers in new code so the
/// rhythm stays consistent; existing views keep their literals until touched.
enum Spacing {
    static let xxs: CGFloat = 4
    static let xs:  CGFloat = 8
    static let sm:  CGFloat = 12
    static let md:  CGFloat = 16
    static let lg:  CGFloat = 20
    static let xl:  CGFloat = 24
    static let xxl: CGFloat = 32
}

// MARK: - Radii

/// Three corner radii, matching what the app already used: 12 for inner chips
/// and fields, 16 for cards and primary buttons, 22 for pills and capsules.
enum Radius {
    static let chip: CGFloat = 12
    static let card: CGFloat = 16
    static let pill: CGFloat = 22
}

// MARK: - Motion

/// The app's animation vocabulary. `spring` is the default for anything the
/// user caused, `snap` for selection feedback, `gentle` for ambient changes
/// (rings filling, values counting up) that shouldn't grab attention.
enum Motion {
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.85)
    static let snap   = Animation.easeInOut(duration: 0.15)
    static let gentle = Animation.easeInOut(duration: 0.6)

    /// The hero entrance used by the celebration and welcome screens.
    static let entrance = Animation.spring(response: 0.7, dampingFraction: 0.8)
}

// MARK: - Colour

extension Color {
    /// The single brand accent. Every `.green` / `Color(.systemGreen)` in the
    /// app means "progress" and should become this, so the accent can move in
    /// one place. Slightly deeper than `systemGreen` in light for contrast on
    /// white cards, and lifted in dark so it doesn't muddy against near-black.
    static var appAccent: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.35, green: 0.84, blue: 0.55, alpha: 1)
            : UIColor(red: 0.13, green: 0.68, blue: 0.36, alpha: 1) })
    }

    /// Weight lost — the same accent, named for intent so call sites read well.
    static var appPositive: Color { .appAccent }

    /// Weight gained, or a metric moving the "wrong" way.
    ///
    /// Deliberately **not** red and not grey. Red frames a normal water
    /// fluctuation as a failure, and the old grey read as the app sulking. A
    /// neutral slate says "recorded, not judged" — which is also the honest
    /// reading, since day-to-day weight noise isn't fat gain.
    static var appNeutral: Color {
        Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.55, green: 0.60, blue: 0.68, alpha: 1)
            : UIColor(red: 0.42, green: 0.47, blue: 0.55, alpha: 1) })
    }

    /// A very low-opacity accent wash, for icon tiles and highlight cards.
    static var appAccentSoft: Color { Color.appAccent.opacity(0.13) }
}

// MARK: - Elevation

/// A raised card on a grouped background.
///
/// Two shadow layers rather than one: a tight, slightly darker contact shadow
/// that anchors the card to the page, plus a wide soft one for depth. A single
/// shadow at this radius reads as a blur; the pair reads as a physical object,
/// which is most of what "premium" means on a flat surface.
struct CardStyle: ViewModifier {
    var radius: CGFloat = Radius.card
    var padding: CGFloat? = Spacing.lg

    func body(content: Content) -> some View {
        content
            .padding(padding ?? 0)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.appCard)
                    .shadow(color: .black.opacity(0.04), radius: 2,  y: 1)
                    .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
            )
    }
}

extension View {
    /// The standard card treatment. Pass `padding: nil` when the content needs
    /// to bleed to the card's edge (images, charts) and pad internally instead.
    func cardStyle(radius: CGFloat = Radius.card, padding: CGFloat? = Spacing.lg) -> some View {
        modifier(CardStyle(radius: radius, padding: padding))
    }
}

// MARK: - Haptics

/// Wraps UIKit's feedback generators so call sites stay one line and the
/// generators are created lazily on the main actor.
///
/// The app shipped with none of this. Haptics are the cheapest large gain in
/// perceived quality on iOS: the ruler detents, the save, and the milestone
/// moments all feel mechanical without them.
@MainActor
enum Haptics {
    /// A discrete value changed — ruler detents, segmented toggles, chart scrub.
    static func tick() {
        let g = UISelectionFeedbackGenerator()
        g.prepare()
        g.selectionChanged()
    }

    /// A deliberate action landed — button taps, sheet commits.
    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        let g = UIImpactFeedbackGenerator(style: style)
        g.prepare()
        g.impactOccurred()
    }

    /// Something good happened — a milestone, a successful save.
    static func success() {
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Something needs attention. Used sparingly; a weight *gain* is explicitly
    /// not a warning, because it usually isn't one.
    static func warning() {
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }
}
