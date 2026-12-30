import SwiftUI

// The Live Activity's visual layer and shared rain/wintry palette.
//
// `LACardPalette` and `LAStyle` are shared across the iOS and watchOS app and
// widget targets. The ActivityKit views below (`#if canImport(ActivityKit)`)
// are shared by the iOS app and widget extension: the widget renders them for
// real, and the app compiles them too so a DEBUG harness can put the lock-screen
// card on screen and screenshot it — otherwise the card is only reachable by
// locking the device, and `simctl` has no lock command. Everything the wintry
// palette touches (the track, its glow, the now-dot ring) lives on this card
// and nowhere in the Dynamic Island, so without this the palette could only be
// checked by eye against a mockup.
//
// Palette from docs/design/live-activity/rain-mockup-v3.html (rain) and
// snow-mockup-v3.html variant W1b (wintry); the decision record is
// docs/superpowers/specs/2026-07-27-wintry-live-activity-design.md.

enum LACardPalette {
    static let bgTop = Color(red: 0x28 / 255, green: 0x39 / 255, blue: 0x4F / 255)
    static let bgBottom = Color(red: 0x15 / 255, green: 0x23 / 255, blue: 0x3D / 255)

    static var background: LinearGradient {
        LinearGradient(colors: [bgTop, bgBottom], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Everything that differs between falling rain and falling snow. Resolved once
/// from the content state and threaded down, so adding a treatment later means
/// adding a case here rather than hunting for hard-coded cyan.
struct LAStyle {
    let accent: Color        // track head, status dot, keyline
    let accentDeep: Color    // track tail
    let glow: Color          // halo under the track, status dot, wet hour dots
    /// Ring around the white "now" dot. It exists to keep that dot legible where
    /// the track passes underneath it — which happens in the "falling now" state,
    /// where the segment starts at 0. The paler the track, the more this matters.
    let nowRing: Color
    let flag: Color          // the little time flag above the track
    let compact: Color       // Dynamic Island compact/minimal foreground
    let glyph: String        // SF Symbol

    var segmentFill: LinearGradient {
        LinearGradient(colors: [accent, accentDeep], startPoint: .leading, endPoint: .trailing)
    }

    static let cutout = Color(red: 0x0B / 255, green: 0x15 / 255, blue: 0x24 / 255)

    static let rain = LAStyle(
        accent: Color(red: 0x54 / 255, green: 0xC3 / 255, blue: 0xF5 / 255),
        accentDeep: Color(red: 0x38 / 255, green: 0xAD / 255, blue: 0xE7 / 255),
        glow: Color(red: 0x54 / 255, green: 0xC3 / 255, blue: 0xF5 / 255),
        nowRing: .white.opacity(0.22),
        flag: Color(red: 0x9D / 255, green: 0xDC / 255, blue: 0xFF / 255),
        compact: Color(red: 0xCF / 255, green: 0xEE / 255, blue: 0xFF / 255),
        glyph: "drop.fill"
    )

    // "W1b" from docs/design/live-activity/snow-mockup-v3.html: a white glow with
    // the blue tint pulled almost out of the track, and a blue-grey ring rather
    // than a dark one — bright enough to read as snow, with the now-dot still
    // separating from a nearly white track.
    static let wintry = LAStyle(
        accent: .white,
        accentDeep: Color(red: 0xDC / 255, green: 0xE8 / 255, blue: 0xF0 / 255),
        glow: .white,
        nowRing: Color(red: 0xB0 / 255, green: 0xCB / 255, blue: 0xE0 / 255).opacity(0.75),
        flag: Color(red: 0xEA / 255, green: 0xF4 / 255, blue: 0xFF / 255),
        compact: Color(red: 0xE8 / 255, green: 0xF4 / 255, blue: 0xFC / 255),
        glyph: "snowflake"
    )

    #if canImport(ActivityKit)
    /// A missing `precip` means the payload predates the field — treat it as
    /// rain, which is exactly how those payloads rendered before.
    static func of(_ state: RainActivityAttributes.ContentState) -> LAStyle {
        state.precip == .wintry ? .wintry : .rain
    }
    #endif
}

#if canImport(ActivityKit)
/// Non-color phase badge: hollow accent ring + outlined drop/snowflake for
/// approaching precipitation; solid accent disc + dark cutout glyph for active
/// precipitation; distinct icons for intermittent and ended states.
struct PhaseBadgeView: View {
    let state: RainActivityAttributes.ContentState
    let size: CGFloat

    private var style: LAStyle { LAStyle.of(state) }
    private var isWintry: Bool { state.precip == .wintry }

    var body: some View {
        switch state.resolvedPhase {
        case .starting:
            ZStack {
                Circle()
                    .strokeBorder(style.accent, lineWidth: 1.5)
                Image(systemName: isWintry ? "snowflake" : "drop")
                    .font(.system(size: size * 0.54, weight: .semibold))
                    .foregroundStyle(style.accent)
            }
            .frame(width: size, height: size)

        case .stopping, .steady:
            ZStack {
                Circle()
                    .fill(style.accent)
                Image(systemName: isWintry ? "snowflake" : "drop.fill")
                    .font(.system(size: size * 0.54, weight: .semibold))
                    .foregroundStyle(LAStyle.cutout)
            }
            .frame(width: size, height: size)

        case .intermittent:
            Image(systemName: isWintry ? "cloud.snow.fill" : "cloud.rain.fill")
                .font(.system(size: size * 0.78))
                .foregroundStyle(style.accent)
                .frame(width: size, height: size)

        case .ended:
            Image(systemName: "checkmark.circle")
                .font(.system(size: size * 0.84, weight: .semibold))
                .foregroundStyle(style.accent)
                .frame(width: size, height: size)
        }
    }
}

struct CompactLeadingPhaseView: View {
    let state: RainActivityAttributes.ContentState

    var body: some View {
        PhaseBadgeView(state: state, size: 19)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.compactLeadingAccessibilityLabel)
    }
}

/// Minimal Dynamic Island view (`36.7 pt` circle): combines the hollow-ring vs
/// solid-disc silhouette with a tiny `Start` / `Stop` / `Now` label and a live
/// ticking VoiceOver representation when a countdown is active.
struct MinimalPhaseView: View {
    let state: RainActivityAttributes.ContentState
    var isStale: Bool = false

    private var style: LAStyle { LAStyle.of(state) }
    private var isWintry: Bool { state.precip == .wintry }

    var body: some View {
        let content = minimalContent
        if !isStale, let target = state.countdownTarget, target > .now {
            content
                .accessibilityRepresentation {
                    HStack {
                        Text(state.countdownLeadPhrase)
                        Text(timerInterval: Date.now...target, countsDown: true, showsHours: false)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.updatesFrequently)
                }
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.staticAccessibilitySummary(isStale: isStale || state.countdownTarget != nil))
        }
    }

    @ViewBuilder
    private var minimalContent: some View {
        switch state.resolvedPhase {
        case .starting:
            ZStack {
                Circle()
                    .strokeBorder(style.accent, lineWidth: 1.5)
                VStack(spacing: 1) {
                    Image(systemName: isWintry ? "snowflake" : "drop")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(style.accent)
                    Text(state.minimalPhaseLabel ?? "Start")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(style.compact)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: 34, height: 34)

        case .stopping, .steady:
            ZStack {
                Circle()
                    .fill(style.accent)
                VStack(spacing: 1) {
                    Image(systemName: isWintry ? "snowflake" : "drop.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LAStyle.cutout)
                    Text(state.minimalPhaseLabel ?? "Stop")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(LAStyle.cutout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .frame(width: 34, height: 34)

        case .intermittent:
            Image(systemName: isWintry ? "cloud.snow.fill" : "cloud.rain.fill")
                .font(.system(size: 14))
                .foregroundStyle(style.accent)

        case .ended:
            Image(systemName: "checkmark.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(style.accent)
        }
    }
}

/// Expanded leading Dynamic Island view: keeps copy short (`Dry now` vs
/// `Raining now`) so it stays single-line beside the TrueDepth camera.
struct ExpandedLeadingView: View {
    let state: RainActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 6) {
            PhaseBadgeView(state: state, size: 15)
                .accessibilityHidden(true)
            Text(state.expandedLeadingText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(state.resolvedPhase == .starting ? .white.opacity(0.85) : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

/// Full-width hero row in `DynamicIslandExpandedRegion(.bottom)` directly above
/// `SlimTrackView`. Stale or elapsed targets must render `fallbackText` rather
/// than an auto-ticking timer so expired countdowns never freeze at `0:00`.
struct ExpandedCountdownRow: View {
    let state: RainActivityAttributes.ContentState
    var isStale: Bool = false
    var fallbackText: String = "Updating"

    var body: some View {
        if !isStale, let target = state.countdownTarget, target > .now {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(state.countdownLeadPhrase)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 8)
                // No .fixedSize here: forcing ideal-width measurement of the
                // auto-ticking timer text crashes the extension's layout pass.
                Text(timerInterval: Date.now...target, countsDown: true, showsHours: false)
                    .font(.system(size: 21, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 96, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        } else if isStale || state.countdownTarget != nil {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(nonCountdownCopy.title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 8)
                Text(fallbackText)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.staticAccessibilitySummary(isStale: true))
        } else {
            let (title, detail, highlightDetail) = nonCountdownCopy
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(title)
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if !detail.isEmpty {
                    Spacer(minLength: 8)
                    Text(detail)
                        .font(.system(size: highlightDetail ? 17 : 13, weight: highlightDetail ? .heavy : .semibold))
                        .foregroundStyle(highlightDetail ? .white : .white.opacity(0.75))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.staticAccessibilitySummary(isStale: false))
        }
    }

    private var nonCountdownCopy: (title: String, detail: String, highlightDetail: Bool) {
        switch state.resolvedPhase {
        case .starting:
            return ("\(state.precipNoun) starts", state.heroText ?? "Soon", true)
        case .stopping:
            return ("\(state.precipNoun) stops", state.heroText ?? "Ending", true)
        case .steady:
            return ("Steady \(state.precipNoun.lowercased())", state.subBold, false)
        case .intermittent:
            return (state.heroText ?? "Showers", state.subBold, false)
        case .ended:
            return ("Clear now", state.subBold, false)
        }
    }
}

/// Stacked trailing Dynamic Island compact view: `Starts` / `Stops` (9 pt) above
/// the 12 pt live countdown when active; explicit short status (`Soon`, `Ending`,
/// `Now`, `On/off`, `Clear`) when non-countdown; cloud icon when stale or expired
/// so a countdown never clamps to `0:00`.
struct CompactCountdownView: View {
    let state: RainActivityAttributes.ContentState
    var isStale: Bool = false

    private var style: LAStyle { LAStyle.of(state) }

    var body: some View {
        if !isStale, let target = state.countdownTarget, target > .now {
            VStack(alignment: .trailing, spacing: 1) {
                Text(state.compactPhaseLabel)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.78))
                    .lineLimit(1)
                    .accessibilityHidden(true)
                Text(timerInterval: Date.now...target, countsDown: true, showsHours: false)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(style.compact)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .frame(maxWidth: 46, alignment: .trailing)
                    .multilineTextAlignment(.trailing)
            }
            .accessibilityRepresentation {
                HStack {
                    Text(state.countdownLeadPhrase)
                    Text(timerInterval: Date.now...target, countsDown: true, showsHours: false)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.updatesFrequently)
            }
        } else if isStale || state.countdownTarget != nil {
            Image(systemName: state.precip == .wintry ? "cloud.snow.fill" : "cloud.rain.fill")
                .font(.system(size: 12))
                .foregroundStyle(style.compact)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.staticAccessibilitySummary(isStale: true))
        } else {
            Text(nonCountdownCompactLabel)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(style.compact)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: 46, alignment: .trailing)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(state.staticAccessibilitySummary(isStale: false))
        }
    }

    private var nonCountdownCompactLabel: String {
        switch state.resolvedPhase {
        case .starting: return state.heroText ?? "Soon"
        case .stopping: return state.heroText ?? "Ending"
        case .steady, .intermittent, .ended: return state.compactPhaseLabel
        }
    }
}

// MARK: - Lock screen

struct LockScreenActivityView: View {
    let state: RainActivityAttributes.ContentState
    var isStale: Bool = false

    private var style: LAStyle { LAStyle.of(state) }
    private var isStaleOrExpiredCountdown: Bool {
        isStale || (state.countdownTarget.map { $0 <= .now } ?? false)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow
            heroRow
                .padding(.top, 11)
            SlimTrackView(state: state, isStale: isStale)
                .padding(.top, 18)
                .padding(.horizontal, 4)
        }
        .padding(.init(top: 14, leading: 16, bottom: 16, trailing: 16))
        .background(LACardPalette.background)
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            // The app icon itself, not a stand-in: this slot is the activity's
            // identity badge, so it shows the same tile the home screen does.
            // It is the one element the wintry treatment leaves alone — the
            // weather shows on the track and the island glyph, not on who is
            // reporting it.
            AppIconTile(size: 20)
            Text("Gonna Rain?")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.72))
            Spacer()
            HStack(spacing: 5) {
                Circle()
                    .fill(style.accent)
                    .frame(width: 6, height: 6)
                    .shadow(color: style.glow, radius: 3.5)
                Text(state.statusText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private var heroRow: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HeroCountdownText(state: state, fontSize: 31, isStale: isStaleOrExpiredCountdown)
                contextLine
            }
            Spacer()
            Text(state.rightText)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.trailing)
                .lineLimit(2)
        }
    }

    @ViewBuilder
    private var contextLine: some View {
        if isStaleOrExpiredCountdown {
            Text("Checking latest forecast")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
        } else {
            let bold = Text(state.subBold)
                .fontWeight(.semibold)
                .foregroundColor(.white)
            let rest = Text(state.subRest)
                .fontWeight(.medium)
                .foregroundColor(.white.opacity(0.72))
            (state.boldFirst ? bold + rest : rest + bold)
                .font(.system(size: 13))
                .lineLimit(1)
        }
    }
}

// MARK: - Hero countdown

/// Big ticking countdown ("12:34" + "min") when there's a target, else the
/// static hero word ("Showers").
struct HeroCountdownText: View {
    let state: RainActivityAttributes.ContentState
    let fontSize: CGFloat
    var isStale: Bool = false

    var body: some View {
        if !isStale, let target = state.countdownTarget, target > .now {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                // No .fixedSize here: forcing ideal-width measurement of the
                // auto-ticking timer text crashes the extension's layout pass.
                // Cap tightly enough to avoid a wide gap before "min" and scale
                // down rather than truncate or wrap.
                Text(timerInterval: Date.now...target, countsDown: true, showsHours: false)
                    .font(.system(size: fontSize, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: fontSize * 2.8, alignment: .leading)
                Text("min")
                    .font(.system(size: fontSize * 0.52, weight: .bold))
                    .foregroundStyle(.white.opacity(0.72))
            }
        } else if isStale || state.countdownTarget != nil {
            Text("Updating")
                .font(.system(size: fontSize * 0.84, weight: .heavy))
                .foregroundStyle(.white)
        } else {
            Text(state.heroText ?? state.statusText)
                .font(.system(size: fontSize * 0.84, weight: .heavy))
                .foregroundStyle(.white)
        }
    }
}

// MARK: - Slim track

/// The thin Uber-style timeline: grey rail, cyan stretches where it rains,
/// faint hour dots, a white "now" dot, labels below, optional time flag above.
struct SlimTrackView: View {
    let state: RainActivityAttributes.ContentState
    var showPhaseFlag: Bool = false
    var isStale: Bool = false

    private var style: LAStyle { LAStyle.of(state) }
    private var effectiveIsStale: Bool {
        isStale || (state.countdownTarget.map { $0 <= .now } ?? false)
    }

    private var hourFractions: [Double] {
        guard state.windowMinutes >= 60 else { return [] }
        return stride(from: 60, to: state.windowMinutes, by: 60)
            .map { Double($0) / Double(state.windowMinutes) }
    }

    private func isWet(_ fraction: Double) -> Bool {
        state.segments.contains { fraction >= $0.start && fraction <= $0.end }
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let w = geo.size.width
                ZStack(alignment: .leading) {
                    // flag above the track
                    if !effectiveIsStale, let flag = state.flagText, let pos = state.flagPosition {
                        let label = showPhaseFlag ? state.phaseFlagText(for: flag) : flag
                        // 12-hour strings like "Starts 12:45 PM" or "7:50 PM" need an
                        // edge inset scaled to label length so flags never clip.
                        let halfFlag: CGFloat = showPhaseFlag
                            ? max(38, CGFloat(label.count) * 3.1 + 4)
                            : max(12, CGFloat(label.count) * 3.1 + 4)
                        Text(label)
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(style.flag)
                            .fixedSize()
                            .position(x: min(max(pos * w, halfFlag), max(halfFlag, w - halfFlag)), y: 0)
                    }
                    // Rail and segments carry no y-offset on purpose. The ZStack
                    // centres them in this 16pt frame, i.e. on y=8 — the same
                    // line the hour dots and the "now" dot are positioned on.
                    // An earlier `.offset(y: 6)` hung the rail 6pt BELOW that
                    // line (measured on device: dot centre y=8, rail centre
                    // y=14), so the dots floated above the track instead of
                    // sitting on it, and the now-dot only grazed the segment it
                    // is supposed to sit inside. The mockups put all three on
                    // one line; so does this.
                    Capsule()
                        .fill(.white.opacity(0.15))
                        .frame(height: 4)
                    // precip segments
                    ForEach(Array(state.segments.enumerated()), id: \.offset) { _, seg in
                        Capsule()
                            .fill(style.segmentFill)
                            .frame(width: max((seg.end - seg.start) * w, 4), height: 4)
                            .shadow(color: style.glow.opacity(0.55), radius: 4.5)
                            .offset(x: seg.start * w)
                    }
                    // hour dots
                    ForEach(hourFractions, id: \.self) { f in
                        Circle()
                            .fill(isWet(f) ? style.accent : .white.opacity(0.4))
                            .frame(width: 3, height: 3)
                            .shadow(color: isWet(f) ? style.glow : .clear, radius: 3.5)
                            .position(x: f * w, y: 8)
                    }
                    // now dot (window always starts at now)
                    Circle()
                        .fill(.white)
                        .frame(width: 10, height: 10)
                        .background {
                            Circle()
                                .stroke(style.nowRing, lineWidth: 3)
                        }
                        .shadow(color: .black.opacity(0.45), radius: 1.5, y: 1)
                        .position(x: 5, y: 8)
                }
            }
            .frame(height: 16)
            HStack {
                Text("Now")
                Spacer()
                Text(state.midLabel)
                Spacer()
                Text(state.endLabel)
            }
            .font(.system(size: 9.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.4))
            .padding(.top, 5)
        }
        .opacity(effectiveIsStale ? 0.45 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(effectiveIsStale ? "Forecast updating" : state.trackAccessibilitySummary)
    }
}
#endif
