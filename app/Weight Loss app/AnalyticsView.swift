//
//  AnalyticsView.swift
//  Light: Weight Loss Tracker
//
//  The Progress tab. Extracted from `ContentView.swift` when it grew past the
//  point where it belonged inside a 2,800-line file.
//
//  What was here before: a chart of raw daily weigh-ins, and four cards showing
//  the same "weight change" figure over four different windows. It never
//  answered any question a person actually has — am I on track, when will I get
//  there, is this a plateau or just noise, am I even logging consistently — and
//  when there wasn't enough data it invented two points from the start weight so
//  the chart would never look empty.
//
//  The rebuild follows two rules from `Insights.swift`: smooth before you judge,
//  and never fabricate. The trend line is the primary series and the raw
//  readings are demoted to faint dots, so the user can *see* that the scatter is
//  noise and the direction is real. Anything the data can't support says so and
//  explains what would unlock it.
//

import SwiftUI
import Charts

// MARK: - Chart point

private struct WeightDataPoint: Identifiable {
    let id = UUID()
    let date: Date
    let displayWeight: Double
    let isTrend: Bool
}

// MARK: - Analytics

struct AnalyticsView: View {
    @AppStorage("startWeightKg")    private var startWeightKg:   Double = 0
    @AppStorage("currentWeightKg")  private var currentWeightKg: Double = 0
    @AppStorage("goalWeightKg")     private var goalWeightKg:    Double = 0
    @AppStorage("weightHistoryCSV") private var weightHistoryCSV = ""
    @AppStorage("weightLogDatesCSV") private var weightLogDatesCSV = ""

    @State private var selectedPeriod = 1          // 0=Week 1=Month 2=All
    @State private var selectedDate: Date? = nil
    @State private var showUpdateWeight = false
    @State private var photoDateKey: String? = nil

    private let cal = Calendar.current

    private var insights: Insights { Insights.current() }

    // MARK: Series

    private var cutoff: Date {
        switch selectedPeriod {
        case 0:  return cal.date(byAdding: .day, value: -7,  to: Date())!
        case 1:  return cal.date(byAdding: .day, value: -30, to: Date())!
        default: return .distantPast
        }
    }

    /// Raw weigh-ins in the window — the noisy truth.
    private var rawPoints: [WeightDataPoint] {
        insights.input.history
            .filter { $0.date >= cutoff }
            .map { WeightDataPoint(date: $0.date, displayWeight: WeightFormat.display($0.kg), isTrend: false) }
    }

    /// The smoothed line. Only drawn once smoothing means something — below that
    /// it would just be the raw points redrawn with a different colour, implying
    /// a confidence the data doesn't have.
    private var trendPoints: [WeightDataPoint] {
        guard insights.input.history.count >= 3 else { return [] }
        return insights.trend
            .filter { $0.date >= cutoff }
            .map { WeightDataPoint(date: $0.date, displayWeight: WeightFormat.display($0.kg), isTrend: true) }
    }

    private var hasChart: Bool { rawPoints.count >= 2 }

    /// Y range covering the data *and* the goal line, so the goal never sits
    /// off-screen. Padded, not zero-based — a zero-based axis for a 180 lb
    /// person compresses months of work into a flat line.
    private var yRange: ClosedRange<Double> {
        var values = rawPoints.map(\.displayWeight)
        if goalWeightKg > 0, !values.isEmpty {
            let goal = WeightFormat.display(goalWeightKg)
            // Only stretch to the goal when it's close enough to be a useful
            // reference; a 60 lb goal gap would flatten everything else.
            if let lo = values.min(), abs(lo - goal) < (values.max()! - lo) + 25 {
                values.append(goal)
            }
        }
        let lo = values.min() ?? 0
        let hi = values.max() ?? 100
        let pad = max((hi - lo) * 0.25, 2)
        return (lo - pad)...(hi + pad)
    }

    private var scrubbed: WeightDataPoint? {
        guard let selectedDate else { return nil }
        return rawPoints.min {
            abs($0.date.timeIntervalSince(selectedDate)) < abs($1.date.timeIntervalSince(selectedDate))
        }
    }

    // MARK: Body

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: Spacing.lg) {
                header
                    .padding(.horizontal, Spacing.lg)

                HeadlineInsightCard(insights: insights)
                    .padding(.horizontal, Spacing.md)

                chartCard
                    .padding(.horizontal, Spacing.md)

                if let plateau = insights.plateau {
                    PlateauCard(days: plateau.days)
                        .padding(.horizontal, Spacing.md)
                }

                insightGrid
                    .padding(.horizontal, Spacing.md)

                if ProgressPhotos.count >= 1 {
                    PhotoTimeline(onSelect: { photoDateKey = $0 })
                }

                MilestoneLog()
                    .padding(.horizontal, Spacing.md)

                Spacer(minLength: Spacing.lg)
            }
            .padding(.top, Spacing.sm)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .sheet(isPresented: $showUpdateWeight) {
            UpdateWeightSheet(currentWeightKg: currentWeightKg) { newKg, photo in
                WeightLogger.log(kg: newKg, photo: photo)
                showUpdateWeight = false
            }
        }
        .sheet(item: Binding(
            get: { photoDateKey.map(PhotoKey.init) },
            set: { photoDateKey = $0?.value }
        )) { key in
            PhotoViewer(dateKey: key.value)
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            // Matches the tab label rather than inventing a second name for the
            // same place. Replaces the greeting that used to head this tab and
            // Calendar identically, so neither had a title of its own.
            Text("Analytics")
                .font(.system(size: 28, weight: .bold))
            Spacer()
            Menu {
                Button("Week")  { selectedPeriod = 0 }
                Button("Month") { selectedPeriod = 1 }
                Button("All")   { selectedPeriod = 2 }
            } label: {
                HStack(spacing: 4) {
                    Text(L(["Week", "Month", "All"][selectedPeriod]))
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(.systemGray6)))
                .foregroundColor(.primary)
            }
        }
    }

    // MARK: Chart

    private var chartCard: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            chartHeader

            if hasChart {
                chart
                    .frame(height: 200)
                legend
            } else {
                ChartEmptyState(logCount: insights.input.history.count) {
                    showUpdateWeight = true
                }
            }
        }
        .cardStyle()
    }

    private var chartHeader: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Weight trend")
                    .font(.system(size: 17, weight: .bold))
                // Fixed height so scrubbing never reflows the card.
                Group {
                    if let point = scrubbed {
                        HStack(spacing: 4) {
                            Text(verbatim: decimalString(point.displayWeight))
                                .font(.system(size: 13, weight: .semibold))
                            Text(verbatim: "·").foregroundColor(.secondary)
                            Text(LocalizedCalendar.numericMonthDay(point.date))
                                .font(.system(size: 13))
                                .foregroundColor(.secondary)
                        }
                    } else if let rate = insights.ratePerWeekKg {
                        HStack(spacing: 4) {
                            Image(systemName: rate >= 0 ? "arrow.down.right" : "arrow.up.right")
                                .font(.system(size: 10, weight: .bold))
                            Text(WeightFormat.rateString(perWeekKg: rate))
                                .font(.system(size: 12, weight: .medium))
                        }
                        .foregroundColor(rate >= 0 ? .appAccent : .appNeutral)
                    } else {
                        Text(verbatim: " ").font(.system(size: 12))
                    }
                }
                .frame(height: 18, alignment: .leading)
            }
            Spacer()
        }
    }

    private var chart: some View {
        Chart {
            // Goal line. The single most useful reference on the chart, and it
            // was never drawn — the user could see their weight but not what
            // they were aiming at.
            if goalWeightKg > 0 {
                RuleMark(y: .value("Goal", WeightFormat.display(goalWeightKg)))
                    .foregroundStyle(Color.appAccent.opacity(0.5))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text(LFormat("Goal %@", WeightFormat.string(goalWeightKg)))
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.appAccent)
                    }
            }

            if let point = scrubbed {
                RuleMark(x: .value("Date", point.date))
                    .foregroundStyle(Color(.systemGray3))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }

            // Raw readings, deliberately faint. Showing them at all is the
            // point: the user sees the scatter *and* sees that the trend
            // ignores it, which is the lesson that stops a two-pound water
            // bounce from reading as failure.
            ForEach(rawPoints) { point in
                PointMark(x: .value("Date", point.date),
                          y: .value("Weight", point.displayWeight))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .symbolSize(scrubbed?.id == point.id ? 70 : 26)
            }

            ForEach(trendPoints) { point in
                AreaMark(x: .value("Date", point.date),
                         yStart: .value("Base", yRange.lowerBound),
                         yEnd: .value("Weight", point.displayWeight))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(colors: [Color.appAccent.opacity(0.28),
                                                Color.appAccent.opacity(0.02)],
                                       startPoint: .top, endPoint: .bottom)
                    )

                LineMark(x: .value("Date", point.date),
                         y: .value("Weight", point.displayWeight))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(Color.appAccent)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
            }
        }
        .chartYScale(domain: yRange)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { value in
                AxisValueLabel {
                    if let date = value.as(Date.self) {
                        Text(LocalizedCalendar.numericMonthDay(date))
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }
                AxisGridLine().foregroundStyle(Color.clear)
                AxisTick().foregroundStyle(Color.clear)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) {
                        Text(verbatim: "\(Int(v))")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                }
                AxisGridLine().foregroundStyle(Color(.systemGray5).opacity(0.5))
                AxisTick().foregroundStyle(Color.clear)
            }
        }
        .chartXSelection(value: $selectedDate)
    }

    private var legend: some View {
        HStack(spacing: Spacing.md) {
            HStack(spacing: 5) {
                Capsule().fill(Color.appAccent).frame(width: 14, height: 3)
                Text("Trend").font(.system(size: 11)).foregroundColor(.secondary)
            }
            HStack(spacing: 5) {
                Circle().fill(Color.secondary.opacity(0.35)).frame(width: 5, height: 5)
                Text("Daily weigh-ins").font(.system(size: 11)).foregroundColor(.secondary)
            }
            Spacer()
        }
    }

    // MARK: Insight grid

    private var insightGrid: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            Text("Your numbers")
                .font(.system(size: 17, weight: .bold))

            LazyVGrid(columns: [GridItem(.flexible(), spacing: Spacing.sm),
                                GridItem(.flexible(), spacing: Spacing.sm)],
                      spacing: Spacing.sm) {

                InsightTile(
                    icon: "arrow.down.right", tint: .appAccent,
                    title: L("Total lost"),
                    // A flat "0.0 lbs" on day one is the same demotivating zero
                    // the old percentage ring showed, just smaller. Until the
                    // scale has actually moved, say what unlocks it instead.
                    value: totalChangeValue,
                    caption: (insights.totalChangeKg ?? 0) >= 0
                        ? L("since you started") : L("gained since start"),
                    lockedHint: insights.input.history.count <= 1
                        ? L("Log again to see your change")
                        : L("Log a weight to start")
                )

                InsightTile(
                    icon: "speedometer", tint: .appAccent,
                    title: L("Weekly pace"),
                    value: insights.ratePerWeekKg.map { WeightFormat.string(abs($0)) },
                    caption: L("per week"),
                    lockedHint: L("Needs 2 weeks of logs")
                )

                InsightTile(
                    icon: "flag.checkered", tint: .appAccent,
                    title: L("Goal date"),
                    value: insights.projectedGoalDate.map { LocalizedCalendar.shortMonthDay($0) },
                    caption: paceCaption,
                    lockedHint: L("Needs a steady trend")
                )

                InsightTile(
                    icon: "target", tint: .appAccent,
                    title: L("To go"),
                    value: insights.remainingKg.map { WeightFormat.string($0) },
                    caption: insights.goalProgress.map { percentString($0) + " " + L("complete") } ?? L("to goal"),
                    lockedHint: L("Set a goal weight")
                )

                InsightTile(
                    icon: "checkmark.circle", tint: .appAccent,
                    title: L("Consistency"),
                    value: insights.consistency.map { percentString($0) },
                    caption: L("of the last 30 days"),
                    lockedHint: L("Needs a week of history")
                )

                InsightTile(
                    icon: "flame", tint: .orange,
                    title: L("Longest streak"),
                    value: insights.longestStreak > 0 ? LFormat("%lld days", insights.longestStreak) : nil,
                    caption: LFormat("now: %lld days", insights.currentStreak),
                    lockedHint: L("Log two days in a row")
                )

                InsightTile(
                    icon: "trophy", tint: .appAccent,
                    title: L("Best week"),
                    value: insights.bestWeekLossKg.map { WeightFormat.string($0) },
                    caption: L("your record 7 days"),
                    lockedHint: L("Needs 2 weeks of logs")
                )

                InsightTile(
                    icon: "heart.text.square", tint: .appAccent,
                    title: L("BMI"),
                    value: insights.bmi.map { decimalString($0) },
                    caption: insights.bmiCategory.map { L($0.rawValue) } ?? L("body mass index"),
                    lockedHint: L("Syncing your profile")
                )
            }
        }
    }

    /// `nil` until the weight has actually moved, so the tile teaches rather
    /// than reporting a zero.
    private var totalChangeValue: String? {
        guard let change = insights.totalChangeKg, abs(change) > 0.05 else { return nil }
        return WeightFormat.string(abs(change))
    }

    private var paceCaption: String {
        guard let ahead = insights.daysAheadOfPlan else { return L("at your current pace") }
        if ahead >= 3  { return LFormat("%lld days ahead of plan", ahead) }
        if ahead <= -3 { return LFormat("%lld days behind plan", -ahead) }
        return L("right on plan")
    }
}

/// `sheet(item:)` needs an `Identifiable`; a bare date-key string isn't one.
private struct PhotoKey: Identifiable {
    let value: String
    var id: String { value }
    init(_ value: String) { self.value = value }
}

// MARK: - Headline

/// One sentence at the top of the tab, chosen by `Insights.headline`.
///
/// Ranked by what actually changes behaviour: being ahead of the plan the user
/// committed to beats a bare projection, a projection beats a rate, and a
/// detected plateau outranks everything because that's the moment they're
/// deciding whether to quit.
struct HeadlineInsightCard: View {
    let insights: Insights

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.sm) {
            RoundedRectangle(cornerRadius: 2)
                .fill(Color.appAccent)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 3) {
                Text(eyebrow)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.appAccent)
                    .tracking(1)
                Text(sentence)
                    .font(.system(size: 15, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .fill(Color.appAccent.opacity(0.07))
        )
    }

    private var eyebrow: String {
        switch insights.headline {
        case .plateau:      return L("WHAT'S HAPPENING")
        case .goalReached:  return L("GOAL REACHED")
        case .earlyDays:    return L("GETTING STARTED")
        default:            return L("YOUR PROGRESS")
        }
    }

    private var sentence: String {
        switch insights.headline {
        case .goalReached:
            return L("You've reached your goal weight. Everything from here is about keeping it.")
        case .plateau(let days):
            return LFormat("Your weight has held steady for %lld days. That's a normal part of losing weight, not a sign it stopped working.", days)
        case .aheadOfPlan(let days):
            return LFormat("You're %lld days ahead of the goal date you set. Whatever you're doing is working.", days)
        case .behindPlan(let days):
            return LFormat("You're tracking about %lld days behind your goal date. Small and steady still gets you there.", days)
        case .projection(let date, _):
            return LFormat("At your current pace you'll reach your goal around %@.",
                           LocalizedCalendar.shortMonthDay(date))
        case .rate(let perWeekKg):
            return LFormat("You're losing about %@ — a healthy, sustainable pace.",
                           WeightFormat.rateString(perWeekKg: perWeekKg))
        case .consistency(let logged, let window):
            return LFormat("You've logged %1$lld of the last %2$lld days. Consistency is the part you control.",
                           logged, window)
        case .earlyDays(let needed):
            return LFormat("Log %lld more days and your trend line unlocks — that's the number that actually tracks fat loss.", needed)
        }
    }
}

// MARK: - Plateau

/// Only appears when a stall is real. Explaining it is the whole point: a
/// stalled scale is the most common moment someone deletes a weight app, and it
/// is usually water retention rather than stopped fat loss.
struct PlateauCard: View {
    let days: Int

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: 6) {
                Image(systemName: "pause.circle.fill")
                    .font(.system(size: 14))
                    .foregroundColor(.appNeutral)
                Text(LFormat("%lld days without a change", days))
                    .font(.system(size: 15, weight: .semibold))
            }
            Text("Fat loss doesn't show up smoothly. Your body holds water while it releases fat, so the scale stays flat and then drops several days' worth at once. As long as your habits haven't changed, this is the part that comes before a drop.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
        }
        .cardStyle()
    }
}

// MARK: - Insight tile

/// One metric.
///
/// The locked state matters as much as the filled one. The old cards rendered a
/// missing value as "—" inside green success chrome with a downward arrow,
/// which read as "you lost nothing" rather than "there isn't enough data yet".
/// Here an empty tile is visually quiet and says exactly what would fill it.
struct InsightTile: View {
    let icon: String
    let tint: Color
    let title: String
    let value: String?
    let caption: String
    let lockedHint: String

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Circle()
                    .fill(value == nil ? Color(.systemGray6) : tint.opacity(0.13))
                    .frame(width: 32, height: 32)
                Image(systemName: value == nil ? "lock" : icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(value == nil ? .secondary : tint)
            }

            Text(title)
                .font(.system(size: 11))
                .foregroundColor(.secondary)

            if let value {
                Text(value)
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text(caption)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(lockedHint)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
        .cardStyle(padding: Spacing.md)
    }
}

// MARK: - Chart empty state

/// What the chart shows before there's a chart.
///
/// The old code silently fabricated two data points from the start weight so the
/// canvas would never look bare — which taught the user that the app makes
/// numbers up. Saying "one more log and this becomes real" is both honest and a
/// clearer call to action.
struct ChartEmptyState: View {
    let logCount: Int
    let onLog: () -> Void

    var body: some View {
        VStack(spacing: Spacing.sm) {
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 30))
                .foregroundColor(Color(.systemGray3))
            Text(logCount == 0 ? "No weigh-ins yet" : "One more weigh-in")
                .font(.system(size: 15, weight: .semibold))
            Text(logCount == 0
                 ? "Log your weight and your chart starts here."
                 : "Two points make a line. Log again tomorrow and your trend begins.")
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button {
                Haptics.impact(.light)
                onLog()
            } label: {
                Text("Log weight")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.appOnInk)
                    .padding(.horizontal, Spacing.lg)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(Color.appInk))
            }
            .padding(.top, Spacing.xxs)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.xl)
    }
}

// MARK: - Photo timeline

/// Every progress photo, oldest to newest.
///
/// Thumbnails are decoded at display size — the previous loader read every photo
/// at full resolution, which was survivable for the two-photo cancel sheet and
/// would not be for a scroller.
struct PhotoTimeline: View {
    let onSelect: (String) -> Void

    @State private var keys: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.sm) {
            HStack(spacing: 6) {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                Text("Photo timeline")
                    .font(.system(size: 17, weight: .bold))
                Spacer()
                Text(LFormat("%lld photos", keys.count))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .padding(.horizontal, Spacing.md)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.xs) {
                    ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                        PhotoThumb(dateKey: key,
                                   badge: index == 0 ? L("Then")
                                        : (index == keys.count - 1 ? L("Now") : nil))
                            .onTapGesture {
                                Haptics.impact(.light)
                                onSelect(key)
                            }
                    }
                }
                .padding(.horizontal, Spacing.md)
            }
        }
        .onAppear { keys = ProgressPhotos.allDateKeys() }
    }
}

private struct PhotoThumb: View {
    let dateKey: String
    let badge: String?

    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .fill(Color(.systemGray6))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 92, height: 122)
            .clipShape(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            .overlay(alignment: .topLeading) {
                if let badge {
                    Text(badge)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.black.opacity(0.5)))
                        .padding(6)
                }
            }

            if let date = WeightHistory.date(fromKey: dateKey) {
                Text(LocalizedCalendar.shortMonthDay(date))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .task { image = ProgressPhotos.thumbnail(dateKey: dateKey, maxPixel: 200) }
    }
}

/// Full-screen viewer for one photo.
struct PhotoViewer: View {
    let dateKey: String
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            }

            VStack {
                HStack {
                    if let date = WeightHistory.date(fromKey: dateKey) {
                        Text(LocalizedCalendar.longDate(date))
                            .font(.system(size: 14, weight: .medium))
                            .foregroundColor(.white.opacity(0.8))
                    }
                    Spacer()
                    Button { dismiss() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundColor(.white)
                            .padding(9)
                            .background(Circle().fill(.white.opacity(0.18)))
                    }
                    .accessibilityLabel("Close")
                }
                .padding(Spacing.lg)
                Spacer()
            }
        }
        .task { image = ProgressPhotos.full(dateKey: dateKey) }
    }
}

// MARK: - Milestone log

/// The trophy case: every milestone earned, most recent first.
///
/// Achievements that vanish the moment their celebration is dismissed don't
/// accumulate into anything. A visible record of what you've already done is
/// what makes the next one feel worth having.
struct MilestoneLog: View {
    @State private var earned: [String] = []

    var body: some View {
        Group {
            if !earned.isEmpty {
                VStack(alignment: .leading, spacing: Spacing.sm) {
                    HStack(spacing: 6) {
                        Image(systemName: "rosette")
                            .font(.system(size: 13))
                            .foregroundColor(.secondary)
                        Text("Milestones")
                            .font(.system(size: 17, weight: .bold))
                    }

                    VStack(spacing: 0) {
                        ForEach(Array(earned.enumerated()), id: \.element) { index, id in
                            if index > 0 { Divider().padding(.leading, 42) }
                            HStack(spacing: Spacing.sm) {
                                ZStack {
                                    Circle().fill(Color.appAccentSoft).frame(width: 30, height: 30)
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.appAccent)
                                }
                                Text(Self.label(for: id))
                                    .font(.system(size: 14, weight: .medium))
                                Spacer()
                            }
                            .padding(.vertical, 9)
                        }
                    }
                    .cardStyle(padding: Spacing.md)
                }
            }
        }
        // Most recent first — the ledger stores achievement order.
        .onAppear { earned = Milestones.earned.reversed() }
    }

    /// Ledger ids are stable identifiers, not display text, so they're
    /// translated here rather than stored localized.
    static func label(for id: String) -> String {
        let parts = id.split(separator: "-", maxSplits: 1).map(String.init)
        let value = parts.count == 2 ? Int(parts[1]) : nil

        switch parts[0] {
        case "firstLog":     return L("First weigh-in logged")
        case "goalReached":  return L("Reached your goal weight")
        case "poundsLost":   return LFormat("%lld lbs lost", value ?? 0)
        case "goalPercent":  return LFormat("%lld%% of your goal", value ?? 0)
        case "streak":       return LFormat("%lld day streak", value ?? 0)
        case "month":        return LFormat("%lld months in", value ?? 0)
        case "bmi":          return LFormat("Reached %@ BMI range", L(parts.count == 2 ? parts[1] : ""))
        default:             return id
        }
    }
}
