// Tests for WHO the cron alerts and WHEN.
//
// abuse.test.ts drives scheduled() to count what a tick spends; nothing there
// asserts that the right device is alerted at the right minute. That gate is the
// product: an alert later than the lead time the user asked for (up to one
// server check period early is the accepted safe direction), a duplicate, or a
// missing one is (per VISION.md) a bug of the highest class. These pin the
// contract through the real scheduled() handler with a stubbed WeatherKit and a
// stubbed APNs, so the arithmetic inside the tick is what is under test.

import { describe, expect, it, beforeAll, beforeEach, vi } from 'vitest';
import worker, { isInQuietHours, isWet } from '../src/index';
import { DeviceRegistration } from '../src/types';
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

/**
 * A 60-minute WeatherKit `forecastNextHour`, one entry per minute. `wet(i)`
 * decides minute i; `firstMinuteOffset` shifts the whole series, because the
 * real feed's first timestamp is often a few minutes in the past by the time
 * the tick reads it.
 */
function forecast(
  now: number,
  wet: (i: number) => boolean,
  options: { firstMinuteOffsetMinutes?: number; chance?: number; intensity?: number } = {}
): { forecastNextHour: { minutes: Minute[] } } {
  const offset = (options.firstMinuteOffsetMinutes ?? 0) * 60_000;
  return {
    forecastNextHour: {
      minutes: Array.from({ length: 60 }, (_, i) => ({
        startTime: new Date(now + offset + i * 60_000).toISOString(),
        precipitationChance: wet(i) ? (options.chance ?? 0.9) : 0,
        precipitationIntensity: wet(i) ? (options.intensity ?? 2) : 0,
      })),
    },
  };
}

interface Planted {
  n: number;
  leadTimeMinutes?: number;
  rainStartEnabled?: boolean;
  rainEndEnabled?: boolean;
  quietHoursEnabled?: boolean;
  quietHoursStartMinutes?: number;
  quietHoursEndMinutes?: number;
  timeZoneIdentifier?: string;
}

/** Puts every device straight into KV, all in the same grid cell. */
async function plant(harness: Harness, devices: Planted[], now: number): Promise<void> {
  const { lat, lon } = coordsForCell(0);
  for (const d of devices) {
    await harness.kv.put(
      `device:${fakeToken(d.n)}`,
      JSON.stringify({
        token: fakeToken(d.n),
        lat,
        lon,
        leadTimeMinutes: d.leadTimeMinutes ?? 20,
        rainStartEnabled: d.rainStartEnabled,
        rainEndEnabled: d.rainEndEnabled,
        quietHoursEnabled: d.quietHoursEnabled,
        quietHoursStartMinutes: d.quietHoursStartMinutes,
        quietHoursEndMinutes: d.quietHoursEndMinutes,
        timeZoneIdentifier: d.timeZoneIdentifier,
        registeredAt: new Date(now - d.n * 1000).toISOString(),
        renewedAt: new Date(now).toISOString(),
      }),
      { expirationTtl: DEVICE_RECORD_TTL_SECONDS }
    );
  }
}

/** Plants a Live Activity push token for device `n`, as /register-activity would. */
async function plantActivity(harness: Harness, n: number, activityN: number, now: number): Promise<void> {
  await harness.kv.put(
    `activity:${fakeToken(n)}`,
    JSON.stringify({ activityToken: fakeToken(activityN), activityUpdatedAt: new Date(now).toISOString() }),
    { expirationTtl: DEVICE_RECORD_TTL_SECONDS, metadata: { activityToken: fakeToken(activityN) } }
  );
}

interface AlertPush {
  token: string;
  title: string;
}

interface ActivityPush {
  token: string;
  event: string;
  statusText: string;
  subBold: string;
}

/** Runs one real cron tick and returns every alert and Live Activity update it sent. */
async function tick(
  harness: Harness,
  forecastFor: (now: number) => unknown
): Promise<{ alerts: AlertPush[]; activities: ActivityPush[]; now: number }> {
  const now = Date.now();
  const alerts: AlertPush[] = [];
  const activities: ActivityPush[] = [];

  vi.stubGlobal('fetch', async (input: RequestInfo | URL, init?: RequestInit) => {
    const url = String(input instanceof Request ? input.url : input);
    if (url.includes('weatherkit.apple.com')) {
      return new Response(JSON.stringify(forecastFor(now)), { status: 200 });
    }
    if (url.includes('push.apple.com')) {
      const headers = new Headers(init?.headers);
      const token = url.slice(url.lastIndexOf('/') + 1);
      if (headers.get('apns-push-type') === 'alert') {
        const payload = JSON.parse(String(init?.body)) as { aps: { alert: { title: string } } };
        alerts.push({ token, title: payload.aps.alert.title });
      }
      if (headers.get('apns-push-type') === 'liveactivity') {
        const payload = JSON.parse(String(init?.body)) as {
          aps: { event: string; 'content-state': { statusText: string; subBold: string } };
        };
        const state = payload.aps['content-state'];
        activities.push({ token, event: payload.aps.event, statusText: state.statusText, subBold: state.subBold });
      }
      return new Response('', { status: 200 });
    }
    throw new Error(`Unexpected outbound request to ${url}`);
  });

  try {
    await worker.scheduled({} as ScheduledEvent, harness.env, {
      waitUntil: () => {},
      passThroughOnException: () => {},
    } as unknown as ExecutionContext);
  } finally {
    vi.unstubAllGlobals();
  }

  return { alerts, activities, now };
}

function alerted(alerts: AlertPush[]): string[] {
  return alerts.map((a) => a.token).sort();
}

describe('shared alert contract', () => {
  it.each([
    { chance: 0.5, intensity: 0, wet: true },
    { chance: 0.499, intensity: 0, wet: false },
    { chance: 0.4, intensity: 0.1, wet: true },
    { chance: 0.4, intensity: 0.099, wet: false },
    { chance: 0.2, intensity: 1, wet: true },
    { chance: 0.6, intensity: 0, wet: true },
  ])('classifies chance=$chance intensity=$intensity as wet=$wet', ({ chance, intensity, wet }) => {
    expect(isWet({ precipitationChance: chance, precipitationIntensity: intensity })).toBe(wet);
  });

  const device = (overrides: Partial<DeviceRegistration>): DeviceRegistration => ({
    token: fakeToken(1),
    lat: 0,
    lon: 0,
    leadTimeMinutes: 20,
    registeredAt: '2026-01-01T00:00:00.000Z',
    quietHoursEnabled: true,
    quietHoursStartMinutes: 22 * 60,
    quietHoursEndMinutes: 7 * 60,
    timeZoneIdentifier: 'America/Los_Angeles',
    ...overrides,
  });

  it('handles overnight and same-day windows at inclusive/exclusive boundaries', () => {
    const overnight = device({});
    expect(isInQuietHours(overnight, new Date('2026-01-01T06:00:00.000Z'))).toBe(true); // 22:00
    expect(isInQuietHours(overnight, new Date('2026-01-01T15:00:00.000Z'))).toBe(false); // 07:00

    const daytime = device({ quietHoursStartMinutes: 9 * 60, quietHoursEndMinutes: 17 * 60 });
    expect(isInQuietHours(daytime, new Date('2026-01-01T17:00:00.000Z'))).toBe(true); // 09:00
    expect(isInQuietHours(daytime, new Date('2026-01-02T01:00:00.000Z'))).toBe(false); // 17:00
  });

  it('uses IANA timezone rules across DST and timezone changes', () => {
    const losAngeles = device({ quietHoursStartMinutes: 22 * 60, quietHoursEndMinutes: 3 * 60 });
    expect(isInQuietHours(losAngeles, new Date('2026-03-08T09:30:00.000Z'))).toBe(true); // 01:30 PST
    expect(isInQuietHours(losAngeles, new Date('2026-03-08T10:30:00.000Z'))).toBe(false); // 03:30 PDT

    const morning = { quietHoursStartMinutes: 8 * 60, quietHoursEndMinutes: 9 * 60 };
    const instant = new Date('2026-01-01T16:30:00.000Z');
    expect(isInQuietHours(device({ ...morning, timeZoneIdentifier: 'America/Los_Angeles' }), instant)).toBe(true);
    expect(isInQuietHours(device({ ...morning, timeZoneIdentifier: 'America/New_York' }), instant)).toBe(false);
  });

  it('fails closed when an enabled quiet-hours record is incomplete', () => {
    expect(isInQuietHours(device({ timeZoneIdentifier: undefined }), new Date())).toBe(true);
  });

  it('suppresses both rain-start and rain-end alert pushes while quiet', async () => {
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T12:00:00.000Z'));
      const policy = {
        quietHoursEnabled: true,
        quietHoursStartMinutes: 11 * 60,
        quietHoursEndMinutes: 13 * 60,
        timeZoneIdentifier: 'UTC',
      };
      const starting = makeHarness({ signingKey });
      await plant(starting, [{ n: 1, ...policy }], Date.now());
      expect((await tick(starting, (t) => forecast(t, (i) => i >= 10))).alerts).toEqual([]);

      const ending = makeHarness({ signingKey });
      await plant(ending, [{ n: 2, ...policy }], Date.now());
      expect((await tick(ending, (t) => forecast(t, (i) => i < 20))).alerts).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('rain-start alerts', () => {
  it('reach a device only once the rain is inside its own lead time', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(
      harness,
      [
        { n: 1, leadTimeMinutes: 10 },
        { n: 2, leadTimeMinutes: 30 },
        { n: 3, leadTimeMinutes: 25 }, // inside the window on its lead time alone
      ],
      now
    );

    // Dry for 25 minutes, then rain for the rest of the hour.
    const { alerts } = await tick(harness, (t) => forecast(t, (i) => i >= 25));

    expect(alerted(alerts)).toEqual([fakeToken(2), fakeToken(3)].sort());
    expect(alerts.every((a) => a.title === 'Rain in ~25 min')).toBe(true);
  });

  it('widens the window by one cron period so the shortest lead time can fire on its first tick', async () => {
    // A 10-minute lead time equals the cron period: rain any further out than
    // 10 minutes used to land outside `<= leadTimeMinutes` and only alert on the
    // following tick, with under a minute of lead left. The first wet minute is
    // at i=20, exactly lead time plus one cron period, so the widened window's
    // upper edge is pinned as inclusive rather than merely bracketed.
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(harness, [{ n: 1, leadTimeMinutes: 10 }], now);

    const { alerts } = await tick(harness, (t) => forecast(t, (i) => i >= 20));

    expect(alerted(alerts)).toEqual([fakeToken(1)]);
  });

  it('still holds a ceiling: nothing fires further out than lead time plus one cron period', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(harness, [{ n: 1, leadTimeMinutes: 10 }], now);

    const { alerts } = await tick(harness, (t) => forecast(t, (i) => i >= 21));

    expect(alerts).toEqual([]);
  });

  it('still fire when the feed says the rain began a few minutes ago', async () => {
    // WeatherKit's minute series is often stamped a few minutes before the tick
    // reads it. A first wet minute slightly in the past is "starting now", not
    // a missed event — but one more than five minutes back is stale and skipped.
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], now);

    // Series starts 8 minutes ago; dry until minute 5 (= 3 minutes ago).
    const recent = await tick(harness, (t) =>
      forecast(t, (i) => i >= 5, { firstMinuteOffsetMinutes: -8 })
    );
    expect(alerted(recent.alerts)).toEqual([fakeToken(1)]);
    expect(recent.alerts[0].title).toBe('Rain starting now');

    // Same shape, but the first wet minute is 6 minutes back: too old.
    const stale = makeHarness({ signingKey });
    await plant(stale, [{ n: 1, leadTimeMinutes: 20 }], now);
    const late = await tick(stale, (t) =>
      forecast(t, (i) => i >= 2, { firstMinuteOffsetMinutes: -8 })
    );
    expect(late.alerts).toEqual([]);
  });

  it('reach devices where WeatherKit has no minute forecast, from the hourly one', async () => {
    // Outside forecastNextHour coverage the tick used to return before any
    // alert. Hourly readings: the current hour dry, the next wet — so rain
    // begins at the top of the next hour. The clock is pinned so that the
    // minutes to that hour are a chosen number, not whatever the wall clock
    // happens to read.
    const hourly = (t: number) => {
      const hour0 = t - (t % 3_600_000);
      return {
        forecastHourly: {
          hours: [0, 1, 2].map((h) => ({
            forecastStart: new Date(hour0 + h * 3_600_000).toISOString(),
            precipitationChance: h === 1 ? 0.9 : 0,
            precipitationIntensity: h === 1 ? 2 : 0,
          })),
        },
      };
    };
    const devices = [
      { n: 1, leadTimeMinutes: 60 },
      { n: 2, leadTimeMinutes: 20 },
    ];

    vi.useFakeTimers();
    try {
      // Five past: 55 minutes to the rain, inside the 60-minute lead time only.
      vi.setSystemTime(new Date('2026-01-01T10:05:00.000Z'));
      const early = makeHarness({ signingKey });
      await plant(early, devices, Date.now());
      const atFivePast = await tick(early, hourly);
      expect(alerted(atFivePast.alerts)).toEqual([fakeToken(1)]);
      expect(atFivePast.alerts[0].title).toBe('Rain in ~55 min');

      // Quarter to: 15 minutes, inside both.
      vi.setSystemTime(new Date('2026-01-01T10:45:00.000Z'));
      const late = makeHarness({ signingKey });
      await plant(late, devices, Date.now());
      const atQuarterTo = await tick(late, hourly);
      expect(alerted(atQuarterTo.alerts)).toEqual([fakeToken(1), fakeToken(2)].sort());
      expect(atQuarterTo.alerts.every((a) => a.title === 'Rain in ~15 min')).toBe(true);
    } finally {
      vi.useRealTimers();
    }
  });

  it('are not repeated for one onset, however long the ticks watch it approach', async () => {
    // A 60-minute lead time watches one shower come in for the best part of an
    // hour, and it is one event the whole way. The last two ticks here are past
    // the 30-minute floor, so it is the recorded onset holding them silent.
    vi.useFakeTimers();
    try {
      const noon = Date.parse('2026-01-01T12:00:00.000Z');
      vi.setSystemTime(new Date(noon));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 60 }], Date.now());

      // One fixed onset, 55 minutes out at noon, seen afresh by every tick.
      const onset = Date.parse('2026-01-01T12:55:00.000Z');
      const sameRain = (t: number) => forecast(t, (i) => t + i * 60_000 >= onset);

      const first = await tick(harness, sameRain);
      expect(alerted(first.alerts)).toEqual([fakeToken(1)]);
      expect(first.alerts[0].title).toBe('Rain in ~55 min');

      for (const minute of [10, 20, 30, 40, 50]) {
        vi.setSystemTime(new Date(noon + minute * 60_000));
        const later = await tick(harness, sameRain);
        expect(later.alerts).toEqual([]);
      }
    } finally {
      vi.useRealTimers();
    }
  });

  it('are floored at one every 30 minutes when the forecast onset oscillates', async () => {
    // The far end of the nowcast is where it is least sure, and `isWet`'s hard
    // chance cut flips a whole minute on a small change — so a single band can
    // read as an onset 50 minutes out on one tick and 59 on the next, each a
    // different onset. Without a floor that is a push every tick.
    vi.useFakeTimers();
    try {
      const noon = Date.parse('2026-01-01T12:00:00.000Z');
      vi.setSystemTime(new Date(noon));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 60 }], Date.now());

      const near = Date.parse('2026-01-01T12:50:00.000Z');
      const far = Date.parse('2026-01-01T13:09:00.000Z');
      const onsetAt = (onset: number) => (t: number) =>
        forecast(t, (i) => t + i * 60_000 >= onset);

      const first = await tick(harness, onsetAt(near));
      expect(alerted(first.alerts)).toEqual([fakeToken(1)]);

      // 19 minutes of wander each way — a distinct onset every time, and every
      // one of these ticks is inside the floor, the last exactly on its edge.
      for (const [minute, onset] of [
        [10, far],
        [20, near],
        [30, far],
      ] as const) {
        vi.setSystemTime(new Date(noon + minute * 60_000));
        const later = await tick(harness, onsetAt(onset));
        expect(later.alerts).toEqual([]);
      }
    } finally {
      vi.useRealTimers();
    }
  });

  it('still announce a second, distinct shower once the floor is past', async () => {
    // Suppressing on elapsed time alone swallowed this: at a 60-minute lead time
    // the record from the noon shower covered every tick until 13:15, so a
    // wholly different shower forecast inside that band was never announced —
    // the silent-alert failure VISION.md ranks alongside the duplicate. The
    // 30-minute floor still holds the tick before it, as it did at the base.
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T12:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 60 }], Date.now());

      // Shower A: 12:02 to 12:12, two minutes out.
      const first = await tick(harness, (t) => forecast(t, (i) => i >= 2 && i < 12));
      expect(alerted(first.alerts)).toEqual([fakeToken(1)]);
      expect(first.alerts[0].title).toBe('Rain in a few minutes');

      // A has passed, and the feed now shows shower B starting at 12:50.
      const onsetB = Date.parse('2026-01-01T12:50:00.000Z');
      const showerB = (t: number) => forecast(t, (i) => t + i * 60_000 >= onsetB);

      // 12:20, twenty minutes on: a distinct onset, but inside the floor.
      vi.setSystemTime(new Date('2026-01-01T12:20:00.000Z'));
      const held = await tick(harness, showerB);
      expect(held.alerts).toEqual([]);

      // 12:40, past the floor: B is nothing the noon alert covered.
      vi.setSystemTime(new Date('2026-01-01T12:40:00.000Z'));
      const second = await tick(harness, showerB);
      expect(alerted(second.alerts)).toEqual([fakeToken(1)]);
      expect(second.alerts[0].title).toBe('Rain in ~10 min');
    } finally {
      vi.useRealTimers();
    }
  });

  it('take an onset that has drifted by a cron period plus the slack for the same rain', async () => {
    // The edge of that judgement, past the floor so only the onset decides: one
    // shower's forecast onset wanders between ticks, and up to a tick's gap plus
    // the lag the series is stamped with, it is the rain already announced.
    const noon = Date.parse('2026-01-01T12:00:00.000Z');
    const onset = Date.parse('2026-01-01T12:55:00.000Z');
    const announce = async (): Promise<Harness> => {
      const harness = makeHarness({ signingKey });
      vi.setSystemTime(new Date(noon));
      await plant(harness, [{ n: 1, leadTimeMinutes: 60 }], Date.now());
      const first = await tick(harness, (t) => forecast(t, (i) => t + i * 60_000 >= onset));
      expect(alerted(first.alerts)).toEqual([fakeToken(1)]);
      return harness;
    };
    // Forty minutes on, so the 30-minute floor has expired either way.
    const driftedTo = async (harness: Harness, minutes: number) => {
      vi.setSystemTime(new Date(noon + 40 * 60_000));
      const moved = onset + minutes * 60_000;
      return tick(harness, (t) => forecast(t, (i) => t + i * 60_000 >= moved));
    };

    vi.useFakeTimers();
    try {
      const atEdge = await driftedTo(await announce(), 15);
      expect(atEdge.alerts).toEqual([]);

      const past = await driftedTo(await announce(), 16);
      expect(alerted(past.alerts)).toEqual([fakeToken(1)]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('treat a dedup record written before onset keying as the same rain', async () => {
    // `notified-start:` used to hold nothing but the time of the last alert.
    // Such a record says only "this device has been told about the rain it can
    // see now", so past the floor it goes on suppressing until it expires: a
    // deploy must not repeat an alert.
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T12:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], Date.now());
      await harness.kv.put(`notified-start:${fakeToken(1)}`, String(Date.now() - 40 * 60_000), {
        expirationTtl: 3600,
      });

      const { alerts } = await tick(harness, (t) => forecast(t, (i) => i >= 10));
      expect(alerts).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('are not repeated by the tick that watches one onset arrive', async () => {
    // Hourly-fallback path, where onsets sit on clock hours and the synthesized
    // series starts one cron period behind `now` — so at 13:00 the first minute
    // read is 12:50, still dry, and the 13:00 onset is still a rain START. The
    // default lead time alerts at 12:30 and every later tick in the span is the
    // same event, including the one that lands as the rain begins.
    const hourly = (wetHour: number) => () => ({
      forecastHourly: {
        hours: [11, 12, 13, 14].map((h) => ({
          forecastStart: new Date(Date.parse(`2026-01-01T${h}:00:00.000Z`)).toISOString(),
          precipitationChance: h === wetHour ? 0.9 : 0,
          precipitationIntensity: h === wetHour ? 2 : 0,
        })),
      },
    });

    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T12:30:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], Date.now());

      const first = await tick(harness, hourly(13));
      expect(alerted(first.alerts)).toEqual([fakeToken(1)]);
      expect(first.alerts[0].title).toBe('Rain in ~30 min');

      for (const at of ['12:40', '12:50', '13:00']) {
        vi.setSystemTime(new Date(`2026-01-01T${at}:00.000Z`));
        const later = await tick(harness, hourly(13));
        expect(later.alerts).toEqual([]);
      }
    } finally {
      vi.useRealTimers();
    }
  });

  it('are not repeated by a later tick that still sees the same onset ahead', async () => {
    // The dedup has to cover every tick that can alert one onset: at a
    // 30-minute lead time the tick 30 minutes after the first alert still sees
    // that onset (5 minutes out, so not yet raining) and used to announce it a
    // second time.
    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date('2026-01-01T12:00:00.000Z'));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 30 }], Date.now());

      // One fixed onset, 35 minutes out at noon, seen afresh by every tick.
      const onset = Date.parse('2026-01-01T12:35:00.000Z');
      const sameRain = (t: number) => forecast(t, (i) => t + i * 60_000 >= onset);

      const noon = await tick(harness, sameRain);
      expect(alerted(noon.alerts)).toEqual([fakeToken(1)]);
      expect(noon.alerts[0].title).toBe('Rain in ~35 min');

      for (const minute of [10, 20, 30]) {
        vi.setSystemTime(new Date(Date.parse('2026-01-01T12:00:00.000Z') + minute * 60_000));
        const later = await tick(harness, sameRain);
        expect(later.alerts).toEqual([]);
      }
    } finally {
      vi.useRealTimers();
    }
  });

  it('respect a device that turned rain-start alerts off', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(
      harness,
      [
        { n: 1, leadTimeMinutes: 30, rainStartEnabled: false },
        { n: 2, leadTimeMinutes: 30 }, // undefined means enabled
      ],
      now
    );

    const { alerts } = await tick(harness, (t) => forecast(t, (i) => i >= 10));
    expect(alerted(alerts)).toEqual([fakeToken(2)]);
  });

  it('are not sent while it is already raining', async () => {
    // Rain that is already falling is the rain-END path's business; a start
    // alert for it would be an interruption the user did not ask for.
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(harness, [{ n: 1, leadTimeMinutes: 60, rainEndEnabled: false }], now);

    const { alerts } = await tick(harness, (t) => forecast(t, () => true));
    expect(alerts).toEqual([]);
  });
});

describe('rain-end alerts', () => {
  it('go out only inside the last 30 minutes of the rain', async () => {
    const now = Date.now();

    const farOff = makeHarness({ signingKey });
    await plant(farOff, [{ n: 1 }], now);
    const early = await tick(farOff, (t) => forecast(t, (i) => i < 45));
    expect(early.alerts).toEqual([]);

    const soon = makeHarness({ signingKey });
    await plant(soon, [{ n: 1 }], now);
    const late = await tick(soon, (t) => forecast(t, (i) => i < 20));
    expect(alerted(late.alerts)).toEqual([fakeToken(1)]);
    expect(late.alerts[0].title).toBe('Rain ending soon');
  });

  it('respect a device that turned rain-end alerts off', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(
      harness,
      [
        { n: 1, rainEndEnabled: false },
        { n: 2 },
      ],
      now
    );

    const { alerts } = await tick(harness, (t) => forecast(t, (i) => i < 20));
    expect(alerted(alerts)).toEqual([fakeToken(2)]);
  });

  it('are not sent when the rain outlasts the forecast hour', async () => {
    const harness = makeHarness({ signingKey });
    const now = Date.now();
    await plant(harness, [{ n: 1 }], now);

    const { alerts } = await tick(harness, (t) => forecast(t, () => true));
    expect(alerts).toEqual([]);
  });
});

describe('snow alert copy', () => {
  // The Live Activity has said "Snow incoming" since the wintry port, but the
  // alert pushed in the same tick still said "Rain". The Worker is the only
  // alert sender, so its copy is the only copy a user sees.
  const snowing = (wet: (i: number) => boolean) => (t: number) => {
    const base = forecast(t, wet);
    return {
      ...base,
      forecastNextHour: { ...base.forecastNextHour, summary: [{ condition: 'snow' }] },
    };
  };

  it('names snow on the start alert', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1, leadTimeMinutes: 30 }], Date.now());
    const { alerts } = await tick(harness, snowing((i) => i >= 25));
    expect(alerts.map((a) => a.title)).toEqual(['Snow in ~25 min']);
  });

  it('names snow on the end alert', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1 }], Date.now());
    const { alerts } = await tick(harness, snowing((i) => i < 20));
    expect(alerts.map((a) => a.title)).toEqual(['Snow ending soon']);
  });

  it('names snow on the resume alert', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1 }], Date.now());
    // Falling now, a break opening before the next tick, then more behind it.
    const { alerts } = await tick(harness, snowing((i) => i < 5 || i >= 20));
    expect(alerts.map((a) => a.title)).toEqual(['More snow coming']);
  });

  it('keeps saying rain when the summary is rain', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1, leadTimeMinutes: 30 }], Date.now());
    const { alerts } = await tick(harness, (t) => {
      const base = forecast(t, (i) => i >= 25);
      return {
        ...base,
        forecastNextHour: { ...base.forecastNextHour, summary: [{ condition: 'rain' }] },
      };
    });
    expect(alerts.map((a) => a.title)).toEqual(['Rain in ~25 min']);
  });
});

describe('rain-resume alerts', () => {
  // The server's half of the app's "More rain coming": a break in the rain with
  // more behind it inside the hour. Registered devices get no local alerts at
  // all, so without this a short break went unannounced — the next start alert
  // fell inside the 30-minute floor of the one before it.

  /**
   * A minute series that is wet inside each [from, to) window, given as UTC
   * clock times, whose first minute lags the tick by `lagMinutes`.
   */
  const showers =
    (windows: Array<[string, string]>, lagMinutes = 0) =>
    (t: number) => {
      const first = t - lagMinutes * 60_000;
      return forecast(first, (i) =>
        windows.some(
          ([from, to]) =>
            first + i * 60_000 >= Date.parse(`2026-01-01T${from}:00.000Z`) &&
            first + i * 60_000 < Date.parse(`2026-01-01T${to}:00.000Z`)
        )
      );
    };
  const at = (clock: string) => vi.setSystemTime(new Date(`2026-01-01T${clock}:00.000Z`));

  it('announce rain coming back after a short break, inside the floor of the start alert', async () => {
    vi.useFakeTimers();
    try {
      at('12:00');
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], Date.now());
      const weather = showers([['12:02', '12:12'], ['12:25', '12:45']]);

      const first = await tick(harness, weather);
      expect(first.alerts.map((a) => a.title)).toEqual(['Rain in a few minutes']);

      // Ten minutes after that alert: it is raining, the break opens before the
      // next tick, and the rain behind it is announced in place of the end.
      at('12:10');
      const breaking = await tick(harness, weather);
      expect(breaking.alerts).toEqual([{ token: fakeToken(1), title: 'More rain coming' }]);

      // The next tick sees the same rain as an ordinary start: already told.
      at('12:20');
      expect((await tick(harness, weather)).alerts).toEqual([]);

      // Once it is falling again, the last break of the hour is an ordinary end.
      at('12:30');
      expect((await tick(harness, weather)).alerts.map((a) => a.title)).toEqual(['Rain ending soon']);
    } finally {
      vi.useRealTimers();
    }
  });

  it('are floored like any start alert when rain flickers off and on every tick', async () => {
    // Each tick sees a one-minute dip just ahead with rain right behind it. The
    // first resume is news; the ones after it, inside the floor, are a push
    // every ten minutes about the same rain.
    vi.useFakeTimers();
    try {
      at('12:00');
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], Date.now());
      const weather = showers([
        ['12:00', '12:08'],
        ['12:09', '12:18'],
        ['12:19', '12:28'],
        ['12:29', '12:40'],
      ]);

      const first = await tick(harness, weather);
      expect(first.alerts.map((a) => a.title)).toEqual(['More rain coming']);

      for (const clock of ['12:10', '12:20']) {
        at(clock);
        expect((await tick(harness, weather)).alerts).toEqual([]);
      }

      at('12:30');
      expect((await tick(harness, weather)).alerts.map((a) => a.title)).toEqual(['Rain ending soon']);
    } finally {
      vi.useRealTimers();
    }
  });

  it('wait for a break that opens before the next tick, ending as usual until then', async () => {
    vi.useFakeTimers();
    try {
      at('12:00');
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 20 }], Date.now());
      const weather = showers([['11:30', '12:20'], ['12:35', '13:30']]);

      const early = await tick(harness, weather);
      expect(early.alerts.map((a) => a.title)).toEqual(['Rain ending soon']);

      at('12:10');
      const opening = await tick(harness, weather);
      expect(opening.alerts.map((a) => a.title)).toEqual(['More rain coming']);
    } finally {
      vi.useRealTimers();
    }
  });

  it('are sent once per break, however many ticks still see it', async () => {
    // The minute feed lags the tick, so the tick after a break opens can still
    // start on the wet side of it and read the same break a second time.
    vi.useFakeTimers();
    try {
      at('12:10');
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 10 }], Date.now());
      const windows: Array<[string, string]> = [['12:00', '12:15'], ['12:30', '13:00']];

      const first = await tick(harness, showers(windows));
      expect(first.alerts.map((a) => a.title)).toEqual(['More rain coming']);

      at('12:20');
      const again = await tick(harness, showers(windows, 8));
      expect(again.alerts).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('are not followed by a start alert for the same rain, even when it is due past an hour out', async () => {
    // A resume can announce rain further out than the lead time, so its dedup
    // record has to last until that rain arrives — plus the drift one onset
    // is allowed — rather than the hour a start alert's would.
    vi.useFakeTimers();
    try {
      at('12:10');
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1, leadTimeMinutes: 10 }], Date.now());

      const resumed = await tick(harness, showers([['12:00', '12:15'], ['13:08', '14:00']]));
      expect(resumed.alerts.map((a) => a.title)).toEqual(['More rain coming']);

      // The onset has drifted 12 minutes later by the time it is inside the
      // start window, and the alert that announced it is an hour old.
      at('13:10');
      const due = await tick(harness, showers([['13:20', '14:00']]));
      expect(due.alerts).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });

  it('respect quiet hours and the rain-start opt-out, which leaves the end alert in place', async () => {
    vi.useFakeTimers();
    try {
      at('12:10');
      const harness = makeHarness({ signingKey });
      await plant(
        harness,
        [
          { n: 1 },
          { n: 2, rainStartEnabled: false },
          {
            n: 3,
            quietHoursEnabled: true,
            quietHoursStartMinutes: 12 * 60,
            quietHoursEndMinutes: 13 * 60,
            timeZoneIdentifier: 'UTC',
          },
          { n: 4, rainStartEnabled: false, rainEndEnabled: false },
        ],
        Date.now()
      );

      const { alerts } = await tick(harness, showers([['12:00', '12:12'], ['12:25', '12:45']]));
      expect(alerts.sort((a, b) => a.token.localeCompare(b.token))).toEqual([
        { token: fakeToken(1), title: 'More rain coming' },
        { token: fakeToken(2), title: 'Rain ending soon' },
      ]);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('Live Activity updates where WeatherKit has no minute forecast', () => {
  it('end the activity at the tick after a wet hour ends', async () => {
    // Hour 10 wet, hour 11 dry, one device with a Live Activity. The terminal
    // "Rain ended" update goes out at the tick that first sees a dry minute at
    // or before now behind a wet one. With the real feed that is the 11:00
    // tick, because the feed's first minute lags it; the synthesized series
    // begins one cron interval back for the same reason, so that tick still
    // opens on the last wet minutes of hour 10 instead of on a dry hour 11 it
    // would have returned from before any Live Activity work.
    const hour = (h: number) => Date.UTC(2026, 0, 1, h, 0, 0);
    const hourly = () => ({
      forecastHourly: {
        hours: [9, 10, 11, 12].map((h) => ({
          forecastStart: new Date(hour(h)).toISOString(),
          precipitationChance: h === 10 ? 0.9 : 0,
          precipitationIntensity: h === 10 ? 2 : 0,
        })),
      },
    });

    vi.useFakeTimers();
    try {
      vi.setSystemTime(new Date(hour(10) + 50 * 60_000));
      const harness = makeHarness({ signingKey });
      await plant(harness, [{ n: 1 }], Date.now());
      await plantActivity(harness, 1, 2, Date.now());

      // Ten to eleven: still raining, ten minutes left on the countdown.
      const tenTo = await tick(harness, hourly);
      expect(tenTo.activities).toEqual([
        { token: fakeToken(2), event: 'update', statusText: 'Raining now', subBold: 'stops in about 10 min' },
      ]);
      expect(alerted(tenTo.alerts)).toEqual([fakeToken(1)]);
      expect(tenTo.alerts[0].title).toBe('Rain ending soon');

      // On the hour: the dry minute has arrived, so the activity is ended and
      // its token dropped; the rain-end alert was already sent ten minutes ago.
      vi.setSystemTime(new Date(hour(11)));
      const onTheHour = await tick(harness, hourly);
      expect(onTheHour.activities).toEqual([
        { token: fakeToken(2), event: 'end', statusText: 'Rain ended', subBold: 'Rain has stopped' },
      ]);
      expect(harness.kv.raw(`activity:${fakeToken(1)}`)).toBeUndefined();
      expect(onTheHour.alerts).toEqual([]);

      // Ten past: a dry hour all round, nothing more to say.
      vi.setSystemTime(new Date(hour(11) + 10 * 60_000));
      const tenPast = await tick(harness, hourly);
      expect(tenPast.activities).toEqual([]);
      expect(tenPast.alerts).toEqual([]);
    } finally {
      vi.useRealTimers();
    }
  });
});

describe('what counts as a wet minute', () => {
  // This is the same OR predicate used by iOS: an actual amount or at least a
  // 50% chance is rain. These exercise it through the complete cron path.
  const rainAt10 = (options: { chance: number; intensity: number }) => (t: number) =>
    forecast(t, (i) => i >= 10, options);

  it('accepts a predicted amount even when chance is low', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1, leadTimeMinutes: 30 }], Date.now());
    const { alerts } = await tick(harness, rainAt10({ chance: 0.2, intensity: 0.1 }));
    expect(alerted(alerts)).toEqual([fakeToken(1)]);
  });

  it('accepts likely rain even when the predicted amount is zero', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1, leadTimeMinutes: 30 }], Date.now());
    const { alerts } = await tick(harness, rainAt10({ chance: 0.95, intensity: 0 }));
    expect(alerted(alerts)).toEqual([fakeToken(1)]);
  });

  it('sends nothing at all for a dry hour', async () => {
    const harness = makeHarness({ signingKey });
    await plant(harness, [{ n: 1, leadTimeMinutes: 60 }], Date.now());
    const { alerts } = await tick(harness, (t) => forecast(t, () => false));
    expect(alerts).toEqual([]);
  });
});
