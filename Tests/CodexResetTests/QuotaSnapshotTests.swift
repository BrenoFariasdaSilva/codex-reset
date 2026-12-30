import XCTest
@testable import CodexReset

final class QuotaSnapshotTests: XCTestCase {
    private func snapshot(_ primary: String = "null", _ secondary: String = "null", reached: String = "null", plan: String = "plus", limit: String = "codex", permission: String? = "true", account: String? = "account-a") throws -> AccountRateLimits {
        let permissionField = permission.map { ",\"ordinaryUsageAllowed\":\($0)" } ?? ""
        let accountField = account.map { ",\"accountId\":\"\($0)\"" } ?? ""
        let json = """
        {"rateLimits":{"planType":"\(plan)","limitId":"\(limit)","primary":\(primary),"secondary":\(secondary),"rateLimitReachedType":\(reached)}\(permissionField)\(accountField)}
        """
        return try JSONDecoder().decode(AccountRateLimits.self, from: Data(json.utf8))
    }

    func testFullSnapshotsOmitAbsentWindowsWithoutInventingCapacity() throws {
        let fiveHour = "{\"usedPercent\":0,\"windowDurationMins\":300}"
        let weekly = "{\"usedPercent\":41,\"windowDurationMins\":10080}"
        let both = try snapshot(fiveHour, weekly)
        XCTAssertEqual(both.rateLimits.windows.map(\.windowDurationMins), [300, 10080])
        XCTAssertEqual(both.availability, .available)

        let weeklyOnly = try snapshot("null", weekly)
        XCTAssertEqual(weeklyOnly.rateLimits.windows.map(\.windowDurationMins), [10080])
        XCTAssertEqual(weeklyOnly.availability, .available)
        XCTAssertEqual(try snapshot(fiveHour).rateLimits.windows.count, 1)
        XCTAssertEqual(try snapshot(permission: "null").availability, .unknown)
        XCTAssertEqual(try snapshot().availability, .available)
        XCTAssertEqual(try snapshot("null", "null", reached: "\"rate_limit_reached\"").availability, .exhausted)
    }

    func testWeeklyLimitBlocksWithoutFiveHourWindow() throws {
        let weekly = "{\"usedPercent\":100,\"windowDurationMins\":10080}"
        let limits = try snapshot("null", weekly)
        XCTAssertEqual(limits.availability, .exhausted)
        XCTAssertEqual(limits.exhaustedWindows.count, 1)
    }

    func testCapabilityTransitionDoesNotConfirmRecovery() throws {
        let full = try snapshot("{\"usedPercent\":100,\"windowDurationMins\":300}", "{\"usedPercent\":20,\"windowDurationMins\":10080}")
        let weeklyOnly = try snapshot("null", "{\"usedPercent\":20,\"windowDurationMins\":10080}")
        XCTAssertFalse(weeklyOnly.confirmsRecovery(after: full))
        let recovered = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300}", "{\"usedPercent\":20,\"windowDurationMins\":10080}")
        XCTAssertTrue(recovered.confirmsRecovery(after: full))
        XCTAssertFalse(try snapshot().confirmsRecovery(after: full))
        let changedPlan = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300}", "{\"usedPercent\":20,\"windowDurationMins\":10080}", plan: "pro")
        XCTAssertFalse(changedPlan.confirmsRecovery(after: full))
        let changedBucket = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300}", "{\"usedPercent\":20,\"windowDurationMins\":10080}", limit: "other")
        XCTAssertFalse(changedBucket.confirmsRecovery(after: full))
        let changedAccount = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300}", "{\"usedPercent\":20,\"windowDurationMins\":10080}", account: "account-b")
        XCTAssertFalse(changedAccount.confirmsRecovery(after: full))
        XCTAssertFalse(changedAccount.hasSameCapabilities(as: full))
    }

    func testBackendPermissionGatesAvailabilityAndRecovery() throws {
        let blockedWindow = "{\"usedPercent\":100,\"windowDurationMins\":300}"
        let recoveredWindow = "{\"usedPercent\":0,\"windowDurationMins\":300}"
        let blocked = try snapshot(blockedWindow)
        XCTAssertEqual(try snapshot(recoveredWindow, permission: "false").availability, .exhausted)
        XCTAssertEqual(try snapshot(recoveredWindow, permission: "null").availability, .unknown)
        XCTAssertEqual(try snapshot(recoveredWindow, permission: nil).availability, .unknown)
        XCTAssertFalse(try snapshot(recoveredWindow, permission: "null").confirmsRecovery(after: blocked))
        XCTAssertFalse(try snapshot(recoveredWindow, permission: nil).confirmsRecovery(after: blocked))
        XCTAssertFalse(try snapshot(recoveredWindow, account: nil).confirmsRecovery(after: blocked))
        XCTAssertFalse(try snapshot(recoveredWindow, account: "").confirmsRecovery(after: blocked))
        XCTAssertTrue(try snapshot(recoveredWindow).confirmsRecovery(after: blocked))
    }

    func testOlderSnapshotWithoutBackendPermissionShowsWindowsButNotCapacity() throws {
        let legacy = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300}", permission: nil, account: nil)
        XCTAssertEqual(legacy.rateLimits.windows.map(\.usedPercent), [0])
        XCTAssertEqual(legacy.availability, .unknown)
        let blocked = try snapshot("{\"usedPercent\":100,\"windowDurationMins\":300}", permission: nil, account: nil)
        XCTAssertFalse(legacy.confirmsRecovery(after: blocked))
    }

    func testMenuBarUsesReportedWindowAndLocalizedBlockingState() throws {
        let previousLanguage = UserDefaults.standard.object(forKey: "language")
        defer {
            if let previousLanguage {
                UserDefaults.standard.set(previousLanguage, forKey: "language")
            } else {
                UserDefaults.standard.removeObject(forKey: "language")
            }
        }
        let weekly = try snapshot("null", "{\"usedPercent\":41,\"windowDurationMins\":10080}")
        let unknown = try snapshot("null", "{\"usedPercent\":41,\"windowDurationMins\":10080}", permission: "null")
        let denied = try snapshot("null", "{\"usedPercent\":41,\"windowDurationMins\":10080}", permission: "false")
        let deniedWithoutReachedType = try snapshot("null", "{\"usedPercent\":41,\"windowDurationMins\":10080}", reached: "\"none\"", permission: "false")
        let exhausted = try snapshot("null", "{\"usedPercent\":100,\"windowDurationMins\":10080}")
        let backendBlocked = try snapshot("null", "{\"usedPercent\":41,\"windowDurationMins\":10080}", reached: "\"rate_limit_reached\"")
        let allowedWithoutWindows = try snapshot()

        for language in ["en", "zh"] {
            UserDefaults.standard.set(language, forKey: "language")
            let current = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: weekly, countdown: nil)
            XCTAssertEqual(current.title, "1w 41%")
            XCTAssertEqual(current.ringPercent, 41)
            let unavailable = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: unknown, countdown: nil)
            XCTAssertEqual(unavailable.title, "Codex ?")
            XCTAssertNil(unavailable.ringPercent)
            let blocked = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: denied, countdown: nil)
            XCTAssertEqual(blocked.title, "Codex ⚠️")
            XCTAssertNil(blocked.ringPercent)
            let deniedWithNone = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: deniedWithoutReachedType, countdown: nil)
            XCTAssertEqual(deniedWithNone.title, "Codex ⚠️")
            let reached = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: exhausted, countdown: nil)
            XCTAssertEqual(reached.title, language == "en" ? "⏳ limit reached" : "⏳ 已到上限")
            XCTAssertEqual(reached.ringPercent, 100)
            let blockedByBackend = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: backendBlocked, countdown: nil)
            XCTAssertEqual(blockedByBackend.title, reached.title)
            XCTAssertNil(blockedByBackend.ringPercent)
            let noWindows = StatusItemPresentation.make(mode: "desktop-control", stale: false, hasError: false, limits: allowedWithoutWindows, countdown: nil)
            XCTAssertEqual(noWindows.title, "Codex ✓")
            XCTAssertNil(noWindows.ringPercent)
        }
        XCTAssertEqual(StatusItemPresentation.make(mode: "desktop-control", stale: true, hasError: true, limits: weekly, countdown: nil).title, "Codex ⚠️")
        XCTAssertEqual(StatusItemPresentation.make(mode: "connecting", stale: false, hasError: false, limits: nil, countdown: nil).title, "Codex…")
    }

    @MainActor
    func testCountdownRequiresConfirmedPermission() throws {
        let reset = Int(Date().timeIntervalSince1970) + 3600
        let exhaustedWindow = "{\"usedPercent\":100,\"windowDurationMins\":10080,\"resetsAt\":\(reset)}"
        let model = AppModel(codexHome: NSTemporaryDirectory() + UUID().uuidString)
        model.rateLimits = try snapshot("null", exhaustedWindow, permission: "false")
        XCTAssertNil(model.countdownText())
        model.rateLimits = try snapshot("null", exhaustedWindow, permission: "null")
        XCTAssertNil(model.countdownText())
        model.rateLimits = try snapshot("null", exhaustedWindow)
        XCTAssertNotNil(model.countdownText())
    }

    func testAlternativeDurationAndUnknownDurationKeepTheirMeaning() throws {
        let alternative = try snapshot("{\"usedPercent\":30,\"windowDurationMins\":60}")
        XCTAssertEqual(alternative.rateLimits.windows.first?.windowDurationMins, 60)
        let unknown = try snapshot("{\"usedPercent\":0}")
        XCTAssertNil(unknown.rateLimits.windows.first?.windowDurationMins)
        XCTAssertNil(unknown.rateLimits.windows.first?.resetsAt)
    }

    func testMalformedPercentAndDurationAreRejected() {
        XCTAssertThrowsError(try snapshot("{\"usedPercent\":101}"))
        XCTAssertThrowsError(try snapshot("{\"usedPercent\":-1}"))
        XCTAssertThrowsError(try snapshot("{\"usedPercent\":20,\"windowDurationMins\":0}"))
        XCTAssertThrowsError(try snapshot("{\"windowDurationMins\":300}"))
    }

    func testWindowRemovalDoesNotCreateHistoryButRealResetDoes() throws {
        var tracker = FiveHourResetTracker()
        let blocked = try snapshot("{\"usedPercent\":100,\"windowDurationMins\":300,\"resetsAt\":100000}")
        let weekly = try snapshot("null", "{\"usedPercent\":20,\"windowDurationMins\":10080}")
        let refreshed = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300,\"resetsAt\":118000}")
        XCTAssertNil(tracker.observe(blocked, now: 99990))
        XCTAssertNil(tracker.observe(weekly, now: 100001))
        XCTAssertNil(tracker.observe(refreshed, now: 100001))
        tracker.clear()
        XCTAssertNil(tracker.observe(blocked, now: 99990))
        let event = tracker.observe(refreshed, now: 100001)
        XCTAssertEqual(event?.start, 100000)
        XCTAssertEqual(event?.next, 118000)
        XCTAssertEqual(event?.used, 0)
        tracker.clear()
        let emptyOld = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300,\"resetsAt\":200000}")
        let emptyNew = try snapshot("{\"usedPercent\":0,\"windowDurationMins\":300,\"resetsAt\":218000}")
        XCTAssertNil(tracker.observe(emptyOld, now: 199999))
        XCTAssertEqual(tracker.observe(emptyNew, now: 200001)?.start, 200000)
    }
}
