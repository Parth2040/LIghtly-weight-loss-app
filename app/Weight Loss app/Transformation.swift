//
//  Transformation.swift
//  Light: Weight Loss Tracker
//
//  "Look how far you've come" — the single most motivating thing this app can
//  show anyone, and until now it lived in exactly one place: the sheet that
//  appears when you try to cancel your subscription. It was being used as a
//  retention weapon rather than a reason to open the app.
//
//  Two variants, because most users never take photos:
//
//  • **Photos** — the first and latest shot side by side, both whole, both
//    visible at once. Nothing else the app can render competes with seeing
//    yourself change.
//  • **Numbers** — deliberately not a consolation prize. Weight alone is an
//    abstraction, so a single start → goal track gives the change a *place* you
//    can see at a glance, and the day count reframes it as accumulated work
//    rather than a statistic.
//
//  Both share the same footprint and both are shareable, because a comparison
//  someone shows a friend is the strongest pride loop there is.
//

import SwiftUI

// MARK: - Card

/// The transformation card that appears on Home and Analytics.
struct TransformationCard: View {
    let startKg: Double
    let currentKg: Double
    let days: Int
    /// Home's hero already shows the total change at 52pt directly above this
    /// card, so repeating it here just makes the same number twice on one
    /// screen. Analytics has no hero, so it keeps it.
    var showDelta: Bool = true
    var onAddPhoto: (() -> Void)? = nil

    @State private var pair = ProgressPhotos.pair
    @State private var beforeImage: UIImage?
    @State private var afterImage: UIImage?
    @State private var showShare = false

    private var changeKg: Double { startKg - currentKg }
    private var hasPhotos: Bool { beforeImage != nil && afterImage != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            header

            if let beforeImage, let afterImage, let pair {
                SideBySideComparison(before: beforeImage, after: afterImage)

                // Dates only — the "Then"/"Now" labels already sit on the photos
                // themselves. Repeating them here was saying the same word twice,
                // six points apart.
                HStack {
                    photoDate(pair.firstKey)
                    Spacer()
                    photoDate(pair.latestKey)
                }
            } else {
                NumbersComparison(startKg: startKg, currentKg: currentKg, showDelta: showDelta)

                if let onAddPhoto {
                    Button {
                        Haptics.impact(.light)
                        onAddPhoto()
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "camera.fill").font(.system(size: 12, weight: .semibold))
                            // Leading-aligned, and given the whole remaining
                            // width. The `Spacer()` this replaces sized the text
                            // to its own ideal width, so a wrapped second line
                            // floated inside a box whose edges nothing else on
                            // the row shared — it read as accidentally centred.
                            // A row is an icon, a label and a chevron; the label
                            // starts where every other label on the row starts.
                            Text(ProgressPhotos.count == 1
                                 ? "Add one more photo to unlock your comparison"
                                 : "Add a photo to see the difference")
                                .font(.system(size: 13, weight: .medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundColor(.appAccent)
                        .padding(.vertical, Spacing.sm)
                        .padding(.horizontal, Spacing.sm)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                .fill(Color.appAccent.opacity(0.09))
                        )
                    }
                }
            }
        }
        .cardStyle()
        .onAppear(perform: loadPhotos)
        .sheet(isPresented: $showShare) {
            ShareProgressSheet(startKg: startKg, currentKg: currentKg, days: days,
                               before: beforeImage, after: afterImage)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: hasPhotos ? "photo.on.rectangle.angled" : "chart.bar.fill")
                .font(.system(size: 13))
                .foregroundColor(.appAccent)
            Text("Your transformation")
                .font(.system(size: 15, weight: .semibold))
            Spacer()
            if days > 0 {
                Text(LFormat("%lld days", days))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.secondary)
            }
            Button {
                Haptics.impact(.light)
                showShare = true
            } label: {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .accessibilityLabel("Share your progress")
        }
    }

    @ViewBuilder
    private func photoDate(_ dateKey: String) -> some View {
        if let date = WeightHistory.date(fromKey: dateKey) {
            Text(LocalizedCalendar.shortMonthDay(date))
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
        }
    }

    /// Thumbnails, not full images — this card sits inside a scroll view and may
    /// be on screen alongside a chart and a photo timeline.
    private func loadPhotos() {
        pair = ProgressPhotos.pair
        guard let pair else { return }
        beforeImage = ProgressPhotos.thumbnail(dateKey: pair.firstKey, maxPixel: 700)
        afterImage  = ProgressPhotos.thumbnail(dateKey: pair.latestKey, maxPixel: 700)
    }
}

// MARK: - Before / after pair

/// The two photos next to each other, both visible at once.
///
/// This was a drag-to-reveal slider, which is the shape everyone knows from
/// renovation posts. Two things were wrong with it here. A slider shows one
/// photo at a time, so the comparison happens in memory rather than in front of
/// you — and the whole point is letting someone see both and judge for
/// themselves. Worse, it forced a portrait phone photo into one short landscape
/// band: a 941×1672 body shot rendered in a 370×300 frame kept about a third of
/// the picture and cut the head off the top.
///
/// **The frame follows the photos, not the other way round.** The pair's most
/// portrait aspect ratio becomes the frame's, so an ordinary phone photo is
/// shown whole with no crop at all; the clamp only stops an extreme panorama
/// from producing a card taller than the screen. A photo shorter than the frame
/// gets a centre crop on its width, which keeps a body centred.
struct SideBySideComparison: View {
    let before: UIImage
    let after: UIImage

    /// 2pt, not a gap: the two photos read as one object with a seam, which is
    /// what makes the eye traverse them as a single comparison.
    private static let seam: CGFloat = 2

    /// Portrait-most of the pair, so neither photo is cropped vertically.
    /// Clamped: `0.5` still allows a very tall phone photo, `1.1` keeps two
    /// landscape shots from spreading into a squat strip.
    private var aspect: CGFloat {
        let ratios = [before, after].map { $0.size.width / max($0.size.height, 1) }
        return min(max(ratios.min() ?? 0.75, 0.5), 1.1)
    }

    var body: some View {
        GeometryReader { geo in
            let side = (geo.size.width - Self.seam) / 2
            HStack(spacing: Self.seam) {
                photo(before, tag: L("Then"), width: side)
                photo(after,  tag: L("Now"),  width: side)
            }
        }
        // Height is driven by the width the card gives us, via the pair's own
        // aspect ratio — an aspectRatio on the container rather than a hardcoded
        // 300, which is what cropped everything before.
        .aspectRatio(aspect * 2, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel("Before and after comparison")
    }

    private func photo(_ image: UIImage, tag: String, width: CGFloat) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: width, height: width / aspect)
            .clipped()
            .overlay(alignment: .topLeading) {
                // A short scrim under the chip: on a bright photo the capsule
                // alone doesn't separate the label from what's behind it.
                LinearGradient(colors: [.black.opacity(0.35), .black.opacity(0)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 54)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topLeading) { chip(tag).padding(9) }
    }

    /// Always-dark chips: they sit on a photograph, not on a theme surface, so
    /// literal black/white is correct here rather than the `Theme.swift` roles.
    private func chip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(.black.opacity(0.45)))
    }
}

// MARK: - Numbers comparison

/// The fallback when there aren't two photos — which is most people, most of the
/// time, so it gets the same care as the photo variant rather than being a
/// stripped-down placeholder.
///
/// **One bar, not two.** This drew a "Then" bar and a "Now" bar stacked, which
/// looked like a comparison and wasn't one: the "Then" bar was scaled against
/// the start weight, so it was *always* full. A bar pinned at 100% for every
/// user on every day carries no information — it's a grey rule that costs a row
/// of height and makes the reader work out that the only real signal is the
/// second bar being slightly shorter than the first.
///
/// What replaces it is the journey itself: a single track running from the
/// start weight to the goal, filled to where the user is now. Same footprint,
/// and now every part of it says something — the fill is progress, the gap is
/// what's left, and all three numbers (start, current, goal) are labelled where
/// they actually sit on the line instead of floating next to bars.
///
/// With no usable goal there is nothing to scale against, so it drops to a plain
/// then → now readout rather than inventing an axis.
struct NumbersComparison: View {
    let startKg: Double
    let currentKg: Double
    var showDelta: Bool = true

    @AppStorage("goalWeightKg") private var goalWeightKg: Double = 0

    private var changeKg: Double { startKg - currentKg }
    private var isLoss: Bool { changeKg >= 0 }
    private var moveColor: Color { isLoss ? .appAccent : .appNeutral }

    /// How far along the start → goal line the user is, `0…1`.
    ///
    /// Signed division, so it works for a goal above the start weight (someone
    /// gaining) as well as below it. `nil` when there's no goal to measure
    /// against — the bar would be a picture of nothing.
    private var progress: Double? {
        guard goalWeightKg > 0, abs(goalWeightKg - startKg) > 0.05 else { return nil }
        return min(1, max(0, (currentKg - startKg) / (goalWeightKg - startKg)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.md) {
            if showDelta {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: isLoss ? "arrow.down" : "arrow.up")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundColor(moveColor)
                    Text(WeightFormat.number(abs(changeKg)))
                        .font(.system(size: 44, weight: .bold))
                        .foregroundColor(moveColor)
                        .contentTransition(.numericText())
                    Text(WeightFormat.unitLabel)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundColor(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(WeightFormat.deltaString(changeKg))
            }

            if let progress {
                journey(progress)
            } else {
                thenNow
            }
        }
    }

    // MARK: Journey bar

    private func journey(_ progress: Double) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            // Current weight sits above the track it describes, with its label
            // beside it rather than pushed apart by a `Spacer()`. Flushed right
            // it landed directly over the "Goal" endpoint below, and two large
            // numbers stacked in the same column read for a moment as the same
            // end of the line.
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Now")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(verbatim: WeightFormat.string(currentKg))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(moveColor)
                    .contentTransition(.numericText())
                Spacer()
            }

            track(progress)

            HStack(alignment: .firstTextBaseline) {
                endpoint(L("Then"), kg: startKg, alignment: .leading)
                Spacer()
                endpoint(L("Goal"), kg: goalWeightKg, alignment: .trailing)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress toward goal")
        // `verbatim` because the two halves are already localized — an
        // interpolated literal would resolve to the `LocalizedStringKey`
        // overload and go looking for the key "%@, %@".
        .accessibilityValue(
            Text(verbatim: "\(percentString(progress)), \(WeightFormat.string(currentKg))")
        )
    }

    /// A plain filled capsule — no marker knob at the fill's end.
    ///
    /// A ringed circle sitting on a track is the shape of a slider thumb, and
    /// people reach for those. This bar reports a value; nothing here is
    /// draggable, so it shouldn't wear the one control affordance iOS reserves
    /// for something that is. The rounded cap already reads as "filled to here".
    private func track(_ progress: Double) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color(.systemGray5))
                Capsule()
                    .fill(moveColor)
                    .frame(width: geo.size.width * progress)
            }
            .animation(Motion.gentle, value: progress)
        }
        .frame(height: 10)
    }

    private func endpoint(_ label: String, kg: Double, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Text(verbatim: WeightFormat.string(kg))
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: No-goal fallback

    private var thenNow: some View {
        HStack(spacing: Spacing.md) {
            value(L("Then"), kg: startKg, color: .secondary)
            Image(systemName: "arrow.right")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.top, 14)
            value(L("Now"), kg: currentKg, color: moveColor)
            Spacer()
        }
    }

    private func value(_ label: String, kg: Double, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
            Text(verbatim: WeightFormat.string(kg))
                .font(.system(size: 20, weight: .bold))
                .foregroundColor(color)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Share

/// The image people actually post. Rendered off-screen at 3× and handed to the
/// system share sheet.
///
/// The app could previously only share a line of plain text ("Aug 5: 143.2
/// lbs"), which nobody has ever wanted to send anyone.
struct ShareProgressSheet: View {
    let startKg: Double
    let currentKg: Double
    let days: Int
    let before: UIImage?
    let after: UIImage?

    @Environment(\.dismiss) private var dismiss
    @State private var rendered: UIImage?

    /// The card is laid out at a fixed width so the rendered image and the
    /// on-screen preview are the same thing. Scaling the preview to fit is what
    /// keeps it centred on every phone size instead of stranding it at the top
    /// of a tall scroll view.
    private static let cardWidth: CGFloat = 340

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("Share your progress")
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

            // Centred in whatever space is left, shrinking on small screens
            // rather than overflowing or leaving a dead white gap.
            GeometryReader { geo in
                let scale = min(1, min(
                    (geo.size.width - Spacing.xxl * 2) / Self.cardWidth,
                    (geo.size.height - Spacing.lg * 2) / max(cardHeight, 1)
                ))
                card
                    .frame(width: Self.cardWidth)
                    .clipShape(RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 20, y: 8)
                    .scaleEffect(scale)
                    .frame(width: geo.size.width, height: geo.size.height)
            }

            footer
        }
        .presentationDetents([.large])
        .task { render() }
    }

    /// Rough rendered height, used only to decide the preview's scale.
    private var cardHeight: CGFloat {
        let photos = (before != nil && after != nil) ? ShareCardContent.photoHeight(for: Self.cardWidth) : 0
        return photos + 190
    }

    private var footer: some View {
        VStack(spacing: 0) {
            Divider()
            Group {
                if let rendered {
                    ShareLink(item: Image(uiImage: rendered),
                              preview: SharePreview(L("My progress"), image: Image(uiImage: rendered))) {
                        HStack(spacing: 7) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.system(size: 15, weight: .semibold))
                            Text("Share")
                                .font(.system(size: 17, weight: .semibold))
                        }
                        .foregroundColor(.appOnInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(
                            RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                                .fill(Color.appInk)
                        )
                    }
                } else {
                    // Same footprint while the image renders, so the button
                    // doesn't pop in and shift the layout.
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
            .padding(.horizontal, Spacing.lg)
            .padding(.top, Spacing.sm)
        }
        .background(Color.appSurface)
    }

    @MainActor
    private func render() {
        let renderer = ImageRenderer(content: card.frame(width: Self.cardWidth))
        renderer.scale = 3
        rendered = renderer.uiImage
    }

    /// Always dark, in both appearances — this leaves the app and needs to look
    /// the same wherever it lands, so the `Theme.swift` roles don't apply.
    private var card: some View {
        ShareCardContent(startKg: startKg, currentKg: currentKg, days: days,
                         before: before, after: after, width: Self.cardWidth)
    }
}

private struct ShareCardContent: View {
    let startKg: Double
    let currentKg: Double
    let days: Int
    let before: UIImage?
    let after: UIImage?
    let width: CGFloat

    private var changeKg: Double { startKg - currentKg }

    private static let gap: CGFloat = 2

    /// Each photo is a 4:5 portrait — the shape a body shot actually wants, and
    /// the shape that survives being posted to a feed.
    static func photoHeight(for width: CGFloat) -> CGFloat {
        ((width - gap) / 2) * 1.25
    }

    private var photoSize: CGSize {
        let w = (width - Self.gap) / 2
        return CGSize(width: w, height: w * 1.25)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let before, let after {
                HStack(spacing: Self.gap) {
                    photo(before, tag: L("Then"))
                    photo(after, tag: L("Now"))
                }
            }

            VStack(spacing: Spacing.xs) {
                Text(changeKg >= 0 ? "LOST" : "CHANGE")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Color(red: 0.35, green: 0.84, blue: 0.55))
                    .tracking(2)

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(WeightFormat.number(abs(changeKg)))
                        .font(.system(size: 52, weight: .bold))
                        .foregroundColor(.white)
                    Text(WeightFormat.unitLabel)
                        .font(.system(size: 20, weight: .medium))
                        .foregroundColor(.white.opacity(0.5))
                }

                if days > 0 {
                    Text(LFormat("in %lld days", days))
                        .font(.system(size: 14))
                        .foregroundColor(.white.opacity(0.55))
                }
            }
            .padding(.vertical, Spacing.xl)

            // Wordmark only. This is the one part of the app that travels to
            // other people's feeds, so it should read as a brand rather than as
            // a decorated line of text.
            Text(verbatim: "LIGHT")
                .font(.system(size: 11, weight: .semibold))
                .tracking(2.5)
                .foregroundColor(.white.opacity(0.45))
                .padding(.bottom, Spacing.lg)
        }
        .frame(maxWidth: .infinity)
        .background(Color.black)
    }

    /// The frame is explicit in **both** axes.
    ///
    /// It used to be `.frame(maxWidth: .infinity).frame(height: 260)`, which
    /// leaves `scaledToFill` to resolve its own width from the image's aspect
    /// ratio — so a landscape photo laid out far wider than its half of the card,
    /// stole space from the other one, and pushed its own caption outside the
    /// visible area. Fixing the width first makes the split exactly 50/50 and
    /// keeps both captions on screen, whatever shape the source photos are.
    private func photo(_ image: UIImage, tag: String) -> some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFill()
            .frame(width: photoSize.width, height: photoSize.height)
            .clipped()
            .overlay(alignment: .bottom) {
                // A short scrim so a white or washed-out photo can't swallow the
                // caption — the capsule alone isn't enough on a bright image.
                LinearGradient(colors: [.black.opacity(0), .black.opacity(0.55)],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: 56)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottomLeading) {
                Text(tag)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.white)
                    .tracking(0.5)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(10)
            }
            .frame(width: photoSize.width, height: photoSize.height)
            .clipped()
    }
}
