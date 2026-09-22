//
//  WeightLogger.swift
//  Light: Weight Loss Tracker
//
//  The one place a weigh-in is recorded.
//
//  This logic existed twice — verbatim — in `HomeView` and in `SettingsView`'s
//  inline weight editor. Two copies of an ordering-sensitive sequence is a bug
//  waiting to happen: the milestone check *must* run against the cache as it
//  stood before the new value lands, and the second copy had already drifted
//  into evaluating a different set of state.
//
//  Order matters here, so it's spelled out:
//    1. evaluate milestones against the pre-write cache
//    2. write the photo (so the upload can attach it)
//    3. mutate the cache
//    4. queue the upload
//

import SwiftUI

@MainActor
enum WeightLogger {

    /// Record a weigh-in for a given day and return everything it earned.
    ///
    /// The returned events are ranked, highest priority first — the caller
    /// presents the first one and can queue the rest.
    @discardableResult
    static func log(kg: Double, photo: UIImage? = nil, date: Date = Date()) -> [MilestoneEvent] {
        let d = UserDefaults.standard
        let key = WeightHistory.dateKey(date)

        // 1. Milestones, before anything is written.
        let events = Milestones.evaluate(newKg: kg, now: date)

        // 2. Photo first, so `flushPending` can attach it to the upload.
        if let photo {
            ProgressPhotos.save(photo, forDateKey: key)
        }

        // 3. Cache. `previousWeightKg` keeps the value being replaced so Home can
        //    show a day-over-day delta.
        d.set(d.double(forKey: "currentWeightKg"), forKey: "previousWeightKg")
        d.set(kg, forKey: "currentWeightKg")

        var dates = WeightHistory.logDates(d.string(forKey: "weightLogDatesCSV") ?? "")
        dates.insert(key)
        d.set(dates.sorted().joined(separator: ","), forKey: "weightLogDatesCSV")

        // Append-only: readers de-dupe by keeping the last entry per date, which
        // is what makes re-logging a day work without a rewrite.
        let existing = d.string(forKey: "weightHistoryCSV") ?? ""
        let entry = "\(key):\(kg)"
        d.set(existing.isEmpty ? entry : "\(existing),\(entry)", forKey: "weightHistoryCSV")

        // Record the clock time of this log. Not used for scheduling anything —
        // it's what lets the app describe a weigh-in habit ("you usually weigh in
        // around 7am") without changing the history CSV's format.
        recordLogTime(date)

        // 4. Upload. Queued even when unauthenticated — the account may not exist
        //    yet if onboarding finished offline.
        SyncManager.shared.pushWeight(kg: kg)

        Haptics.success()
        return events
    }

    // MARK: - Weigh-in time

    private static let logTimesKey = "logTimeMinutesCSV"

    /// Keep the last 30 weigh-in times, as minutes past midnight.
    private static func recordLogTime(_ date: Date) {
        let comps = Calendar.current.dateComponents([.hour, .minute], from: date)
        let minutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let d = UserDefaults.standard
        var values = (d.string(forKey: logTimesKey) ?? "")
            .split(separator: ",").compactMap { Int($0) }
        values.append(minutes)
        if values.count > 30 { values.removeFirst(values.count - 30) }
        d.set(values.map(String.init).joined(separator: ","), forKey: logTimesKey)
    }

    /// The user's typical weigh-in time, as minutes past midnight — the median of
    /// recent logs, or `nil` until there are enough to be meaningful.
    static var typicalLogMinutes: Int? {
        let values = (UserDefaults.standard.string(forKey: logTimesKey) ?? "")
            .split(separator: ",").compactMap { Int($0) }.sorted()
        guard values.count >= 3 else { return nil }
        return values[values.count / 2]
    }
}
