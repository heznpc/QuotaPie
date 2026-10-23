import XCTest
@testable import QuotaPie

final class AccountResetCreditTests: XCTestCase {
    private func reading(_ count: Any = NSNull(), account: String = "main", at: Double = 1000, freshness: String = "fresh") -> [String: Any] {
        ["provider": "codex", "account": account, "bucket": "codex:primary:300", "label": "5h",
         "freshness": freshness, "observedAtMs": at, "source": "codex-app-server", "quality": "authoritative", "resetCreditsAvailable": count]
    }
    private func account(_ windows: [[String: Any]], healthy: Bool = true) throws -> AccountState {
        let value: [String: Any] = ["provider": "codex", "account": "main", "accountLabel": "Main", "enabled": true,
                                   "collection": ["health": healthy ? "recent-success" : "stale"], "windows": windows]
        return try JSONDecoder().decode(AccountState.self, from: JSONSerialization.data(withJSONObject: value))
    }

    func testZeroUnknownInvalidAndForeignAccountsRemainDistinct() throws {
        XCTAssertEqual(AccountResetCreditPresentation(account: try account([reading(0)]), current: true).count, 0)
        for windows in [[reading()], [reading(-1)], [reading(1.5)], [reading(4, account: "other")],
                        [reading(3), reading(4)], [reading(3), reading(at: 2000)]] {
            XCTAssertNil(AccountResetCreditPresentation(account: try account(windows), current: true).count)
        }
    }

    func testStaleAndFailedCollectionRetainOnlyHistoricalCounts() throws {
        for (windows, healthy, connected) in [([reading(3, freshness: "stale")], true, true),
                                             ([reading(3)], false, true), ([reading(3)], true, false)] {
            let presentation = AccountResetCreditPresentation(account: try account(windows, healthy: healthy), current: connected)
            XCTAssertEqual(presentation.count, 3)
            XCTAssertFalse(presentation.current)
            XCTAssertEqual(presentation.text, Strings.t("resetCredits.previous", "3"))
        }
        let current = AccountResetCreditPresentation(account: try account([reading(3)]), current: true)
        XCTAssertTrue(current.current)
        XCTAssertEqual(current.text, Strings.t("resetCredits.count", "3"))
    }
}
