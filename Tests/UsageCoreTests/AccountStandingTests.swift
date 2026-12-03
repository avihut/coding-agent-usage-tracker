import Foundation
import Testing

@testable import UsageCore

/// An account whose sign-in or plan lapsed (2026-12-03, user-reported: a
/// work account whose payment lapsed read "Sign-in expired", in a banner
/// above every account, its forecasts still running). The real refusal is
/// `real-2026-12-03-plan-refused.json`, captured from that account.
@Suite("Account standing")
struct AccountStandingTests {
    private func refusal(status: Int, body: Data) async -> UsageClientError? {
        let token = uniqueToken()
        StubURLProtocol.register(token: token) { _ in (status, body) }
        do {
            _ = try await stubbedClient().fetchRawUsage(accessToken: token)
            return nil
        } catch let error as UsageClientError {
            return error
        } catch {
            return nil
        }
    }

    private func envelope(code: String?, message: String?) -> Data {
        var error: [String: Any] = ["type": "permission_error"]
        if let message { error["message"] = message }
        if let code { error["details"] = ["error_code": code] }
        return try! JSONSerialization.data(withJSONObject: ["type": "error", "error": error])
    }

    // MARK: - Telling a plan refusal from a stale sign-in

    @Test("the real refusal reads as payment due, not sign-in")
    func realRefusal() async {
        let error = await refusal(status: 403, body: loadFixture("real-2026-12-03-plan-refused"))
        guard case .paymentLapsed = error else {
            Issue.record("expected paymentLapsed, got \(String(describing: error))")
            return
        }
    }

    @Test("either the code or the message alone is enough")
    func eitherSignal() async {
        for body in [
            envelope(code: "oauth_not_allowed_for_organization", message: nil),
            envelope(code: nil, message: "OAuth authentication is currently NOT ALLOWED for this organization."),
        ] {
            let error = await refusal(status: 403, body: body)
            guard case .paymentLapsed = error else {
                Issue.record("expected paymentLapsed, got \(String(describing: error))")
                continue
            }
        }
    }

    /// Anything short of that evidence keeps the reading the app always
    /// had: a stale sign-in.
    @Test("any other 403 is still a sign-in", arguments: [
        Data(),
        Data("not json".utf8),
        Data("[]".utf8),
        Data(#"{"error": "a string"}"#.utf8),
        Data(#"{"error": {"details": {"error_code": 7}}}"#.utf8),
    ])
    func otherForbidden(body: Data) async {
        let error = await refusal(status: 403, body: body)
        guard case .signInExpired = error else {
            Issue.record("expected signInExpired, got \(String(describing: error))")
            return
        }
    }

    @Test("a different refusal code is still a sign-in")
    func otherCode() async {
        let error = await refusal(
            status: 403, body: envelope(code: "oauth_token_revoked", message: "OAuth token has been revoked."))
        guard case .signInExpired = error else {
            Issue.record("expected signInExpired, got \(String(describing: error))")
            return
        }
    }

    @Test("a 401 is a sign-in whatever its body says")
    func unauthorizedIsSignIn() async {
        let error = await refusal(status: 401, body: loadFixture("real-2026-12-03-plan-refused"))
        guard case .signInExpired = error else {
            Issue.record("expected signInExpired, got \(String(describing: error))")
            return
        }
    }

    @Test("a plan refusal is not retried and lands as payment due")
    func service() async {
        let token = uniqueToken()
        let attempts = Box(0)
        StubURLProtocol.register(token: token) { _ in
            attempts.mutate { $0 += 1 }
            return (403, loadFixture("real-2026-12-03-plan-refused"))
        }
        let state = await makeService(token: token, cache: temporaryCache()).refresh()
        #expect(state == .unavailable(.paymentLapsed))
        #expect(attempts.value == 1)
    }

    // MARK: - What the faces are told

    @Test("a lapsed sign-in or plan labels the account; only no sign-in or a refused plan blocks it")
    func blocking() {
        #expect(UsageError.paymentLapsed.accountLabel == "Payment due")
        #expect(UsageError.signInExpired.accountLabel == "Sign-in expired")
        #expect(UsageError.noCredentials.accountLabel == "Signed out")
        #expect(UsageError.paymentLapsed.blocksAccount)
        #expect(UsageError.noCredentials.blocksAccount)
        // A stale token: the agent refreshes it on its next run, so the
        // account works — labelled, never drawn as unusable.
        #expect(!UsageError.signInExpired.blocksAccount)
        let passing: [UsageError] = [
            .keychainDenied, .credentialsUnreadable, .rateLimited(retryAfter: 60), .http(502),
            .network, .schema, .noLocalData, .agentTimedOut, .agentOutputUnreadable,
            .agentCommandFailed,
        ]
        for error in passing {
            #expect(!error.blocksAccount, "\(error)")
            #expect(error.accountLabel == nil)
        }
        #expect(UsageError.paymentLapsed.blocksAccount)
        #expect(!UsageError.paymentLapsed.isRetrying)
    }

    @Test("payment due names the agent and says usually")
    func copy() {
        #expect(UsageError.paymentLapsed.shortText(agent: "Agent") == "Payment due — Agent can't use this plan")
        let hint = UsageError.paymentLapsed.hint(agent: "Agent") ?? ""
        #expect(hint.hasPrefix("Usually a payment past due."))
    }

    @Test("the digest carries payment due as itself")
    func digestCode() {
        let (code, status) = LiveStateBuilder.errorCode(.paymentLapsed)
        #expect(code == "paymentLapsed")
        #expect(status == nil)
        #expect(LiveStateBuilder.usageError(code: code, httpStatus: status) == .paymentLapsed)
    }

    // MARK: - How a face draws it

    @Test("a blocked segment keeps its percent, spent, with nothing to count down")
    func blockedSegment() {
        let segment = MenuBarSegment(
            tag: "W", percent: 82, level: .warning, severity: 0.9,
            exhaustsAt: Date(timeIntervalSince1970: 1_000), resetsAt: Date(timeIntervalSince1970: 2_000))
        let blocked = segment.blocked
        #expect(blocked.tag == "W")
        #expect(blocked.percent == 82)
        #expect(blocked.level == .critical)
        #expect(blocked.severity == nil)
        #expect(blocked.exhaustsAt == nil)
        #expect(blocked.resetsAt == nil)
        // Nothing for the bar's "Runs out" element to count down to.
        #expect(UsageFormatting.menuBarCountdowns(
            [blocked], scope: .earliest, now: Date(timeIntervalSince1970: 0)).isEmpty)
    }

    @Test("the blocked caption names the reading's own stamp")
    func blockedCaption() {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let readAt = ISO8601DateFormatter().date(from: "2026-12-03T10:47:00Z")!
        #expect(UsageFormatting.blockedCaption(
            readAt: readAt, now: readAt.addingTimeInterval(3600), calendar: utc,
            timeZone: utc.timeZone, locale: Locale(identifier: "en_US_POSIX"))
            == "Can't be used · last read 10:47")
        #expect(UsageFormatting.blockedCaption(readAt: nil, now: readAt) == "Can't be used")
    }

    // MARK: - No forecast for an account that can't be used

    private let now = ISO8601DateFormatter().date(from: "2026-12-03T15:25:00Z")!

    private var meters: [Meter] {
        [
            Meter(
                id: "seven_day", label: "Weekly · all models", percent: 82,
                resetsAt: now.addingTimeInterval(4 * 86400), level: .warning, rank: 1,
                limitWindow: 7 * 86400),
        ]
    }

    private func held(until end: Date) -> [String: UsagePrediction] {
        let samples = (0...8).map { step in
            UsageSample(
                t: end.addingTimeInterval(Double(step - 8) * 1800),
                percents: ["Weekly · all models": 66 + step * 2])
        }
        return PredictionEngine.predictAll(
            meters: meters, samples: samples, profiles: [:], previous: [:], now: end)
    }

    private func section(_ state: DisplayState, predictions: [String: UsagePrediction]) -> LiveState {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let provider = ClaudeProvider()
        return LiveStateBuilder.build(
            provider: provider, host: "daemon", pid: 909, appVersion: "0.104.0",
            state: state, predictions: predictions, samples: [], timeline: [], activity: [],
            pricing: provider.bundledRates, colorLedger: ModelColorLedger(),
            graceSeconds: ActivityGrace.defaultSeconds, activeInterval: 300, paceMultiplier: 1,
            nextPollAt: nil, backoffUntil: nil, apiBudget: nil,
            now: now, calendar: utc, locale: Locale(identifier: "en_US_POSIX"))
    }

    /// The reporter's account: read at 12:47, refused since — well inside
    /// the reading's horizon, so only the standing can drop the forecast.
    @Test("a blocked account publishes its last level and no forecast")
    func blockedDropsForecast() throws {
        let readAt = now.addingTimeInterval(-38 * 60)
        let predictions = held(until: readAt)
        #expect(!predictions.isEmpty)
        let blocked = section(
            .cached(Snapshot(meters: meters, fetchedAt: readAt), error: .paymentLapsed),
            predictions: predictions)
        #expect(blocked.engine.asOf == nil)
        #expect(blocked.engine.error?.code == "paymentLapsed")
        let weekly = try #require(blocked.meters.first)
        #expect(weekly.percent == 82)
        #expect(weekly.forecast == nil)
        #expect(weekly.risk == nil)
        for segment in blocked.menuBar {
            #expect(segment.percent == 82)
            #expect(segment.exhaustsAt == nil)
            #expect(segment.severity == nil)
        }
        // The same cache behind a passing failure, or a stale token, keeps
        // its forecast (within the reading's horizon, as before).
        for error in [UsageError.network, .signInExpired] {
            let passing = section(
                .cached(Snapshot(meters: meters, fetchedAt: readAt), error: error),
                predictions: predictions)
            #expect(passing.meters.first?.forecast != nil, "\(error)")
        }
    }
}
