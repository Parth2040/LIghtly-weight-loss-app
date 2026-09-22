//
//  WeightCelebration.swift
//  Light: Weight Loss Tracker
//
//  Milestones, the celebration screen, and the throttled App Store review ask.
//
//  What this used to be: one rule — a new all-time low — firing an identical
//  full-screen confetti moment whether the user had dropped ten pounds or one
//  tenth of one. Everything else in a weight-loss journey passed in silence,
//  including *reaching the goal weight*, which had no acknowledgement at all.
//  Meanwhile a routine 0.2 lb low interrupted the app with a full-screen takeover
//  the user had to dismiss, which is how celebration becomes an annoyance.
//
//  What it is now: a set of milestones with three intensity tiers, so the size
//  of the moment matches the size of the achievement. Most are one-time — you
//  cross ten pounds lost exactly once — and the ones that legitimately repeat
//  (a new low, breaking a plateau) say so explicitly.
//
//  Copy lives in the view, not here, so the English source strings stay
//  compile-time literals that the string catalogue can key off. This file only
//  decides *what* happened.
//

import SwiftUI
import StoreKit

// MARK: - Milestone kinds

enum MilestoneKind: Equatable {
    case firstLog
    case newLow(dropFromBestKg: Double)
    case poundsLost(Int)            // crossing a 5 lb multiple of total loss
    case goalPercent(Int)           // 25 / 50 / 75
    case streak(Int)                // 3 / 7 / 14 / 30 / 60 / 100 days
    case goalReached
    case bmiCategoryImproved(to: BMI.Category)
    case monthAnniversary(Int)      // months since the account started
    case plateauBroken(days: Int)

    /// Stable identity for the "already earned" ledger.
    ///
    /// Associated values that describe the *magnitude* of a repeatable event
    /// (how far below the previous best, how long the plateau ran) are
    /// deliberately excluded — they'd make every occurrence unique and defeat
    /// the de-dup for the one-time kinds.
    var ledgerID: String {
        switch self {
        case .firstLog:                    return "firstLog"
        case .newLow:                      return "newLow"
        case .poundsLost(let n):           return "poundsLost-\(n)"
        case .goalPercent(let n):          return "goalPercent-\(n)"
        case .streak(let n):               return "streak-\(n)"
        case .goalReached:                 return "goalReached"
        case .bmiCategoryImproved(let c):  return "bmi-\(c.rawValue)"
        case .monthAnniversary(let n):     return "month-\(n)"
        case .plateauBroken:               return "plateauBroken"
        }
    }

    /// Whether this can fire more than once in a lifetime.
    var isRepeatable: Bool {
        switch self {
        case .newLow, .plateauBroken: return true
        default: return false
        }
    }

    /// Which milestone wins when several land on the same weigh-in.
    /// Lower sorts first.
    var priority: Int {
        switch self {
        case .goalReached:          return 0
        case .bmiCategoryImproved:  return 1
        case .goalPercent:          return 2
        case .poundsLost:           return 3
        case .streak:               return 4
        case .newLow:               return 5
        case .plateauBroken:        return 6
        case .monthAnniversary:     return 7
        case .firstLog:             return 8
        }
    }

    /// How loudly to celebrate. The whole point of tiering: a full-screen
    /// takeover for a routine new low trains people to dismiss celebrations
    /// without reading them.
    var tier: CelebrationTier {
        switch self {
        case .goalReached:                 return .major
        case .bmiCategoryImproved:         return .major
        case .goalPercent(let n):          return n >= 50 ? .major : .standard
        case .poundsLost(let n):           return n >= 25 ? .major : .standard
        case .streak(let n):               return n >= 100 ? .major : (n <= 3 ? .subtle : .standard)
        case .firstLog:                    return .standard
        case .monthAnniversary:            return .standard
        case .newLow:                      return .subtle
        case .plateauBroken:               return .subtle
        }
    }
}

/// How a milestone is presented. `subtle` stays inline as a toast; the other two
/// take the screen, with `major` adding a denser gold-tinted confetti burst.
enum CelebrationTier {
    case subtle, standard, major

    var confettiCount: Int {
        switch self {
        case .subtle:   return 24
        case .standard: return 80
        case .major:    return 160
        }
    }

    var isFullScreen: Bool { self != .subtle }
}

struct MilestoneEvent: Identifiable, Equatable {
    let id = UUID()
    let kind: MilestoneKind
    /// Total lost at the moment it fired, in kg — every celebration shows this
    /// as its anchor number.
    let totalLostKg: Double
    let askForReview: Bool

    var tier: CelebrationTier { kind.tier }

    static func == (a: MilestoneEvent, b: MilestoneEvent) -> Bool { a.id == b.id }
}

// MARK: - Evaluation

enum Milestones {

    private static let ledgerKey = "earnedMilestonesCSV"
    private static let poundSteps  = [5, 10, 15, 20, 25, 30, 40, 50, 75, 100]
    private static let percentSteps = [25, 50, 75]
    private static let streakSteps = [3, 7, 14, 30, 60, 100]

    // MARK: Ledger

    /// Earned milestone ids in the order they were achieved.
    ///
    /// Insertion order, not a sorted set: the log renders this as a history, and
    /// sorting the ids alphabetically puts "poundsLost-10" before
    /// "poundsLost-5" and interleaves unrelated kinds. Chronology is the only
    /// ordering that means anything here, and appending preserves it without
    /// needing to store timestamps.
    static var earned: [String] {
        (UserDefaults.standard.string(forKey: ledgerKey) ?? "")
            .split(separator: ",").map(String.init)
    }

    static func hasEarned(_ id: String) -> Bool { earned.contains(id) }

    private static func record(_ ids: [String]) {
        var all = earned
        for id in ids where !all.contains(id) { all.append(id) }
        UserDefaults.standard.set(all.joined(separator: ","), forKey: ledgerKey)
    }

    /// Cleared alongside everything else on sign-out / delete. `resetApp()` wipes
    /// the whole UserDefaults domain so this is belt-and-braces, but a milestone
    /// ledger surviving a reset would silently suppress every celebration for the
    /// next account on the device.
    static func clearLedger() {
        UserDefaults.standard.removeObject(forKey: ledgerKey)
    }

    // MARK: Evaluate

    /// Everything this weigh-in earned, highest priority first.
    ///
    /// Must be called **before** the new weight is written to the cache — the
    /// comparison is against history as it stood, which is how "new low" and
    /// "crossed 10 lb" can be detected at all.
    static func evaluate(newKg: Double, now: Date = Date()) -> [MilestoneEvent] {
        let d = UserDefaults.standard
        let historyCSV = d.string(forKey: "weightHistoryCSV") ?? ""
        let logDatesCSV = d.string(forKey: "weightLogDatesCSV") ?? ""
        let startKg = d.double(forKey: "startWeightKg")
        let goalKg  = d.double(forKey: "goalWeightKg")

        let before = WeightHistory.parse(historyCSV)
        let priorInsights = Insights(InsightInput(
            history: before,
            logDates: WeightHistory.logDates(logDatesCSV),
            startKg: startKg,
            goalKg: goalKg,
            goalDate: ProfileCache.goalDate,
            heightCm: ProfileCache.heightCm,
            accountStart: ProfileCache.startDate,
            now: now
        ))

        let totalLostKg = max(0, startKg - newKg)
        let totalLostLbs = totalLostKg * WeightFormat.kgToLbs
        var found: [MilestoneKind] = []

        // ── Goal reached ────────────────────────────────────────────────
        if goalKg > 0, newKg <= goalKg {
            found.append(.goalReached)
        }

        // ── First log ───────────────────────────────────────────────────
        // Onboarding seeds one entry, so the first *user* weigh-in sees a
        // history of at most one.
        if before.count <= 1 {
            found.append(.firstLog)
        }

        // ── New all-time low ────────────────────────────────────────────
        var priorMin = startKg > 0 ? startKg : .greatestFiniteMagnitude
        for entry in before { priorMin = min(priorMin, entry.kg) }
        let isNewLow = priorMin.isFinite && newKg < priorMin - 0.0001
        if isNewLow {
            found.append(.newLow(dropFromBestKg: priorMin - newKg))
        }

        // ── Pounds lost, in 5 lb steps ──────────────────────────────────
        // Uses pounds regardless of the display unit: the thresholds are the
        // culturally meaningful ones, and a kg user still gets a milestone at
        // the same body-composition points.
        let priorLostLbs = max(0, (startKg - (before.last?.kg ?? startKg))) * WeightFormat.kgToLbs
        for step in poundSteps where totalLostLbs >= Double(step) && priorLostLbs < Double(step) {
            found.append(.poundsLost(step))
        }

        // ── Percentage of the goal ──────────────────────────────────────
        let span = startKg - goalKg
        if span > 0 {
            let percentNow = (startKg - newKg) / span * 100
            let percentBefore = (startKg - (before.last?.kg ?? startKg)) / span * 100
            for step in percentSteps where percentNow >= Double(step) && percentBefore < Double(step) {
                found.append(.goalPercent(step))
            }
        }

        // ── Streak ──────────────────────────────────────────────────────
        var logDates = WeightHistory.logDates(logDatesCSV)
        logDates.insert(WeightHistory.dateKey(now))
        let streak = WeightHistory.currentStreak(logDates: logDates, now: now)
        for step in streakSteps where streak == step {
            found.append(.streak(step))
        }

        // ── BMI category improvement ────────────────────────────────────
        if let height = ProfileCache.heightCm,
           let newCategory = BMI.category(weightKg: newKg, heightCm: height),
           let oldCategory = BMI.category(weightKg: before.last?.kg ?? startKg, heightCm: height),
           newCategory.rank < oldCategory.rank {
            found.append(.bmiCategoryImproved(to: newCategory))
        }

        // ── Monthly anniversary ─────────────────────────────────────────
        if let days = priorInsights.daysElapsed, days >= 30 {
            found.append(.monthAnniversary(days / 30))
        }

        // ── Plateau broken ──────────────────────────────────────────────
        // Only counts as broken if the stall was real *and* this weigh-in is a
        // genuine new low — otherwise ordinary noise inside a plateau would
        // "break" it every few days.
        if let plateau = priorInsights.plateau, isNewLow {
            found.append(.plateauBroken(days: plateau.days))
        }

        // ── Filter against the ledger, rank, and record ─────────────────
        let alreadyEarned = earned
        let fresh = found.filter { $0.isRepeatable || !alreadyEarned.contains($0.ledgerID) }
        guard !fresh.isEmpty else { return [] }

        record(fresh.filter { !$0.isRepeatable }.map(\.ledgerID))

        let ranked = fresh.sorted { $0.priority < $1.priority }

        // The review ask rides on a genuine peak — halfway to the goal, or ten
        // pounds down — not on any new low, which was firing at moments the user
        // barely registered.
        let isPeak = ranked.contains {
            if case .goalReached = $0 { return true }
            if case .goalPercent(let n) = $0, n >= 50 { return true }
            if case .poundsLost(let n) = $0, n >= 10 { return true }
            return false
        }
        let ask = isPeak && ReviewRequest.isEligible(totalLostLbs: totalLostLbs, historyCSV: historyCSV)

        return ranked.enumerated().map { index, kind in
            MilestoneEvent(kind: kind,
                           totalLostKg: totalLostKg,
                           askForReview: ask && index == 0)
        }
    }
}

// MARK: - Review request throttling

/// Gates the StoreKit review prompt so it only fires at a warmed-up positive
/// moment — and at most once per app version.
enum ReviewRequest {
    private static let versionKey = "lastReviewRequestVersion"

    static func isEligible(totalLostLbs: Double, historyCSV: String) -> Bool {
        // Logged on at least 3 distinct days (including today's weigh-in).
        var days = Set(historyCSV.split(separator: ",").compactMap {
            $0.split(separator: ":", maxSplits: 1).first.map(String.init)
        })
        days.insert(WeightHistory.dateKey(Date()))
        guard days.count >= 3 else { return false }

        // Made real progress.
        guard totalLostLbs >= 2 else { return false }

        // Not already asked in this app version.
        return UserDefaults.standard.string(forKey: versionKey) != currentVersion()
    }

    static func markRequested() {
        UserDefaults.standard.set(currentVersion(), forKey: versionKey)
    }

    private static func currentVersion() -> String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }
}

// MARK: - Copy

/// The words for each milestone.
///
/// Kept in the view layer so every English source string stays a compile-time
/// literal — `Text("…")` and `LFormat("…")` are what the string catalogue
/// extracts, and a sentence assembled in the engine would key off a useless
/// `"%@ %@"`.
extension MilestoneEvent {

    var eyebrow: String {
        switch kind {
        case .goalReached:          return L("GOAL REACHED")
        case .bmiCategoryImproved:  return L("NEW CATEGORY")
        case .goalPercent:          return L("MILESTONE")
        case .poundsLost:           return L("MILESTONE")
        case .streak:               return L("STREAK")
        case .newLow:               return L("NEW LOW")
        case .plateauBroken:        return L("PLATEAU BROKEN")
        case .firstLog:             return L("FIRST WEIGH-IN")
        case .monthAnniversary:     return L("ANNIVERSARY")
        }
    }

    /// The big number or phrase under the eyebrow.
    var headline: String {
        switch kind {
        case .streak(let days):
            return LFormat("%lld day streak", days)
        case .monthAnniversary(let months):
            return LFormat("%lld months in", months)
        case .bmiCategoryImproved(let category):
            return L(category.rawValue)
        case .firstLog:
            return L("You're on the board")
        default:
            return WeightFormat.deltaString(totalLostKg)
        }
    }

    var title: String {
        switch kind {
        case .goalReached:          return L("You did it. 🏆")
        case .bmiCategoryImproved:  return L("You changed category. 📉")
        case .goalPercent(let n):   return LFormat("%lld%% of the way there.", n)
        case .poundsLost:           return L("Another milestone down. 💪")
        case .streak:               return L("You keep showing up. 🔥")
        case .newLow:               return L("You're locked in. 🔒")
        case .plateauBroken:        return L("The stall is over. 🚀")
        case .firstLog:             return L("This is where it starts.")
        case .monthAnniversary:     return L("Still going.")
        }
    }

    var body: String {
        switch kind {
        case .goalReached:
            return L("You set a goal weight and you reached it. Whatever you did to get here, it worked — and you now know you can do it.")
        case .bmiCategoryImproved(let category):
            return LFormat("Your BMI just moved into the %@ range. That's a real change in your health, not just a number on a scale.", L(category.rawValue))
        case .goalPercent(let n):
            return LFormat("You're %lld%% of the way from where you started to where you're going. The hardest part is behind you.", n)
        case .poundsLost:
            return L("That's real weight, gone and staying gone. Milestones like this are what a year of small decisions actually looks like.")
        case .streak(let days):
            return LFormat("%lld days in a row. Consistency is the only part of this you control — and you're winning it.", days)
        case .newLow(let dropKg):
            return LFormat("You just hit a new low — down %@ from your previous best. This is exactly what progress looks like. Keep going.",
                           WeightFormat.string(dropKg))
        case .plateauBroken(let days):
            return LFormat("Your weight held steady for %lld days and then broke through. That's how fat loss actually works — flat, then a drop.", days)
        case .firstLog:
            return L("Your first weigh-in is logged. From here the app can show you trends, not just numbers — keep logging and it gets sharper every day.")
        case .monthAnniversary:
            return L("Most people quit in the first month. You didn't.")
        }
    }
}

// MARK: - Celebration screen

/// Deliberately always dark, in both appearances — like the welcome screen and
/// the onboarding fact steps. That's why the literals here are `Color.black` and
/// `.white` rather than the `Theme.swift` roles.
struct MilestoneCelebrationView: View {
    let event: MilestoneEvent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.requestReview) private var requestReview
    @State private var appeared = false

    private var accent: Color {
        event.tier == .major ? Color(red: 1.0, green: 0.80, blue: 0.35) : .green
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                ZStack {
                    Circle().fill(accent.opacity(0.15)).frame(width: 110, height: 110)
                    Text(verbatim: symbol).font(.system(size: 56))
                }
                .scaleEffect(appeared ? 1 : 0.4)
                .opacity(appeared ? 1 : 0)
                .accessibilityHidden(true)

                Spacer().frame(height: 32)

                Text(event.eyebrow)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(accent)
                    .tracking(2)

                Text(event.headline)
                    .font(.system(size: 40, weight: .bold))
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.top, 8)
                    .padding(.horizontal, 24)

                Spacer().frame(height: 24)

                VStack(spacing: 14) {
                    Text(event.title)
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)
                    Text(event.body)
                        .font(.system(size: 16))
                        .foregroundColor(.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                }
                .padding(.horizontal, 32)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 20)

                Spacer()

                Button {
                    Haptics.impact(.light)
                    dismiss()
                } label: {
                    Text("Keep Going")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 17)
                        .background(Color.white)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 48)
                .opacity(appeared ? 1 : 0)
            }

            // Confetti rains in front of the content (non-interactive).
            ConfettiView(isActive: appeared, tier: event.tier)
        }
        .onAppear {
            Haptics.success()
            withAnimation(Motion.entrance.delay(0.1)) { appeared = true }
        }
        .task {
            // Ask for a review at this high point, if eligible. Delay so the
            // celebration lands first and it feels like a natural pause.
            if event.askForReview {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                ReviewRequest.markRequested()
                requestReview()
            }
        }
    }

    private var symbol: String {
        switch event.kind {
        case .goalReached:          return "🏆"
        case .bmiCategoryImproved:  return "📉"
        case .streak:               return "🔥"
        case .plateauBroken:        return "🚀"
        case .firstLog:             return "✅"
        case .monthAnniversary:     return "📅"
        default:                    return "🎉"
        }
    }
}

// MARK: - Inline toast

/// The `subtle` tier. A routine new low deserves acknowledgement, not a
/// full-screen interruption the user has to dismiss before carrying on.
struct MilestoneToast: View {
    let event: MilestoneEvent

    var body: some View {
        HStack(spacing: Spacing.sm) {
            ZStack {
                Circle().fill(Color.appAccentSoft).frame(width: 34, height: 34)
                Image(systemName: "arrow.down.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.appAccent)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(event.eyebrow)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.appAccent)
                    .tracking(0.8)
                Text(event.headline)
                    .font(.system(size: 15, weight: .semibold))
            }
            Spacer()
        }
        .padding(.horizontal, Spacing.md)
        .padding(.vertical, Spacing.sm)
        .background(
            Capsule()
                .fill(Color.appCard)
                .shadow(color: .black.opacity(0.10), radius: 12, y: 4)
        )
        .padding(.horizontal, Spacing.lg)
    }
}

// MARK: - Confetti

/// A lightweight, dependency-free confetti burst: colored pieces rain down from
/// the top with random drift, spin, and timing. One-shot — starts when `isActive`
/// becomes true. Purely decorative, so it never intercepts touches.
private struct ConfettiPiece: Identifiable {
    let id = UUID()
    let xFraction: CGFloat   // horizontal start, 0...1 of the width
    let color: Color
    let size: CGFloat
    let isRectangle: Bool
    let delay: Double
    let duration: Double
    let spin: Double         // total degrees of rotation
    let drift: CGFloat       // horizontal drift while falling

    static func random(palette: [Color]) -> ConfettiPiece {
        let spinMagnitude = Double.random(in: 180...720)
        return ConfettiPiece(
            xFraction: .random(in: 0...1),
            color: palette.randomElement() ?? .green,
            size: .random(in: 7...12),
            isRectangle: Bool.random(),
            delay: Double.random(in: 0...0.6),
            duration: Double.random(in: 1.6...3.0),
            spin: Bool.random() ? spinMagnitude : -spinMagnitude,
            drift: .random(in: -60...60)
        )
    }
}

struct ConfettiView: View {
    let isActive: Bool
    var tier: CelebrationTier = .standard

    private static let standardPalette: [Color] =
        [.green, .mint, .yellow, .orange, .pink, .blue, .white]
    /// Gold-weighted for the rare, genuinely big moments.
    private static let majorPalette: [Color] =
        [Color(red: 1.0, green: 0.84, blue: 0.4), Color(red: 1.0, green: 0.72, blue: 0.2),
         .white, .yellow, .orange, .mint]

    private var pieces: [ConfettiPiece] {
        let palette = tier == .major ? Self.majorPalette : Self.standardPalette
        return (0..<tier.confettiCount).map { _ in ConfettiPiece.random(palette: palette) }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                ForEach(pieces) { piece in
                    ConfettiPieceView(piece: piece, canvas: geo.size, isActive: isActive)
                }
            }
        }
        .allowsHitTesting(false)
        .ignoresSafeArea()
    }
}

private struct ConfettiPieceView: View {
    let piece: ConfettiPiece
    let canvas: CGSize
    let isActive: Bool
    @State private var falling = false

    var body: some View {
        filledShape
            .frame(width: piece.size, height: pieceHeight)
            .rotationEffect(.degrees(falling ? piece.spin : 0))
            .position(x: xPos, y: yPos)
            .onAppear { if isActive { start() } }
            .onChange(of: isActive) { _, active in if active { start() } }
    }

    private var pieceHeight: CGFloat { piece.isRectangle ? piece.size * 0.5 : piece.size }

    private var xPos: CGFloat {
        let base = canvas.width * piece.xFraction
        return falling ? base + piece.drift : base
    }

    private var yPos: CGFloat {
        falling ? canvas.height + 40 : -40
    }

    @ViewBuilder
    private var filledShape: some View {
        if piece.isRectangle {
            RoundedRectangle(cornerRadius: 2).fill(piece.color)
        } else {
            Circle().fill(piece.color)
        }
    }

    private func start() {
        guard !falling else { return }
        withAnimation(.easeIn(duration: piece.duration).delay(piece.delay)) {
            falling = true
        }
    }
}
