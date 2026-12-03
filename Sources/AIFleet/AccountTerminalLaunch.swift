import Foundation

@MainActor
enum AccountTerminalLaunch {
    static let option = "--fleet-launch-account"
    static let signOutOption = "--sign-out"

    static func supports(_ providerID: String) -> Bool {
        providerID == "codex" || ProviderTerminalLaunch.providers.contains(providerID)
    }

    static func run(_ arguments: [String]) -> Never {
        do {
            guard arguments.count >= 2, supports(arguments[0]),
                  let account = AccountStore.shared.accounts.first(where: { $0.id == arguments[1] }),
                  let connection = account.connection(for: arguments[0]) else { throw ProviderTerminalLaunch.Failure.invalidProfile }
            let providerID = connection.providerID
            let launchArguments = try nativeArguments(for: providerID, action: Array(arguments.dropFirst(2)))
            if providerID == "codex" {
                let selection = try CodexMonitoringStore.shared.terminalSelection(for: account)
                CodexTerminalLaunch.run(arguments: [], explicitSelection: selection)
            }
            let profile = try ProviderLaunchStore.shared.terminalProfile(for: account, providerID: providerID)
            guard launchArguments.isEmpty || profile.native else { throw ProviderTerminalLaunch.Failure.invalidProfile }
            ProviderTerminalLaunch.run(providerID, arguments: launchArguments, explicitProfile: profile,
                                       expectedIdentity: connection.verifiedIdentity)
        } catch {
            FileHandle.standardError.write(Data("AI Fleet: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func nativeArguments(for providerID: String, action: [String]) throws -> [String] {
        if action.isEmpty { return [] }
        if providerID == AntigravityProfile.providerID && action == [signOutOption] { return AntigravityProfile.nativeSignOutArguments }
        throw ProviderTerminalLaunch.Failure.invalidProfile
    }
}
