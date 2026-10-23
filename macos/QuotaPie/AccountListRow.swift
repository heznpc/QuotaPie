import SwiftUI

struct AccountListRow: View {
    let account: AccountState
    let showingStartupCache: Bool
    let transportUnavailable: Bool
    let select: () -> Void
    var useAccount: (() -> Void)? = nil
    var canUseAccount = true
    var requestAccountAction: RequestAccountActionState? = nil
    var routingOption: RequestAccountOption? = nil
    var configureCredits: ((Bool) -> Void)? = nil
    var creditSaving = false
    var chooseNewConversationAccount: (() -> Void)? = nil
    @State private var hovering = false

    private var presentation: AccountListPresentation { AccountListPresentation(account: account) }
    private var creditsAreCurrent: Bool {
        !showingStartupCache && !transportUnavailable && account.collection.isHealthy && account.credits?.isCurrent() == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                headerButton
                if let state = requestAccountAction, case .unavailable = state {
                    // The full reason is shown below the account, never as an inert button.
                    EmptyView()
                } else if let useAccount, let state = requestAccountAction {
                    RequestAccountControl(state: state, action: useAccount)
                        .font(.caption).controlSize(.small)
                        .accessibilityIdentifier("account.use." + account.id)
                }
            }
            if case .unavailable(let reason) = requestAccountAction, reason != routingOption?.statusText {
                Label(reason, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
            }
            if let option = routingOption {
                Label(option.statusText, systemImage: option.available ? "checkmark.circle" : "exclamationmark.circle")
                    .font(.caption).foregroundStyle(option.available ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("account.routingReason." + account.id)
                if let configureCredits, option.canAllowCredits == true {
                    Button(Strings.t(option.creditAllowed == true ? "requestAccount.credits.stop" : "requestAccount.credits.continue")) {
                        configureCredits(option.creditAllowed != true)
                    }.buttonStyle(.bordered).controlSize(.small)
                        .disabled(!canUseAccount || creditSaving)
                        .accessibilityIdentifier("account.credits." + account.id)
                    if option.creditAllowed != true {
                        Text(Strings.t("requestAccount.credits.explanation"))
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            if let chooseNewConversationAccount {
                Button(Strings.t("requestAccount.newConversations.configure"), action: chooseNewConversationAccount)
                    .font(.caption).buttonStyle(.bordered).controlSize(.small)
                    .disabled(!canUseAccount)
                    .accessibilityIdentifier("account.newConversations." + account.id)
            }
            Button(action: select) {
                quotaContent.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // The header's accessibility value already includes every reading.
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(hovering ? Color.primary.opacity(0.04) : Color.clear)
        .onHover { hovering = $0 }
    }

    private var headerButton: some View {
        Button(action: select) {
            HStack(spacing: 8) {
                Image(nsImage: AccountBadge(accountID: account.id, name: account.accountLabel).image(size: 20))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(account.accountLabel).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(account.providerTitle)
                        if presentation.additionalLimitCount > 0 {
                            Text("·")
                            Text(Strings.t("accounts.list.moreLimits", String(presentation.additionalLimitCount)))
                        }
                    }.font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("account.row." + account.id)
        .accessibilityLabel("\(account.providerTitle) · \(account.accountLabel)")
        .accessibilityValue(accessibilityValue)
        .help(Strings.t("accounts.list.open", account.accountLabel))
    }

    private var quotaContent: some View {
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(presentation.visibleWindows) { window in quotaSummary(window) }
            }
            if let credits = account.credits, credits.subscriptionExhausted || credits.spendingObserved {
                HStack(alignment: .firstTextBaseline) {
                    Text(Strings.t(creditsAreCurrent ? "credits.title" : "credits.previous")).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(creditsAreCurrent ? credits.decreaseText : "—").monospacedDigit()
                }.font(.caption).accessibilityIdentifier("credits.row." + account.id)
            }
            AccountResetCredits(account: account, current: !showingStartupCache && !transportUnavailable)
            if let warning = warningText {
                Label(warning, systemImage: account.isClaudeDesktopWithoutQuota ? "info.circle" : "exclamationmark.circle")
                    .font(.caption2).foregroundStyle(account.isClaudeDesktopWithoutQuota ? Color.secondary : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var warningText: String? {
        if account.hasUnavailableQuotaAccess { return account.collectionStatusText }
        var warnings: [String] = []
        let category = account.collection.errorCategory ?? account.collection.health
        let sharedFailure = transportUnavailable && ["network", "stale-success", "attempted-then-failed"].contains(category)
        if !account.collection.isHealthy && !sharedFailure {
            warnings.append(historicalWarning(account.collectionStatusText))
        }
        if account.windows.contains(where: \.isResetTicketPending) {
            warnings.append(Strings.t("accounts.list.resetTicketPending"))
        } else if account.windows.contains(where: \.isUsageBlocked) {
            warnings.append(account.usageRestrictionText ?? Strings.t("accounts.list.usageBlocked"))
        } else if account.windows.contains(where: \.isUsagePermissionUnknown) {
            warnings.append(Strings.t("accounts.list.permissionUnknown"))
        }
        if !warnings.isEmpty { return warnings.joined(separator: " · ") }
        // A shared connection failure is explained once above the account list.
        if transportUnavailable { return nil }
        if showingStartupCache { return Strings.t("collection.previousReading") }
        if account.windows.contains(where: { $0.freshness == "reset_due" }) { return Strings.t("window.resetDue") }
        if account.windows.contains(where: { $0.freshness == "stale" }) { return Strings.t("window.stale") }
        if account.windows.contains(where: { $0.freshness != "fresh" }) { return Strings.t("window.unknown") }
        return nil
    }

    private func historicalWarning(_ warning: String) -> String {
        let hasReading = presentation.visibleWindows.contains { $0.remainingPercent != nil }
        return hasReading && !transportUnavailable ? "\(warning) · \(Strings.t("accounts.list.previous"))" : warning
    }

    private func isCurrent(_ window: QuotaWindow) -> Bool {
        !showingStartupCache && !transportUnavailable && account.collection.isHealthy && window.freshness == "fresh"
    }

    private func remainingText(_ window: QuotaWindow) -> String {
        guard let remaining = window.remainingPercent, remaining.isFinite else { return "—" }
        return "\(Int(min(100, max(0, remaining)).rounded()))%"
    }

    private func quotaSummary(_ window: QuotaWindow) -> some View {
        let label = window.shortLabel
        let current = isCurrent(window)
        let remaining = window.remainingPercent.flatMap { $0.isFinite ? min(100, max(0, $0)) : nil }
        let tone = current ? (window.isResetTicketPending || window.isUsageBlocked || window.isUsagePermissionUnknown ? Color.orange :
            window.isLowRemaining ? Color.red : Color.primary) : Color.secondary
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(label).font(.caption2).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(remainingText(window)).font(.system(size: 14, weight: .medium).monospacedDigit())
                    .foregroundStyle(tone).fixedSize()
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                    if let remaining {
                        Capsule().fill(tone.opacity(current ? 0.65 : 0.28))
                            .frame(width: geometry.size.width * remaining / 100)
                    }
                }
            }.frame(height: 3).accessibilityHidden(true)
            if current, let reset = AccountListPresentation.knownResetTime(window.resetsAtMs) {
                Text(Strings.t("detail.overview.resetsAt", reset))
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var accessibilityValue: String {
        var values: [String] = []
        for window in presentation.visibleWindows {
            values.append("\(Strings.t(isCurrent(window) ? "overview.remaining" : "overview.cachedRemaining", window.shortLabel)) \(remainingText(window))")
            if isCurrent(window), let reset = AccountListPresentation.knownResetTime(window.resetsAtMs) {
                values.append(Strings.t("detail.overview.resetsAt", reset))
            }
        }
        if let warning = warningText { values.append(warning) }
        if let credits = account.credits, credits.subscriptionExhausted || credits.spendingObserved {
            values.append(creditsAreCurrent ? Strings.t("credits.observedDecrease", credits.decreaseText) : Strings.t("credits.previous"))
        }
        if !account.hasUnavailableQuotaAccess,
           let measured = account.collection.lastSuccessAtMs, measured.isFinite, measured > 0 {
            values.append(Strings.t("collection.measuredAt", Date(timeIntervalSince1970: measured / 1_000)
                .formatted(date: .abbreviated, time: .shortened)))
        }
        if presentation.additionalLimitCount > 0 {
            values.append(Strings.t("accounts.list.moreLimits", String(presentation.additionalLimitCount)))
        }
        return values.joined(separator: ", ")
    }
}
