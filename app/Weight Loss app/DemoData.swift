import Foundation

/// Sample data for running the app from Xcode.
///
/// Turned on by the `-DemoData YES` launch argument in the shared scheme
/// (Product → Scheme → Edit Scheme → Run → Arguments), so pressing Run in Xcode
/// opens straight into a populated app instead of an empty one or onboarding.
/// Untick the argument there to get the normal first-run flow back.
///
/// Debug builds only: Release (App Store, TestFlight) compiles `isActive` to
/// `false`, so none of this can reach a real user.
///
/// While active, `SyncManager` neither pulls nor pushes — a sync would replace
/// the sample history with the server's, and a weigh-in logged during a demo
/// must never land in a real account.
enum DemoData {
    #if DEBUG
    /// Read from the launch-argument domain: `-DemoData YES`.
    static var isActive: Bool { UserDefaults.standard.bool(forKey: "DemoData") }
    #else
    static let isActive = false
    #endif

    private static let seededKey = "demoDataSeeded"

    /// Seed once per install, so weigh-ins added while demoing survive the next
    /// launch. Delete the app from the simulator to start the sample over.
    static func seedIfNeeded() {
        guard isActive else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: seededKey) else { return }

        // Dates are counted back from today, so the latest weigh-in is always
        // today and the streak, calendar and "this week" stats look current.
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func key(_ daysAgo: Int) -> String {
            WeightHistory.dateKey(cal.date(byAdding: .day, value: -daysAgo, to: today)!)
        }
        let logs = samples.map { (key: key($0.daysAgo), kg: $0.kg) }

        d.set(logs.map { "\($0.key):\($0.kg)" }.joined(separator: ","), forKey: "weightHistoryCSV")
        d.set(logs.map(\.key).joined(separator: ","), forKey: "weightLogDatesCSV")
        d.set(logs.first!.kg, forKey: "startWeightKg")
        d.set(logs[logs.count - 2].kg, forKey: "previousWeightKg")
        d.set(logs.last!.kg, forKey: "currentWeightKg")
        d.set(52.1632, forKey: "goalWeightKg")   // 115 lb

        // ProfileCache: 5'4", ~26 years old, goal date ~5 months out, and an
        // account that started on the first sample day.
        d.set(162.56, forKey: "profileHeightCm")
        d.set(key(-151), forKey: "profileGoalDate")
        d.set(WeightHistory.dateKey(cal.date(byAdding: .year, value: -26, to: today)!),
              forKey: "profileBirthDate")
        d.set(ISO8601DateFormatter().string(from: cal.date(byAdding: .day, value: -samples[0].daysAgo, to: today)!),
              forKey: "profileStartDate")

        // Milestones already earned along the way, in the order they happened.
        d.set("firstLog,newLow,streak-3,streak-7,streak-14,poundsLost-5,goalPercent-25,month-1,month-2,poundsLost-10,goalPercent-50,poundsLost-15,goalPercent-75",
              forKey: "earnedMilestonesCSV")
        d.set("440,445,452,438,447", forKey: "logTimeMinutesCSV")   // ~7:20–7:30 am

        d.set("lbs", forKey: "weightUnit")
        d.set("ft", forKey: "heightUnit")
        if (d.string(forKey: "userName") ?? "").isEmpty { d.set("Alex", forKey: "userName") }
        if (d.string(forKey: "userEmail") ?? "").isEmpty { d.set("demo@example.com", forKey: "userEmail") }
        d.set("", forKey: "pendingWeightPushesCSV")
        d.set(true, forKey: "hasCompletedOnboarding")
        d.set(true, forKey: "hasSeenWelcome")

        d.set(true, forKey: seededKey)
    }

    /// 135 → 130 lb, back up to 140, then down to 120 over ~2½ months, with a
    /// few missed days. `(days before today, kg)`.
    private static let samples: [(daysAgo: Int, kg: Double)] = [
        (74, 61.235), (73, 60.9629), (72, 61.099), (71, 60.6907), (70, 60.7814), (69, 60.6),
        (68, 60.3732), (67, 60.4639), (66, 60.1011), (65, 60.1918), (64, 59.9196), (63, 59.7835),
        (62, 59.8289), (61, 59.9196), (60, 59.466), (59, 59.4207), (58, 59.466), (57, 59.5114),
        (56, 59.2392), (55, 59.0124), (54, 58.9671), (53, 59.0124), (52, 59.6475), (51, 59.6475),
        (49, 60.0557), (48, 60.3279), (47, 60.6454), (46, 61.1443), (44, 61.3258), (43, 61.7794),
        (42, 62.0515), (40, 62.4597), (39, 62.7773), (38, 62.8226), (37, 63.0494), (36, 63.503),
        (35, 63.3216), (34, 62.9587), (33, 62.6412), (32, 62.5505), (31, 62.2329), (30, 61.9154),
        (29, 61.8701), (28, 61.5979), (27, 61.099), (26, 61.0082), (25, 60.7361), (24, 60.6454),
        (22, 60.1011), (21, 59.6475), (20, 59.6928), (19, 59.0578), (18, 58.9217), (17, 58.831),
        (16, 58.2867), (15, 58.196), (14, 57.7424), (13, 57.7877), (12, 57.5609), (10, 56.9713),
        (9, 56.8806), (8, 56.3816), (7, 56.2909), (6, 55.9734), (5, 55.7466), (4, 55.4291),
        (3, 55.3383), (2, 55.1569), (1, 54.6579), (0, 54.4311),
    ]
}
