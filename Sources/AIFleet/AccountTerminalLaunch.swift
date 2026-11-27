import Foundation

@MainActor
enum AccountTerminalLaunch {
    static let option = "--fleet-launch-account"

    static func supports(_ providerID: String) -> Bool {
        providerID == "codex" || ProviderTerminalLaunch.providers.contains(providerID)
    }

    static func run(_ arguments: [String]) -> Never {
        do {
            guard arguments.count == 2, supports(arguments[0]),
                  let account = AccountStore.shared.accounts.first(where: { $0.id == arguments[1] }),
                  let connection = account.connection(for: arguments[0]) else { throw ProviderTerminalLaunch.Failure.invalidProfile }
            let providerID = connection.providerID
            if providerID == "codex" {
                let selection = try CodexMonitoringStore.shared.terminalSelection(for: account)
                CodexTerminalLaunch.run(arguments: [], explicitSelection: selection)
            }
            let profile = try ProviderLaunchStore.shared.terminalProfile(for: account, providerID: providerID)
            ProviderTerminalLaunch.run(providerID, arguments: [], explicitProfile: profile, expectedIdentity: connection.verifiedIdentity)
        } catch {
            FileHandle.standardError.write(Data("AI Fleet: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
