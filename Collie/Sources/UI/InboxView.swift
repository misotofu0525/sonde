import SwiftUI

struct InboxView: View {
    let machineStore: MachineStore
    let spaceStore: SpaceStore
    let connectionManager: SSHConnectionManager
    let onSelectTarget: (TerminalSessionTarget) -> Void
    var onLaunchAgent: (AgentLaunchContext) -> Void = { _ in }
    var onOpenSettings: () -> Void = {}

    var body: some View {
        SpaceDeckView(
            presentation: .home,
            machineStore: machineStore,
            spaceStore: spaceStore,
            connectionManager: connectionManager,
            onSelectTarget: onSelectTarget,
            onLaunchAgent: onLaunchAgent,
            onOpenSettings: onOpenSettings
        )
        .toolbar(.hidden, for: .navigationBar)
    }
}
