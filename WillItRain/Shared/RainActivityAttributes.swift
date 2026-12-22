#if canImport(ActivityKit)
import ActivityKit
import Foundation

/// Shared between the app (starts/updates activities) and the widget extension
/// (renders them). ContentState is pushed over APNs too, so keep it small —
/// the whole payload must stay under 4KB.
nonisolated struct RainActivityAttributes: ActivityAttributes {
    /// Which of the two visual treatments to draw. Deliberately two cases, not
    /// the app's full `PrecipitationType`: the widget's only decision is cyan
    /// rain vs the pale "frost" look, and keeping it binary keeps the pushed
    /// payload small and spares the Worker from modelling WeatherKit's taxonomy.
    nonisolated enum Precip: String, Codable, Hashable {
        case rain
        case wintry
    }

    /// Which precipitation transition the Live Activity represents. Optional on
    /// `ContentState` so pushes from a Worker that predates this field still
    /// decode cleanly via `resolvedPhase`.
    nonisolated enum Phase: String, Codable, Hashable {
        case starting
        case stopping
        case steady
        case intermittent
        case ended
    }

    nonisolated struct ContentState: Codable, Hashable {
        nonisolated struct Segment: Codable, Hashable {
            /// Normalized 0…1 positions across the track window.
            var start: Double
            var end: Double
        }

        /// Header status, e.g. "Rain incoming" / "Raining now" / "On & off".
        var statusText: String
        /// Hero countdown target. When nil, `heroText` is shown instead.
        var countdownTarget: Date?
        /// Static hero, e.g. "Showers" (intermittent state).
        var heroText: String?
        /// Context line: the bold phrase and the rest. `boldFirst` controls order:
        /// "**Light rain** · lasts about 40 min" vs "Raining · **stops around 4:33**".
        var subBold: String
        var subRest: String
        var boldFirst: Bool
        /// Right-aligned secondary text: location, intensity, or "until 6 PM".
        var rightText: String
        /// Cyan stretches on the slim track.
        var segments: [Segment]
        /// Track span in minutes (labels and hour dots derive from this).
        var windowMinutes: Int
        var midLabel: String
        var endLabel: String
        /// Small time flag above the track ("4:33") and its 0…1 position.
        var flagText: String?
        var flagPosition: Double?
        /// Rain vs wintry styling. MUST stay Optional: the synthesized Codable
        /// init throws on a missing key even when a property has a default, so a
        /// non-optional would make ActivityKit fail to decode any push from a
        /// Worker that predates this field — the activity would freeze with no
        /// error rather than degrade. `nil` renders as rain, i.e. old behaviour.
        var precip: Precip?
        /// Transition direction. MUST stay Optional for the same backward-
        /// compatible Codable reason as `precip`; `resolvedPhase` infers it when nil.
        var phase: Phase? = nil

        var resolvedPhase: Phase {
            if let phase { return phase }
            let status = statusText.lowercased()
            let statusWords = status.split(whereSeparator: { !$0.isLetter })
            let hasNowWord = statusWords.contains("now")
            let bold = subBold.lowercased()
            let hero = (heroText ?? "").lowercased()
            if countdownTarget != nil {
                if hasNowWord || bold.contains("stops") {
                    return .stopping
                }
                return .starting
            }
            if status.contains("ended") || hero == "clear" {
                return .ended
            }
            if status.contains("on & off") {
                return .intermittent
            }
            if hero == "ending" || bold.contains("stops") {
                return .stopping
            }
            if hero == "soon" || status.contains("incoming") {
                return .starting
            }
            if hasNowWord {
                return .steady
            }
            return .starting
        }

        var precipNoun: String {
            let status = statusText.lowercased()
            if status.contains("wintry mix") { return "Wintry mix" }
            if status.contains("snow") { return "Snow" }
            if status.contains("hail") { return "Hail" }
            if status.contains("sleet") { return "Sleet" }
            if status.contains("rain") { return "Rain" }
            let hero = (heroText ?? "").lowercased()
            if hero.contains("wintry mix") { return "Wintry mix" }
            if hero.contains("flurries") || hero.contains("snow") { return "Snow" }
            return precip == .wintry ? "Snow" : "Rain"
        }

        var countdownLeadPhrase: String {
            switch resolvedPhase {
            case .starting: return "\(precipNoun) starts in"
            case .stopping: return "\(precipNoun) stops in"
            case .steady: return statusText
            case .intermittent: return heroText ?? "Showers"
            case .ended: return statusText
            }
        }

        var compactPhaseLabel: String {
            switch resolvedPhase {
            case .starting: return "Starts"
            case .stopping: return "Stops"
            case .steady: return "Now"
            case .intermittent: return "On/off"
            case .ended: return "Clear"
            }
        }

        var minimalPhaseLabel: String? {
            switch resolvedPhase {
            case .starting: return "Start"
            case .stopping: return "Stop"
            case .steady: return "Now"
            case .intermittent, .ended: return nil
            }
        }

        var expandedLeadingText: String {
            switch resolvedPhase {
            case .starting: return "Dry now"
            case .stopping, .steady, .ended: return statusText
            case .intermittent: return "On & off"
            }
        }

        func phaseFlagText(for rawFlag: String) -> String {
            switch resolvedPhase {
            case .starting: return "Starts \(rawFlag)"
            case .stopping: return "Stops \(rawFlag)"
            case .steady, .intermittent, .ended: return rawFlag
            }
        }

        var compactLeadingAccessibilityLabel: String {
            switch resolvedPhase {
            case .starting: return "\(precipNoun) starts in"
            case .stopping: return "\(precipNoun) stops in"
            case .steady: return statusText
            case .intermittent: return precip == .wintry ? "On and off flurries" : "On and off showers"
            case .ended: return "\(precipNoun) ended"
            }
        }

        func staticAccessibilitySummary(isStale: Bool) -> String {
            if isStale {
                switch resolvedPhase {
                case .starting: return "\(precipNoun) start time updating"
                case .stopping: return "\(precipNoun) stop time updating"
                case .steady, .intermittent, .ended: return "\(statusText), updating"
                }
            }
            switch resolvedPhase {
            case .starting:
                return "\(precipNoun) starts soon"
            case .stopping:
                return "\(precipNoun) ending soon"
            case .steady:
                return subBold.isEmpty ? statusText : "\(statusText), \(subBold)"
            case .intermittent:
                return subBold.isEmpty ? compactLeadingAccessibilityLabel : "\(compactLeadingAccessibilityLabel), \(subBold)"
            case .ended:
                return "\(precipNoun) ended, clear"
            }
        }

        var trackAccessibilitySummary: String {
            let combined = (boldFirst ? subBold + subRest : subRest + subBold)
                .replacingOccurrences(of: " · ", with: ", ")
                .replacingOccurrences(of: "·", with: ", ")
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",")))
            if rightText.isEmpty {
                return combined.isEmpty ? statusText : combined
            }
            return combined.isEmpty ? rightText : "\(combined), \(rightText)"
        }
    }

    var locationName: String
}
#endif
