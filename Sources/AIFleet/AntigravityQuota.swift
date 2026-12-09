import CryptoKit
import Foundation

/// Antigravity CLI keeps its Google sign-in in the login Keychain, service `gemini`, account
/// `antigravity`. go-keyring stores it as `go-keyring-base64:` and Base64 of a JSON record.
struct AntigravityLoginSnapshot: Equatable {
    let auth: LocalProviderAuth
    var accessToken: String? = nil
    var email: String? = nil
    var expired = false
    var credentialKey: String? = nil

    static func read(directory: URL? = nil, now: Date = Date()) -> Self {
        if let directory {
            guard (try? AntigravityProfile.validate(directory: directory)) != nil else { return Self(auth: .unknown) }
            let file = directory.appendingPathComponent(AntigravityProfile.tokenFile)
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = attributes[.size] as? NSNumber, size.intValue <= 1_048_576 else { return Self(auth: .unknown) }
                guard let data = ProviderFile.read(file) else { return Self(auth: .unknown) }
                return decode(data, now: now)
            }
            catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
                return Self(auth: .signedOut)
            }
            catch { return Self(auth: .unknown) }
        }
        guard let result = LocalCommandReader.read(
            executableURL: URL(fileURLWithPath: "/usr/bin/security"),
            arguments: ["find-generic-password", "-s", "gemini", "-a", "antigravity", "-w"]) else {
            return Self(auth: .unknown)
        }
        // 44 is errSecItemNotFound: the CLI has never signed in, or signed out.
        guard result.exitCode == 0 else { return Self(auth: result.exitCode == 44 ? .signedOut : .unknown) }
        return decode(result.data, now: now)
    }

    static func decode(_ data: Data, now: Date) -> Self {
        struct Record: Decodable {
            struct Token: Decodable {
                let access_token: String?
                let refresh_token: String?
                let expiry: String?
            }
            let token: Token?
            let id_token_email: String?
        }
        let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "go-keyring-base64:"
        let payload = raw.hasPrefix(prefix) ? Data(base64Encoded: String(raw.dropFirst(prefix.count))) : Data(raw.utf8)
        guard let payload, let record = try? JSONDecoder().decode(Record.self, from: payload) else {
            return Self(auth: .unknown)
        }
        let access = record.token?.access_token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let refresh = record.token?.refresh_token?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let expired = record.token?.expiry.flatMap(date).map { $0 <= now } ?? false
        // Only the CLI renews the hourly access token. A refresh token alone proves no access.
        let auth: LocalProviderAuth = !access.isEmpty && !expired ? .signedIn : (!refresh.isEmpty ? .unknown : .signedOut)
        let credential = access.isEmpty ? refresh : access
        let key = credential.isEmpty ? nil : SHA256.hash(data: Data(credential.utf8)).map { String(format: "%02x", $0) }.joined()
        return Self(auth: auth, accessToken: access.isEmpty || expired ? nil : access,
                    email: record.id_token_email, expired: expired, credentialKey: key)
    }

    /// Go writes the expiry with nanoseconds and a zone offset; the fraction is dropped.
    static func date(_ value: String) -> Date? {
        ISO8601DateFormatter().date(from: value.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression))
    }
}

enum AntigravityQuota {
    private static let liveSession = URLSession.quotaSession(delegate: AntigravityRedirectGuard())
    /// The host Antigravity CLI 1.5.15 itself calls.
    static let endpoint = "https://daily-cloudcode-pa.googleapis.com/v1internal:"
    private struct RequestFailure: Error {
        let code: Int
        let retryAt: Date?
    }

    static func status(_ detail: String, auth: ProviderStatus.Authentication = .unknown,
                       account: ProviderAccountIdentity? = nil, reason: ProviderStatus.QuotaFailure? = nil) -> ProviderStatus {
        ProviderStatus(id: "antigravity", name: "Antigravity", state: auth == .signInRequired ? .noKey : .offline,
                       detail: detail, lastUpdated: Date(), account: account, authentication: auth,
                       quotaState: auth == .signedIn ? .unavailable : .unknown, quotaFailure: reason)
    }

    static func check(directory: URL, manualRequestID: UUID? = nil, poller: QuotaRequestPoller = .antigravity,
                      session: URLSession = liveSession,
                      executable: URL? = ProviderCatalog.executableURL(for: ProviderCatalog.antigravity)) async -> ProviderStatus {
        await check(manualRequestID: manualRequestID, poller: poller, session: session,
                    scope: AccountLoginScope(provider: AntigravityProfile.providerID, directory: directory.path),
                    usage: { AntigravityUsage.read(executable: executable, directory: directory) },
                    read: { .read(directory: directory) })
    }

    static func check(manualRequestID: UUID? = nil, poller: QuotaRequestPoller = .antigravity,
                      session: URLSession = liveSession,
                      scope: AccountLoginScope? = nil,
                      usage: @escaping @Sendable () -> AntigravityUsage.Reading = { AntigravityUsage.read() },
                      read: @escaping @Sendable () -> AntigravityLoginSnapshot = { .read() }) async -> ProviderStatus {
        let initial = await Task.detached(priority: .utility) { read() }.value
        guard let key = initial.credentialKey, initial.auth == .signedIn || initial.auth == .unknown && initial.expired else {
            return loginStatus(initial, scoped: scope != nil)
        }
        return await poller.status(key: scope.map { "\($0.key).\(key)" } ?? key, manualRequestID: manualRequestID) {
            let reading = await Task.detached(priority: .utility) { usage() }.value
            // Usage reads this credential source and can renew it. Bind its output only if the
            // credential stayed the same or rotated for the same, subsequently verified email.
            let current: AntigravityLoginSnapshot
            if case .legacy = reading { current = initial }
            else { current = await Task.detached(priority: .utility) { read() }.value }
            guard let token = current.accessToken else {
                if case .failed(.rateLimited) = reading { return .init(status: loginStatus(current, scoped: scope != nil), rateLimited: true) }
                return .init(status: loginStatus(current, scoped: scope != nil))
            }
            if current.credentialKey != key {
                guard let before = initial.email, let after = current.email, !before.isEmpty,
                      before.caseInsensitiveCompare(after) == .orderedSame else {
                    return .init(status: status("Login changed · refresh", reason: .identityUnverified))
                }
            }
            return await fetch(token: token, cachedEmail: current.email, session: session, usage: reading)
        }
    }

    private static func loginStatus(_ snapshot: AntigravityLoginSnapshot, scoped: Bool) -> ProviderStatus {
        let account = ProviderAccountIdentity(email: snapshot.email, organizationID: nil, organizationName: nil, subscriptionType: nil)
        if snapshot.auth == .signedOut {
            return status("Sign in required", auth: .signInRequired, account: account)
        }
        let renewal = scoped ? "Sign in with Google to renew this profile" : "Open agy to renew sign-in"
        return status(snapshot.expired ? renewal : "Auth status unknown", account: account,
                      reason: snapshot.expired ? .credentialsExpired : .identityUnverified)
    }

    static func fetch(token: String, cachedEmail: String? = nil, session: URLSession = liveSession,
                      usage: AntigravityUsage.Reading = .legacy) async -> QuotaFetchResult {
        var identity = cachedEmail.map {
            ProviderAccountIdentity(email: $0, organizationID: nil, organizationName: nil, subscriptionType: nil)
        }
        var identityConfirmed = false
        do {
            // Check the token's actual email instead of attributing quota to the stored label.
            let user = try await request(url: URL(string: "https://www.googleapis.com/oauth2/v2/userinfo")!,
                                         token: token, body: nil, session: session)
            guard let email = user["email"] as? String, !email.isEmpty else {
                return .init(status: status("Sign in required", account: identity))
            }
            identityConfirmed = true
            identity = ProviderAccountIdentity(email: email, organizationID: nil, organizationName: nil, subscriptionType: nil)
            if case .report = usage, let cachedEmail, !cachedEmail.isEmpty,
               cachedEmail.caseInsensitiveCompare(email) != .orderedSame {
                return .init(status: status("Quota account could not be verified", reason: .identityUnverified))
            }
            if case .failed(let reason) = usage {
                switch reason {
                case .rateLimited:
                    return .init(status: status("Signed in · quota update paused", auth: .signedIn, account: identity, reason: reason), rateLimited: true)
                case .signInRequired:
                    return .init(status: status("Sign in required", auth: .signInRequired, account: identity, reason: reason))
                case .accessDenied:
                    return .init(status: status("Signed in · quota access denied", auth: .signedIn, account: identity, reason: reason))
                case .accountVerification:
                    return .init(status: status("Google account needs verification", auth: .signedIn, account: identity, reason: reason))
                default:
                    return .init(status: status("Signed in · quota unavailable", auth: .signedIn, account: identity, reason: reason))
                }
            }
            // Plan and project are labels here. The model list is requested even without them.
            var project: String?
            do {
                let load = try await request(url: URL(string: endpoint + "loadCodeAssist")!, token: token,
                    body: ["metadata": ["ideType": "IDE_UNSPECIFIED", "platform": "PLATFORM_UNSPECIFIED", "pluginType": "GEMINI"]],
                    session: session)
                let tier = load["paidTier"] as? [String: Any] ?? load["currentTier"] as? [String: Any]
                project = load["cloudaicompanionProject"] as? String
                    ?? (load["cloudaicompanionProject"] as? [String: Any])?["id"] as? String
                identity = ProviderAccountIdentity(email: email, organizationID: project, organizationName: nil,
                                                   subscriptionType: tier?["name"] as? String ?? tier?["id"] as? String)
            } catch {
                // The native report already carries the quotas. Plan metadata is optional.
                if case .legacy = usage {
                    guard let failure = error as? RequestFailure, failure.code != 401, failure.code != 429 else { throw error }
                }
            }
            if case .report(let data) = usage {
                return .init(status: measured(try AntigravityUsage.windows(from: data), account: identity, now: Date()))
            }
            let models = try await request(url: URL(string: endpoint + "fetchAvailableModels")!, token: token,
                                           body: project.map { ["project": $0] } ?? [:], session: session)
            return .init(status: try decode(JSONSerialization.data(withJSONObject: models), account: identity))
        } catch let failure as RequestFailure {
            if failure.code != 401 && !identityConfirmed {
                return .init(status: status("Sign in required", account: identity),
                             rateLimited: failure.code == 429,
                             retryAt: failure.code == 429 ? failure.retryAt ?? Date().addingTimeInterval(300) : nil)
            }
            switch failure.code {
            case 401: return .init(status: status("Sign in required", auth: .signInRequired, account: identity))
            case 403: return .init(status: status("Signed in · quota access denied", auth: .signedIn, account: identity, reason: .accessDenied))
            case 429: return .init(status: status("Signed in · quota update paused", auth: .signedIn, account: identity, reason: .rateLimited),
                                   rateLimited: true, retryAt: failure.retryAt ?? Date().addingTimeInterval(300))
            default: return .init(status: status("Signed in · quota unavailable", auth: .signedIn, account: identity))
            }
        } catch {
            return .init(status: status(identityConfirmed ? "Signed in · quota unavailable" : "Sign in required",
                                        auth: identityConfirmed ? .signedIn : .unknown, account: identity,
                                        reason: error is DecodingError ? .invalidResponse : .network))
        }
    }

    private static func request(url: URL, token: String, body: [String: Any]?, session: URLSession) async throws -> [String: Any] {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.quotaData(for: request)
        guard let response = response as? HTTPURLResponse else { throw RequestFailure(code: 0, retryAt: nil) }
        guard response.statusCode == 200 else {
            throw RequestFailure(code: response.statusCode,
                                 retryAt: QuotaFetchResult.retryDate(response.value(forHTTPHeaderField: "Retry-After"), now: Date()))
        }
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw RequestFailure(code: 0, retryAt: nil)
        }
        return value
    }

    /// `fetchAvailableModels` maps a model id to its details. Each model carries its own quota:
    /// `quotaInfo.remainingFraction` in [0,1] and `quotaInfo.resetTime`. The response is proto3
    /// JSON, which leaves out a zero, so a quota with a reset time and no fraction is spent.
    static func decode(_ data: Data, account: ProviderAccountIdentity?, now: Date = Date()) throws -> ProviderStatus {
        struct QuotaInfo: Decodable { let remainingFraction: Double?; let resetTime: String? }
        struct Model: Decodable { let displayName: String?; let quotaInfo: QuotaInfo?; let disabled: Bool? }
        struct Response: Decodable { let models: [String: Model]? }
        let response = try JSONDecoder().decode(Response.self, from: data)
        var families: [String: [ProviderLimitWindow]] = [:]
        for (id, model) in response.models ?? [:] where model.disabled != true {
            guard let quota = model.quotaInfo else { continue }
            let reset = quota.resetTime.flatMap(AntigravityLoginSnapshot.date)
            guard let remaining = quota.remainingFraction ?? (reset == nil ? nil : 0),
                  remaining.isFinite, (0...1).contains(remaining) else { continue }
            let name = model.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? id
            families[family(name), default: []].append(ProviderLimitWindow(
                id: id, label: name, remainingPercent: remaining * 100, resetAt: reset))
        }
        // "Gemini 3.8 Flash (High)", "(Medium)" and "(Low)" draw on one quota: one line when they agree.
        let windows = families.flatMap { family, variants -> [ProviderLimitWindow] in
            let sorted = variants.sorted { $0.id < $1.id }
            guard let first = sorted.first, sorted.count > 1,
                  sorted.allSatisfy({ $0.remainingPercent == first.remainingPercent && $0.resetAt == first.resetAt }) else {
                return sorted
            }
            return [ProviderLimitWindow(id: first.id, label: family, remainingPercent: first.remainingPercent, resetAt: first.resetAt)]
        }.sorted { ($0.label, $0.id) < ($1.label, $1.id) }
        return measured(windows, account: account, now: now)
    }

    private static func measured(_ windows: [ProviderLimitWindow], account: ProviderAccountIdentity?, now: Date) -> ProviderStatus {
        guard let lowest = windows.min(by: { $0.remainingPercent < $1.remainingPercent }) else {
            return status("Signed in · no quota data", auth: .signedIn, account: account)
        }
        return ProviderStatus(id: "antigravity", name: "Antigravity", state: lowest.remainingPercent <= 10 ? .limited : .ok,
            detail: "\(quotaPercent(lowest.remainingPercent)) left",
            lastUpdated: now, remainingPercent: lowest.remainingPercent,
            windowLabel: lowest.label, resetAt: lowest.resetAt, limitWindows: windows, account: account,
            authentication: .signedIn)
    }

    /// A display name without its closing parenthetical: the thinking level of one model.
    static func family(_ name: String) -> String {
        guard name.hasSuffix(")"), let open = name.lastIndex(of: "(") else { return name }
        let base = name[..<open].trimmingCharacters(in: .whitespaces)
        return base.isEmpty ? name : base
    }
}

private final class AntigravityRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
