// Tests for WHAT the cron pushes into a Live Activity, and for the admin
// endpoints that drive that path on demand.
//
// cron-alerts.test.ts pins who gets an ordinary alert and when. This file pins
// the content-state that rides the `liveactivity` push, because that payload is
// a full replacement, not a merge: whatever the Worker sends is what the card
// draws from the next tick on. The field that matters most is `precip` — the
// rain-vs-wintry styling the widget reads — and the contract is that every
// production push carries it. A push without it decodes as nil on the phone
// and quietly turns a snowing card cyan.

import { describe, expect, it, beforeAll, beforeEach, vi } from 'vitest';
import worker, { classifyForecastPrecip, precipFromForecast } from '../src/index';
import { DEVICE_RECORD_TTL_SECONDS } from '../src/abuse';
import { Harness, coordsForCell, fakeToken, generateSigningKey, makeHarness } from './harness';

let signingKey = '';

beforeAll(async () => {
  signingKey = await generateSigningKey();
});

beforeEach(() => {
  vi.restoreAllMocks();
  vi.spyOn(console, 'log').mockImplementation(() => {});
  vi.spyOn(console, 'warn').mockImplementation(() => {});
  vi.spyOn(console, 'error').mockImplementation(() => {});
});

interface Minute {
  startTime: string;
  precipitationChance: number;
  precipitationIntensity: number;
}

interface SummaryPeriod {
  startTime?: string;
  condition?: string;
}

/**
 * A 60-minute `forecastNextHour`, one entry per minute, plus the `summary`
 * rollup the precipitation type comes from. `summary: undefined` leaves the
 * field out entirely, as a pre-2026 response shape (or a schema change) would.
 */
function forecast(
  now: number,
  wet: (i: number) => boolean,
  options: { firstMinuteOffsetMinutes?: number; summary?: SummaryPeriod[] } = {}
): {
  forecastNextHour: { minutes: Minute[]; summary?: SummaryPeriod[] };
} {
  const offset = (options.firstMinuteOffsetMinutes ?? 0) * 60_000;
  return {
    forecastNextHour: {
      minutes: Array.from({ length: 60 }, (_, i) => ({
        startTime: new Date(now + offset + i * 60_000).toISOString(),
        precipitationChance: wet(i) ? 0.9 : 0,
        precipitationIntensity: wet(i) ? 2 : 0,
      })),
      ...(options.summary === undefined ? {} : { summary: options.summary }),
    },
  };
}

const activityTokenFor = (n: number) => `ac${n.toString(16).padStart(2, '0')}`.repeat(41);

/** Plants one device with a running Live Activity, straight into KV. */
async function plantWithActivity(
  harness: Harness,
  n: number,
  now: number,
  options: {
    leadTimeMinutes?: number;
    withActivity?: boolean;
    rainStartEnabled?: boolean;
    rainEndEnabled?: boolean;
    timeZoneIdentifier?: string;
  } = {}
): Promise<void> {
  const { lat, lon } = coordsForCell(0);
  await harness.kv.put(
    `device:${fakeToken(n)}`,
    JSON.stringify({
      token: fakeToken(n),
      lat,
      lon,
      leadTimeMinutes: options.leadTimeMinutes ?? 30,
      rainStartEnabled: options.rainStartEnabled,
      rainEndEnabled: options.rainEndEnabled,
      timeZoneIdentifier: options.timeZoneIdentifier,
      registeredAt: new Date(now - n * 1000).toISOString(),
      renewedAt: new Date(now).toISOString(),
    }),
    { expirationTtl: DEVICE_RECORD_TTL_SECONDS }
  );
  if (options.withActivity === false) return;
  const activityToken = activityTokenFor(n);
  await harness.kv.put(
    `activity:${fakeToken(n)}`,
    JSON.stringify({ activityToken, activityUpdatedAt: new Date(now).toISOString() }),
    { expirationTtl: DEVICE_RECORD_TTL_SECONDS, metadata: { activityToken } }
  );
}

interface ActivityPush {
  activityToken: string;
  event: string;
  priority: string | null;
  contentState: Record<string, unknown>;
  aps: Record<string, unknown>;
}

interface Captured {
  activityPushes: ActivityPush[];
  alertPushes: number;
}

/** Stubs WeatherKit and APNs for one call, recording every Live Activity push. */
async function capturing<T>(
  forecastFor: (now: number) => unknown,
  run: () => Promise<T>
): Promise<{ result: T; captured: Captured }> {
  const now = Date.now();
  const captured: Captured = { activityPushes: [], alertPushes: 0 };

  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input instanceof Request ? input.url : input);
    if (url.includes('weatherkit.apple.com')) {
      return new Response(JSON.stringify(forecastFor(now)), { status: 200 });
    }
    if (url.includes('push.apple.com')) {
      const headers = new Headers(init?.headers);
      const payload = JSON.parse(String(init?.body)) as { aps: Record<string, unknown> };
      if (headers.get('apns-push-type') === 'liveactivity') {
        captured.activityPushes.push({
          activityToken: url.slice(url.lastIndexOf('/') + 1),
          event: String(payload.aps.event),
          priority: headers.get('apns-priority'),
          contentState: payload.aps['content-state'] as Record<string, unknown>,
          aps: payload.aps,
        });
      } else {
        captured.alertPushes += 1;
      }
      return new Response('', { status: 200 });
    }
    throw new Error(`Unexpected outbound request to ${url}`);
  });

  try {
    return { result: await run(), captured };
  } finally {
    vi.unstubAllGlobals();
  }
}

async function tick(harness: Harness, forecastFor: (now: number) => unknown): Promise<Captured> {
  const { captured } = await capturing(forecastFor, () =>
    worker.scheduled({} as ScheduledEvent, harness.env, {
      waitUntil: () => {},
      passThroughOnException: () => {},
    } as unknown as ExecutionContext)
  );
  return captured;
}

const rainAt = (from: number, summary?: SummaryPeriod[]) => (t: number) =>
  forecast(t, (i) => i >= from, { summary });
const rainingUntil = (until: number, summary?: SummaryPeriod[]) => (t: number) =>
  forecast(t, (i) => i < until, { summary });
/** Wet in every minute of the series: no rain start and no rain end exists. */
const steadyRain = (summary?: SummaryPeriod[]) => (t: number) => forecast(t, () => true, { summary });
/** Wet one minute ago, dry from now on: the rain has just stopped. */
const justStopped = (summary?: SummaryPeriod[]) => (t: number) =>
  forecast(t, (i) => i < 1, { firstMinuteOffsetMinutes: -1, summary });

describe('precipFromForecast', () => {
  const withSummary = (summary?: SummaryPeriod[]) => ({
    forecastNextHour: { minutes: [], ...(summary === undefined ? {} : { summary }) },
  });

  it('defaults to rain when the summary is missing, empty, or all clear', () => {
    expect(precipFromForecast({})).toBe('rain');
    expect(precipFromForecast(withSummary(undefined))).toBe('rain');
    expect(precipFromForecast(withSummary([]))).toBe('rain');
    expect(precipFromForecast(withSummary([{ condition: 'clear' }]))).toBe('rain');
    expect(precipFromForecast(withSummary([{}]))).toBe('rain');
    expect(classifyForecastPrecip({})).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });
    expect(classifyForecastPrecip(withSummary([]))).toEqual({
      precip: 'rain',
      source: 'default',
      summary: [],
    });
  });

  it('reads what is falling now, the first period, when given no event time', () => {
    expect(precipFromForecast(withSummary([{ condition: 'clear' }, { condition: 'snow' }]))).toBe('rain');
    expect(precipFromForecast(withSummary([{ condition: 'snow' }, { condition: 'clear' }]))).toBe('wintry');
    expect(precipFromForecast(withSummary([{ condition: 'rain' }, { condition: 'snow' }]))).toBe('rain');
  });

  it('resolves an event time to the period covering it, or the next labelled one if that is clear', () => {
    const t0 = Date.parse('2026-01-10T08:00:00Z');
    const at = (minutes: number) => new Date(t0 + minutes * 60_000).toISOString();
    const summary = [
      { startTime: at(0), condition: 'clear' },
      { startTime: at(20), condition: 'snow' },
      { startTime: at(40), condition: 'rain' },
      { startTime: at(50), condition: 'clear' },
    ];
    expect(precipFromForecast(withSummary(summary), at(10))).toBe('wintry');
    expect(precipFromForecast(withSummary(summary), at(20))).toBe('wintry');
    expect(precipFromForecast(withSummary(summary), at(30))).toBe('wintry');
    expect(precipFromForecast(withSummary(summary), at(40))).toBe('rain');
    expect(precipFromForecast(withSummary(summary), at(45))).toBe('rain');
    expect(precipFromForecast(withSummary(summary), at(55))).toBe('rain');
  });

  it('falls back to the first non-clear period when the summary carries no start times', () => {
    const at = new Date().toISOString();
    expect(precipFromForecast(withSummary([{ condition: 'clear' }, { condition: 'snow' }]), at)).toBe('wintry');
    expect(precipFromForecast(withSummary([{ condition: 'rain' }, { condition: 'snow' }]), at)).toBe('rain');
    expect(precipFromForecast(withSummary([{ condition: 'clear' }]), at)).toBe('rain');
    expect(precipFromForecast(withSummary([{ condition: 'Clear' }, { condition: 'snow' }]), at)).toBe('rain');
  });

  it('classifies exact WeatherKit PrecipitationType wintry values on forecastNextHour.summary and treats everything else as rain', () => {
    for (const c of ['snow', 'sleet', 'hail', 'mixed']) {
      expect(precipFromForecast(withSummary([{ condition: c }])), c).toBe('wintry');
    }
    for (const c of [
      'clear',
      'rain',
      'precipitation',
      'drizzle',
      'wintry',
      'Snow',
      'WintryMix',
      'FreezingRain',
      'HeavySnow',
      'Flurries',
      ' snow ',
      'wintry_mix',
      'HeavyRain',
      'Cloudy',
    ]) {
      expect(precipFromForecast(withSummary([{ condition: c }])), c).toBe('rain');
    }
  });

  it('falls back to forecastHourly.hours precipitationType and conditionCode when forecastNextHour is absent or empty', () => {
    const hour0 = Date.UTC(2026, 0, 10, 8, 0, 0);
    const hour = (offset: number) => new Date(hour0 + offset * 3_600_000).toISOString();

    // Outside minute coverage: upcoming snow hour matched by `at` via precipitationType.
    const hourlySnow = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hour(0),
            precipitationChance: 0,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'Cloudy',
          },
          {
            forecastStart: hour(1),
            precipitationChance: 0.9,
            precipitationIntensity: 2.5,
            precipitationType: 'snow',
            conditionCode: 'HeavySnow',
          },
          {
            forecastStart: hour(2),
            precipitationChance: 0.8,
            precipitationIntensity: 1.5,
            precipitationType: 'rain',
            conditionCode: 'Rain',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(hourlySnow, hour(1), hour0 + 30 * 60_000)).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'HeavySnow',
    });
    expect(precipFromForecast(hourlySnow, hour(2), hour0 + 30 * 60_000)).toBe('rain');
    // Currently in clear hour (no `at`): reads current hour, not later snow.
    expect(precipFromForecast(hourlySnow, undefined, hour0 + 30 * 60_000)).toBe('rain');
    // Currently in snow hour (no `at`): reads current hour as wintry.
    expect(precipFromForecast(hourlySnow, undefined, hour0 + 75 * 60_000)).toBe('wintry');

    // Empty forecastNextHour.summary also falls back to forecastHourly.hours.
    expect(
      classifyForecastPrecip(
        { forecastNextHour: { minutes: [], summary: [] }, ...hourlySnow },
        hour(1),
        hour0 + 30 * 60_000
      )
    ).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: [],
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'HeavySnow',
    });

    // conditionCode alone (e.g. FreezingRain with precipitationType='rain', or Flurries with no precipitationType).
    for (const code of [
      'Snow',
      'HeavySnow',
      'Flurries',
      'SunFlurries',
      'BlowingSnow',
      'Blizzard',
      'Sleet',
      'Hail',
      'WintryMix',
      'FreezingDrizzle',
      'FreezingRain',
    ]) {
      const forecastWithCode = {
        forecastHourly: {
          hours: [
            {
              forecastStart: hour(0),
              precipitationChance: 0.9,
              precipitationIntensity: 2,
              precipitationType: 'rain',
              conditionCode: code,
            },
          ],
        },
      };
      expect(precipFromForecast(forecastWithCode, hour(0), hour0 + 10 * 60_000), code).toBe('wintry');
    }
    for (const code of ['wintry', 'snow', 'wintryMix', 'freezing_rain', 'heavy-snow', 'HeavyRain', 'Cloudy']) {
      const forecastWithCode = {
        forecastHourly: {
          hours: [
            {
              forecastStart: hour(0),
              precipitationChance: 0.9,
              precipitationIntensity: 2,
              precipitationType: 'rain',
              conditionCode: code,
            },
          ],
        },
      };
      expect(precipFromForecast(forecastWithCode, hour(0), hour0 + 10 * 60_000), code).toBe('rain');
    }

    // precipitationType alone (sleet/hail/mixed/snow) with no conditionCode.
    for (const type of ['snow', 'sleet', 'hail', 'mixed']) {
      const forecastWithType = {
        forecastHourly: {
          hours: [
            {
              forecastStart: hour(0),
              precipitationChance: 0.9,
              precipitationIntensity: 2,
              precipitationType: type,
            },
          ],
        },
      };
      expect(precipFromForecast(forecastWithType, hour(0), hour0 + 10 * 60_000), type).toBe('wintry');
    }
    for (const type of ['clear', 'rain', 'precipitation', 'wintry', 'Snow', 'WintryMix', 'FreezingRain']) {
      const forecastWithType = {
        forecastHourly: {
          hours: [
            {
              forecastStart: hour(0),
              precipitationChance: 0.9,
              precipitationIntensity: 2,
              precipitationType: type,
            },
          ],
        },
      };
      expect(precipFromForecast(forecastWithType, hour(0), hour0 + 10 * 60_000), type).toBe('rain');
    }

    // Missing hourly precipitationType and conditionCode safely degrades to rain.
    const hourlyUntyped = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hour(0),
            precipitationChance: 0.9,
            precipitationIntensity: 2,
          },
        ],
      },
    };
    expect(classifyForecastPrecip(hourlyUntyped, hour(0), hour0 + 10 * 60_000)).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });
  });

  it('prefers forecastNextHour.summary over forecastHourly.hours when both are present', () => {
    const hour0 = Date.UTC(2026, 0, 10, 8, 0, 0);
    const forecastBoth = {
      forecastNextHour: {
        minutes: [],
        summary: [{ startTime: new Date(hour0).toISOString(), condition: 'rain' }],
      },
      forecastHourly: {
        hours: [
          {
            forecastStart: new Date(hour0).toISOString(),
            precipitationChance: 0.9,
            precipitationIntensity: 2,
            precipitationType: 'snow',
            conditionCode: 'HeavySnow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(forecastBoth, undefined, hour0 + 10 * 60_000)).toEqual({
      precip: 'rain',
      source: 'nextHourSummary',
      summary: ['rain'],
    });
  });

  it('keeps wintry classification on the lookback hour when hourly snow just ended on the hour boundary', () => {
    const hour0 = Date.UTC(2026, 0, 10, 10, 0, 0);
    const hour = (offset: number) => new Date(hour0 + offset * 3_600_000).toISOString();
    const hourlyEnded = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hour(0),
            precipitationChance: 0.9,
            precipitationIntensity: 2.5,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
          {
            forecastStart: hour(1),
            precipitationChance: 0,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'Cloudy',
          },
        ],
      },
    };
    // Tick at 11:00Z right as hour 10:00Z snow finishes: lookback (10:50Z) was wet snow.
    expect(classifyForecastPrecip(hourlyEnded, undefined, hour0 + 3_600_000)).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'Snow',
    });
  });

  it('uses the wet lookback hour even when the new dry hour has a wintry conditionCode', () => {
    const hour0 = Date.UTC(2026, 0, 10, 10, 0, 0);
    const hour = (offset: number) => new Date(hour0 + offset * 3_600_000).toISOString();
    const rainEndedIntoBlowingSnow = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hour(0),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'rain',
            conditionCode: 'Rain',
          },
          {
            forecastStart: hour(1),
            precipitationChance: 0.1,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'BlowingSnow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(rainEndedIntoBlowingSnow, undefined, hour0 + 65 * 60_000)).toEqual({
      precip: 'rain',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'rain',
      hourlyConditionCode: 'Rain',
    });

    const dryLookbackIntoBlowingSnow = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hour(0),
            precipitationChance: 0,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'Cloudy',
          },
          {
            forecastStart: hour(1),
            precipitationChance: 0.1,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'BlowingSnow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(dryLookbackIntoBlowingSnow, undefined, hour0 + 65 * 60_000)).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'clear',
      hourlyConditionCode: 'BlowingSnow',
    });
  });

  it('checks lookback before window fallback and ignores out-of-window hourly arrays', () => {
    const hour09 = Date.UTC(2026, 0, 10, 9, 0, 0);
    const hourAt = (h: number) => new Date(hour09 + (h - 9) * 3_600_000).toISOString();
    const at1105 = Date.UTC(2026, 0, 10, 11, 5, 0);

    // No hour contains 11:05Z, but 10:00Z contains lookback (10:55Z) and 09:00Z is outside the window.
    const missingCurrentWithLookback = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(9),
            precipitationChance: 0,
            precipitationIntensity: 0,
            precipitationType: 'rain',
            conditionCode: 'Rain',
          },
          {
            forecastStart: hourAt(10),
            precipitationChance: 0.9,
            precipitationIntensity: 2.5,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(missingCurrentWithLookback, undefined, at1105)).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'Snow',
    });

    // Neither now nor lookback is covered, but 12:00Z overlaps [10:55Z, 12:04Z].
    const futureOverlapping = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(9),
            precipitationChance: 0,
            precipitationIntensity: 0,
            precipitationType: 'rain',
            conditionCode: 'Rain',
          },
          {
            forecastStart: hourAt(12),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(futureOverlapping, undefined, at1105)).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'Snow',
    });

    // Entirely past or entirely beyond the synthesized window -> source: 'default'.
    const entirelyPast = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(8),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
          {
            forecastStart: hourAt(9),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(entirelyPast, undefined, at1105)).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });

    const entirelyFuture = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(13),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(entirelyFuture, undefined, at1105)).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });

    // Exact synthesized window boundaries match nextHourMinutes:
    // at 11:00:30Z the last synthesized minute is 11:59:30Z, so 12:00Z is outside;
    // at 11:10:00Z lookback is 11:00:00Z, so 10:00Z (ending at 11:00:00Z) is outside.
    const nextHourOnly = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(12),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(nextHourOnly, undefined, Date.UTC(2026, 0, 10, 11, 0, 30))).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });
    expect(classifyForecastPrecip(nextHourOnly, undefined, Date.UTC(2026, 0, 10, 11, 1, 0))).toEqual({
      precip: 'wintry',
      source: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'snow',
      hourlyConditionCode: 'Snow',
    });

    const prevHourOnly = {
      forecastHourly: {
        hours: [
          {
            forecastStart: hourAt(10),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          },
        ],
      },
    };
    expect(classifyForecastPrecip(prevHourOnly, undefined, Date.UTC(2026, 0, 10, 11, 10, 0))).toEqual({
      precip: 'rain',
      source: 'default',
      summary: null,
    });
  });
});

describe('the cron pushes precip on every Live Activity update', () => {
  it('sends rain copy and precip=rain when the summary says rain', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, rainAt(20, [{ condition: 'rain' }]));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].activityToken).toBe(activityTokenFor(1));
    expect(activityPushes[0].event).toBe('update');
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Rain incoming',
      subBold: 'Rain expected',
      precip: 'rain',
    });
  });

  it('sends snow copy and precip=wintry when the summary says snow', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    // Clear now, snow from the minute the rain-start push is about.
    const { activityPushes } = await tick(harness, (t) =>
      forecast(t, (i) => i >= 20, {
        summary: [
          { startTime: new Date(t).toISOString(), condition: 'clear' },
          { startTime: new Date(t + 20 * 60_000).toISOString(), condition: 'snow' },
        ],
      })
    );

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Snow incoming',
      subBold: 'Snow expected',
      precip: 'wintry',
    });
  });

  it('sends snow copy on a gradual onset, where the wet minute precedes the snow period', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    // The per-minute chance crosses the cron's bar two minutes before Apple's
    // stricter summary rolls the hour over to snow.
    const { activityPushes } = await tick(harness, (t) =>
      forecast(t, (i) => i >= 18, {
        summary: [
          { startTime: new Date(t).toISOString(), condition: 'clear' },
          { startTime: new Date(t + 20 * 60_000).toISOString(), condition: 'snow' },
        ],
      })
    );

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Snow incoming',
      subBold: 'Snow expected',
      precip: 'wintry',
    });
  });

  it('labels the rain-start push by the period the rain starts in, not an earlier one', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    // A flurry too light for the per-minute test sits between now and the
    // rain the push is about; the push must say rain.
    const { activityPushes } = await tick(harness, (t) =>
      forecast(t, (i) => i >= 20, {
        summary: [
          { startTime: new Date(t).toISOString(), condition: 'clear' },
          { startTime: new Date(t + 5 * 60_000).toISOString(), condition: 'snow' },
          { startTime: new Date(t + 15 * 60_000).toISOString(), condition: 'rain' },
        ],
      })
    );

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Rain incoming',
      subBold: 'Rain expected',
      precip: 'rain',
    });
  });

  it('labels the falling-now push by what is falling now, not by snow later in the hour', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    // Light rain now, below the summary's confidence bar so it rolls up as
    // clear, with snow arriving later in the hour. The card is about the rain.
    const { activityPushes } = await tick(
      harness,
      rainingUntil(40, [{ condition: 'clear' }, { condition: 'snow' }])
    );

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('update');
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Raining now',
      subRest: 'Raining · ',
      precip: 'rain',
    });
  });

  it('still sends precip=rain when the summary field is absent altogether', async () => {
    // The old behaviour, and the right default for a rain app: a schema change
    // upstream must degrade to rain, never to a payload with no precip.
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, rainAt(20));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].contentState.precip).toBe('rain');
  });

  it('keeps the wintry treatment on the falling-now update', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, rainingUntil(40, [{ condition: 'sleet' }]));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('update');
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Snowing now',
      subRest: 'Snowing · ',
      precip: 'wintry',
    });
  });

  it('keeps the wintry treatment on the terminal end push and drops the token', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    // Wet at minute 0 (one minute ago), dry from minute 1 (= now): the rain has
    // just ended, so the cron sends the final state and ends the activity.
    const { activityPushes } = await tick(harness, (t) =>
      forecast(t, (i) => i < 1, { firstMinuteOffsetMinutes: -1, summary: [{ condition: 'snow' }] })
    );

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('end');
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Snow ended',
      subBold: 'Snow has stopped',
      precip: 'wintry',
    });
    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
  });

  it('sends Rain ended (not Snow ended) on an hourly end push when wet rain transitions to a dry wintry conditionCode', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, (t) => ({
      forecastHourly: {
        hours: [
          {
            forecastStart: new Date(t - 65 * 60_000).toISOString(),
            precipitationChance: 0.9,
            precipitationIntensity: 2.0,
            precipitationType: 'rain',
            conditionCode: 'Rain',
          },
          {
            forecastStart: new Date(t - 5 * 60_000).toISOString(),
            precipitationChance: 0.1,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'BlowingSnow',
          },
          {
            forecastStart: new Date(t + 55 * 60_000).toISOString(),
            precipitationChance: 0.1,
            precipitationIntensity: 0,
            precipitationType: 'clear',
            conditionCode: 'BlowingSnow',
          },
        ],
      },
    }));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('end');
    expect(activityPushes[0].contentState).toMatchObject({
      statusText: 'Rain ended',
      subBold: 'Rain has stopped',
      precip: 'rain',
    });
    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
  });

  it('never sends a Live Activity payload without precip', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plantWithActivity(harness, 1, now);
    await plantWithActivity(harness, 2, now);

    const shapes = [
      rainAt(20),
      rainAt(20, [{ condition: 'snow' }]),
      rainingUntil(40),
      rainingUntil(40, [{ condition: 'mixed' }]),
      steadyRain(),
      steadyRain([{ condition: 'snow' }]),
    ];
    for (const shape of shapes) {
      // Fresh dedup state per shape so every push actually goes out.
      for (const n of [1, 2]) {
        await harness.kv.delete(`notified-start:${fakeToken(n)}`);
        await harness.kv.delete(`notified-end:${fakeToken(n)}`);
      }
      const { activityPushes } = await tick(harness, shape);
      expect(activityPushes.length).toBeGreaterThan(0);
      for (const push of activityPushes) {
        expect(push.contentState).toHaveProperty('precip');
        expect(['rain', 'wintry']).toContain(push.contentState.precip);
      }
    }
  });
});

// Live Activity refreshes follow the card, not the alert settings. The card is
// something the user started and is looking at; rainStartEnabled and
// rainEndEnabled say only whether they want a notification.
describe('Live Activity refreshes are independent of the notification toggles', () => {
  it('keep the raining-now countdown going for a device that turned rain-end alerts off', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now(), { rainEndEnabled: false });

    // Twenty minutes left: inside the rain-end alert window, so the alert's
    // silence below is the toggle's doing, not the window's.
    const captured = await tick(harness, rainingUntil(20));

    expect(captured.alertPushes).toBe(0);
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].event).toBe('update');
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Raining now',
      subBold: 'break ahead',
      heroText: null,
    });
    expect(typeof captured.activityPushes[0].contentState.countdownTarget).toBe('number');
  });

  it('end the activity for such a device when the rain stops', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now(), { rainEndEnabled: false });

    const captured = await tick(harness, justStopped());

    expect(captured.alertPushes).toBe(0);
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].event).toBe('end');
    expect(captured.activityPushes[0].contentState).toMatchObject({ statusText: 'Rain ended' });
    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
  });

  it('keep refreshing with every notification toggle off', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now(), { rainStartEnabled: false, rainEndEnabled: false });

    const captured = await tick(harness, rainingUntil(40));

    expect(captured.alertPushes).toBe(0);
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].contentState.statusText).toBe('Raining now');
  });

  it('still alert the devices that kept rain-end alerts on, alongside the refresh', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plantWithActivity(harness, 1, now, { rainEndEnabled: false });
    await plantWithActivity(harness, 2, now);

    const captured = await tick(harness, rainingUntil(20));

    expect(captured.alertPushes).toBe(1);
    expect(captured.activityPushes.map((p) => p.activityToken).sort()).toEqual(
      [activityTokenFor(1), activityTokenFor(2)].sort()
    );
  });
});

// Rain that outlasts the forecast window has no dry minute to count down to,
// so neither a rain start nor a rain end exists. The tick used to return
// before any Live Activity work in that case, and the card froze on its last
// push for as long as the rain held.
describe('steady rain with no dry minute in the forecast', () => {
  it('sends a raining-now refresh with no countdown instead of nothing', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const captured = await tick(harness, steadyRain([{ condition: 'rain' }]));

    expect(captured.alertPushes).toBe(0);
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].activityToken).toBe(activityTokenFor(1));
    expect(captured.activityPushes[0].event).toBe('update');
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Raining now',
      countdownTarget: null,
      heroText: 'Raining',
      subRest: 'Raining · ',
      // One wet stretch across the whole window.
      segments: [{ start: 0, end: 1 }],
      precip: 'rain',
    });
    // An update, not an end: the activity keeps its token.
    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeDefined();
  });

  it('refreshes on every tick the rain holds', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    for (let i = 0; i < 3; i++) {
      const captured = await tick(harness, steadyRain());
      expect(captured.activityPushes, `tick ${i}`).toHaveLength(1);
      expect(captured.activityPushes[0].contentState.heroText).toBe('Raining');
      expect(captured.alertPushes, `tick ${i}`).toBe(0);
    }
  });

  it('keeps the wintry copy in steady snow', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const captured = await tick(harness, steadyRain([{ condition: 'snow' }]));

    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Snowing now',
      heroText: 'Snowing',
      subRest: 'Snowing · ',
      precip: 'wintry',
    });
  });

  it('refreshes where WeatherKit has only the hourly forecast', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());
    const hour = 3_600_000;

    const captured = await tick(harness, (t) => ({
      forecastHourly: {
        hours: [-1, 0, 1, 2].map((h) => ({
          forecastStart: new Date(Math.floor(t / hour) * hour + h * hour).toISOString(),
          precipitationChance: 0.9,
          precipitationIntensity: 2,
        })),
      },
    }));

    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].contentState).toMatchObject({ countdownTarget: null, heroText: 'Raining', precip: 'rain' });
  });

  it('uses wintry copy and precip=wintry where WeatherKit has only a snowy hourly forecast', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());
    const hour = 3_600_000;

    const captured = await tick(harness, (t) => ({
      forecastHourly: {
        hours: [-1, 0, 1, 2].map((h) => ({
          forecastStart: new Date(Math.floor(t / hour) * hour + h * hour).toISOString(),
          precipitationChance: 0.9,
          precipitationIntensity: 2.5,
          precipitationType: 'snow',
          conditionCode: 'HeavySnow',
        })),
      },
    }));

    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Snowing now',
      countdownTarget: null,
      heroText: 'Snowing',
      subRest: 'Snowing · ',
      precip: 'wintry',
    });
  });

  it('sends nothing to a device with no running Live Activity', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now(), { withActivity: false });

    const captured = await tick(harness, steadyRain());

    expect(captured.activityPushes).toEqual([]);
    expect(captured.alertPushes).toBe(0);
  });
});

// Priority 10 is metered against ActivityKit's hourly budget; the every-tick
// refreshes of a raining card go at 5 so the pushes that change what the card
// says are never the ones throttled.
describe('Live Activity push priority', () => {
  it('sends the rain-start update at priority 10', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, rainAt(20));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].contentState.statusText).toBe('Rain incoming');
    expect(activityPushes[0].priority).toBe('10');
  });

  it('sends the raining-now countdown refresh at priority 5', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, rainingUntil(40));

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('update');
    expect(activityPushes[0].priority).toBe('5');
  });

  it('sends the steady-rain refresh at priority 5', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, steadyRain());

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].priority).toBe('5');
  });

  it('sends the rain-end push that ends the activity at priority 10', async () => {
    const harness = makeHarness({ signingKey });
    await plantWithActivity(harness, 1, Date.now());

    const { activityPushes } = await tick(harness, justStopped());

    expect(activityPushes).toHaveLength(1);
    expect(activityPushes[0].event).toBe('end');
    expect(activityPushes[0].priority).toBe('10');
  });

  it('sends the admin test pushes, update and end alike, at priority 10', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;

    for (const event of ['update', 'end']) {
      await plantWithActivity(harness, 1, Date.now());
      const { result, captured } = await capturing(rainAt(20), () =>
        worker.fetch(adminRequest('/test-activity', { token: fakeToken(1), event }), harness.env)
      );
      expect(result.status, event).toBe(200);
      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe(event);
      expect(captured.activityPushes[0].priority, event).toBe('10');
    }
  });
});

// The admin endpoints. Sending one real push at one real device is the whole
// point of these, so they must stay behind ADMIN_TOKEN: the Worker URL ships
// in the app binary.
const ADMIN = 'local-test-secret';

function adminRequest(path: string, body: unknown, options: { token?: string | null } = {}): Request {
  const headers: Record<string, string> = { 'Content-Type': 'application/json' };
  if (options.token !== null) headers['X-Admin-Token'] = options.token ?? ADMIN;
  return new Request(`https://worker.test${path}`, {
    method: 'POST',
    headers,
    body: typeof body === 'string' ? body : JSON.stringify(body),
  });
}

describe('/test-activity', () => {
  it('and the other test endpoints refuse a missing or wrong admin token', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    const body = { token: fakeToken(1), lat: 37.3, lon: -122.0 };

    for (const path of ['/test-activity', '/test-rain', '/test-cron']) {
      const missing = await worker.fetch(adminRequest(path, body, { token: null }), harness.env);
      expect(missing.status, `${path} without a token`).toBe(401);
      const wrong = await worker.fetch(adminRequest(path, body, { token: 'wrong' }), harness.env);
      expect(wrong.status, `${path} with the wrong token`).toBe(401);
    }
  });

  it('fails closed when no ADMIN_TOKEN is configured at all', async () => {
    const harness = makeHarness({ signingKey });
    const res = await worker.fetch(adminRequest('/test-activity', { token: fakeToken(1) }), harness.env);
    expect(res.status).toBe(401);
  });

  it('tells a missing device apart from a device with no running activity', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    await plantWithActivity(harness, 1, Date.now(), { withActivity: false });

    const noDevice = await worker.fetch(adminRequest('/test-activity', { token: fakeToken(2) }), harness.env);
    expect(noDevice.status).toBe(404);

    const noActivity = await worker.fetch(adminRequest('/test-activity', { token: fakeToken(1) }), harness.env);
    expect(noActivity.status).toBe(409);

    const badToken = await worker.fetch(adminRequest('/test-activity', { token: 'nope' }), harness.env);
    expect(badToken.status).toBe(400);

    const malformed = await worker.fetch(adminRequest('/test-activity', '{not json'), harness.env);
    expect(malformed.status).toBe(400);
  });

  it('pushes the requested precip at the stored activity token', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    await plantWithActivity(harness, 1, Date.now());

    const { result, captured } = await capturing(rainAt(20), () =>
      worker.fetch(
        adminRequest('/test-activity', { token: fakeToken(1), precip: 'wintry', minutesUntil: 30 }),
        harness.env
      )
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      ok: true,
      event: 'update',
      precip: 'wintry',
      phase: 'starting',
      minutesUntil: 30,
    });
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].activityToken).toBe(activityTokenFor(1));
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Snow incoming',
      precip: 'wintry',
      phase: 'starting',
    });
    expect(captured.alertPushes).toBe(0);
  });

  it('omits precip entirely when the body carries none, to stand in for an old Worker', async () => {
    // Absence, not null: the legacy payload has no key at all, and that is the
    // shape the widget's Optional decode has to survive.
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    await plantWithActivity(harness, 1, Date.now());

    const { result, captured } = await capturing(rainAt(20), () =>
      worker.fetch(adminRequest('/test-activity', { token: fakeToken(1), minutesUntil: 11 }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({ precip: null, phase: null });
    expect(captured.activityPushes).toHaveLength(1);
    expect(captured.activityPushes[0].contentState).not.toHaveProperty('precip');
    expect(captured.activityPushes[0].contentState).not.toHaveProperty('phase');
    expect(captured.activityPushes[0].contentState.statusText).toBe('Rain incoming');
  });

  it('can end the activity', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    await plantWithActivity(harness, 1, Date.now());

    const { result, captured } = await capturing(rainAt(20), () =>
      worker.fetch(adminRequest('/test-activity', { token: fakeToken(1), precip: 'rain', event: 'end' }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({ ok: true, event: 'end', precip: 'rain', phase: 'ended' });
    expect(captured.activityPushes[0].event).toBe('end');
    expect(captured.activityPushes[0].contentState).toMatchObject({
      statusText: 'Rain ended',
      countdownTarget: null,
      heroText: 'Clear',
      subBold: 'Rain has stopped',
      segments: [],
      precip: 'rain',
      phase: 'ended',
    });
    expect(captured.activityPushes[0].aps).toHaveProperty('dismissal-date');
    // The token goes with the activity, as on the cron's end path; the device
    // record stays so ordinary alerts continue.
    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
    expect(harness.kv.raw(`device:${fakeToken(1)}`)).toBeDefined();
  });

  it('keeps the activity token after a plain update', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    await plantWithActivity(harness, 1, Date.now());

    await capturing(rainAt(20), () =>
      worker.fetch(adminRequest('/test-activity', { token: fakeToken(1), precip: 'rain' }), harness.env)
    );

    expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeDefined();
  });
});

describe('/test-cron dryRun', () => {
  const body = { token: fakeToken(1), lat: 41.8781, lon: -87.6298 };

  it('reports what the summary said without pushing anything', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;

    const { result, captured } = await capturing(
      rainAt(20, [{ condition: 'clear' }, { condition: 'snow' }]),
      () => worker.fetch(adminRequest('/test-cron', { ...body, dryRun: true }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      ok: true,
      result: 'rain_detected',
      precip: 'wintry',
      summary: ['clear', 'snow'],
      dryRun: true,
    });
    expect(captured.alertPushes).toBe(0);
    expect(captured.activityPushes).toHaveLength(0);
  });

  it('reports what the cron would push while it is raining: what is falling now, not snow later', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;

    const { result } = await capturing(
      (t) =>
        forecast(t, (i) => i < 40, {
          summary: [
            { startTime: new Date(t).toISOString(), condition: 'clear' },
            { startTime: new Date(t + 30 * 60_000).toISOString(), condition: 'snow' },
          ],
        }),
      () => worker.fetch(adminRequest('/test-cron', { ...body, dryRun: true }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      result: 'rain_detected',
      minutesUntilRain: 0,
      precip: 'rain',
      summary: ['clear', 'snow'],
    });
  });

  it('reports a null summary when WeatherKit sends none, and still does not throw', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;

    const { result } = await capturing(
      () => ({}),
      () => worker.fetch(adminRequest('/test-cron', { ...body, dryRun: true }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      result: 'no_forecast_data',
      precip: 'rain',
      precipSource: 'default',
      summary: null,
    });
  });

  it('reports hourly fallback precipitation diagnostics when forecastNextHour is absent', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    const hour = 3_600_000;

    const { result } = await capturing(
      (t) => ({
        forecastHourly: {
          hours: [-1, 0, 1, 2].map((h) => ({
            forecastStart: new Date(Math.floor(t / hour) * hour + h * hour).toISOString(),
            precipitationChance: 0.85,
            precipitationIntensity: 2.0,
            precipitationType: 'sleet',
            conditionCode: 'WintryMix',
          })),
        },
      }),
      () => worker.fetch(adminRequest('/test-cron', { ...body, dryRun: true }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      ok: true,
      result: 'rain_detected',
      precip: 'wintry',
      precipSource: 'hourly',
      summary: null,
      hourlyPrecipitationType: 'sleet',
      hourlyConditionCode: 'WintryMix',
      dryRun: true,
    });
  });

  it('reports precipSource=default when forecastHourly.hours is entirely outside the next-hour window', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;
    const hour = 3_600_000;

    const { result } = await capturing(
      (t) => ({
        forecastHourly: {
          hours: [-3, -2].map((h) => ({
            forecastStart: new Date(Math.floor(t / hour) * hour + h * hour).toISOString(),
            precipitationChance: 0.9,
            precipitationIntensity: 2.5,
            precipitationType: 'snow',
            conditionCode: 'Snow',
          })),
        },
      }),
      () => worker.fetch(adminRequest('/test-cron', { ...body, dryRun: true }), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({
      ok: true,
      result: 'no_forecast_data',
      precip: 'rain',
      precipSource: 'default',
      summary: null,
      dryRun: true,
    });
  });

  it('pushes the alert when not a dry run', async () => {
    const harness = makeHarness({ signingKey });
    harness.env.ADMIN_TOKEN = ADMIN;

    const { result, captured } = await capturing(rainAt(20), () =>
      worker.fetch(adminRequest('/test-cron', body), harness.env)
    );

    expect(result.status).toBe(200);
    expect(await result.json()).toMatchObject({ result: 'rain_detected', dryRun: false });
    expect(captured.alertPushes).toBe(1);
  });
});

// Regression coverage for expired 0:00 Dynamic Island Live Activity states.
describe('preventing expired 0:00 Live Activity states', () => {
  const APPLE_EPOCH_OFFSET = 978307200;

  it('ends a stranded Live Activity and clears its token on a dry tick (W1/W2)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      const captured = await tick(harness, (t) =>
        forecast(t, () => false, { firstMinuteOffsetMinutes: -1, summary: [{ condition: 'clear' }] })
      );

      expect(captured.alertPushes).toBe(0);
      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe('end');
      expect(captured.activityPushes[0].priority).toBe('10');
      expect(captured.activityPushes[0].contentState).toMatchObject({
        statusText: 'Rain ended',
        countdownTarget: null,
        heroText: 'Clear',
        segments: [],
        precip: 'rain',
      });
      expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
    } finally {
      vi.useRealTimers();
    }
  });

  it('sends nothing on a dry tick when no device has an active Live Activity', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now(), { withActivity: false });

      const captured = await tick(harness, (t) =>
        forecast(t, () => false, { firstMinuteOffsetMinutes: -1 })
      );

      expect(captured.alertPushes).toBe(0);
      expect(captured.activityPushes).toHaveLength(0);
    } finally {
      vi.useRealTimers();
    }
  });

  it('updates approaching Live Activity when rain shifts past leadTimeMinutes + CRON_PERIOD_MINUTES (W2)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now(), { leadTimeMinutes: 15 });

      // Rain shifted out to +45m (beyond 15 + 10 = 25m alert window): alert stays silent, card updates.
      const captured = await tick(harness, rainAt(45));

      expect(captured.alertPushes).toBe(0);
      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe('update');
      expect(captured.activityPushes[0].contentState.statusText).toBe('Rain incoming');
      expect(captured.activityPushes[0].contentState.countdownTarget).toBe(
        (Date.now() + 45 * 60_000) / 1000 - APPLE_EPOCH_OFFSET
      );
    } finally {
      vi.useRealTimers();
    }
  });

  it('ends a Live Activity when the only wet minute in the feed is strictly in the past', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      // minutes[0] dry at -2m, minutes[1] wet at -1m, minutes[2..] all dry.
      const captured = await tick(harness, (t) =>
        forecast(t, (i) => i === 1, { firstMinuteOffsetMinutes: -2, summary: [{ condition: 'rain' }] })
      );

      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe('end');
      expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
    } finally {
      vi.useRealTimers();
    }
  });

  it('never emits a past countdownTarget when rainStart is already in the past within slack, including mid-minute ticks (W3)', async () => {
    vi.useFakeTimers();
    try {
      // Mid-minute tick at 10:00:30Z: minutes[0] dry at 09:59:00Z, minutes[1] wet at 10:00:00Z covering now.
      vi.setSystemTime(new Date('2026-12-22T10:00:30.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      const captured = await tick(harness, () => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(Date.UTC(2026, 11, 22, 9, 59, 0) + i * 60_000).toISOString(),
            precipitationChance: i === 1 ? 0.9 : 0,
            precipitationIntensity: i === 1 ? 2 : 0,
          })),
          summary: [{ startTime: '2026-12-22T09:59:00.000Z', condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      const state = captured.activityPushes[0].contentState;
      expect(state.countdownTarget).toBeNull();
      expect(state.statusText).toBe('Raining now');
      expect(state.heroText).toBe('Raining');
    } finally {
      vi.useRealTimers();
    }
  });

  it('omits countdownTarget and shows Soon when rainStart is under 2 min ahead (W3b / stale-date floor)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      const captured = await tick(harness, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t - 40_000 + i * 60_000).toISOString(),
            precipitationChance: i >= 1 ? 0.9 : 0,
            precipitationIntensity: i >= 1 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].contentState).toMatchObject({
        statusText: 'Rain incoming',
        countdownTarget: null,
        heroText: 'Soon',
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it('omits countdownTarget and shows Ending when rain ends in under 2 min (including +20s without premature end)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      // minutes[0] wet at -40s, minutes[1] dry at +20s -> still raining for 20s, must update not end early.
      const captured = await tick(harness, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t - 40_000 + i * 60_000).toISOString(),
            precipitationChance: i === 0 ? 0.9 : 0,
            precipitationIntensity: i === 0 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe('update');
      expect(captured.activityPushes[0].contentState).toMatchObject({
        statusText: 'Raining now',
        countdownTarget: null,
        heroText: 'Ending',
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it('still updates an approaching Live Activity when rainStartEnabled is false (W4)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now(), { rainStartEnabled: false });

      const captured = await tick(harness, rainAt(10));

      expect(captured.alertPushes).toBe(0);
      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].event).toBe('update');
      expect(captured.activityPushes[0].contentState.statusText).toBe('Rain incoming');
    } finally {
      vi.useRealTimers();
    }
  });

  it('bounds APNs stale-date to exact rainEndMs and clamps non-null past targets to nowSeconds', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      // Exact +8m20s stop timestamp: must encode exact rainEndMs, not rounded +8m00s.
      const captured = await tick(harness, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t - 40_000 + i * 60_000).toISOString(),
            precipitationChance: i < 9 ? 0.9 : 0,
            precipitationIntensity: i < 9 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      const push = captured.activityPushes[0];
      const expectedUnix = Math.floor((Date.now() + 8 * 60_000 + 20_000) / 1000);
      expect(push.contentState.countdownTarget).toBe(expectedUnix - APPLE_EPOCH_OFFSET);
      expect(push.aps['stale-date']).toBe(expectedUnix - 15);

      // Direct APNs helper clamp: a non-null target <= nowSeconds clamps to nowSeconds, not +45m.
      const { sendLiveActivityUpdate, encodeActivityDate, LIVE_ACTIVITY_PRIORITY } = await import('../src/apns');
      let sentStaleDate: number | undefined;
      vi.stubGlobal('fetch', async (_url: RequestInfo | URL, init?: RequestInit) => {
        const body = JSON.parse(String(init?.body)) as { aps: Record<string, number> };
        sentStaleDate = body.aps['stale-date'];
        return new Response('', { status: 200 });
      });
      await sendLiveActivityUpdate(
        activityTokenFor(1),
        {
          statusText: 'Rain incoming',
          countdownTarget: encodeActivityDate(new Date(Date.now() - 5_000)),
          heroText: null,
          subBold: 'Rain expected',
          subRest: ' · next hour',
          boldFirst: true,
          rightText: '',
          segments: [],
          windowMinutes: 90,
          midLabel: '+45 min',
          endLabel: '+90 min',
          flagText: null,
          flagPosition: null,
          precip: 'rain',
          phase: 'starting',
        },
        harness.env,
        { event: 'update', priority: LIVE_ACTIVITY_PRIORITY.transition }
      );
      expect(sentStaleDate).toBe(Math.floor(Date.now() / 1000));
    } finally {
      vi.unstubAllGlobals();
      vi.useRealTimers();
    }
  });

  it('sends explicit phase on every production Live Activity push (starting, stopping, steady, ended)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));

      // 1. Approaching > 2m -> starting
      const hStart = makeHarness({ signingKey });
      await plantWithActivity(hStart, 1, Date.now());
      const startCaptured = await tick(hStart, rainAt(15));
      expect(startCaptured.activityPushes[0].contentState.phase).toBe('starting');

      // 2. Approaching < 2m (Soon) -> starting
      const hSoon = makeHarness({ signingKey });
      await plantWithActivity(hSoon, 2, Date.now());
      const soonCaptured = await tick(hSoon, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t - 40_000 + i * 60_000).toISOString(),
            precipitationChance: i >= 1 ? 0.9 : 0,
            precipitationIntensity: i >= 1 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));
      expect(soonCaptured.activityPushes[0].contentState).toMatchObject({
        heroText: 'Soon',
        phase: 'starting',
      });

      // 3. Raining now with dry minute ahead -> stopping
      const hStop = makeHarness({ signingKey });
      await plantWithActivity(hStop, 3, Date.now());
      const stopCaptured = await tick(hStop, rainingUntil(20));
      expect(stopCaptured.activityPushes[0].contentState.phase).toBe('stopping');

      // 4. Raining now < 2m left (Ending) -> stopping
      const hEnding = makeHarness({ signingKey });
      await plantWithActivity(hEnding, 4, Date.now());
      const endingCaptured = await tick(hEnding, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t - 40_000 + i * 60_000).toISOString(),
            precipitationChance: i === 0 ? 0.9 : 0,
            precipitationIntensity: i === 0 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));
      expect(endingCaptured.activityPushes[0].contentState).toMatchObject({
        heroText: 'Ending',
        phase: 'stopping',
      });

      // 5. Steady rain (no dry minute in series) -> steady
      const hSteady = makeHarness({ signingKey });
      await plantWithActivity(hSteady, 5, Date.now());
      const steadyCaptured = await tick(hSteady, steadyRain());
      expect(steadyCaptured.activityPushes[0].contentState.phase).toBe('steady');

      // 6. Rain ended -> ended
      const hEnded = makeHarness({ signingKey });
      await plantWithActivity(hEnded, 6, Date.now());
      const endedCaptured = await tick(hEnded, justStopped());
      expect(endedCaptured.activityPushes[0].contentState.phase).toBe('ended');
    } finally {
      vi.useRealTimers();
    }
  });

  it('formats State B stop subtitle as absolute local time when timeZoneIdentifier is stored and non-drifting copy when absent', async () => {
    vi.useFakeTimers();
    try {
      // Dec 29, 2026 18:32:00 PST (2026-12-30T02:32:00Z); +78 min = 7:50 PM PST.
      const baseMs = Date.parse('2026-12-30T02:32:00.000Z');
      vi.setSystemTime(new Date(baseMs));

      const withTz = makeHarness({ signingKey });
      await plantWithActivity(withTz, 1, baseMs, { timeZoneIdentifier: 'America/Los_Angeles' });

      const seventyEightMinForecast = (t: number) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 85 }, (_, i) => ({
            startTime: new Date(t + i * 60_000).toISOString(),
            precipitationChance: i < 78 ? 0.9 : 0,
            precipitationIntensity: i < 78 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      });

      const tzCaptured = await tick(withTz, seventyEightMinForecast);
      expect(tzCaptured.activityPushes).toHaveLength(1);
      const tzState = tzCaptured.activityPushes[0].contentState;
      expect(tzState.subBold).toBe('stops around 7:50 PM');
      expect(tzState.subBold).not.toMatch(/stops in about \d+ min/);
      expect(tzState.flagText).toBe('7:50 PM');
      expect(tzState.flagPosition).toBeCloseTo(78 / 90, 5);

      const withoutTz = makeHarness({ signingKey });
      await plantWithActivity(withoutTz, 2, baseMs);
      const noTzCaptured = await tick(withoutTz, seventyEightMinForecast);
      expect(noTzCaptured.activityPushes).toHaveLength(1);
      const noTzState = noTzCaptured.activityPushes[0].contentState;
      expect(noTzState.subBold).toBe('break ahead');
      expect(noTzState.subBold).not.toMatch(/stops in about \d+ min/);
      expect(noTzState.flagText).toBeNull();
      expect(noTzState.flagPosition).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it('omits live countdownTarget below 135s (120s OS staleDate floor + 15s lead buffer)', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-12-22T10:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, Date.now());

      // +125s remaining sits inside 120s floor + 15s lead, so it must send Ending (no countdownTarget).
      const captured = await tick(harness, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 60 }, (_, i) => ({
            startTime: new Date(t + 5_000 + i * 60_000).toISOString(),
            precipitationChance: i < 2 ? 0.9 : 0,
            precipitationIntensity: i < 2 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].contentState).toMatchObject({
        statusText: 'Raining now',
        countdownTarget: null,
        heroText: 'Ending',
        phase: 'stopping',
      });
    } finally {
      vi.useRealTimers();
    }
  });

  it('leaves omitted timeZoneIdentifier undefined on /register so State B uses break ahead instead of UTC', async () => {
    vi.useFakeTimers();
    try {
      const baseMs = Date.parse('2026-12-30T02:32:00.000Z');
      vi.setSystemTime(new Date(baseMs));
      const harness = makeHarness({ signingKey });
      const { lat, lon } = coordsForCell(0);

      const regRes = await worker.fetch(
        new Request('https://worker.test/register', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': '198.51.100.10' },
          body: JSON.stringify({
            token: fakeToken(1),
            lat,
            lon,
            leadTimeMinutes: 30,
          }),
        }),
        harness.env
      );
      expect(regRes.status).toBe(200);

      const actRes = await worker.fetch(
        new Request('https://worker.test/register-activity', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', 'CF-Connecting-IP': '198.51.100.10' },
          body: JSON.stringify({
            token: fakeToken(1),
            activityToken: activityTokenFor(1),
          }),
        }),
        harness.env
      );
      expect(actRes.status).toBe(200);

      const captured = await tick(harness, rainingUntil(20));
      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].contentState.subBold).toBe('break ahead');
      expect(captured.activityPushes[0].contentState.flagText).toBeNull();
      expect(captured.activityPushes[0].contentState.flagPosition).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });

  it('omits Worker track flag when rainEndMs exceeds the 90-minute track window', async () => {
    vi.useFakeTimers();
    try {
      const baseMs = Date.parse('2026-12-30T02:32:00.000Z');
      vi.setSystemTime(new Date(baseMs));
      const harness = makeHarness({ signingKey });
      await plantWithActivity(harness, 1, baseMs, { timeZoneIdentifier: 'America/Los_Angeles' });

      // 100 minutes until stop: past the 90-minute track window.
      const captured = await tick(harness, (t) => ({
        forecastNextHour: {
          minutes: Array.from({ length: 105 }, (_, i) => ({
            startTime: new Date(t + i * 60_000).toISOString(),
            precipitationChance: i < 100 ? 0.9 : 0,
            precipitationIntensity: i < 100 ? 2 : 0,
          })),
          summary: [{ startTime: new Date(t).toISOString(), condition: 'rain' }],
        },
      }));

      expect(captured.activityPushes).toHaveLength(1);
      expect(captured.activityPushes[0].contentState.subBold).toBe('stops around 8:12 PM');
      expect(captured.activityPushes[0].contentState.flagText).toBeNull();
      expect(captured.activityPushes[0].contentState.flagPosition).toBeNull();
    } finally {
      vi.useRealTimers();
    }
  });
});
