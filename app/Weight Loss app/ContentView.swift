import SwiftUI
import Charts
import PhotosUI
import PostHog
import RevenueCat
import RevenueCatUI

// MARK: - Root Tab Shell

struct ContentView: View {
    @State private var selectedTab = 0
    private let net = NetworkMonitor.shared

    init() {
        UITabBar.appearance().unselectedItemTintColor = UIColor.systemGray3
    }

    var body: some View {
        VStack(spacing: 0) {
            if !net.isConnected {
                OfflineBanner()
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            TabView(selection: $selectedTab) {
                HomeView()
                    .tabItem {
                        Label("Home", systemImage: selectedTab == 0 ? "house.fill" : "house")
                    }
                    .tag(0)
                AnalyticsView()
                    .tabItem {
                        Label("Analytics", systemImage: selectedTab == 1 ? "chart.bar.fill" : "chart.bar")
                    }
                    .tag(1)
                CalendarView()
                    .tabItem {
                        Label("Calendar", systemImage: selectedTab == 2 ? "calendar" : "calendar")
                    }
                    .tag(2)
                CoachView()
                    .tabItem {
                        Label("Coach", systemImage: selectedTab == 3 ? "sparkles" : "sparkles")
                    }
                    .tag(3)
                SettingsView()
                    .tabItem {
                        Label("Settings", systemImage: selectedTab == 4 ? "gearshape.fill" : "gearshape")
                    }
                    .tag(4)
            }
            .tint(.appInk)
        }
        .animation(.easeInOut(duration: 0.25), value: net.isConnected)
    }
}

// MARK: - Home View

struct HomeView: View {
    @AppStorage("userName")         private var userName         = ""
    @AppStorage("startWeightKg")    private var startWeightKg:   Double = 0
    @AppStorage("currentWeightKg")  private var currentWeightKg: Double = 0
    @AppStorage("previousWeightKg") private var previousWeightKg: Double = 0
    @AppStorage("goalWeightKg")     private var goalWeightKg:    Double = 0
    @AppStorage("weightLogDatesCSV")  private var weightLogDatesCSV  = ""
    @AppStorage("weightHistoryCSV")   private var weightHistoryCSV   = ""
    @AppStorage("hasSeenWelcome")    private var hasSeenWelcome    = false
    @State private var showWelcome      = false
    @State private var showUpdateWeight = false
    @State private var showDayProgress  = false
    @State private var selectedWeekDay: Date? = nil
    @State private var showPaywall      = false
    @State private var celebration: MilestoneEvent? = nil
    @State private var toast: MilestoneEvent? = nil
    /// The weigh-in under the finger while scrubbing the hero sparkline.
    @State private var scrubbedPoint: WeighIn? = nil

    private let sub = SubscriptionManager.shared

    private let cal = Calendar.current

    // MARK: Derived values

    private var insights: Insights { Insights.current() }

    private var progressFraction: Double { insights.goalProgress ?? 0 }

    private var loggedDates: Set<String> { WeightHistory.logDates(weightLogDatesCSV) }

    private func dateKey(_ d: Date) -> String { WeightHistory.dateKey(d) }

    /// Counted through yesterday — see `WeightHistory.currentStreak`. The old
    /// version required today, so an unbroken streak read `0` every morning.
    private var streakCount: Int { insights.currentStreak }

    private var isTodayLogged: Bool { insights.isTodayLogged }

    private var weekDays: [(date: Date, letter: String)] {
        let today   = cal.startOfDay(for: Date())
        let weekday = cal.component(.weekday, from: today)
        let offset  = weekday == 1 ? -6 : -(weekday - 2)
        let monday  = cal.date(byAdding: .day, value: offset, to: today)!
        return (0..<7).map { i in
            let date = cal.date(byAdding: .day, value: i, to: monday)!
            return (date, LocalizedCalendar.weekdaySymbol(for: date, calendar: cal))
        }
    }

    /// Day-over-day change in kg, positive for a loss.
    private var todayChangeKg: Double? {
        guard previousWeightKg > 0, isTodayLogged else { return nil }
        return previousWeightKg - currentWeightKg
    }

    private var totalChangeKg: Double { startWeightKg - currentWeightKg }

    /// Show the transformation card once there's an actual before and after to
    /// compare — either two photos, or a real change in weight. On day one it
    /// would just be the same number twice.
    private var showTransformation: Bool {
        ProgressPhotos.pair != nil || abs(totalChangeKg) > 0.05
    }

    private func showToast(_ event: MilestoneEvent) {
        withAnimation(Motion.spring) { toast = event }
        Task {
            try? await Task.sleep(nanoseconds: 3_200_000_000)
            withAnimation(Motion.spring) { toast = nil }
        }
    }

    // MARK: Body

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: Spacing.lg) {
                    topBar
                        .padding(.horizontal, Spacing.lg)

                    heroCard
                        .padding(.horizontal, Spacing.md)
                        .onTapGesture { showDayProgress = true }

                    if showTransformation {
                        TransformationCard(
                            startKg: startWeightKg,
                            currentKg: currentWeightKg,
                            days: insights.daysElapsed ?? 0,
                            showDelta: false,          // the hero above owns it
                            onAddPhoto: { showUpdateWeight = true }
                        )
                        .padding(.horizontal, Spacing.md)
                    }

                    weekStrip
                        .padding(.horizontal, Spacing.md)

                    statsCard
                        .padding(.horizontal, Spacing.md)

                    if showFirstPhotoNudge {
                        firstPhotoCard
                            .padding(.horizontal, Spacing.md)
                    }
                }
                .padding(.top, Spacing.sm)
                // Room for the pinned button *and* the tab bar, so the last card
                // can scroll clear of both rather than ending underneath them.
                .padding(.bottom, 132)
            }

            logButton
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .overlay(alignment: .top) {
            if let toast {
                MilestoneToast(event: toast)
                    .padding(.top, Spacing.xs)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onAppear {
            if !hasSeenWelcome {
                showWelcome = true
                hasSeenWelcome = true
            }
            Task {
                await sub.refresh()
                if !sub.isPro {
                    showPaywall = true
                }
            }
            // Flush any offline weigh-ins, then pull the latest history into the cache.
            Task { await SyncManager.shared.syncPending() }
        }
        .fullScreenCover(isPresented: $showPaywall) {
            PaywallView()
                .onPurchaseCompleted { customerInfo in
                    sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                    if sub.isPro { showPaywall = false }
                }
                .onRestoreCompleted { customerInfo in
                    sub.isPro = customerInfo.entitlements["Weight Loss App Pro"]?.isActive == true
                    if sub.isPro { showPaywall = false }
                }
                .interactiveDismissDisabled()
        }
        .fullScreenCover(isPresented: $showWelcome) {
            WelcomeView(name: userName)
        }
        .sheet(isPresented: $showUpdateWeight) {
            UpdateWeightSheet(currentWeightKg: currentWeightKg) { newKg, photo in
                let events = WeightLogger.log(kg: newKg, photo: photo)
                showUpdateWeight = false
                // Present the highest-priority milestone once the sheet has
                // dismissed. Subtle-tier events stay inline as a toast rather
                // than taking over the screen.
                if let top = events.first(where: { $0.tier.isFullScreen }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { celebration = top }
                } else if let subtle = events.first {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { showToast(subtle) }
                }
            }
        }
        .fullScreenCover(item: $celebration) { MilestoneCelebrationView(event: $0) }
        .sheet(isPresented: $showDayProgress) {
            DayProgressView(date: Date())
        }
        .sheet(isPresented: Binding(
            get: { selectedWeekDay != nil },
            set: { if !$0 { selectedWeekDay = nil } }
        )) {
            DayProgressView(date: selectedWeekDay!)
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Text(Greeting.line(name: userName))
                .font(.system(size: 20, weight: .bold))

            Spacer()

            streakPill
        }
    }

    /// The streak, with today treated as claimable rather than missing.
    ///
    /// A dimmed pill and an outline flame say "still yours, come and get it";
    /// the old behaviour — resetting the count to zero until the user weighed in
    /// — punished them for opening the app before breakfast.
    private var streakPill: some View {
        HStack(spacing: 4) {
            Image(systemName: isTodayLogged ? "flame.fill" : "flame")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.orange)
            Text(verbatim: "\(streakCount)")
                .font(.system(size: 14, weight: .semibold))
                .contentTransition(.numericText())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(isTodayLogged ? Color.orange.opacity(0.12) : Color.clear)
        )
        .overlay(
            Capsule().strokeBorder(
                Color.orange.opacity(isTodayLogged ? 1 : 0.4),
                lineWidth: 1.5
            )
        )
        .animation(Motion.spring, value: isTodayLogged)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Logging streak")
        .accessibilityValue(
            isTodayLogged
            ? LFormat("%lld days", streakCount)
            : LFormat("%lld days, today not logged yet", streakCount)
        )
    }

    // MARK: Week strip

    private var weekStrip: some View {
        HStack(spacing: 0) {
            ForEach(weekDays.indices, id: \.self) { i in
                let (date, letter) = weekDays[i]
                let isToday  = cal.isDateInToday(date)
                let isPast   = cal.startOfDay(for: date) < cal.startOfDay(for: Date())
                let logged   = loggedDates.contains(dateKey(date))
                let dayNum   = cal.component(.day, from: date)

                ZStack {
                    if isToday {
                        RoundedRectangle(cornerRadius: 20)
                            .fill(Color.appInk)
                            .frame(width: 36, height: 66)
                    }

                    VStack(spacing: 6) {
                        Text(letter)
                            .font(.system(size: 12, weight: .medium))
                            // Today's letter sits on the ink-filled pill, so it
                            // has to be the inverse — plain .white vanished on
                            // the white pill in dark mode.
                            .foregroundColor(isToday ? .appOnInk : .secondary)

                        if isPast || isToday {
                            // A missed day is drawn as an empty ring, not a grey
                            // ✗. Marking every unlogged day with a cross turns
                            // the week into a row of small failures, and being
                            // told off by an app is a reason to stop opening it.
                            // Absence reads as absence; only the wins are marked.
                            ZStack {
                                if logged {
                                    Circle()
                                        .fill(Color.appAccent)
                                        .frame(width: 28, height: 28)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundColor(.white)
                                } else if isToday {
                                    // Today is still winnable — an accent outline
                                    // rather than a dead grey circle.
                                    Circle()
                                        .strokeBorder(Color.appAccent.opacity(0.55),
                                                      style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                                        .frame(width: 28, height: 28)
                                } else {
                                    Circle()
                                        .strokeBorder(Color(.systemGray4), lineWidth: 1.5)
                                        .frame(width: 28, height: 28)
                                }
                            }
                        } else {
                            Text(verbatim: "\(dayNum)")
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                                .frame(width: 28, height: 28)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isPast || isToday {
                        selectedWeekDay = date
                    }
                }
            }
        }
    }

    // MARK: Weight goal card

    /// The hero.
    ///
    /// This used to be a 190pt ring with the percentage of the goal at 44pt in
    /// the middle — which meant the largest thing on the screen read `0%` on day
    /// one and crept up about a point a week. Percent-of-goal has a huge
    /// denominator early, exactly when motivation is most fragile, and it frames
    /// everything as how far there is left to go.
    ///
    /// So the headline is now distance *travelled* — "down 12.4 lbs" — which
    /// only ever grows, and the ring survives at 64pt as supporting context.
    private var heroCard: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            if totalChangeKg > 0.05 {
                lossHero
            } else {
                startingPointHero
            }

            if insights.trend.count >= 3 {
                TrendSparkline(trend: insights.trend,
                               raw: insights.input.history,
                               selected: $scrubbedPoint)
                    .frame(height: 48)
            }
        }
        .cardStyle()
    }

    private var lossHero: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("You're down")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(WeightFormat.number(totalChangeKg))
                        .font(.system(size: 52, weight: .bold))
                        .foregroundColor(.appAccent)
                        .contentTransition(.numericText())
                    Text(WeightFormat.unitLabel)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.secondary)
                }

                // Fixed height: the scrub readout swaps in here, and a row that
                // grew or vanished under the finger would make the whole card
                // jump while you're dragging.
                Group {
                    if let point = scrubbedPoint {
                        HStack(spacing: 5) {
                            Text(WeightFormat.string(point.kg))
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.primary)
                            Text(verbatim: "·").foregroundColor(.secondary)
                            Text(LocalizedCalendar.shortMonthDay(point.date))
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                    } else if let days = insights.daysElapsed, days > 0 {
                        Text(LFormat("in %lld days", days))
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                    }
                }
                .frame(height: 17, alignment: .leading)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(WeightFormat.deltaString(totalChangeKg))

            Spacer()

            goalRing
        }
    }

    /// Day one, or a day when the scale is level with where it started. There is
    /// no loss to celebrate yet, so this points forward instead of showing a
    /// zero.
    private var startingPointHero: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Your starting point")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(.secondary)
                Text(WeightFormat.string(currentWeightKg))
                    .font(.system(size: 40, weight: .bold))
                Text(goalWeightKg > 0
                     ? LFormat("Goal: %@", WeightFormat.string(goalWeightKg))
                     : L("Log daily to see your trend"))
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            Spacer()
            if progressFraction > 0 { goalRing }
        }
    }

    private var goalRing: some View {
        ZStack {
            Circle()
                .stroke(Color(.systemGray5), lineWidth: 7)
            Circle()
                .trim(from: 0, to: progressFraction)
                .stroke(Color.appAccent, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Motion.gentle, value: progressFraction)
            Text(percentString(progressFraction))
                .font(.system(size: 15, weight: .bold))
        }
        .frame(width: 64, height: 64)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress toward goal")
        .accessibilityValue(percentString(progressFraction))
    }

    // MARK: Stats card

    private var statsCard: some View {
        VStack(spacing: Spacing.sm) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "scalemass")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Text("Current weight")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    Text(WeightFormat.string(currentWeightKg))
                        .font(.system(size: 20, weight: .bold))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Rectangle()
                    .fill(Color(.systemGray4))
                    .frame(width: 1, height: 44)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "chart.line.uptrend.xyaxis")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                        Text("Today")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    if let change = todayChangeKg {
                        HStack(spacing: 6) {
                            ZStack {
                                Circle()
                                    .fill(change >= 0 ? Color.appAccent : Color.appNeutral)
                                    .frame(width: 22, height: 22)
                                Image(systemName: change >= 0 ? "arrow.down" : "arrow.up")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundColor(.white)
                            }
                            Text(WeightFormat.deltaString(change))
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundColor(change >= 0 ? .appAccent : .appNeutral)
                                // "1.6 lbs lost" is one short line in English and
                                // "1,6 lbs abgenommen" is not. Wrap rather than
                                // clip mid-word.
                                .lineLimit(2)
                                .minimumScaleFactor(0.8)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(verbatim: "—")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, Spacing.lg)
            }

            // A day-to-day gain is almost always water, not fat. Saying so —
            // and pointing at the trend, which is the number that actually
            // matters — is the difference between a user who shrugs and one who
            // decides the whole thing isn't working and stops logging.
            if let change = todayChangeKg, change < 0, let trendNow = insights.trendNowKg,
               startWeightKg - trendNow > 0.05 {
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Text(LFormat("Day-to-day swings are normal — your trend is still down %@.",
                                 WeightFormat.string(startWeightKg - trendNow)))
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Spacing.lg)
        .padding(.vertical, Spacing.md)
        .cardStyle(padding: nil)
    }

    // MARK: First-week nudge

    /// Day one is otherwise a nearly empty screen — one number and a button.
    ///
    /// Rather than pad it with filler, this points at the single highest-value
    /// thing a new user can do: take the first photo. The before/after
    /// comparison is the most motivating thing the app has, and it only works if
    /// someone took a picture back at the start — which they'll only do if asked
    /// now, not in six weeks when it's too late to matter.
    private var firstPhotoCard: some View {
        HStack(spacing: Spacing.sm) {
            ZStack {
                Circle().fill(Color.appAccentSoft).frame(width: 40, height: 40)
                Image(systemName: "camera.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.appAccent)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Take your first photo")
                    .font(.system(size: 15, weight: .semibold))
                Text("You can't take a 'before' later. One now is what makes the comparison work.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .cardStyle()
        .onTapGesture {
            Haptics.impact(.light)
            showUpdateWeight = true
        }
    }

    /// Only while the photo timeline is genuinely empty and the account is new —
    /// it stops appearing the moment there's a photo or a couple of weeks of
    /// history, so it never becomes wallpaper.
    private var showFirstPhotoNudge: Bool {
        ProgressPhotos.count == 0 && (insights.daysElapsed ?? 0) < 14
    }

    // MARK: Log button

    /// Pinned to the bottom rather than sitting at the end of the scroll.
    ///
    /// Logging a weight is the one action the entire app depends on, and it used
    /// to require scrolling past a 190pt ring to reach. Now it's always a thumb
    /// away, and it acknowledges when today is already done instead of asking
    /// again as though nothing happened.
    private var logButton: some View {
        Button {
            Haptics.impact(.medium)
            showUpdateWeight = true
        } label: {
            HStack(spacing: 7) {
                if isTodayLogged {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                }
                Text(isTodayLogged ? "Update today's weight" : "Log today's weight")
                    .font(.system(size: 17, weight: .semibold))
            }
            .foregroundColor(.appOnInk)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .fill(Color.appInk)
                    .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            )
        }
        .padding(.horizontal, Spacing.md)
        .padding(.bottom, Spacing.xs)
        .background(
            // Fade the scrolling content out behind the button instead of
            // letting cards collide with it. Three stops over a taller run: a
            // two-stop fade this short reads as a hard edge cutting text off
            // mid-word, which is worst in languages with longer labels.
            LinearGradient(
                stops: [
                    .init(color: Color(.systemGroupedBackground).opacity(0),    location: 0),
                    .init(color: Color(.systemGroupedBackground).opacity(0.85), location: 0.45),
                    .init(color: Color(.systemGroupedBackground),               location: 0.75)
                ],
                startPoint: .top, endPoint: .bottom
            )
            .padding(.top, -72)
            .allowsHitTesting(false)
        )
    }
}

// MARK: - Trend sparkline

/// A minimal line of the smoothed trend — enough to read the shape of the last
/// few weeks at a glance without going to Analytics, and scrubbable so a single
/// day's number is one touch away instead of a tab away.
///
/// The **line** is the trend, so it can't show a jagged shape that makes ordinary
/// water fluctuation look like backsliding. The **dot** under your finger is the
/// raw weigh-in you actually logged that day — which is the number people want
/// when they poke at a chart. Both share one y-scale, so a dot sitting off the
/// line is itself the useful signal: that's the day's noise against the trend.
///
/// x is mapped by *date*, not by index, so a week you didn't log reads as a gap
/// rather than being silently compressed.
struct TrendSparkline: View {
    let trend: [WeighIn]
    let raw: [WeighIn]
    @Binding var selected: WeighIn?

    /// Shared scale for both series, so a raw dot and the trend line are
    /// directly comparable.
    private struct Scale {
        let lo, hi: Double
        let start, end: Date
        let size: CGSize

        var span: Double { max(hi - lo, 0.001) }
        var seconds: TimeInterval { max(end.timeIntervalSince(start), 1) }

        func x(_ date: Date) -> CGFloat {
            size.width * CGFloat(date.timeIntervalSince(start) / seconds)
        }

        /// Inset by the stroke width so the extremes aren't clipped.
        func y(_ kg: Double) -> CGFloat {
            3 + (size.height - 6) * (1 - CGFloat((kg - lo) / span))
        }

        func date(atX x: CGFloat) -> Date {
            start.addingTimeInterval(seconds * Double(max(0, min(1, x / size.width))))
        }
    }

    /// Snap to the logged weigh-in nearest the finger, ticking only when the
    /// selection actually changes.
    private func scrub(toX x: CGFloat, scale s: Scale) {
        let target = s.date(atX: x)
        let nearest = raw.min {
            abs($0.date.timeIntervalSince(target)) < abs($1.date.timeIntervalSince(target))
        }
        guard nearest?.date != selected?.date else { return }
        selected = nearest
        Haptics.tick()
    }

    private func scale(for size: CGSize) -> Scale? {
        let values = trend.map(\.kg) + raw.map(\.kg)
        let dates = trend.map(\.date) + raw.map(\.date)
        guard let lo = values.min(), let hi = values.max(),
              let start = dates.min(), let end = dates.max() else { return nil }
        return Scale(lo: lo, hi: hi, start: start, end: end, size: size)
    }

    var body: some View {
        GeometryReader { geo in
            if let s = scale(for: geo.size) {
                ZStack(alignment: .topLeading) {
                    if let selected {
                        Rectangle()
                            .fill(Color.secondary.opacity(0.25))
                            .frame(width: 1)
                            .position(x: s.x(selected.date), y: geo.size.height / 2)
                    }

                    Path { p in
                        for (i, point) in trend.enumerated() {
                            let pt = CGPoint(x: s.x(point.date), y: s.y(point.kg))
                            i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                    }
                    .strokedPath(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(Color.appAccent)

                    if let selected {
                        Circle()
                            .fill(Color.appAccent)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(Color.appCard, lineWidth: 2))
                            .position(x: s.x(selected.date), y: s.y(selected.kg))
                    }
                }
                .contentShape(Rectangle())
                // Press-then-drag, not a bare drag.
                //
                // This sits inside Home's ScrollView, and a `DragGesture` with
                // `minimumDistance: 0` wins immediately — which would make this
                // 48pt band a dead zone where the page refuses to scroll. Holding
                // briefly first hands quick swipes back to the scroll view while
                // still making the values one deliberate touch away. Same pattern
                // Apple Health uses for its charts.
                .gesture(
                    LongPressGesture(minimumDuration: 0.12)
                        .sequenced(before: DragGesture(minimumDistance: 0))
                        .onChanged { value in
                            guard case .second(true, let drag?) = value else { return }
                            scrub(toX: drag.location.x, scale: s)
                        }
                        .onEnded { _ in selected = nil }
                )
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Update Weight Sheet

struct UpdateWeightSheet: View {
    @State private var tempWeightKg: Double
    @State private var unitIndex: Int                // 0 = lb, 1 = kg
    @State private var selectedPhoto: PhotosPickerItem? = nil
    @State private var progressImage: UIImage?       = nil
    @State private var showCamera = false
    /// The user's previous photo, shown as a small reference so the next one is
    /// framed the same way. Comparison shots are only convincing if the pose and
    /// distance roughly match, and nothing in the app used to help with that.
    @State private var referencePhoto: UIImage? = nil

    let onSave: (Double, UIImage?) -> Void
    @Environment(\.dismiss) private var dismiss

    init(currentWeightKg: Double, onSave: @escaping (Double, UIImage?) -> Void) {
        _tempWeightKg = State(initialValue: currentWeightKg)
        // Start on whichever unit the user chose during onboarding, instead of
        // always defaulting to pounds and making a kg user switch every time.
        _unitIndex = State(initialValue: WeightFormat.isImperial ? 0 : 1)
        self.onSave = onSave
    }

    private var isImperial: Bool { unitIndex == 0 }
    private var displayWeight: Double { isImperial ? tempWeightKg * WeightFormat.kgToLbs : tempWeightKg }

    var body: some View {
        VStack(spacing: 0) {
            // ── Header bar ──────────────────────────────────────────────
            ZStack {
                Text("Log your progress")
                    .font(.system(size: 16, weight: .semibold))
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16))
                        .foregroundColor(.primary)
                        .padding(.trailing, 20)
                }
            }
            .frame(height: 52)
            .overlay(alignment: .bottom) { Divider() }

            // ── Content ─────────────────────────────────────────────────
            ScrollView(showsIndicators: false) {
                VStack(spacing: 32) {
                    photoUploadArea
                        .padding(.horizontal, 20)
                    weightSection
                        .padding(.horizontal, 20)
                }
                .padding(.top, 28)
                .padding(.bottom, 24)
            }

            // ── Save button ──────────────────────────────────────────────
            Button {
                Haptics.impact(.medium)
                onSave(tempWeightKg, progressImage)
            } label: {
                Text("Save")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 36)
            .padding(.top, 12)
        }
        .presentationDetents([.large])
        .onAppear(perform: loadReferencePhoto)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in progressImage = image }
                .ignoresSafeArea()
        }
    }

    // MARK: Photo

    private var photoUploadArea: some View {
        VStack(spacing: 12) {
            ZStack {
                if let image = progressImage {
                    // `scaledToFit`, not `scaledToFill`, and no fixed height.
                    //
                    // The well used to be a flat 185pt with the photo filling
                    // it, so a portrait phone shot — which is what a progress
                    // photo almost always is — showed a band across the middle
                    // with the head cut off. You cannot check the framing of a
                    // photo you can only see a third of. The photo now sets its
                    // own height up to a cap that keeps the weight ruler on
                    // screen; past that it letterboxes inside the grey well
                    // rather than cropping, because seeing all of it is the
                    // entire job of this preview.
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(maxHeight: 380)
                        .background(
                            RoundedRectangle(cornerRadius: 16).fill(Color(.systemGray6))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(alignment: .topTrailing) {
                            Button {
                                progressImage = nil
                                selectedPhoto = nil
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .padding(7)
                                    .background(Circle().fill(.black.opacity(0.5)))
                            }
                            .padding(10)
                            .accessibilityLabel("Remove photo")
                        }
                } else {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color(.systemGray6))
                        .frame(height: 185)

                    VStack(spacing: 14) {
                        Text("Add a progress photo")
                            .font(.system(size: 15, weight: .medium))
                        Text("Photos are the clearest proof that something changed.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        HStack(spacing: 10) {
                            if CameraPicker.isAvailable {
                                Button { showCamera = true } label: {
                                    photoSourceLabel("camera.fill", "Camera")
                                }
                            }
                            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                                photoSourceLabel("photo.on.rectangle", "Library")
                            }
                        }
                    }
                }
            }

            // Reference thumbnail: match the last shot's framing.
            if progressImage == nil, let referencePhoto {
                HStack(spacing: 10) {
                    Image(uiImage: referencePhoto)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 34, height: 44)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    Text("Match your last photo's angle and distance for the clearest comparison.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                    Spacer()
                }
            }
        }
        .onChange(of: selectedPhoto) { _, newItem in
            Task {
                if let data = try? await newItem?.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    await MainActor.run { progressImage = image }
                }
            }
        }
    }

    private func photoSourceLabel(_ symbol: String, _ title: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold))
            Text(L(title)).font(.system(size: 14, weight: .semibold))
        }
        .foregroundColor(.appOnInk)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color.appInk))
    }

    private func loadReferencePhoto() {
        guard let latest = ProgressPhotos.allDateKeys().last,
              latest != WeightHistory.dateKey(Date()) else { return }
        referencePhoto = ProgressPhotos.thumbnail(dateKey: latest, maxPixel: 120)
    }

    // MARK: Weight section

    private var weightSection: some View {
        VStack(spacing: 16) {
            Text("Update today's weight")
                .font(.system(size: 16, weight: .medium))

            UnitToggle(options: ["lb", "kg"], selectedIndex: $unitIndex)

            // Large weight value
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(decimalString(displayWeight))
                    .font(.system(size: 64, weight: .bold))
                    .contentTransition(.numericText())
                    .animation(.easeInOut(duration: 0.08), value: displayWeight)
                Text(L(isImperial ? "lb" : "kg"))
                    .font(.system(size: 18))
                    .foregroundColor(.secondary)
            }

            // Full-bleed horizontal ruler
            WeightRulerView(
                weightValue: Binding(
                    get: { displayWeight },
                    set: { v in tempWeightKg = isImperial ? v / WeightFormat.kgToLbs : v }
                )
            )
            .padding(.horizontal, -20)
        }
    }
}

// MARK: - Camera

/// A thin `UIImagePickerController` wrapper.
///
/// The log sheet was library-only, which quietly meant "go take a photo in
/// another app first, then come back" — so almost nobody built a photo history,
/// and the before/after comparison had nothing to show. Capturing in place is
/// the difference between a feature that exists and one that gets used.
struct CameraPicker: UIViewControllerRepresentable {
    let onCapture: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var isAvailable: Bool {
        UIImagePickerController.isSourceTypeAvailable(.camera)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraDevice = .front      // progress shots are self-portraits
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        private let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onCapture(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - Day Progress View

struct DayProgressView: View {
    let date: Date
    @AppStorage("weightHistoryCSV") private var weightHistoryCSV = ""
    @Environment(\.dismiss) private var dismiss

    private var dateTitle: String {
        LocalizedCalendar.longDate(date)
    }

    private var dateKey: String {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        return df.string(from: date)
    }

    private var weightKgForDate: Double? {
        for entry in weightHistoryCSV.split(separator: ",").reversed() {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, String(parts[0]) == dateKey,
                  let weight = Double(parts[1]) else { continue }
            return weight
        }
        return nil
    }

    private var prevWeightKg: Double? {
        var seen = Set<String>()
        var sorted: [(String, Double)] = []
        for entry in weightHistoryCSV.split(separator: ",").reversed() {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let weight = Double(parts[1]),
                  seen.insert(String(parts[0])).inserted else { continue }
            sorted.append((String(parts[0]), weight))
        }
        sorted.sort { $0.0 < $1.0 }
        guard let idx = sorted.firstIndex(where: { $0.0 == dateKey }), idx > 0 else { return nil }
        return sorted[idx - 1].1
    }

    private var progressImage: UIImage? {
        let filename = "progress-\(dateKey).jpg"
        let url = FileManager.default
            .urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(filename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    var body: some View {
        VStack(spacing: 0) {
            navBar
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    Text(dateTitle)
                        .font(.system(size: 22, weight: .bold))
                        .padding(.horizontal, 20)
                        .padding(.top, 24)

                    photoSection

                    if let weightKg = weightKgForDate {
                        weightInfoRow(weightKg: weightKg)
                    } else {
                        noWeightRow
                    }
                }
                .padding(.bottom, 40)
            }
        }
    }

    private var navBar: some View {
        ZStack {
            Text(L(Calendar.current.isDateInToday(date) ? "Today's Weight" : "Past Weight"))
                .font(.system(size: 16, weight: .semibold))
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.primary)
                        .padding(.leading, 20)
                }
                .accessibilityLabel("Back")
                Spacer()
            }
        }
        .frame(height: 52)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var photoSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your Progress:")
                .font(.system(size: 16, weight: .semibold))
                .padding(.horizontal, 20)

            if let image = progressImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity)
                    .frame(height: 280)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal, 20)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(Color(.systemGray6))
                        .frame(height: 200)
                    VStack(spacing: 12) {
                        Image(systemName: "camera")
                            .font(.system(size: 36))
                            .foregroundColor(Color(.systemGray3))
                        Text("No photo logged for this day")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                    }
                }
                .padding(.horizontal, 20)
            }
        }
    }

    @ViewBuilder
    private func weightInfoRow(weightKg: Double) -> some View {
        // Positive = weight lost, matching the convention everywhere else.
        let changeKg = prevWeightKg.map { $0 - weightKg }

        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(WeightFormat.string(weightKg))
                    .font(.system(size: 32, weight: .bold))
                if let change = changeKg, abs(change) > 0.005 {
                    HStack(spacing: 4) {
                        // The arrow was inverted: a loss (change >= 0) drew ↗.
                        Text(verbatim: change >= 0 ? "↘" : "↗")
                        Text(WeightFormat.deltaString(change))
                    }
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(change >= 0 ? .appAccent : .appNeutral)
                }
            }
            Spacer()
            Button {
                let text = LFormat("%1$@: %2$@", dateTitle, WeightFormat.string(weightKg))
                let vc = UIActivityViewController(activityItems: [text], applicationActivities: nil)
                if let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
                   let root = scene.windows.first?.rootViewController {
                    root.present(vc, animated: true)
                }
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 17))
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 44)
                    .background(Color(.systemGray6))
                    .clipShape(Circle())
            }
            .accessibilityLabel("Share")
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.appCard)
                .shadow(color: .black.opacity(0.07), radius: 8, y: 2)
        )
        .padding(.horizontal, 20)
    }

    private var noWeightRow: some View {
        HStack {
            VStack(alignment: .leading, spacing: 6) {
                Text("—")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundColor(.secondary)
                Text("No weight logged for this day")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16)
                .fill(Color.appCard)
                .shadow(color: .black.opacity(0.07), radius: 8, y: 2)
        )
        .padding(.horizontal, 20)
    }
}

// MARK: - Weight Ruler

struct WeightRulerView: View {
    @Binding var weightValue: Double

    @State private var dragBase:   Double = 0
    @State private var isDragging: Bool   = false

    private let tickSpacing: CGFloat = 8   // pts per 0.1 unit

    var body: some View {
        Canvas { context, size in
            let cx           = size.width / 2
            let ticksVisible = Int(cx / tickSpacing) + 20
            let centralTick  = Int(round(weightValue * 10))

            for offset in -ticksVisible...ticksVisible {
                let tick = centralTick + offset
                guard tick > 0 else { continue }

                let x = cx + CGFloat(offset) * tickSpacing
                guard x >= -1, x <= size.width + 1 else { continue }

                let isWhole = tick % 10 == 0
                let isHalf  = tick % 5  == 0
                let tickH:  CGFloat = isWhole ? 20 : (isHalf ? 13 : 8)
                let alpha:  Double  = isWhole ? 0.6 : (isHalf ? 0.4 : 0.25)

                context.stroke(
                    Path { p in
                        p.move(to:    CGPoint(x: x, y: 6))
                        p.addLine(to: CGPoint(x: x, y: 6 + tickH))
                    },
                    with: .color(Color(.label).opacity(alpha)),
                    lineWidth: isWhole ? 1.5 : 1
                )

                if isWhole {
                    context.draw(
                        Text(verbatim: "\(tick / 10)")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary),
                        at: CGPoint(x: x, y: 6 + tickH + 12),
                        anchor: .center
                    )
                }
            }

            // Centre cursor line
            context.stroke(
                Path { p in
                    p.move(to:    CGPoint(x: cx, y: 0))
                    p.addLine(to: CGPoint(x: cx, y: 38))
                },
                with: .color(.appInk),
                lineWidth: 2
            )
        }
        .frame(height: 64)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    if !isDragging {
                        dragBase   = weightValue
                        isDragging = true
                    }
                    let delta = -value.translation.width / tickSpacing / 10
                    let raw   = dragBase + delta
                    weightValue = max(20, min(500, (raw * 10).rounded() / 10))
                }
                .onEnded { _ in isDragging = false }
        )
        // The ruler is a drag gesture on a Canvas, which VoiceOver can't operate.
        // Expose it as an adjustable control so swipe up/down changes the value.
        .accessibilityElement()
        .accessibilityLabel("Weight")
        .accessibilityValue(decimalString(weightValue))
        .accessibilityAdjustableAction { direction in
            let step = 0.1
            switch direction {
            case .increment: weightValue = min(500, ((weightValue + step) * 10).rounded() / 10)
            case .decrement: weightValue = max(20,  ((weightValue - step) * 10).rounded() / 10)
            @unknown default: break
            }
        }
    }
}


// MARK: - Calendar View

struct CalendarView: View {
    @AppStorage("userName")          private var userName          = ""
    @AppStorage("weightLogDatesCSV") private var weightLogDatesCSV = ""
    @AppStorage("weightHistoryCSV")  private var weightHistoryCSV  = ""

    @State private var selectedDay: Date? = nil
    private let cal = Calendar.current

    private var loggedDates: Set<String> {
        Set(weightLogDatesCSV.split(separator: ",").map(String.init).filter { !$0.isEmpty })
    }

    private var parsedHistory: [(date: Date, weightKg: Double)] {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        var seen = Set<String>()
        var result: [(Date, Double)] = []
        for entry in weightHistoryCSV.split(separator: ",").reversed() {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2,
                  let date = df.date(from: String(parts[0])),
                  let weight = Double(parts[1]),
                  seen.insert(String(parts[0])).inserted else { continue }
            result.append((date, weight))
        }
        return result.sorted { $0.0 < $1.0 }
    }

    private var currentMonthStart: Date {
        cal.date(from: cal.dateComponents([.year, .month], from: Date()))!
    }

    // 24 months back → 24 months forward = 49 months total
    private var months: [Date] {
        (-24...24).compactMap { cal.date(byAdding: .month, value: $0, to: currentMonthStart) }
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    calendarTopBar
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .padding(.bottom, 20)

                    LazyVStack(spacing: 32) {
                        ForEach(months, id: \.self) { monthDate in
                            CalendarMonthView(
                                monthDate: monthDate,
                                loggedDates: loggedDates,
                                history: parsedHistory,
                                today: cal.startOfDay(for: Date()),
                                onDayTapped: { day in selectedDay = day }
                            )
                            .id(monthDate)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 40)
                }
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentMonthStart, anchor: .top)
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { selectedDay != nil },
            set: { if !$0 { selectedDay = nil } }
        )) {
            if let day = selectedDay { DayProgressView(date: day) }
        }
    }

    private var calendarTopBar: some View {
        HStack {
            Text(Greeting.line(name: userName))
                .font(.system(size: 20, weight: .bold))
            Spacer()
        }
    }
}

struct CalendarMonthView: View {
    let monthDate: Date
    let loggedDates: Set<String>
    let history: [(date: Date, weightKg: Double)]
    let today: Date
    var onDayTapped: ((Date) -> Void)? = nil

    private let cal = Calendar.current
    private let weekdayLetters = LocalizedCalendar.veryShortWeekdaySymbols

    private var monthTitle: String {
        LocalizedCalendar.monthAndYear(monthDate)
    }

    /// Weight change across this month, in kg, positive for a loss.
    private var monthChangeKg: Double? {
        let comps = cal.dateComponents([.year, .month], from: monthDate)
        let pts = history.filter {
            let c = cal.dateComponents([.year, .month], from: $0.date)
            return c.year == comps.year && c.month == comps.month
        }
        guard pts.count >= 2, let first = pts.first, let last = pts.last else { return nil }
        return first.weightKg - last.weightKg
    }

    // Flat array of (Date?) for the calendar grid, nil = leading/trailing blank
    private var gridDays: [Date?] {
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
        let daysInMonth = cal.range(of: .day, in: .month, for: monthDate)!.count
        let weekday = cal.component(.weekday, from: monthDate) - 1  // 0=Sun … 6=Sat
        var grid: [Date?] = Array(repeating: nil, count: weekday)
        for i in 0..<daysInMonth {
            grid.append(cal.date(byAdding: .day, value: i, to: monthDate))
        }
        while grid.count % 7 != 0 { grid.append(nil) }
        return grid
    }

    private var weeks: [[Date?]] {
        stride(from: 0, to: gridDays.count, by: 7).map {
            Array(gridDays[$0..<min($0 + 7, gridDays.count)])
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            // Month header
            VStack(spacing: 4) {
                Text(monthTitle).font(.system(size: 20, weight: .bold))
                if let lost = monthChangeKg {
                    HStack(spacing: 3) {
                        // Same inversion as `weightInfoRow` — a loss drew ↗.
                        Text(verbatim: lost >= 0 ? "↘" : "↗")
                        Text(LFormat(lost >= 0 ? "%@ lost this month"
                                               : "%@ gained this month",
                                     WeightFormat.string(abs(lost))))
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(lost >= 0 ? .appAccent : .appNeutral)
                } else {
                    Text("— No data this month")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.bottom, 4)

            // Day-of-week row
            HStack(spacing: 0) {
                ForEach(weekdayLetters.indices, id: \.self) { i in
                    Text(weekdayLetters[i])
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            // Calendar rows
            ForEach(weeks.indices, id: \.self) { wi in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { di in
                        dayCellView(date: weeks[wi][di])
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func dayCellView(date: Date?) -> some View {
        if let date {
            let isToday  = cal.isDate(date, inSameDayAs: today)
            let isPast   = date < today
            let dateStr  = { let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.string(from: date) }()
            let logged   = loggedDates.contains(dateStr)
            let dayNum   = cal.component(.day, from: date)

            VStack(spacing: 4) {
                Text(verbatim: "\(dayNum)")
                    .font(.system(size: 14, weight: isToday ? .semibold : .regular))
                    .frame(height: 20)

                // Status indicator. A missed day is an empty ring, matching the
                // Home week strip — marking it with a ✗ turned two years of
                // calendar into a wall of small failures, which is a reason to
                // stop opening the app rather than to log more.
                if logged {
                    ZStack {
                        Circle()
                            .fill(Color.appAccent)
                            .frame(width: 30, height: 30)
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white)
                    }
                } else if isToday {
                    Circle()
                        .strokeBorder(Color.appAccent.opacity(0.55),
                                      style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                        .frame(width: 30, height: 30)
                } else {
                    Circle()
                        .strokeBorder(Color(.systemGray4), lineWidth: isPast ? 1.5 : 1)
                        .frame(width: 30, height: 30)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .background(
                Group {
                    if isToday {
                        RoundedRectangle(cornerRadius: 22)
                            .stroke(Color(.systemGray3), lineWidth: 1.5)
                    }
                }
            )
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                if isPast || isToday { onDayTapped?(date) }
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, minHeight: 58)
        }
    }
}

// MARK: - Chat types

struct ChatMessage: Identifiable {
    let id   = UUID()
    let role: ChatRole
    let text: String
}

enum ChatRole { case user, coach }

// MARK: - Coach View

struct CoachView: View {
    @AppStorage("userName")        private var userName = ""
    @AppStorage("currentWeightKg") private var currentWeightKg: Double = 0
    @AppStorage("startWeightKg")   private var startWeightKg:   Double = 0
    @AppStorage("goalWeightKg")    private var goalWeightKg:    Double = 0

    @State private var messages:       [ChatMessage] = []
    @State private var inputText:       String       = ""
    @State private var isSending:       Bool         = false
    @State private var didLoadHistory:  Bool         = false

    @FocusState private var inputFocused: Bool

    private let net = NetworkMonitor.shared

    private var kgFromGoal: Double { abs(currentWeightKg - goalWeightKg) }
    private var lostSoFarKg: Double { startWeightKg - currentWeightKg }

    var body: some View {
        VStack(spacing: 0) {
            // Title bar
            HStack {
                Text("AI Coach")
                    .font(.system(size: 28, weight: .bold))
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 12)

            // The coach needs the network (it runs on the backend), so show a
            // proper offline screen rather than a dead chat box.
            if net.isConnected {
                chatContent
            } else {
                NoInternetView()
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        // The coach runs on the backend (Gemini → GPT), which builds the system
        // prompt from the user's saved profile + weigh-ins. Load prior chat first.
        .task { await loadHistoryIfNeeded() }
        .onChange(of: net.isConnected) { _, connected in
            if connected { Task { await loadHistoryIfNeeded() } }
        }
    }

    private func loadHistoryIfNeeded() async {
        guard !didLoadHistory else { return }
        // Only mark as loaded on success, so a failed offline attempt retries later.
        if let history = try? await LightAPI.shared.chatHistory() {
            messages = history.map {
                ChatMessage(role: $0.role == "user" ? .user : .coach, text: $0.text)
            }
            didLoadHistory = true
        }
    }

    // MARK: Chat

    private var chatContent: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        insightCard

                        ForEach(messages) { msg in
                            if msg.role == .user {
                                userBubble(msg.text)
                            } else {
                                coachText(msg.text)
                            }
                        }

                        if isSending {
                            ThinkingDots()
                        }

                        // The coach used to open to a blank scroll area with a
                        // text field, which puts the whole burden of knowing what
                        // to ask on the user. These are drawn from their actual
                        // data, so each one is a question the coach can answer
                        // specifically about them.
                        if messages.isEmpty && !isSending {
                            coachOpener
                        }

                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 12)
                }
                .onChange(of: isSending) { _, _ in
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                .onChange(of: messages.count) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
            }

            inputBar
        }
    }

    // MARK: Opening state

    /// A greeting plus suggested questions, shown only when there's no history.
    private var coachOpener: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text(LFormat("Hi %@ — I'm your coach.", userName.isEmpty ? L("there") : userName))
                .font(.system(size: 15, weight: .semibold))
            Text("I can see your weigh-ins, your goal, and what you told us during setup. Ask me anything, or start here:")
                .font(.system(size: 14))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: Spacing.xs) {
                ForEach(suggestedPrompts, id: \.self) { prompt in
                    Button {
                        Haptics.impact(.light)
                        send(prompt)
                    } label: {
                        HStack(spacing: 8) {
                            Text(prompt)
                                .font(.system(size: 14, weight: .medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.secondary)
                        }
                        .foregroundColor(.primary)
                        .padding(.horizontal, Spacing.sm)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .fill(Color(.systemGray6))
                        )
                    }
                }
            }
            .padding(.top, Spacing.xxs)
        }
        .padding(.top, Spacing.xs)
    }

    /// Questions gated on the data actually supporting them — no point offering
    /// "why has my weight stalled?" to someone who isn't stalled, or asking about
    /// a goal date we can't project.
    private var suggestedPrompts: [String] {
        let insights = Insights.current()
        var prompts: [String] = []

        if insights.plateau != nil {
            prompts.append(L("Why has my weight stalled?"))
        }
        if insights.projectedGoalDate != nil {
            prompts.append(L("Am I on track to hit my goal?"))
        }
        if let rate = insights.ratePerWeekKg, rate > 0 {
            prompts.append(LFormat("Is losing %@ healthy?", WeightFormat.rateString(perWeekKg: rate)))
        }
        if insights.input.history.count < 3 {
            prompts.append(L("How often should I weigh myself?"))
        }
        prompts.append(L("What should I eat today?"))
        prompts.append(L("Give me one thing to focus on this week."))

        return Array(prompts.prefix(4))
    }

    // MARK: Insight card

    private var insightCard: some View {
        HStack(alignment: .top, spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.blue)
                .frame(width: 3)

            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13))
                    .foregroundColor(.blue)
                    .padding(.top, 1)

                Text(lostSoFarKg > 0.02
                     ? LFormat("You're %1$@ from your goal. You've lost %2$@ so far — keep it up!",
                               WeightFormat.string(kgFromGoal), WeightFormat.string(lostSoFarKg))
                     : LFormat("You're %@ from your goal. Start logging your weight to track progress.",
                               WeightFormat.string(kgFromGoal)))
                    .font(.system(size: 14))
                    .foregroundColor(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 10)
            .padding(.vertical, 10)
            .padding(.trailing, 10)
        }
        .background(Color(.systemGray6))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Bubbles

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 64)
            Text(text)
                .font(.system(size: 15))
                .foregroundColor(.appOnInk)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(Color(.label))
                .clipShape(RoundedRectangle(cornerRadius: 20))
        }
    }

    private func coachText(_ text: String) -> some View {
        MarkdownText(text: text)
            .foregroundColor(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Input bar

    private var inputBar: some View {
        let canSend = !inputText.trimmingCharacters(in: .whitespaces).isEmpty && !isSending
        return HStack(spacing: 10) {
            TextField("Ask your coach...", text: $inputText, axis: .vertical)
                .font(.system(size: 15))
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(.systemGray6))
                .clipShape(RoundedRectangle(cornerRadius: 22))
                .focused($inputFocused)
                .lineLimit(1...4)

            Button { sendMessage() } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.appOnInk)
                    .frame(width: 36, height: 36)
                    .background(canSend ? Color.appInk : Color(.systemGray4))
                    .clipShape(Circle())
            }
            .disabled(!canSend)
            .accessibilityLabel("Send message")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color(.systemBackground))
        .overlay(alignment: .top) { Divider() }
    }

    // MARK: Send

    private func sendMessage() {
        send(inputText.trimmingCharacters(in: .whitespaces))
    }

    /// Shared by the input bar and the suggested-question chips.
    private func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, !isSending else { return }

        messages.append(ChatMessage(role: .user, text: text))
        inputText    = ""
        inputFocused = false
        isSending    = true

        Task {
            do {
                let reply = try await LightAPI.shared.chat(message: text)
                await MainActor.run {
                    messages.append(ChatMessage(role: .coach, text: reply))
                    isSending = false
                }
            } catch {
                await MainActor.run {
                    messages.append(ChatMessage(role: .coach, text: String(localized: "Sorry, I couldn't reach your coach right now. Please try again in a moment.")))
                    isSending = false
                }
            }
        }
    }
}

// MARK: - Thinking Dots

struct ThinkingDots: View {
    @State private var animating = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(Color(.systemGray3))
                    .frame(width: 8, height: 8)
                    .opacity(animating ? 1.0 : 0.3)
                    .animation(
                        .easeInOut(duration: 0.5)
                            .repeatForever(autoreverses: true)
                            .delay(Double(i) * 0.2),
                        value: animating
                    )
            }
        }
        .padding(.vertical, 4)
        .onAppear { withAnimation { animating = true } }
    }
}

// MARK: - Markdown Text Renderer

struct MarkdownText: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                renderBlock(block)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private enum MDBlock {
        case paragraph(String)
        case heading(String)
        case numberedItem(Int, String)
        case bulletItem(String)
    }

    private var blocks: [MDBlock] {
        var result: [MDBlock] = []
        var pending: [String] = []

        func flush() {
            let joined = pending.joined(separator: " ").trimmingCharacters(in: .whitespaces)
            if !joined.isEmpty { result.append(.paragraph(joined)) }
            pending = []
        }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { flush(); continue }

            if let item = numberedItem(in: line) {
                flush(); result.append(.numberedItem(item.0, item.1)); continue
            }
            if (line.hasPrefix("- ") || line.hasPrefix("* ")) && line.count > 2 {
                flush(); result.append(.bulletItem(String(line.dropFirst(2)))); continue
            }
            if line.hasPrefix("### ") { flush(); result.append(.heading(String(line.dropFirst(4)))); continue }
            if line.hasPrefix("## ")  { flush(); result.append(.heading(String(line.dropFirst(3)))); continue }
            if line.hasPrefix("# ")   { flush(); result.append(.heading(String(line.dropFirst(2)))); continue }
            pending.append(line)
        }
        flush()
        return result
    }

    private func numberedItem(in line: String) -> (Int, String)? {
        var i = line.startIndex
        var digits = ""
        while i < line.endIndex && line[i].isNumber { digits.append(line[i]); i = line.index(after: i) }
        guard !digits.isEmpty, i < line.endIndex, line[i] == "." else { return nil }
        let afterDot = line.index(after: i)
        guard afterDot < line.endIndex, line[afterDot] == " " else { return nil }
        let content = String(line[line.index(after: afterDot)...]).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty, let num = Int(digits) else { return nil }
        return (num, content)
    }

    @ViewBuilder
    private func renderBlock(_ block: MDBlock) -> some View {
        switch block {
        case .paragraph(let s):
            inlineMD(s).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
        case .heading(let s):
            inlineMD(s).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
        case .numberedItem(let n, let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "\(n).").font(.system(size: 15)).foregroundColor(.secondary).frame(width: 22, alignment: .trailing)
                inlineMD(s).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
            }
        case .bulletItem(let s):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: "•").font(.system(size: 15)).foregroundColor(.secondary).frame(width: 22, alignment: .trailing)
                inlineMD(s).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func inlineMD(_ content: String) -> Text {
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: content, options: opts) { return Text(attr) }
        return Text(content)
    }
}

// MARK: - Settings View

struct SettingsView: View {

    // Profile
    @AppStorage("userName")         private var userName         = ""
    @AppStorage("currentWeightKg")  private var currentWeightKg: Double = 0
    @AppStorage("goalWeightKg")     private var goalWeightKg:    Double = 0

    // Units
    @AppStorage("weightUnit")       private var weightUnit       = "lbs"   // "lbs" | "kg"
    @AppStorage("heightUnit")       private var heightUnit       = "ft"    // "ft" | "cm"
    @AppStorage("dateFormat")       private var dateFormat       = "MM/DD" // "MM/DD" | "DD/MM"

    // For editing profile fields
    @AppStorage("weightHistoryCSV")  private var weightHistoryCSV  = ""
    @AppStorage("weightLogDatesCSV") private var weightLogDatesCSV = ""
    @AppStorage("previousWeightKg")  private var previousWeightKg: Double = 0

    // Subscription
    private let subscriptionManager = SubscriptionManager.shared
    @State private var showRetentionSheet  = false
    @State private var showCustomerCenter  = false
    @State private var isRestoring         = false

    // Alerts & sheets
    @State private var showDeleteAlert     = false
    @State private var showSignOutAlert    = false
    @State private var showEditWeight      = false
    @State private var showEditName        = false
    @State private var feedbackKind: FeedbackKind? = nil
    @State private var showEditGoalWeight  = false
    @State private var restoreMessage: String? = nil
    @State private var celebration: MilestoneEvent? = nil

    // MARK: Derived display helpers

    /// `weightUnit` is read here so the rows re-render when the toggle changes;
    /// the formatting itself belongs to `WeightFormat`, which every other screen
    /// now shares.
    private func weightStr(_ kg: Double) -> String {
        _ = weightUnit
        return WeightFormat.string(kg)
    }

    var body: some View {
        NavigationStack {
            List {
                if subscriptionManager.isPro { proBanner }
                profileSection
                inviteSection
                unitsSection
                helpSection
                privacySection
                subscriptionSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
        }
        // ── Profile edit sheets ──────────────────────────────────────────
        .sheet(isPresented: $showEditWeight) {
            UpdateWeightSheet(currentWeightKg: currentWeightKg) { newKg, photo in
                let events = WeightLogger.log(kg: newKg, photo: photo)
                showEditWeight = false
                // Celebrate once the sheet has finished dismissing.
                if let top = events.first(where: { $0.tier.isFullScreen }) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { celebration = top }
                }
            }
        }
        .fullScreenCover(item: $celebration) { MilestoneCelebrationView(event: $0) }
        .sheet(isPresented: $showEditName) {
            EditNameSheet(name: userName) { newName in
                userName = newName
                showEditName = false
            }
        }
        .sheet(isPresented: $showEditGoalWeight) {
            EditGoalWeightSheet(goalWeightKg: goalWeightKg) { newGoalKg in
                goalWeightKg = newGoalKg
                showEditGoalWeight = false
            }
        }
        .sheet(item: $feedbackKind) { kind in
            FeedbackSheet(kind: kind)
        }
        // ── Alerts ──────────────────────────────────────────────────────
        .alert("Delete Account", isPresented: $showDeleteAlert) {
            Button("Delete", role: .destructive) {
                Task {
                    await SyncManager.shared.deleteAccount()   // soft-delete on the server
                    resetApp()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This permanently deletes your account and all data. This cannot be undone.")
        }
        .alert("Sign Out", isPresented: $showSignOutAlert) {
            Button("Sign Out", role: .destructive) { resetApp() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Are you sure you want to sign out?")
        }
        .sheet(isPresented: $showRetentionSheet) {
            RetentionSheet {
                showRetentionSheet = false
                Task { @MainActor in
                    try? await Task.sleep(for: .seconds(0.4))
                    showCustomerCenter = true
                }
            }
        }
        .sheet(isPresented: $showCustomerCenter) {
            CustomerCenterView()
        }
        .alert("Restore Purchases", isPresented: Binding(
            get: { restoreMessage != nil },
            set: { if !$0 { restoreMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(restoreMessage ?? "")
        }
    }

    private func resetApp() {
        // Wipe all stored data
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        // Keychain isn't part of the UserDefaults domain, and unlike UserDefaults
        // it survives an app delete — so any unfinished signup must go explicitly.
        PendingSignup.clear()
        // Progress photos live in Documents, not UserDefaults, so wiping the
        // domain leaves them behind — the next account on this device would open
        // to a stranger's before/after comparison.
        for key in ProgressPhotos.allDateKeys() {
            try? FileManager.default.removeItem(at: ProgressPhotos.url(forDateKey: key))
        }
        // Explicitly set to false so @AppStorage in the root view fires and switches to OnboardingView
        UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
        UserDefaults.standard.synchronize()
        // Detach PostHog identity
        PostHogSDK.shared.reset()
        // Log out RevenueCat anonymous user
        Purchases.shared.logOut { _, _ in }
    }

    // MARK: ── Light Pro membership ───────────────────────────────────

    private var proBanner: some View {
        Section {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(LinearGradient(
                            colors: [Color(.systemGreen), Color(.systemGreen).opacity(0.65)],
                            startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 40, height: 40)
                    Image(systemName: "crown.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lightly Pro")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Your membership is active")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("ACTIVE")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Color(.systemGreen))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color(.systemGreen).opacity(0.15)))
            }
            .padding(.vertical, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Lightly Pro membership, active")
        }
    }

    // MARK: ── Profile ────────────────────────────────────────────────

    private var profileSection: some View {
        Section("Profile") {
            Button { showEditName = true } label: {
                infoRow("person.fill",    .blue, "Name",           userName.isEmpty ? L("Not set") : userName)
            }
            Button { showEditWeight = true } label: {
                infoRow("scalemass.fill", .cyan, "Current Weight", weightStr(currentWeightKg))
            }
            Button { showEditGoalWeight = true } label: {
                infoRow("flag.fill",      .red,  "Goal Weight",    weightStr(goalWeightKg))
            }
        }
    }

    // MARK: ── Invite Friends ─────────────────────────────────────────

    /// A section of its own rather than a row buried in Help, because it's the
    /// only thing in Settings the user gets something out of. `NavigationLink`
    /// inside the existing `NavigationStack` — no new presentation style.
    private var inviteSection: some View {
        Section {
            NavigationLink {
                ReferralView()
            } label: {
                HStack(spacing: 12) {
                    icon("gift.fill", bg: Color.appAccent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invite Friends")
                        Text(LFormat("Give a discount. Get %lld days.", 7))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
            }
        }
    }

    // MARK: ── Goals ──────────────────────────────────────────────────

    // MARK: ── Units ──────────────────────────────────────────────────

    private var unitsSection: some View {
        Section {
            unitRow("scalemass.fill", .blue,   "Weight",      ["lbs", "kg"],       $weightUnit)
            unitRow("ruler.fill",     .orange,  "Height",      ["ft", "cm"],        $heightUnit)
            unitRow("calendar",       .purple,  "Date Format", ["MM/DD", "DD/MM"],  $dateFormat)
        } header: {
            Text("Units")
        }
    }

    // MARK: ── Subscription ───────────────────────────────────────────

    private var subscriptionSection: some View {
        Section("Subscription") {
            Button { showRetentionSheet = true } label: {
                HStack(spacing: 12) {
                    icon("gearshape.fill", bg: .blue)
                    Text("Manage Subscription").foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(.systemGray3))
                }
            }
            Button {
                Task { @MainActor in
                    isRestoring = true
                    await subscriptionManager.restorePurchases()
                    isRestoring = false
                    restoreMessage = subscriptionManager.isPro
                        ? String(localized: "Your subscription has been restored successfully.")
                        : String(localized: "No active subscription found. If you believe this is an error, please contact support.")
                }
            } label: {
                HStack(spacing: 12) {
                    icon("arrow.clockwise", bg: .green)
                    Text(L(isRestoring ? "Restoring..." : "Restore Purchases"))
                        .foregroundColor(isRestoring ? .secondary : .primary)
                    Spacer()
                }
            }
            .disabled(isRestoring)
        }
    }

    // MARK: ── Privacy & Security ─────────────────────────────────────

    private var privacySection: some View {
        Section("Privacy & Security") {
            disclosureRow("hand.raised.fill", .blue, "Privacy Policy",
                          url: "https://app.notion.com/p/Privacy-Policy-3948f2078963800b9df1ca395ebcca6b")
            Button(role: .destructive) { showDeleteAlert  = true } label: {
                HStack(spacing: 12) {
                    icon("trash.fill", bg: .red)
                    Text("Delete Account")
                    Spacer()
                }
            }
            Button(role: .destructive) { showSignOutAlert = true } label: {
                HStack(spacing: 12) {
                    icon("rectangle.portrait.and.arrow.right", bg: .red)
                    Text("Sign Out")
                    Spacer()
                }
            }
        }
    }

    // MARK: ── Help & Support ─────────────────────────────────────────

    private var helpSection: some View {
        Section("Help & Support") {
            Button { feedbackKind = .problem } label: {
                HStack(spacing: 12) {
                    icon("envelope.fill", bg: .green)
                    Text("Report a Problem").foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(.systemGray3))
                }
            }
            Button { feedbackKind = .feature } label: {
                HStack(spacing: 12) {
                    icon("lightbulb.fill", bg: .yellow)
                    Text("Request a Feature").foregroundColor(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Color(.systemGray3))
                }
            }
        }
    }

    // MARK: ── Row builders ────────────────────────────────────────────

    @ViewBuilder
    private func icon(_ name: String, bg: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7)
                .fill(bg)
                .frame(width: 30, height: 30)
            Image(systemName: name)
                .font(.system(size: 14))
                .foregroundStyle(.white)
        }
    }

    @ViewBuilder
    private func infoRow(_ sfSymbol: String, _ color: Color, _ label: String, _ value: String) -> some View {
        HStack(spacing: 12) {
            icon(sfSymbol, bg: color)
            Text(L(label))
            Spacer()
            Text(value)
                .foregroundColor(.secondary)
                .font(.system(size: 14))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func unitRow(_ sfSymbol: String, _ color: Color, _ label: String,
                         _ options: [String], _ selection: Binding<String>) -> some View {
        HStack(spacing: 12) {
            icon(sfSymbol, bg: color)
            Text(L(label))
            Spacer()
            // Unit symbols (lbs/kg, ft/cm) and date patterns are the stored
            // values and read the same in every supported language.
            Picker(L(label), selection: selection) {
                ForEach(options, id: \.self) { Text(verbatim: $0).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(width: 108)
        }
    }


    @ViewBuilder
    private func disclosureRow(_ sfSymbol: String, _ color: Color, _ label: String, url: String) -> some View {
        Button {
            if let link = URL(string: url) { UIApplication.shared.open(link) }
        } label: {
            HStack(spacing: 12) {
                icon(sfSymbol, bg: color)
                Text(L(label)).foregroundColor(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(Color(.systemGray3))
            }
        }
    }
}

// MARK: - Welcome View

struct WelcomeView: View {
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var appeared = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                Spacer()

                // Icon
                ZStack {
                    Circle()
                        .fill(Color.appAccent.opacity(0.15))
                        .frame(width: 100, height: 100)
                    Image(systemName: "checkmark")
                        .font(.system(size: 40, weight: .semibold))
                        .foregroundColor(.appAccent)
                }
                .scaleEffect(appeared ? 1 : 0.4)
                .opacity(appeared ? 1 : 0)

                Spacer().frame(height: 36)

                // Headline
                VStack(spacing: 10) {
                    Text(L(name.isEmpty ? "Welcome to Lightly" : "Welcome to Lightly,"))
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(.green)
                        .tracking(2)
                        .textCase(.uppercase)

                    if !name.isEmpty {
                        Text(verbatim: name)
                            .font(.system(size: 38, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 20)

                Spacer().frame(height: 28)

                // Body
                VStack(spacing: 16) {
                    Text("You just made the best investment of your life.")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .multilineTextAlignment(.center)

                    Text("Every weigh-in, every milestone, every small win from here — it all adds up to the person you're becoming. This is where it changes.")
                        .font(.system(size: 16))
                        .foregroundColor(Color.white.opacity(0.6))
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                }
                .padding(.horizontal, 32)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 20)

                Spacer()

                // CTA
                Button {
                    dismiss()
                } label: {
                    Text("Begin My Journey")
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
                .offset(y: appeared ? 0 : 30)
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.8).delay(0.15)) {
                appeared = true
            }
        }
    }
}

// MARK: - Retention Sheet (Cancellation Prevention)

struct RetentionSheet: View {
    let onConfirmCancel: () -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("nothingChangesFeelings") private var nothingChangesFeelingsCSV = ""

    private let sub = SubscriptionManager.shared
    @State private var signatureLines: [[CGPoint]] = []
    @State private var photos: [(dateStr: String, image: UIImage)] = []

    private var nothingChangesFeelings: [String] {
        nothingChangesFeelingsCSV.split(separator: ",").map(String.init).filter { !$0.isEmpty }
    }

    private var daysSinceStart: Int {
        guard let startDate = sub.customerInfo?
            .entitlements["Weight Loss App Pro"]?.originalPurchaseDate else { return 0 }
        return max(0, Calendar.current.dateComponents([.day], from: startDate, to: Date()).day ?? 0)
    }

    private var showPhotoComparison: Bool {
        daysSinceStart >= 7 && photos.count >= 2
    }

    private var isSigned: Bool { !signatureLines.isEmpty }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 0) {
                headerSection
                    .padding(.horizontal, 24)
                    .padding(.top, 32)

                Group {
                    if showPhotoComparison {
                        photoComparisonSection
                    } else {
                        earlyDaysSection
                    }
                }
                .padding(.top, 24)
                .padding(.horizontal, 24)

                signatureSectionView
                    .padding(.top, 28)
                    .padding(.horizontal, 24)

                buttonSectionView
                    .padding(.top, 16)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 48)
            }
        }
        .onAppear {
            photos = Self.loadProgressPhotos()
        }
    }

    // MARK: Header

    private var headerSection: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Are you sure?")
                    .font(.system(size: 28, weight: .bold))
                Text("Take a moment before you go.")
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 44)

            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
                    .padding(9)
                    .background(Circle().fill(Color(.systemGray5)))
            }
            .accessibilityLabel("Close")
        }
    }

    // MARK: Early Days Section (< 7 days)

    private var earlyDaysSection: some View {
        VStack(spacing: 24) {
            // Circular day progress ring
            ZStack {
                Circle()
                    .stroke(Color(.systemGray5), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: min(CGFloat(max(1, daysSinceStart)) / 30.0, 1.0))
                    .stroke(
                        LinearGradient(
                            colors: [Color.green, Color.green.opacity(0.5)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        style: StrokeStyle(lineWidth: 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.8), value: daysSinceStart)
                VStack(spacing: 2) {
                    Text(verbatim: "\(max(1, daysSinceStart))")
                        .font(.system(size: 40, weight: .bold))
                        .monospacedDigit()
                    Text("of 30 days")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                }
            }
            .frame(width: 130, height: 130)

            // Short headline
            VStack(spacing: 6) {
                Text("You're just warming up.")
                    .font(.system(size: 22, weight: .bold))
                    .multilineTextAlignment(.center)
                Text("Most users see real changes after 30 days.")
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            // Three stats side by side
            HStack(spacing: 10) {
                miniStatCard("94%",  "users see\nresults",      color: .green)
                miniStatCard("21d",  "to form a\nnew habit",    color: .blue)
                miniStatCard("3×",   "more likely\nto succeed", color: .orange)
            }
        }
    }

    private func miniStatCard(_ value: String, _ label: String, color: Color) -> some View {
        VStack(spacing: 6) {
            Text(L(value))
                .font(.system(size: 26, weight: .bold))
                .foregroundColor(color)
            Text(L(label))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 14).fill(color.opacity(0.08)))
    }

    // MARK: Photo Comparison Section (≥ 7 days + ≥ 2 photos)

    private var photoComparisonSection: some View {
        guard photos.count >= 2 else { return AnyView(earlyDaysSection) }
        let first  = photos.first!
        let latest = photos.last!

        return AnyView(
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LFormat("%lld days of real progress.", daysSinceStart))
                        .font(.system(size: 21, weight: .bold))
                    Text("This is what you've been working for. Don't let it go.")
                        .font(.system(size: 15))
                        .foregroundColor(.secondary)
                }

                // Side-by-side photos
                HStack(spacing: 12) {
                    photoCard(image: first.image,  label: "Day 1", dateStr: first.dateStr)
                    photoCard(image: latest.image, label: "Today",  dateStr: latest.dateStr)
                }

                // Feelings warning card
                if !nothingChangesFeelings.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 13))
                                .foregroundColor(.orange)
                            Text("You told us this matters")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.orange)
                        }
                        // The feelings are stored in English (they're part of the
                        // onboarding profile the backend keeps), and each has its
                        // own mid-sentence form so languages that capitalise nouns
                        // aren't broken by a blanket `.lowercased()`.
                        Text(LFormat("You said if nothing changed you'd feel %@. Cancelling now puts you right back there.",
                                     nothingChangesFeelings
                                        .map { L("\($0) (in sentence)") }
                                        .formatted(.list(type: .and))))
                            .font(.system(size: 14))
                            .foregroundColor(.primary.opacity(0.8))
                            .lineSpacing(4)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.orange.opacity(0.07)))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.orange.opacity(0.18), lineWidth: 1))
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(LFormat("Don't let %lld days of hard work go to waste.", daysSinceStart))
                            .font(.system(size: 15, weight: .semibold))
                        Text("Every log, every weigh-in, every decision — it all adds up. Keep going.")
                            .font(.system(size: 14))
                            .foregroundColor(.secondary)
                            .lineSpacing(4)
                    }
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color(.systemGray6)))
                }
            }
        )
    }

    private func photoCard(image: UIImage, label: String, dateStr: String) -> some View {
        VStack(spacing: 6) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(maxWidth: .infinity)
                .aspectRatio(3/4, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color(.systemGray4), lineWidth: 0.5))
            Text(L(label))
                .font(.system(size: 13, weight: .semibold))
            Text(Self.formatPhotoDate(dateStr))
                .font(.system(size: 11))
                .foregroundColor(.secondary)
        }
    }

    // MARK: Signature Section

    private var signatureSectionView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Confirm your decision")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .padding(.top, 4)
                Text("Sign below to confirm you want to cancel your Lightly subscription.")
                    .font(.system(size: 14))
                    .foregroundColor(.secondary)
                    .lineSpacing(3)
            }

            ZStack(alignment: .topTrailing) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14)
                        .fill(Color(.systemGray6))
                    RoundedRectangle(cornerRadius: 14)
                        .strokeBorder(
                            signatureLines.isEmpty ? Color(.systemGray4) : Color(.systemGray3),
                            lineWidth: 1
                        )
                    if signatureLines.isEmpty {
                        Text("Sign here")
                            .font(.system(size: 14))
                            .foregroundColor(Color(.systemGray3))
                    }
                    SignatureCanvasView(lines: $signatureLines)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                }
                .frame(height: 130)

                if !signatureLines.isEmpty {
                    Button { signatureLines = [] } label: {
                        Text("Clear")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule()
                                    .fill(Color(.systemBackground))
                                    .shadow(color: .black.opacity(0.08), radius: 4, x: 0, y: 2)
                            )
                    }
                    .buttonStyle(.plain)
                    .padding(8)
                }
            }
        }
    }

    // MARK: Buttons

    private var buttonSectionView: some View {
        VStack(spacing: 10) {
            Button { dismiss() } label: {
                Text("Keep My Journey")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 17)
                    .background(
                        RoundedRectangle(cornerRadius: 16)
                            .fill(Color.appInk)
                    )
            }

            Button { onConfirmCancel() } label: {
                Text("I don't want to lose weight")
                    .font(.system(size: 14))
                    .foregroundColor(isSigned ? Color(.systemGray) : Color(.systemGray4))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .disabled(!isSigned)
        }
    }

    // MARK: Helpers

    private static func loadProgressPhotos() -> [(dateStr: String, image: UIImage)] {
        let fm = FileManager.default
        let docsURL = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let files = try? fm.contentsOfDirectory(at: docsURL, includingPropertiesForKeys: nil) else { return [] }
        return files
            .filter { $0.lastPathComponent.hasPrefix("progress-") && $0.pathExtension == "jpg" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { url -> (String, UIImage)? in
                let nameWithoutExt = url.deletingPathExtension().lastPathComponent
                let dateStr = nameWithoutExt.replacingOccurrences(of: "progress-", with: "")
                guard let img = UIImage(contentsOfFile: url.path) else { return nil }
                return (dateStr, img)
            }
    }

    private static func formatPhotoDate(_ dateStr: String) -> String {
        let input = DateFormatter()
        input.dateFormat = "yyyy-MM-dd"
        guard let date = input.date(from: dateStr) else { return dateStr }
        return LocalizedCalendar.shortMonthDay(date)
    }
}

// MARK: - Feedback Sheet (Report a Problem / Request a Feature)

enum FeedbackKind: String, Identifiable {
    case problem, feature

    var id: String { rawValue }
    var apiType: String { rawValue }

    // `apiType` above stays English (it's the wire value); everything below is
    // display text and is localized here, at the point of use.
    var title: String {
        self == .problem ? String(localized: "Report a Problem")
                         : String(localized: "Request a Feature")
    }
    var heading: String {
        self == .problem ? String(localized: "What went wrong?")
                         : String(localized: "What would you like us to build?")
    }
    var subheading: String {
        self == .problem
            ? String(localized: "Describe the issue in as much detail as you can.")
            : String(localized: "Describe your idea in as much detail as you like.")
    }
    var placeholder: String {
        self == .problem
            ? String(localized: "e.g. The app crashed when I opened the calendar...")
            : String(localized: "e.g. I'd love a weekly summary of my progress...")
    }
    var successTitle: String {
        self == .problem ? String(localized: "Report Sent!")
                         : String(localized: "Request Submitted!")
    }
    var submitTitle: String {
        self == .problem ? String(localized: "Send Report") : String(localized: "Submit")
    }
}

struct FeedbackSheet: View {
    let kind: FeedbackKind

    @State private var text        = ""
    @State private var submitting  = false
    @State private var submitted   = false
    @State private var errorMessage: String? = nil
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            ZStack {
                Text(kind.title)
                    .font(.system(size: 16, weight: .semibold))
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16))
                        .foregroundColor(.primary)
                        .padding(.trailing, 20)
                }
            }
            .frame(height: 52)
            .overlay(alignment: .bottom) { Divider() }

            if submitted {
                successView
            } else {
                formView
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .alert("Couldn't Send", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Form

    private var formView: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(kind.heading)
                    .font(.system(size: 16, weight: .semibold))
                Text(kind.subheading)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
            }
            .padding(.top, 28)
            .padding(.bottom, 16)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.systemGray6))
                if text.isEmpty {
                    Text(kind.placeholder)
                        .font(.system(size: 15))
                        .foregroundColor(Color(.placeholderText))
                        .padding(.horizontal, 14)
                        .padding(.top, 14)
                }
                TextEditor(text: $text)
                    .font(.system(size: 15))
                    .frame(minHeight: 160)
                    .padding(10)
                    .scrollContentBackground(.hidden)
                    .focused($focused)
                    .disabled(submitting)
            }

            Spacer(minLength: 16)

            Button { submit() } label: {
                HStack(spacing: 8) {
                    if submitting { ProgressView().tint(.white) }
                    Text(submitting ? L("Sending...") : kind.submitTitle)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.appOnInk)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    RoundedRectangle(cornerRadius: 14)
                        .fill(isEmpty || submitting ? Color(.systemGray4) : Color.appInk)
                )
            }
            .disabled(isEmpty || submitting)
            .padding(.bottom, 36)
            .padding(.top, 12)
        }
        .padding(.horizontal, 20)
        .onAppear { focused = true }
    }

    // MARK: Success

    private var successView: some View {
        VStack(spacing: 0) {
            Spacer()

            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.12))
                    .frame(width: 96, height: 96)
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundColor(.green)
            }

            VStack(spacing: 8) {
                Text(kind.successTitle)
                    .font(.system(size: 22, weight: .bold))
                    .padding(.top, 20)
                Text("Thank you for helping improve Lightly.")
                    .font(.system(size: 15))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }

            Spacer()

            Button { dismiss() } label: {
                Text("Done")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 36)
        }
    }

    // MARK: Submit

    private func submit() {
        let message = text.trimmingCharacters(in: .whitespaces)
        guard !message.isEmpty, !submitting else { return }
        submitting = true
        focused = false
        Task {
            do {
                try await LightAPI.shared.submitFeedback(type: kind.apiType, message: message)
                await MainActor.run {
                    submitting = false
                    withAnimation(.easeInOut(duration: 0.3)) { submitted = true }
                }
            } catch {
                await MainActor.run {
                    submitting = false
                    errorMessage = String(localized: "We couldn't send that. Please check your connection and try again.")
                }
            }
        }
    }
}

// MARK: - Edit Name Sheet

struct EditNameSheet: View {
    @State private var nameText: String
    let onSave: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    init(name: String, onSave: @escaping (String) -> Void) {
        _nameText = State(initialValue: name)
        self.onSave = onSave
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Your Name")
                    .font(.system(size: 16, weight: .semibold))
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16))
                        .foregroundColor(.primary)
                        .padding(.trailing, 20)
                }
            }
            .frame(height: 52)
            .overlay(alignment: .bottom) { Divider() }

            VStack(alignment: .leading, spacing: 8) {
                Text("Name")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                TextField("Enter your name", text: $nameText)
                    .font(.system(size: 17))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(Color(.systemGray6))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .focused($focused)
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)

            Spacer()

            Button {
                onSave(nameText.trimmingCharacters(in: .whitespaces))
            } label: {
                Text("Save")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 36)
            .padding(.top, 12)
        }
        .presentationDetents([.height(280)])
        .onAppear { focused = true }
    }
}

// MARK: - Edit Goal Weight Sheet

struct EditGoalWeightSheet: View {
    @State private var tempGoalKg: Double
    @State private var unitIndex: Int   // 0=lb 1=kg
    let onSave: (Double) -> Void
    @Environment(\.dismiss) private var dismiss

    init(goalWeightKg: Double, onSave: @escaping (Double) -> Void) {
        _tempGoalKg = State(initialValue: goalWeightKg)
        // Open on the user's chosen unit rather than always pounds.
        _unitIndex = State(initialValue: WeightFormat.isImperial ? 0 : 1)
        self.onSave = onSave
    }

    private var isImperial: Bool { unitIndex == 0 }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Goal Weight")
                    .font(.system(size: 16, weight: .semibold))
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }
                        .font(.system(size: 16))
                        .foregroundColor(.primary)
                        .padding(.trailing, 20)
                }
            }
            .frame(height: 52)
            .overlay(alignment: .bottom) { Divider() }

            VStack(spacing: 16) {
                UnitToggle(options: ["lb", "kg"], selectedIndex: $unitIndex)

                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(decimalString(isImperial ? tempGoalKg * WeightFormat.kgToLbs : tempGoalKg))
                        .font(.system(size: 64, weight: .bold))
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.08),
                                   value: isImperial ? tempGoalKg * WeightFormat.kgToLbs : tempGoalKg)
                    Text(L(isImperial ? "lb" : "kg"))
                        .font(.system(size: 18))
                        .foregroundColor(.secondary)
                }

                WeightRulerView(
                    weightValue: Binding(
                        get: { isImperial ? tempGoalKg * WeightFormat.kgToLbs : tempGoalKg },
                        set: { v in tempGoalKg = isImperial ? v / WeightFormat.kgToLbs : v }
                    )
                )
                .padding(.horizontal, -20)
            }
            .padding(.horizontal, 20)
            .padding(.top, 28)

            Spacer()

            Button { onSave(tempGoalKg) } label: {
                Text("Save")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Color.appInk))
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 36)
            .padding(.top, 12)
        }
        .presentationDetents([.medium])
    }
}

#Preview {
    ContentView()
}
