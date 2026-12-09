# Gonna Rain?

**Gonna Rain?** is an iOS and Apple Watch app built to answer one question: *is precipitation about to interrupt you, here, soon?*

It focuses on the next hour of rain (or snow) at your location, combining an iPhone app with Lock Screen and Dynamic Island Live Activities, a standalone Apple Watch companion app and Watch face complications, and a zero-dependency Cloudflare Worker backend for remote APNs push alerts.

> For product principles and scope boundaries, see [`VISION.md`](VISION.md). For test architecture and release procedures, see [`TESTING.md`](TESTING.md).

---

## Features

### iPhone App (iOS 17.0+)
- **Next-hour precipitation nowcast:** Minute-by-minute forecasts from Apple WeatherKit, automatically falling back to hourly data where regional minute forecasts are unavailable.
- **Wintry precipitation support:** Distinguishes rain, snow, sleet, hail, and wintry mix across copy, icons, and Live Activity palettes.
- **Interactive timeline & weekly framing:** Scrollable next-hour intensity chart paired with a weekly overview to frame upcoming weather.
- **Configurable push alerts:** Remote APNs notifications for rain starting, ending, and resuming, with selectable lead times (`10`, `15`, `20`, `30`, or `60` minutes) and per-device quiet hours.
- **Live Activities:** Lock Screen and Dynamic Island countdown cards (`WillItRainWidgets`) updated over APNs as precipitation approaches, falls, and clears.
- **Apple Weather attribution:** Compliant with App Store Guideline 5.2.5.

### Apple Watch Companion App (`WillItRainWatch`, watchOS 10.0+)
- **Independent on-watch operation:** Fetches CoreLocation and Apple WeatherKit directly on Apple Watch with no paired-iPhone relay required.
- **Glanceable rain countdown:** Status badge, bold minutes-to-rain or clearing headline, distinct intensity and approximate stop-time detail line, and current/next precipitation window summary.
- **Compact intensity sparkline:** 12 five-minute buckets across the next hour (`+30m` / `+60m`), falling back to 6 hourly buckets (`+3h` / `+6h`) with an `"Hourly forecast"` indicator where minute data is absent.
- **Shared App Group cache & offline fallback:** `WillItRainWatch` and `WillItRainWatchWidgets` share the last fetched `RainForecast` through `WatchSnapshotStore.shared()` backed by App Group `group.com.willitrain.WillItRain` (falling back safely to `UserDefaults.standard` when the container is unavailable), letting complications serve fresh app-fetched forecasts without redundant WeatherKit calls while both targets re-evaluate cached countdowns against the live clock when disconnected (with an `Offline · cached` badge in the companion app).
- **Live legal attribution:** Tapping ` Weather` opens a sheet fetching Apple WeatherKit's live legal attribution text and data sources (Guideline 5.2.5).

### Watch Face Complications (`WillItRainWatchWidgets`)
All four WidgetKit accessory families are driven by `WatchComplicationTimelineBuilder`, which generates deterministic timeline entries from a single WeatherKit fetch (1-minute ticks when precipitation is imminent or active, relaxing to 15- or 30-minute spacing when dry, with 10–60 minute reload intervals tuned for watchOS WidgetKit budgets). Unconfirmed nowcast-horizon hourly readings are filtered out via `confirmedPeriods` so countdowns never bounce on horizon drift.

| Family | Display |
|---|---|
| `accessoryCircular` | Countdown `Gauge` (`14m`, `22m`, `NOW`) with rain/wintry tint, or weather symbol + `"Dry"` / `"--"` when clear or unavailable. |
| `accessoryRectangular` | Condition icon & short status, 14pt wet-accented intensity sparkline, and summary footer (`Moderate · lasts 25m`, `Stops ~5:52 · Heavy`, `Next hour · 20%`). |
| `accessoryInline` | Single-line status above the Watch face clock (`Rain in 14m`, `Rain · clears 22m`, `Dry · 0%`). |
| `accessoryCorner` | Curved countdown value (`14m`, `22m`) or condition icon paired with a `.widgetLabel` progress gauge and corner text (`Rain in 14m`, `Clears in 22m`, `Dry for now`). |

### Push & Live Activity Backend (`backend/`)
- **Cloudflare Workers Free-plan architecture:** Zero runtime npm dependencies; a 10-minute cron (`*/10 * * * *`) groups registered devices into `0.05°` grid cells, fetches WeatherKit once per cell, and fans out APNs alerts and Live Activity updates within strict per-invocation and daily Free-plan quotas.
- **Durable Object abuse protection:** SQLite-backed Durable Objects (`RegistrationLimiter`, `CoverageRegistry`) enforce per-client rate limits, global cell caps, per-cell device caps, and rewrite cooldowns.
- **Anonymous by design:** No accounts or user profiles; KV stores anonymous APNs tokens with 14-day TTL renewal.

---

## Architecture & Repository Layout

Shared Swift forecast, merge, period detection, Watch presentation, and WeatherKit code lives in `WillItRain/Shared/` and is compiled directly into the iOS app, iOS widget extension, watchOS app, and watchOS complications extension with no duplicated precipitation math.

```text
will-it-rain/
├── WillItRain/
│   ├── WillItRain.xcodeproj/        # Shared schemes: WillItRain (iOS), WillItRainWatch (watchOS)
│   ├── Shared/                      # Cross-target Swift models, ForecastMerge, WeatherService,
│   │                                # WatchRainModel, WatchSparklineView, palette & icon mark
│   ├── WillItRain/                  # iOS app (com.willitrain.WillItRain, iOS 17.0+)
│   ├── WillItRainWidgets/           # iOS Live Activities extension (RainLiveActivity)
│   ├── WillItRainWatch/             # watchOS companion app (com.willitrain.WillItRain.watchkitapp, watchOS 10.0+)
│   ├── WillItRainWatchWidgets/      # watchOS complications extension (4 accessory families)
│   ├── WillItRainTests/             # XCTest suite (shared models, WatchRainModel, alerts, build product)
│   └── Design/AppIcon/              # AppIcon.svg source of truth and icon catalog scripts
├── backend/
│   ├── src/                         # Cloudflare Worker (cron alerts, WeatherKit, APNs, DO abuse gates)
│   ├── test/                        # Vitest integration, runtime startup, and unit suites
│   └── wrangler.toml                # Worker config, 10-min cron, KV, and SQLite Durable Objects
├── scripts/
│   ├── test-headless.sh             # Local CI-equivalent runner (backend + iOS + watchOS)
│   ├── test-live-activity.sh        # Local Live Activity simulator verification helper
│   └── test-activity-push.sh        # Manual APNs Live Activity push test script
├── AGENTS.md                        # Build, simulator, and Worker budget reference
├── TESTING.md                       # Test strategy, coverage matrix, and ops runbook
└── VISION.md                        # Product vision and scope constraints
```

> **Note for signed Apple Developer builds:** WeatherKit must be enabled under both **App Services** and **App Capabilities** for the iOS bundle ID (`com.willitrain.WillItRain`) and both watchOS bundle IDs (`com.willitrain.WillItRain.watchkitapp` and `com.willitrain.WillItRain.watchkitapp.widgets`), and App Group `group.com.willitrain.WillItRain` must be enabled on both watchOS bundle IDs.

---

## Building & Testing

### Prerequisites
- **Xcode** (version pinned in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)) with iOS and watchOS Simulator runtimes installed.
- **Node.js 22+** for the Cloudflare Worker backend tests and typecheck.

### Headless Verification (matches CI)

Run everything (backend + iOS unit tests + unsigned watchOS Simulator & Device builds) without opening Simulator.app:

```bash
./scripts/test-headless.sh
```

Or run individual targets:

```bash
./scripts/test-headless.sh ios       # Unsigned iOS build + XCTest suite (including WatchRainModelTests)
./scripts/test-headless.sh watch     # Unsigned WillItRainWatch build for watchOS Simulator & Device
./scripts/test-headless.sh backend   # npm ci, tsc --noEmit, Vitest, and wrangler deploy --dry-run
```

### Opening in Xcode
Open `WillItRain/WillItRain.xcodeproj` and select either:
- **`WillItRain`** scheme to run the iPhone app, Live Activities, and unit tests.
- **`WillItRainWatch`** scheme to run the Apple Watch companion app and complications.
