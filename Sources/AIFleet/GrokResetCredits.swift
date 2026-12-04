import CryptoKit
import Foundation

enum GrokResetCredits {
    static let endpoint = URL(string: "https://grok.com/prod_mc_billing.ConsumerUiSvc/GetRemainingResets")!
    private static let liveSession = URLSession(configuration: .ephemeral, delegate: QuotaRedirectGuard(), delegateQueue: nil)

    static func check(_ connection: ProviderConnection, manualRequestID: UUID? = nil) async -> ProviderStatus {
        guard let url = connection.credentialURL() else { return LocalProviderAuth.unknown.status(for: ProviderCatalog.grok) }
        let snapshot = GrokAuthReader.snapshot(url)
        let status = snapshot.auth.status(for: ProviderCatalog.grok)
        guard let credential = credential(in: snapshot.entries) else { return status }
        let identity = ProviderAccountIdentity(email: credential.email, organizationID: nil, organizationName: nil, subscriptionType: nil)
        let identified = status.withAccount(identity)
        let digest = SHA256.hash(data: Data(credential.key.utf8)).description
        let balance = await QuotaRequestPoller.grok.status(key: digest, manualRequestID: manualRequestID) {
            await fetch(key: credential.key)
        }
        return identified.withResetCredits(balance.resetCredits)
    }

    static func credential(in entries: [String: Any], now: Date = Date()) -> (key: String, email: String?)? {
        let oidc = entries.filter { $0.key.hasPrefix("https://auth.x.ai::") }
        // A consumer reset RPC needs one unambiguous native login in this profile.
        guard oidc.count <= 1,
              let entry = (oidc.first?.value ?? entries["https://accounts.x.ai/sign-in"]) as? [String: Any],
              (entry["principal_type"] as? String)?.lowercased() != "team",
              let key = entry["key"] as? String, !key.isEmpty, !key.hasPrefix("xai-"),
              key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        if let expiresAt = entry["expires_at"] as? String, !expiresAt.isEmpty {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let expiry = fractional.date(from: expiresAt) ?? ISO8601DateFormatter().date(from: expiresAt),
                  expiry > now else { return nil }
        }
        return (key, entry["email"] as? String)
    }

    static func fetch(key: String, session: URLSession = liveSession) async -> QuotaFetchResult {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "POST" // gRPC-Web uses POST for read-only methods too.
        request.httpBody = Data(repeating: 0, count: 5)
        request.httpShouldHandleCookies = false
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/grpc-web+proto", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "x-grpc-web")
        let status = LocalProviderAuth.signedIn.status(for: ProviderCatalog.grok)
        guard let (data, response) = try? await session.quotaData(for: request, delegate: QuotaRedirectGuard()),
              let http = response as? HTTPURLResponse else { return QuotaFetchResult(status: status) }
        if http.statusCode == 429 || http.value(forHTTPHeaderField: "grpc-status") == "8" {
            return QuotaFetchResult(status: status, rateLimited: true,
                                    retryAt: QuotaFetchResult.retryDate(http.value(forHTTPHeaderField: "Retry-After"), now: Date()))
        }
        guard http.statusCode == 200, [nil, "0"].contains(http.value(forHTTPHeaderField: "grpc-status")) else {
            return QuotaFetchResult(status: status)
        }
        do {
            return QuotaFetchResult(status: status.withResetCredits(try decode(data)))
        } catch ReadError.rateLimited {
            return QuotaFetchResult(status: status, rateLimited: true)
        } catch {
            return QuotaFetchResult(status: status)
        }
    }

    // The response contains repeated field 10. Only the response's token IDs (deduplication)
    // and field 30 (expiry) are needed. Neither the wire body nor token IDs enter the status.
    static func decode(_ data: Data, now: Date = Date()) throws -> ResetCredits {
        guard data.count <= 256 * 1024 else { throw ReadError.invalid }
        var frames = Bytes(remaining: Array(data)[...])
        var message: ArraySlice<UInt8>?
        var hasTrailer = false
        while !frames.remaining.isEmpty {
            let flags = try frames.take(1).first!
            let length = try frames.take(4).reduce(0) { ($0 << 8) | UInt64($1) }
            let payload = try frames.take(length)
            guard !hasTrailer else { throw ReadError.invalid }
            switch flags {
            case 0 where message == nil: message = payload
            case 0x80:
                try validateTrailer(payload)
                hasTrailer = true
            default: throw ReadError.invalid
            }
        }
        guard let message else { throw ReadError.invalid }
        var fields = Bytes(remaining: message)
        var expirations: [String: Date] = [:]
        while let field = try fields.nextField() {
            guard field.number == 10 else { continue }
            guard let payload = field.bytes else { throw ReadError.invalid }
            let (id, expiry) = try parseGrant(payload)
            if let old = expirations[id], old != expiry { throw ReadError.invalid }
            expirations[id] = expiry
        }
        guard message.isEmpty || !expirations.isEmpty else { throw ReadError.invalid }
        let dates = expirations.values.filter { $0 > now }.sorted()
        return ResetCredits(availableCount: dates.count, expirations: dates)
    }

    private static func validateTrailer(_ bytes: ArraySlice<UInt8>) throws {
        guard let text = String(bytes: bytes, encoding: .ascii) else { throw ReadError.invalid }
        let codes = text.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let fields = line.split(separator: ":", maxSplits: 1)
            guard fields.count == 2, fields[0].lowercased() == "grpc-status" else { return nil }
            return fields[1].trimmingCharacters(in: .whitespaces)
        }
        if codes == ["8"] { throw ReadError.rateLimited }
        guard codes == ["0"] else { throw ReadError.invalid }
    }

    private static func parseGrant(_ payload: ArraySlice<UInt8>) throws -> (String, Date) {
        var fields = Bytes(remaining: payload)
        var id: String?
        var expiry: Date?
        while let field = try fields.nextField() {
            switch field.number {
            case 10:
                guard id == nil, let bytes = field.bytes else { throw ReadError.invalid }
                id = String(bytes: bytes, encoding: .utf8)
            case 30:
                guard expiry == nil, let bytes = field.bytes else { throw ReadError.invalid }
                var timestamp = Bytes(remaining: bytes)
                var seconds: UInt64?
                var nanos: UInt64 = 0
                while let part = try timestamp.nextField() {
                    if part.number == 1 { seconds = part.varint }
                    if part.number == 2, let value = part.varint { nanos = value }
                }
                guard let seconds, (1...253_402_300_799).contains(seconds), nanos < 1_000_000_000 else { throw ReadError.invalid }
                expiry = Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9)
            default: continue
            }
        }
        guard let id, !id.isEmpty, let expiry else { throw ReadError.invalid }
        return (id, expiry)
    }

    private enum ReadError: Error { case invalid, rateLimited }

    private struct Bytes {
        var remaining: ArraySlice<UInt8>

        mutating func take(_ count: UInt64) throws -> ArraySlice<UInt8> {
            guard count <= UInt64(remaining.count) else { throw ReadError.invalid }
            let bytes = remaining.prefix(Int(count))
            remaining = remaining.dropFirst(Int(count))
            return bytes
        }

        mutating func readVarint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                let byte = try take(1).first!
                guard shift < 63 || byte <= 1 else { throw ReadError.invalid }
                value |= UInt64(byte & 0x7f) << shift
                if byte < 0x80 { return value }
            }
            throw ReadError.invalid
        }

        mutating func nextField() throws -> (number: UInt64, varint: UInt64?, bytes: ArraySlice<UInt8>?)? {
            guard !remaining.isEmpty else { return nil }
            let tag = try readVarint()
            let number = tag >> 3
            guard (1..<(1 << 29)).contains(number) else { throw ReadError.invalid }
            switch tag & 7 {
            case 0: return (number, try readVarint(), nil)
            case 1: _ = try take(8)
            case 2:
                let length = try readVarint()
                return (number, nil, try take(length))
            case 5: _ = try take(4)
            default: throw ReadError.invalid
            }
            return (number, nil, nil)
        }
    }
}
