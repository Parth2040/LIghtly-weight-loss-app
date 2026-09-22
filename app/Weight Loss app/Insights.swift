//
//  Insights.swift
//  Light: Weight Loss Tracker
//
//  Everything the app can honestly say about a user's progress, computed on
//  device from the weigh-in history plus the cached profile.
//
//  Two principles run through this file.
//
//  **Smooth before you judge.** Body weight swings two to four pounds a day on
//  water and food alone. Plotting raw daily values — which is what the app did,
//  on a zoomed non-zero axis that amplified it — turns ordinary noise into what
//  looks like failure, and that is the single most common reason people abandon
//  a weight app. So the trend line is the primary series and every derived
//  number (rate, projection, plateau, best week) is computed from the *trend*,
//  never from raw readings.
//
//  **Never fabricate.** Every value here is optional and states the minimum data
//  it needs. The old chart invented two points from the start weight whenever it
//  had fewer than two real ones, which taught the user the app makes things up.
//  A locked card that says "three more logs and this unlocks" is worth more than
//  a confident wrong number.
//

import Foundation

// MARK: - Input

struct InsightInput {
    let history: [WeighIn]          // ascending, one per day
    let logDates: Set<String>
    let startKg: Double
    let goalKg: Double
    let goalDate: Date?
    let heightCm: Double?
    let accountStart: Date?
    var now: Date = Date()
}

// MARK: - Engine

struct Insights {

    // Thresholds, named so the reasoning is visible at the call site.
    private static let smoothingAlpha       = 0.25   // EWMA weight on the newest reading
    private static let minLogsForTrend      = 3
    private static let minLogsForRate       = 4
    private static let minDaysForRate       = 14
    private static let rateWindowDays       = 28
    private static let plateauWindowDays    = 14
    private static let plateauMinLogs       = 6
    private static let plateauToleranceKg   = 0.227  // ≈ 0.5 lb of movement
    private static let minRateKgPerWeek     = 0.045  // ≈ 0.1 lb/wk — below this, no projection

    let input: InsightInput

    init(_ input: InsightInput) { self.input = input }

    // MARK: Trend

    /// The smoothed series — an exponentially weighted moving average over the
    /// weigh-ins, oldest first.
    ///
    /// EWMA rather than a boxcar mean because logs are irregular: a 7-day window
    /// is empty for a user who weighs in twice a week, whereas an EWMA always
    /// has a value and simply reacts more slowly. `alpha = 0.25` gives roughly a
    /// one-week half-life, which is the timescale real fat loss shows up on.
    var trend: [WeighIn] {
        guard !input.history.isEmpty else { return [] }
        var out: [WeighIn] = []
        var value = input.history[0].kg
        for point in input.history {
            value = Self.smoothingAlpha * point.kg + (1 - Self.smoothingAlpha) * value
            out.append(WeighIn(date: point.date, kg: value))
        }
        return out
    }

    /// The current trend weight — what the user "really" weighs, with the noise
    /// taken out. `nil` until there's enough history for smoothing to mean
    /// anything.
    var trendNowKg: Double? {
        guard input.history.count >= Self.minLogsForTrend else { return nil }
        return trend.last?.kg
    }

    /// The latest raw reading. Always available once anything is logged.
    var currentKg: Double? { input.history.last?.kg }

    // MARK: Totals

    /// Weight lost since the start, positive for a loss.
    ///
    /// Unlike the old `totalWeightLostValue` this is **signed** and never `nil`
    /// on a gain. Hiding a gain behind a dash doesn't spare anyone's feelings;
    /// it just makes the app feel evasive at the moment honesty matters most.
    var totalChangeKg: Double? {
        guard let current = currentKg, input.startKg > 0 else { return nil }
        return input.startKg - current
    }

    /// Fraction of the way from start weight to goal weight, 0...1.
    var goalProgress: Double? {
        let span = input.startKg - input.goalKg
        guard span > 0, let current = currentKg else { return nil }
        return min(1, max(0, (input.startKg - current) / span))
    }

    var remainingKg: Double? {
        guard let current = currentKg else { return nil }
        return max(0, current - input.goalKg)
    }

    var hasReachedGoal: Bool {
        guard let current = currentKg, input.goalKg > 0 else { return false }
        return current <= input.goalKg
    }

    // MARK: Rate

    /// Loss rate in kg per week, positive when losing.
    ///
    /// Least-squares slope of the trend over the trailing 28 days. A slope, not
    /// a first-minus-last delta, because a single noisy endpoint shouldn't be
    /// able to swing the headline number the whole app hangs off.
    var ratePerWeekKg: Double? {
        let cutoff = Calendar.current.date(byAdding: .day, value: -Self.rateWindowDays, to: input.now)!
        let window = trend.filter { $0.date >= cutoff }

        guard window.count >= Self.minLogsForRate,
              let first = window.first, let last = window.last else { return nil }

        let spanDays = Calendar.current.dateComponents([.day], from: first.date, to: last.date).day ?? 0
        guard spanDays >= Self.minDaysForRate else { return nil }

        // x in days since the window start, y in kg.
        let points: [(x: Double, y: Double)] = window.map {
            (Double(Calendar.current.dateComponents([.day], from: first.date, to: $0.date).day ?? 0), $0.kg)
        }
        let n = Double(points.count)
        let sumX = points.reduce(0) { $0 + $1.x }
        let sumY = points.reduce(0) { $0 + $1.y }
        let sumXY = points.reduce(0) { $0 + $1.x * $1.y }
        let sumXX = points.reduce(0) { $0 + $1.x * $1.x }

        let denominator = n * sumXX - sumX * sumX
        guard abs(denominator) > .ulpOfOne else { return nil }

        let slopePerDay = (n * sumXY - sumX * sumY) / denominator
        return -slopePerDay * 7   // negate so positive means losing
    }

    // MARK: Projection

    /// When the current rate would reach the goal weight.
    ///
    /// `nil` when the goal is already met, when there's no measurable rate, or
    /// when the user is gaining — extrapolating a gain to a loss goal produces a
    /// date in the past, which is worse than saying nothing.
    var projectedGoalDate: Date? {
        guard !hasReachedGoal,
              let trendNow = trendNowKg,
              let rate = ratePerWeekKg, rate > Self.minRateKgPerWeek
        else { return nil }

        let weeks = (trendNow - input.goalKg) / rate
        guard weeks > 0, weeks < 520 else { return nil }   // beyond ten years, decline to guess
        return Calendar.current.date(byAdding: .day, value: Int((weeks * 7).rounded()), to: input.now)
    }

    /// Days ahead of (positive) or behind (negative) the goal date the user
    /// committed to during onboarding.
    ///
    /// This is the strongest line the app can produce, and until now the goal
    /// date was collected at step 9, illustrated with a month-by-month plan at
    /// step 11, and then never mentioned again.
    var daysAheadOfPlan: Int? {
        guard let planned = input.goalDate, let projected = projectedGoalDate else { return nil }
        return Calendar.current.dateComponents([.day], from: projected, to: planned).day
    }

    // MARK: Consistency & streaks

    var currentStreak: Int {
        WeightHistory.currentStreak(logDates: input.logDates, now: input.now)
    }

    var longestStreak: Int {
        WeightHistory.longestStreak(logDates: input.logDates)
    }

    var isTodayLogged: Bool {
        WeightHistory.isTodayLogged(logDates: input.logDates, now: input.now)
    }

    /// Days since the journey began — account creation if we know it, otherwise
    /// the first weigh-in.
    var daysElapsed: Int? {
        let origin = input.accountStart ?? input.history.first?.date
        guard let origin else { return nil }
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: origin),
            to: Calendar.current.startOfDay(for: input.now)
        ).day
        return days.map { max(0, $0) }
    }

    /// Share of the last 30 days that were logged, 0...1.
    ///
    /// The only metric on this list the user fully controls — outcome metrics
    /// depend on biology, this one depends only on showing up — so it's the one
    /// worth praising when the scale isn't moving.
    var consistency: Double? {
        guard let elapsed = daysElapsed, elapsed >= 7 else { return nil }
        let window = min(30, elapsed + 1)
        let cutoff = Calendar.current.date(byAdding: .day, value: -(window - 1), to: input.now)!
        let logged = input.logDates.compactMap(WeightHistory.date(fromKey:))
            .filter { $0 >= Calendar.current.startOfDay(for: cutoff) }
            .count
        return min(1, Double(logged) / Double(window))
    }

    // MARK: Plateau

    struct Plateau {
        let days: Int
        let changeKg: Double
    }

    /// A genuine stall: the trend has moved less than half a pound over at least
    /// two weeks, with enough logs in that window to be sure it isn't just
    /// sparse data.
    ///
    /// Detecting this is a retention feature, not a diagnostic one. A stalled
    /// scale is the single most common quit trigger, and it is usually water
    /// retention or a measurement artefact rather than stopped fat loss. Naming
    /// it and explaining it turns the moment someone would have deleted the app
    /// into a moment they trust it.
    var plateau: Plateau? {
        let series = trend
        guard let last = series.last else { return nil }

        // Walk back from today for as long as the trend stays within tolerance
        // of where it is now, so the reported length is the *actual* stall
        // rather than however long the detection window happens to be. A user
        // stuck for five weeks should be told five weeks — capping it at two
        // understates the thing they're frustrated by.
        var startIndex = series.count - 1
        var index = series.count - 1
        while index >= 0, abs(series[index].kg - last.kg) < Self.plateauToleranceKg {
            startIndex = index
            index -= 1
        }

        let window = Array(series[startIndex...])
        guard window.count >= Self.plateauMinLogs, let first = window.first else { return nil }

        let days = Calendar.current.dateComponents([.day], from: first.date, to: last.date).day ?? 0
        guard days >= Self.plateauWindowDays else { return nil }

        return Plateau(days: days, changeKg: first.kg - last.kg)
    }

    // MARK: Records

    /// The largest drop in trend weight across any rolling seven-day span — a
    /// personal record, which is a target that scales with the user instead of
    /// an arbitrary one.
    var bestWeekLossKg: Double? {
        guard trend.count >= Self.minLogsForTrend else { return nil }
        var best: Double = 0
        for (i, start) in trend.enumerated() {
            let limit = Calendar.current.date(byAdding: .day, value: 7, to: start.date)!
            for end in trend[i...] where end.date <= limit {
                best = max(best, start.kg - end.kg)
            }
        }
        return best > 0 ? best : nil
    }

    /// The lowest weight ever recorded, including the start weight.
    var allTimeLowKg: Double? {
        let candidates = input.history.map(\.kg) + (input.startKg > 0 ? [input.startKg] : [])
        return candidates.min()
    }

    // MARK: BMI

    var bmi: Double? {
        guard let current = currentKg else { return nil }
        return BMI.value(weightKg: current, heightCm: input.heightCm)
    }

    var bmiCategory: BMI.Category? { bmi.map(BMI.category) }

    /// The BMI category at the start weight, so a crossing can be detected.
    var startBmiCategory: BMI.Category? {
        BMI.category(weightKg: input.startKg, heightCm: input.heightCm)
    }
}

// MARK: - Headline

extension Insights {

    /// The one sentence worth putting at the top of Analytics.
    ///
    /// Returned as a typed case rather than a built string so the view owns
    /// localisation — a sentence assembled here with interpolation would produce
    /// useless catalogue keys like `"You're %@ ahead"`.
    ///
    /// Ranked by what actually moves someone: being ahead of the commitment they
    /// made beats a raw projection, a projection beats a rate, and an explained
    /// plateau outranks all of them because that's the moment they're deciding
    /// whether to quit.
    enum Headline {
        case plateau(days: Int)
        case aheadOfPlan(days: Int)
        case behindPlan(days: Int)
        case projection(date: Date, goalKg: Double)
        case rate(perWeekKg: Double)
        case consistency(loggedDays: Int, windowDays: Int)
        case goalReached
        case earlyDays(logsNeeded: Int)
    }

    var headline: Headline {
        if hasReachedGoal { return .goalReached }

        if let plateau { return .plateau(days: plateau.days) }

        if let ahead = daysAheadOfPlan {
            // A day or two either side of plan isn't news; don't manufacture drama.
            if ahead >= 3  { return .aheadOfPlan(days: ahead) }
            if ahead <= -3 { return .behindPlan(days: -ahead) }
        }

        if let date = projectedGoalDate { return .projection(date: date, goalKg: input.goalKg) }

        if let rate = ratePerWeekKg, rate > Self.minRateKgPerWeek { return .rate(perWeekKg: rate) }

        if let consistency, let elapsed = daysElapsed {
            let window = min(30, elapsed + 1)
            return .consistency(loggedDays: Int((consistency * Double(window)).rounded()),
                                windowDays: window)
        }

        return .earlyDays(logsNeeded: max(1, Self.minLogsForTrend - input.history.count))
    }
}

// MARK: - Convenience

extension Insights {

    /// Build straight from the live cache. Views use this; tests and previews
    /// can construct an `InsightInput` directly.
    @MainActor
    static func current(now: Date = Date()) -> Insights {
        let d = UserDefaults.standard
        let historyCSV = d.string(forKey: "weightHistoryCSV") ?? ""
        let logDatesCSV = d.string(forKey: "weightLogDatesCSV") ?? ""
        return Insights(InsightInput(
            history: WeightHistory.parse(historyCSV),
            logDates: WeightHistory.logDates(logDatesCSV),
            startKg: d.double(forKey: "startWeightKg"),
            goalKg: d.double(forKey: "goalWeightKg"),
            goalDate: ProfileCache.goalDate,
            heightCm: ProfileCache.heightCm,
            accountStart: ProfileCache.startDate,
            now: now
        ))
    }
}
