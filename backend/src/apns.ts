import { Env, LiveActivityContentState, Precip } from './types';
import { formatError, isTimeoutError, logError } from './logger';

// Generate JWT for APNs authentication (same key as WeatherKit but different use)
// APNs provider tokens may be reused for up to 1 hour; regenerating one per push
// trips APNs "TooManyProviderTokenUpdates" (429). Cache and refresh every ~40 min.
let cachedAPNsJWT: { token: string; iat: number } | null = null;

async function generateAPNsJWT(env: Env): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedAPNsJWT && now - cachedAPNsJWT.iat < 40 * 60) {
    return cachedAPNsJWT.token;
  }
  const header = { alg: 'ES256', kid: env.APPLE_KEY_ID };
  const payload = { iss: env.APPLE_TEAM_ID, iat: now };

  const b64url = (buf: ArrayBuffer) =>
    btoa(String.fromCharCode(...new Uint8Array(buf)))
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '');

  const headerB64 = btoa(JSON.stringify(header)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const payloadB64 = btoa(JSON.stringify(payload)).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
  const signingInput = `${headerB64}.${payloadB64}`;

  const pem = env.APPLE_PRIVATE_KEY.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s|\\n/g, '');
  const keyData = Uint8Array.from(atob(pem), (c) => c.charCodeAt(0));

  const key = await crypto.subtle.importKey('pkcs8', keyData, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign']);
  const signature = await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, new TextEncoder().encode(signingInput));

  const token = `${signingInput}.${b64url(signature)}`;
  cachedAPNsJWT = { token, iat: now };
  return token;
}

// APNs rejections carry a machine-readable `reason` that decides whether the
// token is worth keeping. Callers need the status and reason to tell "this
// device is gone" apart from "APNs is having a bad day", so surface both
// instead of collapsing them into a string.
export class APNsError extends Error {
  constructor(
    readonly status: number,
    readonly reason: string
  ) {
    super(`APNs error ${status}: ${reason}`);
    this.name = 'APNsError';
  }

  // 410 is APNs telling us definitively that the token is no longer valid.
  get isUnregistered(): boolean {
    return this.status === 410 || this.reason.includes('Unregistered');
  }

  // BadDeviceToken is ambiguous: it's what a genuinely dead token returns, but
  // also what *every* token returns if APNS_ENV points at the wrong APNs host.
  // Callers must not treat a single occurrence as proof the device is gone.
  get isBadDeviceToken(): boolean {
    return this.reason.includes('BadDeviceToken');
  }
}

function parseAPNsReason(body: string): string {
  try {
    const parsed = JSON.parse(body) as { reason?: string };
    return parsed.reason ?? body;
  } catch {
    return body;
  }
}

export type Intensity = 'light' | 'moderate' | 'heavy';

export function intensityFromMmPerHr(mmPerHr: number): Intensity {
  if (mmPerHr < 2.5) return 'light';
  if (mmPerHr < 7.5) return 'moderate';
  return 'heavy';
}

// The noun every alert names, matching `precip`. The Live Activity has said
// "Snow incoming" since the wintry port; the alert pushed in the same tick has
// to agree with it, and since the Worker is the only alert sender this is the
// only place a snow alert's wording comes from.
function precipNoun(precip: Precip): string {
  return precip === 'wintry' ? 'Snow' : 'Rain';
}

export async function sendRainAlert(
  deviceToken: string,
  minutesUntilRain: number,
  env: Env,
  intensity: Intensity = 'light',
  precip: Precip = 'rain'
): Promise<void> {
  const noun = precipNoun(precip);
  const lead = intensity === 'light' ? noun : `${intensity[0].toUpperCase()}${intensity.slice(1)} ${noun.toLowerCase()}`;

  let title: string;
  let body: string;
  if (minutesUntilRain <= 0) {
    title = `${noun} starting now`;
    body = `${lead} is beginning in your area.`;
  } else if (minutesUntilRain <= 5) {
    title = `${noun} in a few minutes`;
    body = `${lead} starts in the next few minutes.`;
  } else {
    title = `${noun} in ~${minutesUntilRain} min`;
    body = `${lead} expected in about ${minutesUntilRain} minutes.`;
  }
  await sendNotification(deviceToken, { title, body }, 1, env);
}

// The server's copy of the app's "More rain coming" alert, worded the same.
export async function sendRainResumeAlert(
  deviceToken: string,
  minutesUntilRain: number,
  env: Env,
  precip: Precip = 'rain'
): Promise<void> {
  const noun = precipNoun(precip);
  const body = `${noun} returns in about ${Math.max(1, minutesUntilRain)} min.`;
  await sendNotification(deviceToken, { title: `More ${noun.toLowerCase()} coming`, body }, 1, env);
}

export async function sendRainEndAlert(
  deviceToken: string,
  env: Env,
  minutesUntilEnd = 0,
  precip: Precip = 'rain'
): Promise<void> {
  const noun = precipNoun(precip);
  const body =
    minutesUntilEnd <= 5
      ? `The ${noun.toLowerCase()} should stop in the next few minutes.`
      : `The ${noun.toLowerCase()} should stop in about ${minutesUntilEnd} minutes.`;
  await sendNotification(deviceToken, { title: `${noun} ending soon`, body }, 0, env);
}

// Bound upstream stalls so one hung APNs socket cannot stall a sequential cron tick.
export const APNS_TIMEOUT_MS = 8_000;

async function sendNotification(
  deviceToken: string,
  alert: { title: string; body: string },
  badge: number,
  env: Env
): Promise<void> {
  const host = env.APNS_ENV === 'sandbox' ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
  const startMs = Date.now();
  let status: number | undefined;
  try {
    const token = await generateAPNsJWT(env);
    const resp = await fetch(`https://${host}/3/device/${deviceToken}`, {
      method: 'POST',
      headers: {
        Authorization: `bearer ${token}`,
        'apns-topic': env.APNS_TOPIC,
        'apns-push-type': 'alert',
        'apns-priority': '10',
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        aps: { alert, badge, sound: 'default' },
      }),
      signal: AbortSignal.timeout(APNS_TIMEOUT_MS),
    });
    status = resp.status;

    if (!resp.ok) {
      const reason = parseAPNsReason(await resp.text());
      const durationMs = Date.now() - startMs;
      logError('apns.error', {
        pushType: 'alert',
        env: env.APNS_ENV,
        status: resp.status,
        reason,
        durationMs,
      });
      throw new APNsError(resp.status, reason);
    }
  } catch (err) {
    if (err instanceof APNsError) throw err;
    const durationMs = Date.now() - startMs;
    if (isTimeoutError(err)) {
      logError('apns.timeout', {
        pushType: 'alert',
        env: env.APNS_ENV,
        status,
        timeoutMs: APNS_TIMEOUT_MS,
        durationMs,
        error: formatError(err),
      });
    } else {
      logError('apns.error', {
        pushType: 'alert',
        env: env.APNS_ENV,
        status,
        durationMs,
        error: formatError(err),
      });
    }
    throw err;
  }
}

// ActivityKit decodes a Live Activity push's "content-state" with a default
// JSONDecoder, whose date strategy is `.deferredToDate` — NOT Unix epoch seconds.
// Foundation's reference date is 2001-01-01T00:00:00Z, which is 978307200 seconds
// after the Unix epoch. Any `Date?` field inside content-state (e.g. countdownTarget)
// must be encoded as seconds-since-2001, or ActivityKit will fail to decode the push.
// (The outer `aps` fields — timestamp/stale-date/dismissal-date — are unrelated to
// content-state and use ordinary Unix epoch seconds, per Apple's APNs docs.)
const APPLE_REFERENCE_DATE_OFFSET_SECONDS = 978307200;

export function encodeActivityDate(date: Date): number {
  return date.getTime() / 1000 - APPLE_REFERENCE_DATE_OFFSET_SECONDS;
}

export type LiveActivityEvent = 'update' | 'end';

// ActivityKit meters priority-10 Live Activity pushes against an hourly budget
// and throttles them once it is spent; priority 5 is delivered
// opportunistically and is what Apple asks for on updates that are not
// time-sensitive. The cron refreshes a raining card every tick, so sending
// all of those at 10 would spend the budget on keepalives and leave the
// pushes that change what the card says to be throttled.
//
//   TRANSITION (10) — the card's state changes: rain incoming, the terminal
//                     "Rain ended", and any `end` event.
//   KEEPALIVE  (5)  — the same state redrawn with fresher numbers: the
//                     raining-now refreshes, countdown or steady.
//
// The widget's countdown ticks on-device between pushes, so a keepalive that
// arrives a little late leaves the card correct, just slightly less fresh.
export const LIVE_ACTIVITY_PRIORITY = { transition: 10, keepalive: 5 } as const;
export type LiveActivityPriority = (typeof LIVE_ACTIVITY_PRIORITY)[keyof typeof LIVE_ACTIVITY_PRIORITY];

export interface LiveActivityPushOptions {
  event: LiveActivityEvent;
  // Required, not defaulted: every call site has to say which kind of push it
  // is making, or a new one would silently spend the transition budget.
  priority: LiveActivityPriority;
}

// `precip` is optional in this signature only so the test endpoint can send a
// payload without it, standing in for a pre-1.1.2 Worker. The invariant that
// production always sends it is enforced where the cron's content states are
// declared — each is annotated `LiveActivityContentState`, where the field is
// required. A transport function is the wrong place to hold that guarantee.
export async function sendLiveActivityUpdate(
  activityToken: string,
  contentState: Omit<LiveActivityContentState, 'precip'> & { precip?: Precip },
  env: Env,
  { event, priority }: LiveActivityPushOptions
): Promise<void> {
  const host = env.APNS_ENV === 'sandbox' ? 'api.sandbox.push.apple.com' : 'api.push.apple.com';
  const nowSeconds = Math.floor(Date.now() / 1000);

  const aps: Record<string, unknown> = {
    timestamp: nowSeconds,
    event,
    'content-state': contentState,
    'stale-date': nowSeconds + 45 * 60,
  };
  if (event === 'end') {
    aps['dismissal-date'] = nowSeconds + 5 * 60;
  }

  const startMs = Date.now();
  let status: number | undefined;
  try {
    const token = await generateAPNsJWT(env);
    const resp = await fetch(`https://${host}/3/device/${activityToken}`, {
      method: 'POST',
      headers: {
        Authorization: `bearer ${token}`,
        'apns-topic': `${env.APNS_TOPIC}.push-type.liveactivity`,
        'apns-push-type': 'liveactivity',
        'apns-priority': String(priority),
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({ aps }),
      signal: AbortSignal.timeout(APNS_TIMEOUT_MS),
    });
    status = resp.status;

    if (!resp.ok) {
      const reason = parseAPNsReason(await resp.text());
      const durationMs = Date.now() - startMs;
      logError('apns.error', {
        pushType: 'liveactivity',
        activityEvent: event,
        priority,
        env: env.APNS_ENV,
        status: resp.status,
        reason,
        durationMs,
      });
      throw new APNsError(resp.status, reason);
    }
  } catch (err) {
    if (err instanceof APNsError) throw err;
    const durationMs = Date.now() - startMs;
    if (isTimeoutError(err)) {
      logError('apns.timeout', {
        pushType: 'liveactivity',
        activityEvent: event,
        priority,
        env: env.APNS_ENV,
        status,
        timeoutMs: APNS_TIMEOUT_MS,
        durationMs,
        error: formatError(err),
      });
    } else {
      logError('apns.error', {
        pushType: 'liveactivity',
        activityEvent: event,
        priority,
        env: env.APNS_ENV,
        status,
        durationMs,
        error: formatError(err),
      });
    }
    throw err;
  }
}
