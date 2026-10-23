import Foundation

struct StatusPayload: Decodable {
    var nowMs: Double?
    var headline: Headline?
    var accounts: [AccountState]
    var collection: CollectionRefreshState?
    let events: [QuotaEvent]
    /// A short-lived capability issued by the local service. It is deliberately
    /// kept in memory and is required for every resume-task mutation.
    var actionToken: String?
    var resumeTasks: [ResumeTask]
    let jobs: [ManagedJobSummary]
    let recentWork: [RecentWork]
    let supportsRecentWork: Bool
    let recentWorkState: String
    let hostGoals: HostGoalsPayload?
    var autoResume: AutoResumePayload?
    let resetSignals: ResetSignalPayload?
    let resetTracking: ResetTracking?
    var compaction: CompactionPayload?
    var accountPool: AccountPoolPayload? = nil
    var routing: RoutingActivity? = nil
    var notificationPreferences: NotificationPreferences?

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        nowMs = try values.decodeIfPresent(Double.self, forKey: .nowMs)
        headline = try values.decodeIfPresent(Headline.self, forKey: .headline)
        accounts = try values.decodeIfPresent([AccountState].self, forKey: .accounts) ?? []
        collection = try values.decodeIfPresent(CollectionRefreshState.self, forKey: .collection)
        events = try values.decodeIfPresent([QuotaEvent].self, forKey: .events) ?? []
        actionToken = try values.decodeIfPresent(String.self, forKey: .actionToken)
        resumeTasks = try values.decodeIfPresent([ResumeTask].self, forKey: .resumeTasks) ?? []
        jobs = try values.decodeIfPresent([ManagedJobSummary].self, forKey: .jobs) ?? []
        recentWork = try values.decodeIfPresent([RecentWork].self, forKey: .recentWork) ?? []
        supportsRecentWork = try values.contains(.recentWork) && !values.decodeNil(forKey: .recentWork)
        recentWorkState = try values.decodeIfPresent(String.self, forKey: .recentWorkState) ?? "ready"
        hostGoals = try values.decodeIfPresent(HostGoalsPayload.self, forKey: .hostGoals)
        autoResume = try values.decodeIfPresent(AutoResumePayload.self, forKey: .autoResume)
        resetSignals = try values.decodeIfPresent(ResetSignalPayload.self, forKey: .resetSignals)
        resetTracking = try values.decodeIfPresent(ResetTracking.self, forKey: .resetTracking)
        compaction = try values.decodeIfPresent(CompactionPayload.self, forKey: .compaction)
        accountPool = try values.decodeIfPresent(AccountPoolPayload.self, forKey: .accountPool)
        routing = try values.decodeIfPresent(RoutingActivity.self, forKey: .routing)
        notificationPreferences = try values.decodeIfPresent(NotificationPreferences.self, forKey: .notificationPreferences)
    }

    private enum CodingKeys: String, CodingKey {
        case nowMs, headline, accounts, collection, events, actionToken, resumeTasks, jobs, recentWork, recentWorkState, hostGoals, autoResume, resetSignals, resetTracking, compaction, notificationPreferences, accountPool, routing
    }
}

struct HostGoalsPayload: Decodable {
    let items: [HostGoalLinkSummary]
}

/// The host owns the objective and goal status. QuotaPie only observes the
/// explicitly linked session and the separate local resume conditions.
struct HostGoalLinkSummary: Decodable, Identifiable {
    let id: String
    let taskId: String
    let provider: String
    let account: String
    let accountLabel: String
    let projectLabel: String
    let readState: String
    let objective: String?
    let hostStatus: String?
    let observedAtMs: Double?
    let expiresAtMs: Double?
    let resumeState: String

    func displayReadState(at nowMs: Double, transportUnavailable: Bool) -> String {
        if readState == "account_changed" { return "account_changed" }
        if transportUnavailable { return "stale" }
        if let expiresAtMs, expiresAtMs <= nowMs { return "stale" }
        guard ["loading", "ready", "no_goal", "unsupported", "error", "stale"].contains(readState) else {
            return "unknown"
        }
        if readState == "ready" {
            guard let observedAtMs, observedAtMs > 0, observedAtMs <= nowMs,
                  let expiresAtMs, expiresAtMs > observedAtMs else { return "stale" }
            guard provider == "codex", let objective, !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let hostStatus, Self.hostStates.contains(hostStatus) else { return "unknown" }
        }
        return readState
    }

    func visibleObjective(at nowMs: Double, transportUnavailable: Bool) -> String? {
        guard ["ready", "error", "stale"].contains(readState),
              ["ready", "error", "stale"].contains(displayReadState(at: nowMs, transportUnavailable: transportUnavailable)) else {
            return nil
        }
        return objective
    }

    var hostStatusTitle: String {
        guard let hostStatus, Self.hostStates.contains(hostStatus) else { return Strings.t("goals.host.unknown") }
        return Strings.t("goals.host." + hostStatus)
    }

    func resumeStatusTitle(at nowMs: Double, transportUnavailable: Bool) -> String {
        let state = displayReadState(at: nowMs, transportUnavailable: transportUnavailable)
        if ["no_goal", "unsupported"].contains(state) {
            if ["waiting", "approved", "resumed", "dismissed"].contains(resumeState) {
                return Strings.t("goals.resume." + resumeState)
            }
            return Strings.t("goals.resume.reviewInWork")
        }
        guard state == "ready", ["waiting", "ready", "approved", "resumed", "dismissed"].contains(resumeState) else {
            return Strings.t("goals.resume.unknown")
        }
        return Strings.t("goals.resume." + resumeState)
    }

    func canReview(_ tasks: [ResumeTask], at nowMs: Double, transportUnavailable: Bool) -> Bool {
        ["ready", "no_goal", "unsupported"].contains(displayReadState(at: nowMs, transportUnavailable: transportUnavailable))
            && id == taskId && UUID(uuidString: taskId) != nil
            && ["waiting", "ready", "approved"].contains(resumeState)
            && tasks.contains { $0.id == taskId && $0.provider == provider && $0.account == account && $0.isActive }
    }

    private static let hostStates = ["active", "paused", "blocked", "usageLimited", "budgetLimited", "complete"]
}

/// Recent local activity is evidence for choosing a session to open; it does
/// not imply that the work is unfinished or that observed tokens were wasted.
struct RecentWork: Decodable, Identifiable {
    let id: String
    let provider: String
    let account: String
    let accountLabel: String
    let projectLabel: String
    let tokenCount: Double
    let lastActiveAtMs: Double

    var providerTitle: String { provider == "codex" ? "Codex" : "Claude" }
    var accountTitle: String { accountLabel.isEmpty ? account : accountLabel }
    var tokenText: String {
        tokenCount.formatted(.number.precision(.fractionLength(0)).locale(Locale(identifier: Strings.localeIdentifier())))
    }

    static func isValidID(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        provider = try values.decode(String.self, forKey: .provider)
        account = try values.decode(String.self, forKey: .account)
        accountLabel = try values.decode(String.self, forKey: .accountLabel)
        projectLabel = try values.decode(String.self, forKey: .projectLabel)
        tokenCount = try values.decode(Double.self, forKey: .tokenCount)
        lastActiveAtMs = try values.decode(Double.self, forKey: .lastActiveAtMs)
        guard Self.isValidID(id), ["codex", "claude"].contains(provider),
              tokenCount.isFinite, tokenCount >= 0,
              lastActiveAtMs.isFinite, lastActiveAtMs > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "Invalid recent-work metadata"))
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, account, accountLabel, projectLabel, tokenCount, lastActiveAtMs
    }
}

struct RecentWorkOpenResponse: Decodable { let plan: ResumePlan }

struct AccountPoolPayload: Decodable {
    let enabled: Bool
    let accounts: [String]
    let recent: [RoutedAccountRequest]
    var error: String? = nil
    var reservePercent: [String: Int]? = nil
    var rejected: [PoolRequestRejection]? = nil
    var unresolvedRejections: UnresolvedPoolRejections? = nil
}
struct AccountPoolResponse: Decodable { let pool: AccountPoolPayload }

struct UnresolvedPoolRejections: Decodable {
    let count: Int
    let latestCode: String
    let latestAtMs: Double
}

struct PoolRequestRejection: Decodable, Identifiable {
    let requestId: String
    let sourceAccount: String
    let code: String
    let atMs: Double
    var recovered: Bool? = nil
    var id: String { requestId }
    var reasonKey: String {
        switch code {
        case "pool_lineage_unavailable", "pool_lineage_invalid": return "pool.history.lineage"
        case "pool_thread_identity_required": return "pool.history.thread"
        case "pool_source_quota_exhausted", "pool_target_quota_exhausted", "pool_account_cooldown": return "pool.history.quota"
        case "pool_storage_busy": return "pool.history.busy"
        case "pool_reserve_reached": return "pool.history.reserve"
        case "pool_reserve_quota_unavailable": return "pool.history.quotaUnknown"
        case "pool_source_auth_unavailable", "pool_target_auth_unavailable", "pool_auth_cooldown": return "pool.history.auth"
        case "pool_source_identity_mismatch", "pool_bound_identity_changed", "pool_bound_account_removed": return "pool.history.identity"
        case "pool_recovery_requires_full_history", "pool_attachment_account_unverified": return "pool.history.history"
        case "pool_model_unavailable", "pool_quota_scope_unsupported": return "pool.history.model"
        default: return "pool.history.other"
        }
    }
}

struct RoutedAccountRequest: Decodable {
    let sourceAccount: String
    let account: String
    let accountLabel: String
    let state: String
    let status: Int
    let atMs: Double
    var reason: String? = nil
}

/// Public execution metadata only. Registration and approval stay in the CLI;
/// prompts, step results and native session references are not part of this type.
struct ManagedJobSummary: Decodable, Identifiable {
    struct Policy: Decodable {
        let mode: String
    }

    let id: String
    let label: String
    let provider: String
    let account: String
    let state: String
    let completedSteps: Int
    let totalSteps: Int
    let reason: String?
    let policy: Policy

    var providerTitle: String {
        switch provider {
        case "codex": return "Codex"
        case "claude": return "Claude"
        default: return Strings.t("jobs.unknown")
        }
    }

    var stateTitle: String {
        switch state {
        case "waiting", "ready", "running", "review", "succeeded", "failed", "cancelled":
            return Strings.t("jobs.state.\(state)")
        default:
            return Strings.t("jobs.unknown")
        }
    }

    var policyTitle: String {
        switch policy.mode {
        case "manual", "auto": return Strings.t("jobs.policy.\(policy.mode)")
        default: return Strings.t("jobs.unknown")
        }
    }

    var progressTitle: String {
        Strings.t("jobs.progress", String(completedSteps), String(totalSteps))
    }

    var reasonTitle: String? {
        guard let reason, !reason.isEmpty else { return nil }
        switch reason {
        case "quota-collection-wait": return Strings.t("jobs.reason.collection")
        case "quota-wait", "quota-exhausted", "quota-reserve-wait": return Strings.t("jobs.reason.quota")
        case "quota-retry-review", "review-retry-requested": return Strings.t("jobs.reason.retry")
        case "execution-uncertain", "lease-expired": return Strings.t("jobs.reason.uncertain")
        case "policy-expired": return Strings.t("jobs.reason.expired")
        case "attempts-exhausted": return Strings.t("jobs.reason.attempts")
        case "cli-update-required": return Strings.t("jobs.reason.cliUpdate")
        case "auth-required": return Strings.t("jobs.reason.auth")
        case "provider-access-denied": return Strings.t("jobs.reason.access")
        case "result-limit": return Strings.t("jobs.reason.resultLimit")
        case "profile-changed": return Strings.t("jobs.reason.profile")
        case "workspace-unavailable": return Strings.t("jobs.reason.workspace")
        case "account-or-workspace-unavailable": return Strings.t("jobs.reason.accountWorkspace")
        case "dispatch-precondition-changed": return Strings.t("jobs.reason.precondition")
        case "quota-scope-unconfirmed", "quota-unavailable": return Strings.t("jobs.reason.scope")
        case "execution-failed", "legacy-step-failed": return Strings.t("jobs.reason.failed")
        case "account-binding-changed": return Strings.t("jobs.reason.accountChanged")
        case "user-cancelled": return Strings.t("jobs.reason.cancelled")
        default: return Strings.t("jobs.reason.unknown")
        }
    }
}

/// Work that QuotaPie observed pausing at a provider limit. The service owns
/// the state machine; the app only offers explicit, user-approved actions.
struct ResumeTask: Decodable, Identifiable {
    let id: String
    let provider: String
    let account: String
    let accountLabel: String
    let projectLabel: String
    let state: String
    let registeredAtMs: Double
    let expectedResetAtMs: Double?
    let readyAtMs: Double?
    let errorDetail: String?

    var providerTitle: String {
        provider == "codex" ? "Codex" : provider == "claude" ? "Claude" : provider
    }

    var accountTitle: String {
        accountLabel == account ? accountLabel : "\(accountLabel) [\(account)]"
    }

    var shortReference: String { "#\(id.prefix(8))" }

    var pausedReference: String {
        Strings.t("resume.pausedReference", DisplayFormat.clock(registeredAtMs), shortReference)
    }

    var isWaiting: Bool { state == "waiting" }
    var isReady: Bool { state == "ready" }
    var isApproved: Bool { state == "approved" }
    var isActive: Bool { isWaiting || isReady || isApproved }
}

/// The only executable material accepted from the service. No shell command or
/// prompt field exists in this wire type by design.
struct ResumePlan: Decodable {
    let executable: String
    let arguments: [String]
    let environment: [String: String]
    let workingDirectory: String
}

struct ResumeApprovalResponse: Decodable {
    let task: ResumeTask
    let plan: ResumePlan
}

/// JSON-safe values carried beside a localisation key. The daemon never sends
/// prose as meaning here: numbers and identifiers stay data until this app
/// renders them in the viewer's language.
enum MessageParameter: Decodable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null }
        else if let decoded = try? value.decode(Bool.self) { self = .bool(decoded) }
        else if let decoded = try? value.decode(Double.self) { self = .number(decoded) }
        else if let decoded = try? value.decode(String.self) { self = .string(decoded) }
        else {
            throw DecodingError.typeMismatch(
                MessageParameter.self,
                .init(codingPath: decoder.codingPath, debugDescription: "Expected a JSON scalar")
            )
        }
    }

    var text: String? {
        switch self {
        case .string(let value): return value
        case .number(let value):
            return value.rounded() == value ? String(Int(value)) : String(value)
        case .bool(let value): return String(value)
        case .null: return nil
        }
    }

    var number: Double? {
        if case .number(let value) = self { return value }
        return nil
    }
}

struct LocalizedMessagePayload: Decodable {
    let key: String
    let params: [String: MessageParameter]

    func rendered(fallback: String) -> String {
        guard let arguments else { return fallback }
        let effectiveKey = key == "event.external_relief" && params["resetTicketRecovery"]?.text == "true" ? "event.resetTicketRecovery" : key
        let result = Strings.format(effectiveKey, arguments: arguments)
        return result == effectiveKey ? fallback : result
    }

    private var arguments: [CVarArg]? {
        func text(_ name: String) -> String? { params[name]?.text }
        func required(_ names: String...) -> [CVarArg]? {
            let values = names.compactMap(text)
            return values.count == names.count ? values.map { $0 as CVarArg } : nil
        }

        switch key {
        case "model.notice.compaction", "model.notice.savings", "model.notice.original", "model.notice.unknown",
             "alert.work.notice.message", "alert.work.forecastUnavailable.message":
            return []
        case "model.notice.request":
            return required("fromLabel", "toLabel")
        case "model.notice.confirmed":
            return required("toLabel", "label")
        case "model.notice.completed":
            guard let to = text("toLabel"), let detail = text("detail"), let label = text("label") else { return nil }
            return [to, detail, label == "?" ? Strings.t("model.notice.unknown") : label]
        case "model.notice.failed", "model.notice.providerFailed", "model.notice.cancelled":
            return required("toLabel", "detail")
        case "signal.resetCredits", "signal.credits", "signal.limits", "signal.student", "signal.discounts", "signal.events":
            return required("provider")
        case "signal.claude.possible", "signal.claude.announced", "signal.claude.reported", "signal.claude.updated", "signal.claude.withdrawn",
             "signal.possible", "signal.announced", "signal.reported", "signal.updated", "signal.withdrawn":
            return []
        case "signal.message.relay", "signal.message.direct":
            return required("source", "detail", "url")
        case "alert.remaining.title", "alert.stale.title",
             "alert.rapid.title",
             "alert.event.title.payment",
             "alert.event.title.creditAdded", "alert.event.title.resetCredits",
             "alert.event.title.resync", "alert.event.title.recovered", "alert.pace.title.measured",
             "alert.pace.title.projected", "alert.resume.ready.title", "alert.resume.auto.title":
            return required("provider", "account")
        case "alert.remaining.message":
            return required("label", "percent", "threshold")
        case "alert.rapid.message":
            return required("label", "minutes", "drop", "percent")
        case "alert.stale.message", "alert.resume.ready.message",
             "alert.resume.auto.waiting.message", "alert.resume.auto.queued.message",
             "alert.resume.auto.resumed.message", "alert.resume.auto.review.message":
            return required("label")
        case "alert.resume.auto.incident.title":
            return required("label")
        case "alert.resume.auto.incident.waiting.message", "alert.resume.auto.incident.queued.message",
             "alert.resume.auto.incident.resumed.message", "alert.resume.auto.incident.review.message":
            guard let source = text("sourceAccount") else { return nil }
            var context = Strings.t("alert.resume.auto.source", source)
            if let target = text("quotaAccountLabel"), !target.isEmpty,
               let state = text("quotaTargetState"), ["candidate", "confirmed", "used"].contains(state) {
                context = Strings.t("alert.resume.auto.quota." + state, target) + "\n" + context
            }
            return [context]
        case "alert.resume.auto.source":
            return required("sourceAccount")
        case "alert.resume.auto.quota.candidate", "alert.resume.auto.quota.confirmed", "alert.resume.auto.quota.used":
            return required("quotaAccountLabel")
        case "alert.resume.auto.scanUnavailable.message":
            return []
        case "alert.jobs.title":
            return required("label")
        case "alert.jobs.ready.message", "alert.jobs.succeeded.message",
             "alert.jobs.failed.message", "alert.jobs.review.message":
            return []
        case "alert.pace.message.measured", "alert.pace.message.projected":
            guard let label = text("label") else { return nil }
            let gap = params["minutes"]?.number.map {
                DisplayFormat.interval(milliseconds: $0 * 60_000)
            } ?? text("detail")
            guard let gap else { return nil }
            return [label, gap]
        case "alert.event.title.window", "alert.event.title.account", "alert.event.title.plan":
            return required("account")
        case "alert.test.title", "alert.test.message", "event.account_changed":
            return []
        case "event.paid_usage":
            guard let provider = text("provider") else { return nil }
            return [provider, text("balanceBefore") ?? "?", text("balanceAfter") ?? "?"]
        case "event.credit_topup":
            guard let provider = text("provider") else { return nil }
            let delta = params["balanceAdded"]?.number ?? params["balanceAfter"]?.number.flatMap { after in params["balanceBefore"]?.number.map { after - $0 } }
            return [provider, text("balanceBefore") ?? "?", text("balanceAfter") ?? "?", delta?.formatted(.number.precision(.fractionLength(0...2))) ?? "?"]
        case "event.banked_reset_added", "event.banked_reset_consumed":
            let added = key == "event.banked_reset_added"
            let delta = params[added ? "countAdded" : "countUsed"]?.number ?? params["countAfter"]?.number.flatMap { after in params["countBefore"]?.number.map { abs(after - $0) } }
            var values: [CVarArg] = [text("countBefore") ?? "?", text("countAfter") ?? "?", delta?.formatted(.number.precision(.fractionLength(0...2))) ?? "?"]
            if !added { values.append(text("quotaRecovered") == "true" ? Strings.t("resetTickets.recovered") : Strings.t("resetTickets.pending")) }
            return values
        case "event.window_changed":
            return required("fromLabel", "toLabel")
        case "event.plan_changed":
            return required("fromPlan", "toPlan")
        case "event.first_observation", "event.out_of_order", "event.source_changed",
             "event.source_unknown", "event.scheduled_reset", "event.external_relief", "event.resetTicketRecovery",
             "event.allowance_relief", "event.meter_correction", "event.schedule_rebased",
             "event.bucket_retired":
            return required("label")
        default:
            return nil
        }
    }
}

struct NotificationPresentationPayload: Decodable {
    let title: LocalizedMessagePayload
    let message: LocalizedMessagePayload
}

/// A durable alert claimed from the local QuotaPie service. The claim token is
/// an opaque, short-lived capability and must only be sent back to the matching
/// completion or release endpoint.
struct ClaimedNotification: Decodable, Identifiable {
    let id: String
    let title: String
    let message: String
    let presentation: NotificationPresentationPayload?
    let severity: String
    let createdAtMs: Double
    let expiresAtMs: Double
    let claimToken: String

    var requestIdentifier: String {
        if presentation?.title.key == "model.notice.compaction",
           case .string(let group) = presentation?.message.params["notificationGroup"],
           group.utf8.count == 64,
           group.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
            // The OS replaces this thread's displayed notice. Delivery claims
            // and the completion ledger still use the individual outbox row ID.
            return "local.quotapie.compaction.\(group)"
        }
        if presentation?.title.key == "alert.resume.auto.incident.title",
           presentation?.message.key.hasPrefix("alert.resume.auto.incident.") == true,
           case .string(let group) = presentation?.message.params["notificationGroup"],
           group.utf8.count == 64,
           group.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil {
            return "local.quotapie.auto-resume.\(group)"
        }
        return "local.quotapie.notification.\(id.lowercased())"
    }

    var localizedTitle: String {
        presentation?.title.rendered(fallback: title) ?? title
    }

    var localizedMessage: String {
        presentation?.message.rendered(fallback: message) ?? message
    }
}

struct NotificationClaimResponse: Decodable {
    let notification: ClaimedNotification?
}

enum NotificationCompletionDisposition: String {
    case scheduled
    case suppressed
    case expired
}

/// Menu bar reading for the selected account, with a backend fallback before selection.
struct Headline: Decodable {
    let kind: String
    let provider: String?
    let account: String?
    let accountLabel: String?
    let bucket: String?
    let windowKind: String?
    let windowLabel: String?
    let remainingPercent: Double?
    let exhaustsAtMs: Double?
    let errorCategory: String?
    /// The backend's own rendering, kept as a fallback for anything this app
    /// has no localisation for. Prefer building the sentence from the fields
    /// above so the app follows the viewer's language, not the daemon's.
    let displayText: String
    let displayDetail: String?

    init(account: AccountState) {
        let window = account.overviewWindow
        kind = window?.freshness == "fresh" && account.collection.isHealthy && window?.remainingPercent != nil
            ? "normal" : "degraded"
        provider = account.provider
        self.account = account.account
        accountLabel = account.accountLabel
        bucket = window?.bucket
        windowKind = nil
        windowLabel = window?.shortLabel
        remainingPercent = window?.remainingPercent
        exhaustsAtMs = window?.exhaustsAtMs
        errorCategory = account.collection.errorCategory ?? (window == nil ? "never-attempted" : "stale-success")
        displayText = ""
        displayDetail = nil
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decode(String.self, forKey: .kind)
        provider = try values.decodeIfPresent(String.self, forKey: .provider)
        account = try values.decodeIfPresent(String.self, forKey: .account)
        accountLabel = try values.decodeIfPresent(String.self, forKey: .accountLabel)
        bucket = try values.decodeIfPresent(String.self, forKey: .bucket)
        windowKind = try values.decodeIfPresent(String.self, forKey: .windowKind)
        windowLabel = try values.decodeIfPresent(String.self, forKey: .windowLabel)
        remainingPercent = try values.decodeIfPresent(Double.self, forKey: .remainingPercent)
        exhaustsAtMs = try values.decodeIfPresent(Double.self, forKey: .exhaustsAtMs)
        errorCategory = try values.decodeIfPresent(String.self, forKey: .errorCategory)
        // The fallback to the old names lives only here, at the decoding
        // boundary, so it cannot spread back into the app: an older daemon
        // sends title/detail, a current one sends displayText/displayDetail.
        displayText = try values.decodeIfPresent(String.self, forKey: .displayText)
            ?? values.decodeIfPresent(String.self, forKey: .title)
            ?? ""
        displayDetail = try values.decodeIfPresent(String.self, forKey: .displayDetail)
            ?? values.decodeIfPresent(String.self, forKey: .detail)
    }

    private enum CodingKeys: String, CodingKey {
        case kind, provider, account, accountLabel, bucket, windowKind, windowLabel
        case remainingPercent, exhaustsAtMs, errorCategory
        case displayText, displayDetail, title, detail
    }

    /// The conclusion, said in the viewer's language.
    var localizedTitle: String {
        switch kind {
        case "pace-risk", "normal":
            guard let remainingPercent else { return displayText }
            let providerName = provider == "codex" ? "Codex" : provider == "claude" ? "Claude" : provider ?? ""
            let name = windowKind.flatMap(Self.windowName) ?? windowLabel ?? ""
            return Strings.t("headline.remaining", providerName, name, String(Int(remainingPercent.rounded())))
        case "degraded": return cachedTitle
        case "setup": return Strings.t("headline.setup")
        default: return displayText
        }
    }

    var cachedTitle: String {
        cachedTitle(reason: nil)
    }

    func cachedTitle(reason: String?) -> String {
        guard let remainingPercent, remainingPercent.isFinite else { return reason ?? Strings.t("headline.degraded") }
        let providerName = provider == "codex" ? "Codex" : provider == "claude" ? "Claude" : provider ?? ""
        let name = windowKind.flatMap(Self.windowName) ?? windowLabel ?? ""
        if let reason {
            return Strings.t("headline.cachedReason", providerName, name, String(Int(remainingPercent.rounded())), reason)
        }
        return Strings.t("headline.cached", providerName, name, String(Int(remainingPercent.rounded())))
    }

    /// The supporting line, also said in the viewer's language. Falling back to
    /// the backend's `detail` here is what left a Korean title sitting above an
    /// English sentence.
    var localizedDetail: String? {
        guard let provider else { return displayDetail }
        let providerName = provider == "codex" ? "Codex" : provider == "claude" ? "Claude" : provider
        var parts = [providerName]
        if let accountLabel { parts.append(accountLabel) }
        switch kind {
        case "pace-risk", "normal":
            if let windowKind, let name = Self.windowName(windowKind) { parts.append(name) }
            else if let windowLabel { parts.append(windowLabel) }
        case "degraded", "setup":
            parts.append(Strings.t("collection.\(errorCategory ?? (kind == "degraded" ? "stale-success" : "never-attempted"))"))
        default:
            return displayDetail
        }
        return parts.joined(separator: " · ")
    }

    static func windowName(_ kind: String) -> String? {
        switch kind {
        case "five-hour", "weekly", "monthly": return Strings.t("window.\(kind)")
        default: return nil
        }
    }
}

struct AccountPlan: Codable {
    // Background desktop reads are at most once every five minutes. Stop
    // presenting verification if the UI has not received one for ten minutes,
    // even when a formerly successful local snapshot remains in memory.
    static let maximumVerificationAgeMs: Double = 10 * 60_000
    let kind: String
    let observedAtMs: Double

    func title(atMs nowMs: Double = Date().timeIntervalSince1970 * 1_000) -> String? {
        guard observedAtMs.isFinite, observedAtMs > 0,
              nowMs >= observedAtMs, nowMs - observedAtMs <= Self.maximumVerificationAgeMs,
              ["free", "pro", "max", "team", "enterprise"].contains(kind) else { return nil }
        return Strings.t("claudeDesktop.plan." + kind)
    }
}

struct AccountState: Codable, Identifiable {
    var nickname: String? = nil
    var connection: String? = nil
    var desktopSessionFingerprint: String? = nil
    var plan: AccountPlan? = nil
    var claudeAccess: ClaudeAccessReport? = nil
    var credits: CreditUsage? = nil
    let provider: String
    let account: String
    let accountLabel: String
    let enabled: Bool
    var collection: CollectionState
    var windows: [QuotaWindow]
    let bottleneckBucket: String?
    let updatedAtMs: Double?

    var id: String { "\(provider)/\(account)" }
    var providerTitle: String { provider == "codex" ? "Codex" : provider == "claude" ? "Claude" : provider }
    var isClaudeDesktop: Bool { provider == "claude" && connection == "claude-desktop" }
    var isClaudeDesktopWithoutQuota: Bool { isClaudeDesktop && collection.errorCategory == "no-windows" }

    /// Empty usage is not evidence of a Free plan. Only a current, identity-bound
    /// plan observation supplied by the desktop collector can name the plan.
    var verifiedPlanTitle: String? {
        guard isClaudeDesktop,
              ["recent-success", "no-windows"].contains(collection.errorCategory ?? collection.health) else { return nil }
        return plan?.title()
    }

    var hasUnavailableQuotaAccess: Bool {
        if isClaudeDesktop {
            let category = collection.errorCategory ?? collection.health
            return !["recent-success", "stale-success"].contains(category)
        }
        return collection.hasUnavailableQuotaAccess
    }

    var collectionStatusText: String {
        if isClaudeDesktopWithoutQuota, let verifiedPlanTitle { return verifiedPlanTitle }
        return isClaudeDesktop ? ClaudeDesktopCollectionText.title(category: collection.errorCategory ?? collection.health) : collection.actionText
    }

    var collectionExplanation: String? {
        if isClaudeDesktopWithoutQuota, let verifiedPlanTitle {
            return Strings.t("claudeDesktop.plan.noQuota.detail", verifiedPlanTitle)
        }
        if isClaudeDesktop && hasUnavailableQuotaAccess {
            return ClaudeDesktopCollectionText.detail(category: collection.errorCategory ?? collection.health)
        }
        return isClaudeDesktop ? nil : collection.accessExplanation
    }
}

extension AccountState {
    /// Forecasts belong to one observation. Reuse them only while the cheap
    /// snapshot still names that exact sample, never across new measurements.
    func preservingDetails(from previous: AccountState?) -> AccountState {
        guard let previous, previous.id == id else { return self }
        var copy = self
        copy.windows = windows.map { window in
            guard let old = previous.windows.first(where: { $0.id == window.id && $0.observedAtMs == window.observedAtMs }) else { return window }
            return QuotaWindow(provider: window.provider, account: window.account, bucket: window.bucket, label: window.label,
                windowSeconds: window.windowSeconds, freshness: window.freshness, observedAtMs: window.observedAtMs,
                usedPercent: window.usedPercent, remainingPercent: window.remainingPercent, resetsAtMs: window.resetsAtMs,
                reservePercent: window.reservePercent ?? old.reservePercent, paceRatio: window.paceRatio ?? old.paceRatio,
                exhaustsAtMs: window.exhaustsAtMs ?? old.exhaustsAtMs, minutesBeforeReset: window.minutesBeforeReset ?? old.minutesBeforeReset,
                confidence: old.confidence ?? window.confidence, riskLevel: old.riskLevel ?? window.riskLevel,
                recentBurnPerHour: window.recentBurnPerHour ?? old.recentBurnPerHour, rapidDropPercent: old.rapidDropPercent ?? window.rapidDropPercent,
                rapidIntervalMinutes: old.rapidIntervalMinutes ?? window.rapidIntervalMinutes, showUsageSpeed: window.showUsageSpeed ?? old.showUsageSpeed,
                metadata: window.metadata)
        }
        return copy
    }
}

struct CollectionState: Codable {
    var health: String
    let activeSource: String?
    let lastSuccessAtMs: Double?
    var errorCategory: String?
    var errorDetail: String?

    var isHealthy: Bool { health == "recent-success" }

    var hasUnavailableQuotaAccess: Bool {
        ["claude-code-unavailable", "access-denied"].contains(errorCategory ?? health)
    }

    /// Phrased as something the user can act on. The raw provider error is kept
    /// as supporting detail only.
    var actionText: String {
        Strings.t("collection.\(errorCategory ?? health)")
    }

    /// An app session and the Claude Code quota connection are independent.
    /// This explains collection support without guessing the account's plan.
    var accessExplanation: String? {
        switch errorCategory ?? health {
        case "claude-code-unavailable": return Strings.t("collection.claude-code-unavailable.detail")
        case "access-denied": return Strings.t("collection.access-denied.detail")
        default: return nil
        }
    }

    /// A concrete recovery command is offered only when a login is what is missing.
    var recoveryCommand: String? {
        (errorCategory == "auth-required" || errorCategory == "auth-expired") ? "claude auth login" : nil
    }

    var sourceLabel: String {
        switch activeSource {
        case "claude-oauth", "codex-appserver": return Strings.t("source.official")
        case "claude-desktop": return Strings.t("source.claudeDesktop")
        case "claude-statusline": return Strings.t("source.statusline")
        default: return activeSource ?? "—"
        }
    }
}

struct QuotaWindow: Codable, Identifiable {
    let provider: String
    let account: String
    let bucket: String
    let label: String
    let windowSeconds: Double?
    var freshness: String
    let observedAtMs: Double
    let usedPercent: Double?
    let remainingPercent: Double?
    let resetsAtMs: Double?
    let reservePercent: Double?
    let paceRatio: Double?
    let exhaustsAtMs: Double?
    let minutesBeforeReset: Double?
    let confidence: String?
    let riskLevel: String?
    let recentBurnPerHour: Double?
    let rapidDropPercent: Double?
    let rapidIntervalMinutes: Double?
    let showUsageSpeed: Bool?
    var metadata: QuotaWindowMetadata? = nil
    var resetCreditsAvailable: Double? = nil
    var source: String? = nil
    var quality: String? = nil

    var id: String { "\(provider)/\(account)/\(bucket)" }
    var isAtRisk: Bool { riskLevel == "at-risk" }
    var isWatch: Bool { riskLevel == "watch" }
    var isExhausted: Bool { (remainingPercent ?? 1) <= 0 }
    var isLowRemaining: Bool { QuotaPresentation.isLow(remainingPercent) }
    var isUsageBlocked: Bool { metadata?.ordinaryUsageAllowed == false || metadata?.spendControlReached == true }
    var isUsagePermissionUnknown: Bool { metadata?.hasUnknownPermission == true }
    var isResetTicketPending: Bool {
        guard freshness == "fresh", metadata?.resetTicketPending == true,
              let at = metadata?.resetTicketObservedAtMs, observedAtMs >= at,
              observedAtMs - at <= 600_000 else { return false }
        return isUsageBlocked || isExhausted
    }

    var shortLabel: String {
        guard let windowSeconds else { return label }
        if bucket.hasPrefix("codex_bengalfox:") {
            return "Spark · " + Strings.t(windowSeconds <= 6 * 3_600 ? "window.five-hour" : "window.weekly")
        }
        if windowSeconds >= 28 * 86_400 && windowSeconds <= 31 * 86_400 { return Strings.t("window.monthly") }
        if windowSeconds == 7 * 86_400 {
            if bucket.hasPrefix("seven_day_") {
                let suffix = bucket.dropFirst("seven_day_".count)
                let qualifier = suffix
                    .split(separator: "_")
                    .map { $0.prefix(1).uppercased() + $0.dropFirst() }
                    .joined(separator: " ")
                if !qualifier.isEmpty { return qualifier }
            }
            return Strings.t("window.weekly")
        }
        if windowSeconds == 5 * 3_600 { return Strings.t("window.five-hour") }
        return label
    }

    /// Show measured consumption and mark extrapolation explicitly.
    var paceText: String? {
        guard freshness == "fresh" else { return nil }
        if isExhausted { return Strings.t("window.exhausted") }
        guard showUsageSpeed == true else { return nil }
        if let drop = rapidDropPercent, let minutes = rapidIntervalMinutes, minutes > 0, drop > 0 {
            return Strings.t("window.recentUsage", String(Int(max(1, ceil(minutes)))), String(format: "%.1f", drop))
        }
        if let rate = recentBurnPerHour, rate > 0 {
            return Strings.t("window.measuredRate", String(format: "%.1f", rate))
        }
        return nil
    }
}

struct QuotaWindowMetadata: Codable {
    let claudeResetGrant: ClaudeResetGrantState?
    let ordinaryUsageAllowed: Bool?
    let spendControlReached: Bool?
    let resetTicketPending: Bool?
    let resetTicketObservedAtMs: Double?
    private let ordinaryUsageReported: Bool
    private let spendControlReported: Bool

    var hasUnknownPermission: Bool {
        (ordinaryUsageReported && ordinaryUsageAllowed == nil) || (spendControlReported && spendControlReached == nil)
    }

    private enum CodingKeys: String, CodingKey { case ordinaryUsageAllowed, spendControlReached, resetTicketPending, resetTicketObservedAtMs, claudeResetGrantJSON }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        if let json = try values.decodeIfPresent(String.self, forKey: .claudeResetGrantJSON) {
            claudeResetGrant = try? JSONDecoder().decode(ClaudeResetGrantState.self, from: Data(json.utf8))
        } else { claudeResetGrant = nil }
        resetTicketPending = try values.decodeIfPresent(Bool.self, forKey: .resetTicketPending)
        resetTicketObservedAtMs = try values.decodeIfPresent(Double.self, forKey: .resetTicketObservedAtMs)
        ordinaryUsageReported = values.contains(.ordinaryUsageAllowed)
        spendControlReported = values.contains(.spendControlReached)
        ordinaryUsageAllowed = try values.decodeIfPresent(Bool.self, forKey: .ordinaryUsageAllowed)
        spendControlReached = try values.decodeIfPresent(Bool.self, forKey: .spendControlReached)
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        if let claudeResetGrant {
            let json = String(decoding: try JSONEncoder().encode(claudeResetGrant), as: UTF8.self)
            try values.encode(json, forKey: .claudeResetGrantJSON)
        }
        // An explicit unknown permission must remain unknown after a cache round
        // trip; legacy payloads without these fields remain distinguishable.
        try values.encodeIfPresent(resetTicketPending, forKey: .resetTicketPending)
        try values.encodeIfPresent(resetTicketObservedAtMs, forKey: .resetTicketObservedAtMs)
        if ordinaryUsageReported { try values.encode(ordinaryUsageAllowed, forKey: .ordinaryUsageAllowed) }
        if spendControlReported { try values.encode(spendControlReached, forKey: .spendControlReached) }
    }
}

struct QuotaEvent: Decodable {
    let provider: String
    let account: String
    let kind: String
    let severity: String
    let occurredAtMs: Double
    let displayText: String
    let details: [String: MessageParameter]

    var localizedText: String {
        var params = details
        params["provider"] = .string(provider)
        params["account"] = .string(account)
        return LocalizedMessagePayload(key: "event.\(kind)", params: params)
            .rendered(fallback: displayText)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        provider = try values.decode(String.self, forKey: .provider)
        account = try values.decode(String.self, forKey: .account)
        kind = try values.decode(String.self, forKey: .kind)
        severity = try values.decode(String.self, forKey: .severity)
        occurredAtMs = try values.decode(Double.self, forKey: .occurredAtMs)
        // Old-daemon fallback, decoding boundary only.
        displayText = try values.decodeIfPresent(String.self, forKey: .displayText)
            ?? values.decodeIfPresent(String.self, forKey: .summary)
            ?? ""
        details = try values.decodeIfPresent([String: MessageParameter].self, forKey: .details) ?? [:]
    }

    private enum CodingKeys: String, CodingKey {
        case provider, account, kind, severity, occurredAtMs, displayText, summary, details
    }
}

enum DisplayFormat {
    static func duration(until timestampMs: Double?, now: Date = Date()) -> String {
        guard let timestampMs else { return Strings.t("window.resetUnknown") }
        return interval(milliseconds: max(0, timestampMs - now.timeIntervalSince1970 * 1_000))
    }

    static func interval(milliseconds: Double) -> String {
        let seconds = max(0, milliseconds / 1_000)
        let totalMinutes = Int((seconds / 60).rounded())
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60
        if days > 0 { return Strings.t("time.days", String(days), String(hours)) }
        if hours > 0 { return Strings.t("time.hours", String(hours), String(minutes)) }
        return Strings.t("time.minutes", String(minutes))
    }

    static func clock(_ timestampMs: Double?) -> String {
        guard let timestampMs else { return "—" }
        return clockFormatter.string(from: Date(timeIntervalSince1970: timestampMs / 1_000))
    }

    /// Today shows the time alone; anything later shows the date with it.
    static func resetStamp(_ timestampMs: Double?, now: Date = Date()) -> String {
        guard let timestampMs else { return Strings.t("window.resetUnknown") }
        let date = Date(timeIntervalSince1970: timestampMs / 1_000)
        let calendar = Calendar.current
        let clock = clockFormatter.string(from: date)
        if calendar.isDate(date, inSameDayAs: now) { return Strings.t("window.resetsAt", clock) }
        return Strings.t("window.resetsAt", "\(dayFormatter.string(from: date)) \(clock)")
    }

    static func day(_ timestampMs: Double) -> String {
        dayFormatter.string(from: Date(timeIntervalSince1970: timestampMs / 1_000))
    }

    static func age(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, now.timeIntervalSince(date))
        if seconds < 60 { return Strings.t("time.justNow") }
        if seconds < 3_600 { return Strings.t("time.minutesAgo", String(Int(seconds / 60))) }
        return Strings.t("time.hoursAgo", String(Int(seconds / 3_600)))
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Strings.localeIdentifier())
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: Strings.localeIdentifier())
        formatter.dateFormat = Strings.t("format.dayMonth")
        return formatter
    }()
}

struct ResetSignalPayload: Decodable {
    let enabled: Bool
    let source: String
    let state: String
    let lastSuccessMs: Double?
    let error: String?
    let signals: [ResetSignal]
    var excludedPosts: [ExcludedResetPost]? = nil
    var sources: [ResetSourceHealth]? = nil
    var coverage: String? = nil
    var automation: [ResetAutomationStatus]? = nil
    var coverageKey: String {
        source == "x-api" || coverage == "direct-and-relays" ? "signal.coverage.direct" : "signal.coverage.relays"
    }
}

struct ResetAutomationStatus: Decodable, Identifiable {
    let provider: String
    let registeredCount: Int
    let enabledCount: Int
    let runningCount: Int
    let state: String
    var id: String { provider }
}

struct ResetSourceHealth: Decodable, Identifiable {
    let id: String
    let state: String
    let coverage: String
    let lastAttemptMs: Double?
    let lastSuccessMs: Double?
    let latestPublishedAtMs: Double?
    let lastEvidenceMs: Double?
    let newEvidenceCount: Int?
    let error: String?
    let examinedPosts: Int?
    let latestPostAtMs: Double?
    var title: String { id == "public-feed" ? "Reset Beacon" : id == "codexreset" ? "Codex Reset Monitor" : id == "claudereset" ? "Claude Reset Tracker" : id == "resetradar" ? "Reset Radar" : "X API" }
}

struct CompactionPayload: Decodable {
    let checkedAtMs: Double
    let generations: Int
    let reachable: Int
    let active: [CompactionRecord]
    let recent: [CompactionRecord]
    var policy: CompactionPolicy?
    var savings: TaskSavingsPayload? = nil
    var latest: CompactionRecord? { active.first ?? recent.first }
}

struct CompactionPolicy: Decodable {
    let model: String
    let effort: String
    let models: [String]
    let configurable: Bool
    let generations: Int
    let applied: Int
}

struct CompactionPolicyResponse: Decodable { let policy: CompactionPolicy? }

struct CompactionFollowup: Decodable {
    let requestId: String
    let model: String
    let effort: String?
    let startedAtMs: Double
    var modelText: String { [CompactionRecord.shortModel(model), effort?.capitalized].compactMap { $0 }.joined(separator: " ") }
}

struct CompactionRecord: Decodable, Identifiable {
    let requestId: String
    let threadId: String?
    let from: String
    let to: String
    let requestedEffort: String?
    let reasoningEffort: String?
    let routed: Bool
    let phase: String
    let status: Int
    let at: String
    let startedAtMs: Double
    let elapsedMs: Double
    let active: Bool
    let errorCode: String?
    let finishedAtMs: Double?
    let followup: CompactionFollowup?
    var id: String { requestId }
    var phaseKey: String { "compaction." + (active ? "running" : phase) }
    var modelText: String { [Self.shortModel(to), reasoningEffort?.capitalized].compactMap { $0 }.joined(separator: " ") }
    var routeText: String {
        let original = [Self.shortModel(from), requestedEffort?.capitalized].compactMap { $0 }.joined(separator: " ")
        let compression = routed ? "\(original) → \(modelText)" : modelText
        return followup.map { compression + " → " + $0.modelText } ?? compression
    }
    func elapsed(at date: Date) -> String {
        let ms = active ? max(elapsedMs, date.timeIntervalSince1970 * 1000 - startedAtMs) : elapsedMs
        return String(format: "%.1f", ms / 1000) + Strings.t("compaction.seconds")
    }
    static func shortModel(_ value: String) -> String {
        switch value {
        case "gpt-6-astra": return "Astra"
        case "gpt-5.6-sol": return "Sol"
        case "gpt-5.6-luna": return "Luna"
        case "gpt-5.6-terra": return "Terra"
        default: return value
        }
    }
}

struct BenefitChange: Decodable {
    var before: Double?
    var after: Double?
    var percent: Double?
    var amount: Double?
    var unit: String?
}

struct ResetSignal: Decodable, Identifiable {
    let id: String
    let fingerprint: String
    let author: String
    let sourceUrl: String
    let text: String
    let publishedAtMs: Double
    let state: String
    let resetKind: String
    let timeHint: String?
    let scopeHint: String?
    let observedVia: String
    let targetAtMs: Double?
    var detectedAtMs: Double? = nil
    var contextText: String? = nil
    var provider: String? = nil
    var benefitKind: String? = nil
    var localTimeText: String? = nil
    var forecastText: String? = nil
    var preparationClosed: Bool? = nil
    var timingHistoryText: String? = nil
    var benefitText: String? = nil
    var newsTitle: String? = nil
    var sourcePostId: String? = nil
    var groupId: String? = nil
    var change: BenefitChange? = nil

    var safeSourceURL: URL? {
        let postID = sourcePostId ?? id
        guard let url = URL(string: sourceUrl), url.scheme == "https", url.host == "x.com",
              url.user == nil, url.password == nil, url.port == nil,
              url.path == "/\(author)/status/\(postID)", postID.allSatisfy({ $0.isNumber }), !postID.isEmpty,
              ["thsottiaux", "reach_vb", "dkundel", "openaidevs", "openai", "claudedevs", "claudeai", "anthropicai", "lydiahallie"].contains(author.lowercased())
        else { return nil }
        return url
    }
}

/// Local collection scheduling, separate from the age of each provider reading.
struct CollectionRefreshState: Decodable {
    let refreshing: Bool
    let requestedAtMs: Double?
    let lastStartedAtMs: Double?
    let lastFinishedAtMs: Double?
    let nextAttemptAtMs: Double?

    /// A delayed refresh acknowledgement must not resurrect an already-finished
    /// collection. Scheduled future attempts are not observations of progress.
    var latestEventAtMs: Double {
        [requestedAtMs, lastStartedAtMs, lastFinishedAtMs].compactMap { $0 }
            .filter { $0.isFinite && $0 >= 0 }.max() ?? 0
    }

    func supersedes(_ previous: CollectionRefreshState?) -> Bool {
        guard let previous else { return true }
        if latestEventAtMs != previous.latestEventAtMs { return latestEventAtMs > previous.latestEventAtMs }
        // A very short collection may start and finish in the same millisecond.
        // Its late running acknowledgement must not resurrect the spinner.
        if !previous.refreshing, let finished = previous.lastFinishedAtMs,
           finished >= max(previous.requestedAtMs ?? 0, previous.lastStartedAtMs ?? 0) {
            return !refreshing
        }
        return true
    }
}
