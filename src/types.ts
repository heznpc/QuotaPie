import type { MessageKey, MessageParams, WindowKind } from "./i18n";

import type { Provider, SourceQuality, QuotaObservation } from "../packages/quota-core/src/quota-types.js";
export type { Provider, SourceQuality, QuotaObservation } from "../packages/quota-core/src/quota-types.js";

export type EventKind =
  | "first_observation"
  | "scheduled_reset"
  | "external_relief"
  | "allowance_relief"
  | "schedule_rebased"
  | "meter_correction"
  | "source_unknown"
  | "source_changed"
  | "paid_usage"
  | "credit_topup"
  | "banked_reset_added"
  | "banked_reset_consumed"
  | "bucket_retired"
  | "window_changed"
  | "account_changed"
  | "plan_changed"
  | "out_of_order";

export type Severity = "info" | "warning" | "critical";

// The one list of event kinds that raise an alert. The delivery query and the
// trigger planner both derive from this: when they were written out separately,
// window_changed was added to the planner and not to the query, so the event was
// recorded and then never delivered.
export const ALERTABLE_EVENT_KINDS = [
  "scheduled_reset",
  "banked_reset_added",
  "banked_reset_consumed",
  "external_relief",
  "allowance_relief",
  "schedule_rebased",
  "paid_usage",
  "credit_topup",
  "window_changed",
  "account_changed",
  "plan_changed",
] as const satisfies readonly EventKind[];

export type AlertableEventKind = (typeof ALERTABLE_EVENT_KINDS)[number];

export function isAlertableEventKind(kind: string): kind is AlertableEventKind {
  return (ALERTABLE_EVENT_KINDS as readonly string[]).includes(kind);
}

export interface QuotaEvent {
  id?: number;
  provider: Provider;
  account: string;
  bucket: string;
  kind: EventKind;
  severity: Severity;
  occurredAtMs: number;
  confidence: "low" | "medium" | "high";
  /// A compatibility rendering, not canonical data. It was written in whatever
  /// locale the daemon had when the event was recorded, so a surface that
  /// localises must render from kind and details instead of reading this back
  /// as if it were meaning. (The SQLite column keeping the old name `summary`
  /// is a persistence detail; the mapper translates.)
  displayText: string;
  details: Record<string, string | number | boolean | null>;
}

export type Freshness = "fresh" | "stale" | "reset_due" | "unknown";

export interface WindowAnalysis {
  /** Provider-reported tickets for this account/reading; null is not zero. */
  resetCreditsAvailable?: number | null;
  provider: Provider;
  account: string;
  bucket: string;
  label: string;
  windowSeconds: number | null;
  source: string;
  quality: SourceQuality;
  /** Provider quota associations and permissions from this exact reading. */
  metadata?: QuotaObservation["metadata"];
  freshness: Freshness;
  observedAtMs: number;
  usedPercent: number | null;
  remainingPercent: number | null;
  resetsAtMs: number | null;
  timeToResetMs: number | null;
  reservePercent: number;
  showUsageSpeed?: boolean;
  recentBurnPerHour: number | null;
  rapidDropPercent?: number;
  rapidIntervalMinutes?: number;
  personalBurnPerHour: number | null;
  blendedBurnPerHour: number | null;
  safePacePerActiveHour: number | null;
  paceRatio: number | null;
  exhaustsAtMs: number | null;
  minutesBeforeReset: number | null;
  reserveReachesAtMs?: number | null;
  reserveMinutesBeforeReset?: number | null;
  confidence: "none" | "low" | "medium" | "high";
  sampleCount: number;
  activeHoursUntilReset: number | null;
  bottleneckScore: number;
  riskLevel: RiskLevel;
}

// Risk is "will this run dry before it resets", not "how much is left". 10%
// remaining with a reset in ten minutes is safe; 60% remaining that is
// projected to run out three days early is not.
export type RiskLevel = "none" | "watch" | "at-risk";

export interface ProviderStatus {
  provider: Provider;
  account: string;
  accountLabel: string;
  windows: WindowAnalysis[];
  bottleneckBucket: string | null;
  updatedAtMs: number | null;
}

export interface TriggerDecision {
  key: string;
  title: string;
  message: string;
  /// Required for QuotaPie-produced alerts. Optional only so third-party
  /// command integrations and rows queued by an older daemon keep working
  /// during a rolling upgrade.
  presentation?: NotificationPresentation;
  severity: Severity;
  eventId?: number;
  rearmWhenRemainingAbove?: number;
}

// Finished strings are retained for shell integrations and rolling upgrades,
// but native clients receive this semantic form and render it in the viewer's
// language. This is the localisation boundary: keys and data cross it; prose
// does not.
export interface LocalizedMessage {
  key: MessageKey;
  params: MessageParams;
}

export interface NotificationPresentation {
  title: LocalizedMessage;
  message: LocalizedMessage;
}

export type AppNotificationDisposition =
  | "scheduled"
  | "suppressed"
  | "expired"
  | "cancelled";

export const MACOS_NOTIFICATION_CHANNEL = "macos-notification";

// This is the durable hand-off from the daemon to the native menu bar app.
// It intentionally contains presentation data only: no provider credentials,
// session identifiers, or executable arguments cross this boundary.
export interface AppNotification {
  id: string;
  deliveryKey: string;
  alertKey: string;
  title: string;
  message: string;
  presentation: NotificationPresentation | null;
  severity: Severity;
  createdAtMs: number;
  expiresAtMs: number;
}

export interface AppNotificationClaim extends AppNotification {
  claimToken: string;
  claimedAtMs: number;
}

export type CollectionHealth =
  | "never-attempted"
  | "attempted-then-failed"
  | "stale-success"
  | "recent-success";

export interface CollectionStateRow {
  provider: Provider;
  account: string;
  lastAttemptMs: number | null;
  lastSuccessMs: number | null;
  lastError: string | null;
}

// Categorised by what the user can actually do about it. The raw provider
// message travels separately as detail, and no field ever carries a
// credential or token value.
export type CollectionErrorCategory =
  | "auth-required"
  | "auth-expired"
  | "claude-code-unavailable"
  | "claude-desktop-unavailable"
  | "claude-desktop-keychain"
  | "account-mismatch"
  | "access-denied"
  | "rate-limited"
  | "network"
  | "not-configured"
  | "isolation-unsafe"
  | "provider-error"
  | "no-windows";

// One account can have several sources (claude-oauth, claude-statusline).
// Storing health per source is what stops a failure in one from overwriting
// a recent success in the other.
export interface CollectionSourceStateRow {
  provider: Provider;
  account: string;
  source: string;
  lastAttemptMs: number | null;
  lastSuccessMs: number | null;
  lastError: string | null;
  lastErrorCategory: CollectionErrorCategory | null;
  accountPlan?: AccountPlan & { identity: string };
}

export const ACCOUNT_PLAN_KINDS = ["free", "pro", "max", "team", "enterprise", "unknown"] as const;
export type AccountPlanKind = typeof ACCOUNT_PLAN_KINDS[number];
export interface AccountPlan { kind: AccountPlanKind; observedAtMs: number }

export interface CollectionSourceState {
  source: string;
  health: CollectionHealth;
  lastAttemptAtMs: number | null;
  lastSuccessAtMs: number | null;
  errorCategory: CollectionErrorCategory | null;
  errorDetail: string | null;
}

export interface AccountCollectionState {
  health: CollectionHealth;
  activeSource: string | null;
  lastSuccessAtMs: number | null;
  errorCategory: CollectionErrorCategory | null;
  errorDetail: string | null;
  sources: CollectionSourceState[];
}

// A configured account never disappears just because it has no snapshots.
// The native UI needs to be able to render an honest empty or error state.
export interface AccountState {
  claudeAccess?: import("./claude-access").ClaudeAccessReport;
  connection?: "claude-desktop";
  desktopSessionFingerprint?: string;
  plan?: AccountPlan;
  nickname?: string;
  provider: Provider;
  account: string;
  accountLabel: string;
  enabled: boolean;
  collection: AccountCollectionState;
  windows: WindowAnalysis[];
  bottleneckBucket: string | null;
  updatedAtMs: number | null;
}

export type HeadlineKind = "normal" | "pace-risk" | "degraded" | "setup";

// The menu bar title is one conclusion, not a row of provider abbreviations.
// Which conclusion wins is decided here, where it can be tested; the app only
// draws it.
//
// The semantic fields are the contract. title and detail are a convenience
// rendering in the process locale, so a consumer that does not want to
// translate anything still has something to display, and one that does can
// ignore them entirely.
export interface Headline {
  kind: HeadlineKind;
  provider: Provider | null;
  account: string | null;
  accountLabel: string | null;
  bucket: string | null;
  windowKind: WindowKind | null;
  windowLabel: string | null;
  remainingPercent: number | null;
  exhaustsAtMs: number | null;
  errorCategory: CollectionErrorCategory | null;
  /// Compatibility renderings in the daemon's locale, for consumers that do not
  /// localise. Anything that does should build its sentence from the fields
  /// above; reading these back as meaning is how the two drift apart again.
  displayText: string;
  displayDetail: string | null;
}

export type ResumeTaskState = "waiting" | "ready" | "approved" | "resumed" | "dismissed";

// Only this privacy-reduced record is durable. The provider's native session
// id and working directory are resolved again from its own local session
// index when the user approves a resume.
export interface ResumeTask {
  id: string;
  taskKey: string;
  provider: Provider;
  account: string;
  projectLabel: string;
  bucket: string;
  registeredAtMs: number;
  registeredRemainingPercent: number;
  expectedResetAtMs: number | null;
  state: ResumeTaskState;
  readyAtMs: number | null;
  approvedAtMs: number | null;
  resumedAtMs: number | null;
  dismissedAtMs: number | null;
  updatedAtMs: number;
  errorDetail: string | null;
}

export interface ResumeTaskSummary {
  id: string;
  provider: Provider;
  account: string;
  accountLabel: string;
  projectLabel: string;
  state: ResumeTaskState;
  registeredAtMs: number;
  expectedResetAtMs: number | null;
  readyAtMs: number | null;
  errorDetail: string | null;
}

export interface ResumePlan {
  executable: string;
  arguments: string[];
  environment: Record<string, string>;
  workingDirectory: string;
}
