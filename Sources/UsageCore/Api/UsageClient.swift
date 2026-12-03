import Foundation

public enum UsageClientError: Error, Sendable {
    /// 401, or a 403 that isn't `paymentLapsed` — the access token is stale;
    /// opening Claude Code refreshes it.
    case signInExpired
    /// 403 refusing the account's PLAN, not its token: the sign-in is fine,
    /// but the subscription can't be used — usually a payment past due
    /// (`UsageRefusal`).
    case paymentLapsed
    /// 429 — the server asked us to slow down. Carries Retry-After when sent.
    case rateLimited(retryAfter: TimeInterval?)
    /// Any other non-2xx status.
    case http(Int)
    /// Transport-level failure (offline, DNS, timeout). The caller may retry
    /// once; this client never retries on its own.
    case network(URLError)
    /// 2xx but the body doesn't decode — the undocumented schema moved.
    case schema
    /// A local-files provider found no session artifacts to read usage
    /// from — the agent never ran on this machine (or its traces were
    /// cleaned). Not retried: nothing changes until the agent runs.
    case noLocalData
}

/// One call against the usage endpoint. No retry policy, no UI, no state.
///
/// The endpoint is undocumented — it is what the Claude app's own Usage screen
/// calls. Everything downstream decodes defensively; this type only moves bytes.
public struct UsageClient: Sendable {
    public static let endpoint = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            // Ephemeral: no cookie/cache/credential storage touches disk.
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            self.session = URLSession(configuration: config)
        }
    }

    /// Fetches the raw response body. The token lives in the request header for
    /// the duration of this one call and is never stored on this type.
    public func fetchRawUsage(accessToken: String) async throws -> Data {
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(AppIdentity.userAgent, forHTTPHeaderField: "User-Agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw UsageClientError.network(error)
        }

        guard let http = response as? HTTPURLResponse else {
            throw UsageClientError.network(URLError(.badServerResponse))
        }
        switch http.statusCode {
        case 200...299:
            return data
        case 401:
            throw UsageClientError.signInExpired
        case 403:
            throw UsageRefusal.refusesPlan(data)
                ? UsageClientError.paymentLapsed : UsageClientError.signInExpired
        case 429:
            throw UsageClientError.rateLimited(
                retryAfter: RetryAfter.seconds(from: http.value(forHTTPHeaderField: "Retry-After")))
        default:
            throw UsageClientError.http(http.statusCode)
        }
    }
}

/// What a 403 from the usage endpoint says about the account. The body is
/// the API's error envelope, decoded defensively (every field optional, and
/// a body that isn't one at all reads as "not a plan refusal" — the old
/// sign-in reading stands).
///
/// Captured 2026-12-03 for an account whose subscription had lapsed
/// (fixture `real-2026-12-03-plan-refused.json`): `permission_error`,
/// "OAuth authentication is currently not allowed for this organization.",
/// `details.error_code` = `oauth_not_allowed_for_organization`, with
/// `x-should-retry: false`. Claude Code files the same refusal under its
/// own `oauth_org_not_allowed` and tells the user "usually because a payment
/// is past due" — the body itself can't tell a missed payment from an admin
/// switching subscription access off, so the faces say "usually".
enum UsageRefusal {
    /// The refusal codes and the message that mean "this organization's
    /// plan can't be used through a sign-in" — never a stale token.
    static let planRefusedCodes: Set<String> = ["oauth_not_allowed_for_organization"]
    static let planRefusedMessage = "not allowed for this organization"

    static func refusesPlan(_ body: Data) -> Bool {
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: body),
              let error = envelope.error
        else { return false }
        if let code = error.details?.errorCode, planRefusedCodes.contains(code) { return true }
        return error.message?.lowercased().contains(planRefusedMessage) == true
    }

    private struct Envelope: Decodable {
        let error: Body?
    }

    private struct Body: Decodable {
        let type: String?
        let message: String?
        let details: Details?
    }

    private struct Details: Decodable {
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case errorCode = "error_code"
        }
    }
}
