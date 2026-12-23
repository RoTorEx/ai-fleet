import Foundation

/// The MCP server agents talk to: `AIFleet --fleet-mcp`, over standard input and output.
///
/// It reads what the running app last saved and files Switch requests for the person to confirm.
/// It holds no code that switches an account or answers a request: only the app does that.
/// Both protocol eras are served: the `initialize` handshake (2025-11-25 and earlier) and the
/// per-request metadata of 2026-07-28.
@MainActor
enum FleetMCP {
    static let option = "--fleet-mcp"
    static let modernVersion = "2026-07-28"
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    nonisolated static let switchProviders = ["codex", "claude", AntigravityProfile.providerID, "kimi"]

    private static let versionKey = "io.modelcontextprotocol/protocolVersion"
    private static let clientInfoKey = "io.modelcontextprotocol/clientInfo"
    private static let clientCapabilitiesKey = "io.modelcontextprotocol/clientCapabilities"
    private static let serverInfoKey = "io.modelcontextprotocol/serverInfo"
    private static let instructions = "AI Fleet shows the person's AI accounts, quota limits and reset times, "
        + "and which account new sessions of each vendor use. fleet_request_switch only asks: the person "
        + "confirms in AI Fleet, and running agents keep their accounts either way."

    struct Session {
        /// What a legacy client called itself in `initialize`. Nothing confirms it.
        var statedClient: String?
    }

    static func run() -> Never {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var session = Session()
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if let reply = handle(line: line, session: &session, home: home, awaitDecision: { wait(for: $0, home: home) }) {
                FileHandle.standardOutput.write(Data((reply + "\n").utf8))
            }
        }
        exit(0)
    }

    /// Polls for the app's answer until the request has run out of time.
    static func wait(for request: SwitchRequest, home: URL) -> SwitchDecision? {
        while Date() < request.expiresAt.addingTimeInterval(3) {
            if let decision = SwitchRequests.decision(request.id, home: home) { return decision }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return SwitchRequests.decision(request.id, home: home)
    }

    static func handle(line: String, session: inout Session, home: URL,
                       awaitDecision: (SwitchRequest) -> SwitchDecision?) -> String? {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
            return encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        }
        return handle(message, session: &session, home: home, awaitDecision: awaitDecision).map(encode)
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return data.flatMap { String(data: $0, encoding: .utf8) } ?? #"{"jsonrpc":"2.0","id":null,"error":{"code":-32603,"message":"Internal error"}}"#
    }

    static func handle(_ message: [String: Any], session: inout Session, home: URL,
                       awaitDecision: (SwitchRequest) -> SwitchDecision?) -> [String: Any]? {
        // Responses and notifications get no answer.
        guard let method = message["method"] as? String, let id = message["id"], !(id is NSNull) else { return nil }
        let params = message["params"] as? [String: Any] ?? [:]
        let meta = params["_meta"] as? [String: Any] ?? [:]
        let requested = meta[versionKey] as? String
        let modern = requested != nil
        func failure(_ code: Int, _ text: String, data: [String: Any]? = nil) -> [String: Any] {
            var error: [String: Any] = ["code": code, "message": text]
            if let data { error["data"] = data }
            return ["jsonrpc": "2.0", "id": id, "error": error]
        }
        func result(_ body: [String: Any]) -> [String: Any] {
            var body = body
            if modern {
                body["resultType"] = "complete"
                body["_meta"] = [serverInfoKey: serverInfo]
            }
            return ["jsonrpc": "2.0", "id": id, "result": body]
        }
        if let requested, requested != modernVersion {
            return failure(-32022, "Unsupported protocol version",
                           data: ["supported": [modernVersion] + legacyVersions, "requested": requested])
        }
        if modern, meta[clientCapabilitiesKey] == nil {
            return failure(-32602, "Missing \(clientCapabilitiesKey) in _meta")
        }
        let client = modern ? (meta[clientInfoKey] as? [String: Any])?["name"] as? String : session.statedClient

        switch method {
        case "initialize":
            session.statedClient = (params["clientInfo"] as? [String: Any])?["name"] as? String
            let asked = params["protocolVersion"] as? String
            return result(["protocolVersion": asked.flatMap { legacyVersions.contains($0) ? $0 : nil } ?? legacyVersions[0],
                           "capabilities": ["tools": [String: Any]()], "serverInfo": serverInfo,
                           "instructions": instructions])
        case "ping":
            return result([:])
        case "server/discover":
            guard modern else { return failure(-32601, "Method not found: \(method)") }
            return result(["supportedVersions": [modernVersion], "capabilities": ["tools": [String: Any]()],
                           "instructions": instructions, "ttlMs": 3_600_000, "cacheScope": "public"])
        case "tools/list":
            // The list of tools is the same for everyone; what the tools return is not cached here.
            return result(modern ? ["tools": tools, "ttlMs": 3_600_000, "cacheScope": "public"] : ["tools": tools])
        case "tools/call":
            guard let name = params["name"] as? String else { return failure(-32602, "Missing tool name") }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            let outcome: (text: String, isError: Bool)
            switch name {
            case "fleet_status": outcome = status(home: home)
            case "fleet_request_switch":
                outcome = requestSwitch(arguments, client: client, home: home, awaitDecision: awaitDecision)
            default: return failure(-32602, "Unknown tool: \(name)")
            }
            return result(["content": [["type": "text", "text": outcome.text]], "isError": outcome.isError])
        default:
            return failure(-32601, "Method not found: \(method)")
        }
    }

    private static var serverInfo: [String: Any] {
        ["name": "ai-fleet",
         "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"]
    }

    static let tools: [[String: Any]] = [
        ["name": "fleet_status",
         "title": "AI Fleet accounts and limits",
         "description": "Read-only. The person's accounts in AI Fleet with their vendors (Claude, Codex and others), "
            + "quota limits left, reset times, and which account NEW sessions of each vendor use. "
            + "It returns no emails, tokens, keys or login data.",
         "inputSchema": ["type": "object", "properties": [String: Any](), "additionalProperties": false]],
        ["name": "fleet_request_switch",
         "title": "Ask to switch the account for new sessions",
         "description": "Asks the person at the Mac to switch the account that NEW sessions of one vendor use. "
            + "AI Fleet shows a confirmation window that names who asks and both accounts. Nothing changes "
            + "unless the person confirms there within two minutes; no answer means no switch, and this tool "
            + "cannot confirm it. Running agents, including the one calling this tool, keep their accounts. "
            + "The call waits for the answer.",
         "inputSchema": [
            "type": "object",
            "properties": [
                "provider": ["type": "string", "enum": switchProviders, "description": "The vendor to switch."],
                "account": ["type": "string",
                            "description": "The account to switch to: its badge (such as β) or its name, as fleet_status lists them."],
                "requested_by": ["type": "string",
                                 "description": "Your agent or session name. The person sees it marked as unconfirmed."],
            ],
            "required": ["provider", "account"],
            "additionalProperties": false,
         ]],
    ]

    private static func status(home: URL) -> (text: String, isError: Bool) {
        guard let snapshot = FleetSnapshot.read(home: home) else {
            return ("AI Fleet has not saved its menu yet. Ask the person to open AI Fleet.", true)
        }
        // Built from what the app saved, without emails.
        return (FleetStatusReport(connections: snapshot.connections, asOf: snapshot.generatedAt,
                                  live: snapshot.isLive).json(), false)
    }

    private static func requestSwitch(_ arguments: [String: Any], client: String?, home: URL,
                                      awaitDecision: (SwitchRequest) -> SwitchDecision?) -> (text: String, isError: Bool) {
        if let unknown = arguments.keys.sorted().first(where: { !["provider", "account", "requested_by"].contains($0) }) {
            return ("Unknown argument '\(unknown)'. Nothing was asked.", true)
        }
        guard let provider = (arguments["provider"] as? String).flatMap(FleetCLI.resolveProvider),
              switchProviders.contains(provider) else {
            return ("Choose provider from: \(switchProviders.joined(separator: ", ")). Nothing was asked.", true)
        }
        guard let query = arguments["account"] as? String else { return ("Name the account to switch to. Nothing was asked.", true) }
        guard let snapshot = FleetSnapshot.read(home: home), snapshot.isLive else {
            return ("AI Fleet is not running, so nobody can confirm a switch. Nothing was asked.", true)
        }
        let rows = snapshot.rows.filter { $0.connection.providerID == provider && !$0.isSetup && !$0.account.badge.isEmpty }
        let candidates = rows.map(\.account)
        let name = rows.first?.status.name ?? provider
        // Emails are not part of what this server shows, so they do not name an account here either.
        guard let account = FleetCLI.resolveAccount(query, in: candidates, allowEmail: false) else {
            let choices = candidates.map { "\($0.badge) \($0.name)".trimmingCharacters(in: .whitespaces) }.joined(separator: ", ")
            return ("No clear match for account '\(query)' for \(name). Nothing was asked. "
                + (choices.isEmpty ? "No account holds a \(name) login." : "Choose one of: \(choices)"), true)
        }
        if rows.contains(where: { $0.account.id == account.id && $0.isCurrentCLI == true }) {
            return ("New \(name) sessions already use \(SwitchRecord.Party(account).title). Nothing was asked.", false)
        }
        let stated = [arguments["requested_by"] as? String, client].compactMap { $0 }.filter { !$0.isEmpty }
        let request = SwitchRequest(provider: provider, accountID: account.id,
                                    statedName: stated.isEmpty ? nil : stated.joined(separator: " via "))
        do {
            try SwitchRequests.submit(request, home: home)
        } catch {
            return ("The request could not be handed to AI Fleet: \(error.localizedDescription) Nothing was switched.", true)
        }
        let decision = awaitDecision(request)
        SwitchRequests.discard(request.id, home: home)
        guard let decision else { return ("Not switched: nobody answered in AI Fleet in time.", false) }
        switch decision.outcome {
        case .switched: return (decision.message, false)
        case .declined, .expired: return ("Not switched: \(decision.message)", false)
        case .failed: return ("Not switched: \(decision.message)", true)
        }
    }
}
