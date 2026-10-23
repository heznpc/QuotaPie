import type { AppConfig, TimeRange } from "./config";
import { DEFAULT_LOCALE, t, windowKindOf } from "./i18n";
import type { Locale } from "./i18n";
import type {
  AccountCollectionState,
  AccountState,
  Headline,
  HeadlineKind,
  ProviderStatus,
  QuotaObservation,
  WindowAnalysis,
} from "./types";

const HOUR_MS = 3_600_000;
const DAY_MS = 86_400_000;
const formatterCache = new Map<string, Intl.DateTimeFormat>();
const localPartsCache = new Map<string, { weekday: number; minutes: number }>();

function localParts(timestampMs: number, timeZone: string): { weekday: number; minutes: number } {
  const cacheKey = `${timeZone}:${Math.floor(timestampMs / 60_000)}`;
  const cached = localPartsCache.get(cacheKey);
  if (cached) return cached;
  let formatter = formatterCache.get(timeZone);
  if (!formatter) {
    formatter = new Intl.DateTimeFormat("en-US", {
      timeZone,
      weekday: "short",
      hour: "2-digit",
      minute: "2-digit",
      hourCycle: "h23",
    });
    formatterCache.set(timeZone, formatter);
  }
  const parts = formatter.formatToParts(new Date(timestampMs));
  const weekdayName = parts.find((part) => part.type === "weekday")?.value ?? "Mon";
  const weekdayMap: Record<string, number> = {
    Sun: 0,
    Mon: 1,
    Tue: 2,
    Wed: 3,
    Thu: 4,
    Fri: 5,
    Sat: 6,
  };
  const hour = Number(parts.find((part) => part.type === "hour")?.value ?? "0");
  const minute = Number(parts.find((part) => part.type === "minute")?.value ?? "0");
  const result = { weekday: weekdayMap[weekdayName] ?? 1, minutes: hour * 60 + minute };
  if (localPartsCache.size >= 50_000) localPartsCache.clear();
  localPartsCache.set(cacheKey, result);
  return result;
}

function parseClock(value: string): number {
  const [hourText = "0", minuteText = "0"] = value.split(":");
  const hour = Math.min(24, Math.max(0, Number(hourText)));
  const minute = Math.min(59, Math.max(0, Number(minuteText)));
  return hour * 60 + minute;
}

function rangesForDay(weekday: number, config: AppConfig): TimeRange[] {
  return weekday === 0 || weekday === 6
    ? config.profile.workSchedule.weekend
    : config.profile.workSchedule.weekday;
}

export function isActiveTime(timestampMs: number, config: AppConfig): boolean {
  const { weekday, minutes } = localParts(timestampMs, config.profile.timeZone);
  const currentRanges = rangesForDay(weekday, config);
  for (const range of currentRanges) {
    const start = parseClock(range.start);
    const end = parseClock(range.end);
    if (start === end) return true;
    if (start < end && minutes >= start && minutes < end) return true;
    if (start > end && minutes >= start) return true;
  }

  const previousWeekday = (weekday + 6) % 7;
  for (const range of rangesForDay(previousWeekday, config)) {
    const start = parseClock(range.start);
    const end = parseClock(range.end);
    if (start > end && minutes < end) return true;
  }
  return false;
}

export function activeHoursBetween(startMs: number, endMs: number, config: AppConfig): number {
  if (endMs <= startMs) return 0;
  const stepMs = 5 * 60_000;
  let activeMs = 0;
  for (let cursor = startMs; cursor < endMs; cursor += stepMs) {
    const slice = Math.min(stepMs, endMs - cursor);
    if (isActiveTime(cursor + slice / 2, config)) activeMs += slice;
  }
  return activeMs / HOUR_MS;
}

interface BurnSample {
  rate: number;
  increase: number;
  atMs: number;
  gapMs: number;
  activeHours: number;
}

function currentHistory(history: QuotaObservation[], latest: QuotaObservation): QuotaObservation[] {
  const ordered = history.filter((item) => item.observedAtMs <= latest.observedAtMs)
    .sort((a, b) => a.observedAtMs - b.observedAtMs);
  let start = 0;
  for (let index = 1; index < ordered.length; index++) {
    const previous = ordered[index - 1]!;
    const current = ordered[index]!;
    if (current.metadata?.collectorEpoch !== previous.metadata?.collectorEpoch ||
        (current.usedPercent != null && previous.usedPercent != null && current.usedPercent < previous.usedPercent) ||
        (current.resetsAtMs != null && previous.resetsAtMs != null &&
          Math.abs(current.resetsAtMs - previous.resetsAtMs) > 120_000)) start = index;
  }
  return ordered.slice(start);
}

function burnSamples(history: QuotaObservation[]): BurnSample[] {
  const result: BurnSample[] = [];
  for (let index = 1; index < history.length; index += 1) {
    const previous = history[index - 1];
    const current = history[index];
    if (!previous || !current || previous.usedPercent == null || current.usedPercent == null) continue;
    const gapMs = current.observedAtMs - previous.observedAtMs;
    if (gapMs < 10_000 || gapMs > 6 * HOUR_MS) continue;
    if (
      previous.resetsAtMs != null &&
      current.resetsAtMs != null &&
      Math.abs(previous.resetsAtMs - current.resetsAtMs) > 2 * 60_000
    ) {
      continue;
    }
    const increase = current.usedPercent - previous.usedPercent;
    if (increase < 0) continue;
    // Actual consumption counts at every hour, including outside a saved schedule.
    const activeHours = gapMs / HOUR_MS;
    const rate = increase / activeHours;
    if (Number.isFinite(rate) && rate >= 0) {
      result.push({ rate, increase, atMs: current.observedAtMs, gapMs, activeHours });
    }
  }
  return result;
}

function weightedBurn(samples: BurnSample[]): number | null {
  if (!samples.length) return null;
  const activeHours = samples.reduce((sum, sample) => sum + sample.activeHours, 0);
  if (activeHours <= 0) return null;
  const increase = samples.reduce((sum, sample) => sum + sample.increase, 0);
  return increase / activeHours;
}

export function addActiveHours(
  startMs: number,
  activeHours: number,
  config: AppConfig,
  stopAtMs: number,
): number | null {
  if (activeHours <= 0) return startMs;
  const stepMs = 5 * 60_000;
  let remainingMs = activeHours * HOUR_MS;
  for (let cursor = startMs; cursor < stopAtMs; cursor += stepMs) {
    const slice = Math.min(stepMs, stopAtMs - cursor);
    if (isActiveTime(cursor + slice / 2, config)) {
      if (remainingMs <= slice) return cursor + remainingMs;
      remainingMs -= slice;
    }
  }
  return null;
}

function reserveFor(snapshot: QuotaObservation, config: AppConfig): number {
  const reserve = config.reservePercent[snapshot.provider];
  if (snapshot.windowSeconds != null && snapshot.windowSeconds <= 6 * 3_600) return reserve.short;
  if (snapshot.windowSeconds != null && snapshot.windowSeconds >= 6 * 86_400) return reserve.weekly;
  return reserve.other;
}

export function analyzeWindow(
  latest: QuotaObservation,
  history: QuotaObservation[],
  config: AppConfig,
  nowMs = Date.now(),
): WindowAnalysis {
  const ageMs = Math.max(0, nowMs - latest.observedAtMs);
  let freshness: WindowAnalysis["freshness"] = "fresh";
  if (latest.usedPercent == null || latest.resetsAtMs == null) freshness = "unknown";
  else if (nowMs >= latest.resetsAtMs) freshness = "reset_due";
  else if (ageMs > config.collection.staleAfterSeconds * 1_000) freshness = "stale";

  const segment = currentHistory(history, latest);
  const samples = burnSamples(segment);
  const recentCutoff = nowMs - config.profile.recentLookbackMinutes * 60_000;
  const recentSamples = samples.filter((sample) => sample.atMs >= recentCutoff && sample.gapMs <= 30 * 60_000);
  const recentBurn = weightedBurn(recentSamples);
  const rapidCutoff = nowMs - config.alerts.rapidWindowMinutes * 60_000;
  // Direct endpoints also retain fast push updates that are too close
  // together for a stable hourly-rate estimate.
  const rapidBaseline = segment.find((item) => item.observedAtMs >= rapidCutoff && item.usedPercent != null);
  const rapidDropPercent = rapidBaseline?.usedPercent != null && latest.usedPercent != null
    ? Math.max(0, latest.usedPercent - rapidBaseline.usedPercent) : 0;
  const rapidIntervalMinutes = rapidBaseline == null ? 0 : (latest.observedAtMs - rapidBaseline.observedAtMs) / 60_000;

  const currentLocal = localParts(nowMs, config.profile.timeZone);
  const samePeriod = samples.filter((sample) => {
    const local = localParts(sample.atMs, config.profile.timeZone);
    const sameDayType = (local.weekday === 0 || local.weekday === 6) ===
      (currentLocal.weekday === 0 || currentLocal.weekday === 6);
    const hourDistance = Math.abs(Math.floor(local.minutes / 60) - Math.floor(currentLocal.minutes / 60));
    return sameDayType && Math.min(hourDistance, 24 - hourDistance) <= 2;
  });
  const personalPool = samePeriod.length >= 3 ? samePeriod : samples;
  const personalBurn = weightedBurn(personalPool);

  let blendedBurn: number | null = null;
  if (recentBurn != null && personalBurn != null) {
    const recentWeight = config.profile.recentWeight * Math.min(1, recentSamples.length / 5);
    blendedBurn = recentBurn * recentWeight + personalBurn * (1 - recentWeight);
  } else {
    blendedBurn = recentBurn ?? personalBurn;
  }

  const reservePercent = reserveFor(latest, config);
  const remainingPercent = latest.usedPercent == null ? null : Math.max(0, 100 - latest.usedPercent);
  const safeRemaining = latest.usedPercent == null
    ? null
    : Math.max(0, 100 - reservePercent - latest.usedPercent);
  const timeToResetMs = latest.resetsAtMs == null ? null : Math.max(0, latest.resetsAtMs - nowMs);
  const activeHours = timeToResetMs == null ? null : timeToResetMs / HOUR_MS;
  const safePace = safeRemaining != null && activeHours != null && activeHours > 0
    ? safeRemaining / activeHours
    : null;
  const paceRatio = blendedBurn != null && safePace != null && safePace > 0
    ? blendedBurn / safePace
    : null;

  let exhaustsAtMs: number | null = null;
  let minutesBeforeReset: number | null = null;
  let reserveReachesAtMs: number | null = null;
  let reserveMinutesBeforeReset: number | null = null;
  if (
    freshness === "fresh" &&
    remainingPercent != null && latest.usedPercent !== 0 &&
    recentBurn != null && recentBurn > 0 &&
    latest.resetsAtMs != null
  ) {
    const forecast = nowMs + remainingPercent / recentBurn * HOUR_MS;
    exhaustsAtMs = forecast < latest.resetsAtMs ? forecast : null;
    if (exhaustsAtMs != null) {
      minutesBeforeReset = (latest.resetsAtMs - exhaustsAtMs) / 60_000;
    }
    // A reserve warning forecasts the point where the usable budget ends,
    // while exhaustion continues to mean the entire allowance runs out.
    if (safeRemaining != null) {
      const reserveForecast = nowMs + safeRemaining / recentBurn * HOUR_MS;
      if (reserveForecast < latest.resetsAtMs) {
        reserveReachesAtMs = reserveForecast;
        reserveMinutesBeforeReset = (latest.resetsAtMs - reserveForecast) / 60_000;
      }
    }
  }

  const sampleCount = samples.length;
  // Polling more frequently does not create a longer usage history. Use
  // the evidence behind the current forecast, including unchanged samples
  // in its duration, but require repeated consumption for higher confidence.
  const confidenceSamples = recentBurn != null ? recentSamples : personalPool;
  const evidenceMs = confidenceSamples.reduce((sum, sample) => sum + sample.gapMs, 0);
  const consumptionSamples = confidenceSamples.filter((sample) => sample.increase > 0).length;
  const confidence: WindowAnalysis["confidence"] = blendedBurn == null
    ? "none"
    : confidenceSamples.length >= 20 && evidenceMs >= 2 * HOUR_MS && consumptionSamples >= 6
      ? "high"
      : confidenceSamples.length >= 6 && evidenceMs >= 30 * 60_000 && consumptionSamples >= 2
        ? "medium"
        : "low";

  // Risk is narrowed to one question: will this run dry before it resets?
  // With no samples to forecast from (confidence none), no risk is claimed.
  const projectedShortfall = minutesBeforeReset != null && minutesBeforeReset > 0;
  let riskLevel: WindowAnalysis["riskLevel"] = "none";
  if (freshness === "fresh") {
    if (projectedShortfall && paceRatio != null && paceRatio > 1 && confidence !== "none") {
      riskLevel = "at-risk";
    } else if (
      (paceRatio != null && paceRatio > 1) ||
      (remainingPercent != null && remainingPercent <= reservePercent)
    ) {
      riskLevel = "watch";
    }
  }

  let bottleneckScore = 0;
  if (latest.usedPercent != null) bottleneckScore += latest.usedPercent / 100;
  if (paceRatio != null && paceRatio > 1) bottleneckScore += Math.min(2, paceRatio - 1);
  if (remainingPercent != null && remainingPercent <= reservePercent) bottleneckScore += 1;
  if (freshness !== "fresh") bottleneckScore *= 0.25;

  return {
    provider: latest.provider,
    account: latest.account,
    bucket: latest.bucket,
    label: latest.label,
    windowSeconds: latest.windowSeconds,
    source: latest.source,
    quality: latest.quality,
    resetCreditsAvailable: Number.isSafeInteger(latest.resetCreditsAvailable) && latest.resetCreditsAvailable! >= 0
      ? latest.resetCreditsAvailable! : null,
    ...(latest.metadata ? { metadata: { ...latest.metadata } } : {}),
    freshness,
    observedAtMs: latest.observedAtMs,
    usedPercent: latest.usedPercent,
    remainingPercent,
    resetsAtMs: latest.resetsAtMs,
    timeToResetMs,
    reservePercent,
    showUsageSpeed: config.profile.showUsageSpeed,
    recentBurnPerHour: recentBurn,
    rapidDropPercent,
    rapidIntervalMinutes,
    personalBurnPerHour: personalBurn,
    blendedBurnPerHour: blendedBurn,
    safePacePerActiveHour: safePace,
    paceRatio,
    exhaustsAtMs,
    minutesBeforeReset,
    reserveReachesAtMs,
    reserveMinutesBeforeReset,
    confidence,
    sampleCount,
    activeHoursUntilReset: activeHours,
    bottleneckScore,
    riskLevel,
  };
}

export function groupStatuses(
  windows: WindowAnalysis[],
  accountLabel: (provider: ProviderStatus["provider"], account: string) => string = (_provider, account) => account,
): ProviderStatus[] {
  const providers = new Map<string, WindowAnalysis[]>();
  for (const window of windows) {
    const key = `${window.provider}\u0000${window.account}`;
    const list = providers.get(key) ?? [];
    list.push(window);
    providers.set(key, list);
  }
  return [...providers.values()].map((providerWindows) => {
    const first = providerWindows[0]!;
    const provider = first.provider;
    const account = first.account;
    const sorted = [...providerWindows].sort((a, b) => b.bottleneckScore - a.bottleneckScore);
    return {
      provider,
      account,
      accountLabel: accountLabel(provider, account),
      windows: providerWindows.sort((a, b) => (a.windowSeconds ?? 0) - (b.windowSeconds ?? 0)),
      bottleneckBucket: sorted[0]?.bucket ?? null,
      updatedAtMs: providerWindows.length
        ? Math.max(...providerWindows.map((window) => window.observedAtMs))
        : null,
    };
  });
}

export function analysisHistoryStart(config: AppConfig, nowMs = Date.now()): number {
  return nowMs - config.profile.historyDays * DAY_MS;
}

export function windowShortLabel(window: WindowAnalysis, locale: Locale = DEFAULT_LOCALE): string {
  const kind = windowKindOf(window.windowSeconds);
  // Look the name up directly. Deriving it by stripping words off a headline
  // sentence works until the next language, which is not a useful guarantee.
  return kind === "other" ? window.label : t(`window.${kind}`, {}, locale);
}

// Keep the actual remaining quota visible. Forecasts belong beside their
// measured evidence, not in place of the percentage in the menu bar.
export function buildHeadline(
  states: AccountState[],
  nowMs = Date.now(),
  locale: Locale = DEFAULT_LOCALE,
): Headline {
  const enabled = states.filter((state) => state.enabled);
  // The menu bar represents general Codex work. Separate model allowances
  // (for example Spark) remain in the account details and cannot take it over.
  const freshWindows = enabled.flatMap((state) =>
    state.collection.health === "recent-success"
      ? state.windows.filter((window) =>
        window.freshness === "fresh" && window.remainingPercent != null &&
        (window.provider !== "codex" || window.bucket.startsWith("codex:")))
      : []
  );
  const owner = (window: WindowAnalysis) =>
    enabled.find((state) => state.provider === window.provider && state.account === window.account) ?? null;

  const base = (kind: HeadlineKind): Headline => ({
    kind,
    provider: null,
    account: null,
    accountLabel: null,
    bucket: null,
    windowKind: null,
    windowLabel: null,
    remainingPercent: null,
    exhaustsAtMs: null,
    errorCategory: null,
    displayText: "",
    displayDetail: null,
  });

  // Compare the provider's actual window duration, not a plan name, a fixed
  // five-hour preference, or the time left until the next reset. Unknown or
  // invalid durations follow known windows. Remaining quota only breaks ties.
  const duration = (window: WindowAnalysis) =>
    window.windowSeconds != null && Number.isFinite(window.windowSeconds) && window.windowSeconds > 0
      ? window.windowSeconds : Infinity;
  const leader = [...freshWindows].sort((a, b) =>
    (duration(a) - duration(b)) || (a.remainingPercent! - b.remainingPercent!)
  )[0];
  if (leader) {
    const account = owner(leader);
    const windowKind = windowKindOf(leader.windowSeconds);
    return {
      ...base("normal"),
      provider: leader.provider,
      account: leader.account,
      accountLabel: account?.accountLabel ?? leader.account,
      bucket: leader.bucket,
      windowKind,
      windowLabel: leader.label,
      remainingPercent: leader.remainingPercent,
      exhaustsAtMs: leader.exhaustsAtMs,
      displayText: t("headline.remaining", {
        provider: providerName(leader.provider), windowKind, label: leader.label, percent: leader.remainingPercent!,
      }, locale),
      displayDetail: t("headline.detail", {
        provider: providerName(leader.provider), account: account?.accountLabel ?? leader.account, label: leader.label,
      }, locale),
    };
  }

  // An account whose collection has stalled gives no grounds for saying
  // things are fine. "No risk" and "cannot tell" are kept apart.
  const degraded = enabled.find((state) =>
    state.collection.health === "stale-success" ||
    (state.collection.health === "attempted-then-failed" && state.windows.length > 0)
  );
  if (degraded) {
    const last = degraded.windows.filter(window => window.remainingPercent != null && Number.isFinite(window.remainingPercent) &&
      (window.provider !== "codex" || window.bucket.startsWith("codex:")))
      .sort((a, b) => (duration(a) - duration(b)) || (a.remainingPercent! - b.remainingPercent!))[0];
    const windowKind = last ? windowKindOf(last.windowSeconds) : null;
    return {
      ...base("degraded"),
      provider: degraded.provider,
      account: degraded.account,
      accountLabel: degraded.accountLabel,
      bucket: last?.bucket ?? null,
      windowKind,
      windowLabel: last?.label ?? null,
      remainingPercent: last?.remainingPercent ?? null,
      errorCategory: degraded.collection.errorCategory,
      displayText: last ? t("headline.cached", { provider: providerName(last.provider), windowKind: windowKind ?? undefined,
        label: last.label, percent: last.remainingPercent! }, locale) : t("headline.degraded", {}, locale),
      displayDetail: `${providerName(degraded.provider)} · ${degraded.accountLabel} · ${
        collectionErrorText(degraded.collection, locale)
      }`,
    };
  }

  const needsSetup = enabled.find((state) =>
    state.collection.health === "never-attempted" || state.collection.health === "attempted-then-failed"
  );
  if (needsSetup || !freshWindows.length) {
    const target = needsSetup ?? enabled[0] ?? null;
    return {
      ...base("setup"),
      provider: target?.provider ?? null,
      account: target?.account ?? null,
      accountLabel: target?.accountLabel ?? null,
      errorCategory: target?.collection.errorCategory ?? null,
      displayText: t("headline.setup", {}, locale),
      displayDetail: target
        ? `${providerName(target.provider)} · ${target.accountLabel} · ${
          collectionErrorText(target.collection, locale)
        }`
        : t("headline.noAccounts", {}, locale),
    };
  }

  return { ...base("setup"), displayText: t("headline.setup", {}, locale) };
}

function providerName(provider: ProviderStatus["provider"]): string {
  return provider === "codex" ? "Codex" : "Claude";
}

export function collectionErrorText(
  collection: AccountCollectionState,
  locale: Locale = DEFAULT_LOCALE,
): string {
  if (collection.activeSource === "claude-desktop" && collection.errorCategory === "no-windows")
    return t("collection.desktop-no-windows", {}, locale);
  const key = collection.errorCategory ?? collection.health;
  return t(`collection.${key}`, {}, locale);
}
