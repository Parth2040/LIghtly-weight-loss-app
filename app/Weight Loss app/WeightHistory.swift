//
//  WeightHistory.swift
//  Light: Weight Loss Tracker
//
//  One decoder for `weightHistoryCSV`.
//
//  The same parse loop was written out four times in `ContentView.swift`
//  (DayProgressView twice, AnalyticsView, CalendarView) plus a fifth ad-hoc
//  version in `WeightCelebration.swift`. They agreed, but only by luck — the
//  de-dupe rule is subtle enough that the next copy would have got it wrong.
//
//  The rule, restated because everything depends on it: the CSV is
//  **append-only**, so the same date legitimately appears more than once when a
//  user re-logs a day. The last entry for a date wins. Walking the list in
//  reverse and keeping the first sighting of each date key is what implements
//  that — do not "simplify" it into a forward walk.
//

import Foundation

/// A single weigh-in: a local calendar day and the weight stored for it, in kg.
struct WeighIn: Equatable {
    let date: Date
    let kg: Double
}

enum WeightHistory {

    /// The canonical `yyyy-MM-dd` key. Local timezone, matching how entries are
    /// written and how the server's UTC timestamps get converted on the way in.
    static func dateKey(_ date: Date) -> String {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    static func date(fromKey key: String) -> Date? {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        return df.date(from: key)
    }

    /// Decode `"yyyy-MM-dd:<kg>,..."` into one entry per day, oldest first.
    ///
    /// Malformed entries are skipped rather than throwing — this parses a cache
    /// that can be rebuilt from the server, so a single bad row should never
    /// take a screen down.
    static func parse(_ csv: String) -> [WeighIn] {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"

        var seen = Set<String>()
        var result: [WeighIn] = []

        // Reversed, so the *last* entry for a date is the one we keep.
        for entry in csv.split(separator: ",").reversed() {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let date = df.date(from: String(parts[0])),
                  let kg = Double(parts[1]),
                  seen.insert(String(parts[0])).inserted
            else { continue }
            result.append(WeighIn(date: date, kg: kg))
        }

        return result.sorted { $0.date < $1.date }
    }

    /// The set of `yyyy-MM-dd` keys in `weightLogDatesCSV`.
    static func logDates(_ csv: String) -> Set<String> {
        Set(csv.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    // MARK: - Streaks

    /// The current logging streak, counted **through yesterday**.
    ///
    /// The old implementation started at today and stopped the moment a day
    /// wasn't logged — so a twelve-day streak displayed as `0` every morning
    /// until the user weighed in. That punishes opening the app, which is the
    /// exact behaviour we want to reward.
    ///
    /// Here today is a bonus, not a requirement: if today is logged it counts,
    /// and if it isn't the streak still reads through yesterday and the UI shows
    /// it as claimable rather than lost.
    static func currentStreak(logDates: Set<String>, now: Date = Date()) -> Int {
        let cal = Calendar.current
        var day = cal.startOfDay(for: now)

        // Today is optional — step back to yesterday if it isn't logged yet.
        if !logDates.contains(dateKey(day)) {
            guard let yesterday = cal.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }

        var count = 0
        while logDates.contains(dateKey(day)) {
            count += 1
            guard let previous = cal.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// Whether today's weigh-in is still outstanding — drives the "claim today"
    /// state on the streak pill and the week strip.
    static func isTodayLogged(logDates: Set<String>, now: Date = Date()) -> Bool {
        logDates.contains(dateKey(now))
    }

    /// The longest streak ever achieved. A floor the user defends, and the one
    /// number that never goes down.
    static func longestStreak(logDates: Set<String>) -> Int {
        let days = logDates.compactMap(date(fromKey:)).map {
            Calendar.current.startOfDay(for: $0)
        }.sorted()
        guard !days.isEmpty else { return 0 }

        let cal = Calendar.current
        var longest = 1
        var run = 1
        for i in 1..<days.count {
            let gap = cal.dateComponents([.day], from: days[i - 1], to: days[i]).day ?? 0
            if gap == 1 {
                run += 1
                longest = max(longest, run)
            } else if gap > 1 {
                run = 1
            }
            // gap == 0 can't happen (Set of day keys) but would be a no-op.
        }
        return longest
    }
}
