import SwiftUI

/// A ticket count belongs to one official account snapshot. Missing is not zero.
struct AccountResetCreditPresentation {
    let count: Int?
    let current: Bool

    init(account: AccountState, current: Bool) {
        let readings = account.windows.filter {
            $0.provider == account.provider && $0.account == account.account &&
            $0.source == "codex-app-server" && $0.quality == "authoritative"
        }
        let latest = readings.map(\.observedAtMs).max()
        let reported = readings.filter { $0.observedAtMs == latest && $0.resetCreditsAvailable != nil }
        let values = reported.compactMap(\.resetCreditsAvailable)
        if let value = values.first, value.isFinite, value >= 0, value < Double(Int.max),
           value.rounded() == value, values.allSatisfy({ $0 == value }) {
            count = Int(value)
        } else { count = nil }
        self.current = current && account.collection.isHealthy && !reported.isEmpty && reported.allSatisfy { $0.freshness == "fresh" }
    }

    var text: String { count.map { Strings.t(current ? "resetCredits.count" : "resetCredits.previous", String($0)) }
        ?? Strings.t("resetCredits.unknown") }
}

struct AccountResetCredits: View {
    let account: AccountState
    let current: Bool

    var body: some View {
        if account.provider == "codex" {
            let presentation = AccountResetCreditPresentation(account: account, current: current)
            HStack(alignment: .firstTextBaseline) {
                Text(Strings.t("resetCredits.title")).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(presentation.text).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.caption)
            .accessibilityIdentifier("resetCredits." + account.id)
            .help(Strings.t("resetCredits.help"))
        }
    }
}
