import Foundation
import SwiftUI

enum SpaceAccentToken: String, Codable, CaseIterable, Hashable, Identifiable, Sendable {
    case orange
    case blue
    case green
    case amber

    var id: String { rawValue }

    var label: String {
        switch self {
        case .orange: "ORANGE"
        case .blue: "COBALT"
        case .green: "MINT"
        case .amber: "OCHRE"
        }
    }

    var color: Color {
        switch self {
        case .orange: TE.orange
        case .blue: TE.blue
        case .green: TE.green
        case .amber: TE.amber
        }
    }

    var wash: Color {
        switch self {
        case .orange: TE.orangeWash
        case .blue: TE.blueWash
        case .green: TE.greenWash
        case .amber: TE.amberWash
        }
    }
}

enum DeckLayoutMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case grid
    case carousel

    var id: String { rawValue }

    var label: String {
        switch self {
        case .grid: "网格"
        case .carousel: "大卡"
        }
    }

    var systemImage: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .carousel: "rectangle.stack"
        }
    }
}

struct SpaceProfile: Identifiable, Codable, Hashable, Sendable {
    static let allSpaceID = "__all__"
    static let personalID = "personal"
    static let workID = "work"

    static let defaultPersonal = SpaceProfile(
        id: personalID,
        name: "PERSONAL",
        accentToken: .orange,
        hqDirectory: "~/workspace"
    )

    static let defaultWork = SpaceProfile(
        id: workID,
        name: "WORK",
        accentToken: .blue,
        hqDirectory: nil
    )

    var id: String
    var name: String
    var accentToken: SpaceAccentToken
    /// Optional rule: preferred machine for this Space's HQ agent.
    var hqMachineID: UUID?
    /// Optional rule: root directory identifying this Space's HQ agent (e.g. "~/workspace").
    var hqDirectory: String?
    /// Explicit user-pinned HQ pane for this Space.
    var pinnedHQPaneKey: SessionCacheKey?

    init(
        id: String = UUID().uuidString,
        name: String,
        accentToken: SpaceAccentToken = .orange,
        hqMachineID: UUID? = nil,
        hqDirectory: String? = nil,
        pinnedHQPaneKey: SessionCacheKey? = nil
    ) {
        self.id = id
        self.name = name
        self.accentToken = accentToken
        self.hqMachineID = hqMachineID
        self.hqDirectory = hqDirectory
        self.pinnedHQPaneKey = pinnedHQPaneKey
    }

    var displayName: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "SPACE" : trimmed
    }

    var isBuiltInDefault: Bool {
        id == Self.personalID
    }
}

private struct PersistedSpaceState: Codable {
    var spaces: [SpaceProfile]
    var customAliases: [String: String]
}

@MainActor
@Observable
final class SpaceStore {
    private static let fileName = "spaces.json"
    private static let selectedSpaceKey = "collie.selectedSpaceID"
    private static let deckLayoutKey = "collie.deckLayoutMode"

    private(set) var spaces: [SpaceProfile] = [.defaultPersonal, .defaultWork]
    private(set) var customAliases: [String: String] = [:]
    private(set) var lastWorkerBySpace: [String: SessionCacheKey] = [:]

    var selectedSpaceID: String {
        didSet {
            defaults.set(selectedSpaceID, forKey: Self.selectedSpaceKey)
        }
    }

    var deckLayoutMode: DeckLayoutMode {
        didSet {
            defaults.set(deckLayoutMode.rawValue, forKey: Self.deckLayoutKey)
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let customStorageURL: URL?

    init(defaults: UserDefaults = .standard, storageURL: URL? = nil) {
        self.defaults = defaults
        self.customStorageURL = storageURL
        let savedSpace = defaults.string(forKey: Self.selectedSpaceKey)
        let savedLayout = defaults.string(forKey: Self.deckLayoutKey).flatMap(DeckLayoutMode.init(rawValue:))
        self.selectedSpaceID = savedSpace ?? SpaceProfile.personalID
        self.deckLayoutMode = savedLayout ?? .grid
        load()
        ensureSelectedSpaceValid()
    }

    // MARK: - Space Management

    func space(withID id: String) -> SpaceProfile? {
        spaces.first { $0.id == id }
    }

    func space(for machine: MachineProfile) -> SpaceProfile {
        spaces.first { $0.id == machine.spaceID } ?? spaces.first ?? .defaultPersonal
    }

    func upsertSpace(_ space: SpaceProfile) {
        if let idx = spaces.firstIndex(where: { $0.id == space.id }) {
            spaces[idx] = space
        } else {
            spaces.append(space)
        }
        save()
    }

    func deleteSpace(id: String, machineStore: MachineStore) {
        guard spaces.count > 1 else { return }
        let fallbackID = spaces.first(where: { $0.id != id })?.id ?? SpaceProfile.personalID
        for var machine in machineStore.machines where machine.spaceID == id {
            machine.spaceID = fallbackID
            machineStore.upsert(machine)
        }
        spaces.removeAll { $0.id == id }
        if selectedSpaceID == id {
            selectedSpaceID = fallbackID
        }
        save()
    }

    func recordVisitedSession(_ target: TerminalSessionTarget, isHQ: Bool) {
        let spaceID = space(for: target.machine).id
        if !isHQ {
            lastWorkerBySpace[spaceID] = target.cacheKey
        }
    }

    // MARK: - HQ Matching & Pinning

    func resolvedHQ(
        for spaceID: String,
        in agents: [AggregatedAgentItem],
        remoteHomeLookup: (UUID) -> String?
    ) -> AggregatedAgentItem? {
        guard let space = space(withID: spaceID) else { return nil }
        let scoped = agents.filter { self.space(for: $0.machine).id == spaceID }
        guard !scoped.isEmpty else { return nil }

        // 1. Explicit manual pin wins whenever that pane is still live.
        if let pinned = space.pinnedHQPaneKey,
           let match = scoped.first(where: { $0.cacheKey == pinned }) {
            return match
        }

        // 2. Directory / machine rule match.
        let ruleDir = space.hqDirectory?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !ruleDir.isEmpty || space.hqMachineID != nil {
            if let match = scoped.first(where: { item in
                if let hqMachine = space.hqMachineID, item.machine.id != hqMachine {
                    return false
                }
                guard !ruleDir.isEmpty else { return true }
                return Self.directoryMatches(
                    cwd: item.effectiveCwd,
                    rule: ruleDir,
                    remoteHomeDir: remoteHomeLookup(item.machine.id)
                )
            }) {
                return match
            }
        }

        return nil
    }

    func isHQ(
        _ item: AggregatedAgentItem,
        in agents: [AggregatedAgentItem],
        remoteHomeLookup: (UUID) -> String?
    ) -> Bool {
        let sid = space(for: item.machine).id
        return resolvedHQ(for: sid, in: agents, remoteHomeLookup: remoteHomeLookup)?.cacheKey == item.cacheKey
    }

    func pinHQ(_ item: AggregatedAgentItem, remoteHomeDir: String?) {
        let sid = space(for: item.machine).id
        guard let idx = spaces.firstIndex(where: { $0.id == sid }) else { return }
        spaces[idx].pinnedHQPaneKey = item.cacheKey
        spaces[idx].hqMachineID = item.machine.id
        if let cwd = item.effectiveCwd, !cwd.isEmpty {
            spaces[idx].hqDirectory = AgentLaunchCommandBuilder.displayPath(cwd, remoteHome: remoteHomeDir)
        }
        save()
    }

    func clearHQPin(for spaceID: String) {
        guard let idx = spaces.firstIndex(where: { $0.id == spaceID }) else { return }
        spaces[idx].pinnedHQPaneKey = nil
        save()
    }

    nonisolated static func directoryMatches(cwd: String?, rule: String, remoteHomeDir: String?) -> Bool {
        guard let cwd, !cwd.isEmpty else { return false }
        let normalizedCwd = normalizePath(cwd)
        let trimmedRule = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRule.isEmpty else { return false }

        if trimmedRule.hasPrefix("~") {
            let suffix = String(trimmedRule.dropFirst())
            if let home = remoteHomeDir, !home.isEmpty {
                let expanded = normalizePath(normalizePath(home) + suffix)
                if normalizedCwd == expanded { return true }
            }
            // Fallback when remoteHomeDir hasn't arrived yet: match `/Users/<x><suffix>` or `/home/<x><suffix>`.
            let cleanSuffix = normalizePath(suffix)
            if cleanSuffix.isEmpty {
                let parts = normalizedCwd.split(separator: "/")
                return parts.count == 2 && (parts[0] == "Users" || parts[0] == "home")
            }
            let parts = normalizedCwd.split(separator: "/")
            if parts.count >= 2 && (parts[0] == "Users" || parts[0] == "home") {
                let afterHome = "/" + parts.dropFirst(2).joined(separator: "/")
                return normalizePath(afterHome) == cleanSuffix
            }
            return false
        }

        return normalizedCwd == normalizePath(trimmedRule)
    }

    private nonisolated static func normalizePath(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }

    // MARK: - Local Aliases & Title Resolution

    nonisolated static func aliasKey(machineID: UUID, paneID: String, sessionIdentity: String?) -> String {
        if let sessionIdentity, !sessionIdentity.isEmpty {
            return "\(machineID.uuidString):\(sessionIdentity)"
        }
        return "\(machineID.uuidString):\(paneID)"
    }

    func alias(for item: AggregatedAgentItem) -> String? {
        let primary = Self.aliasKey(
            machineID: item.machine.id,
            paneID: item.agent.paneId,
            sessionIdentity: item.agent.sessionIdentity
        )
        if let value = customAliases[primary], !value.isEmpty { return value }
        let fallback = Self.aliasKey(machineID: item.machine.id, paneID: item.agent.paneId, sessionIdentity: nil)
        if let value = customAliases[fallback], !value.isEmpty { return value }
        return nil
    }

    func alias(for target: TerminalSessionTarget) -> String? {
        guard let paneID = target.edgeSession?.id ?? target.herdrPaneId else { return nil }
        let primary = Self.aliasKey(
            machineID: target.machine.id,
            paneID: paneID,
            sessionIdentity: target.sessionIdentity
        )
        if let value = customAliases[primary], !value.isEmpty { return value }
        let fallback = Self.aliasKey(machineID: target.machine.id, paneID: paneID, sessionIdentity: nil)
        if let value = customAliases[fallback], !value.isEmpty { return value }
        return nil
    }

    func setAlias(_ text: String, machineID: UUID, paneID: String, sessionIdentity: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = Self.aliasKey(machineID: machineID, paneID: paneID, sessionIdentity: sessionIdentity)
        let fallback = Self.aliasKey(machineID: machineID, paneID: paneID, sessionIdentity: nil)
        if trimmed.isEmpty {
            customAliases.removeValue(forKey: primary)
            customAliases.removeValue(forKey: fallback)
        } else {
            customAliases[primary] = trimmed
            if primary != fallback {
                customAliases.removeValue(forKey: fallback)
            }
        }
        save()
    }

    /// Resolves the clearest human-readable task title for cards and session chrome:
    /// 1. Local custom alias
    /// 2. Meaningful terminal title (e.g. Claude OSC title)
    /// 3. Substantive user prompt extracted from the conversation
    /// 4. Explicit non-generic agent name (skipping bare auto-generated `<cli>-<project>` when a topic exists)
    /// 5. Project folder / workspace fallback
    func resolvedTitle(for item: AggregatedAgentItem, summary: SessionPreviewSummary?) -> String {
        if let custom = alias(for: item) { return custom }
        if let terminalTitle = item.agent.cleanedTerminalTitle { return terminalTitle }
        if let topic = summary?.topicPrompt, !topic.isEmpty { return topic }
        if let explicit = item.agent.meaningfulCustomName { return explicit }
        return item.primaryTitle
    }

    func resolvedTitle(for target: TerminalSessionTarget, summary: SessionPreviewSummary?) -> String {
        if let custom = alias(for: target) { return custom }
        if case .herdrAgent(_, let agent, _) = target, let terminalTitle = agent.cleanedTerminalTitle {
            return terminalTitle
        }
        if let topic = summary?.topicPrompt, !topic.isEmpty { return topic }
        return target.title
    }

    #if DEBUG
    func replaceForDemo(spaces demoSpaces: [SpaceProfile], selectedSpaceID: String = SpaceProfile.personalID) {
        self.spaces = demoSpaces
        self.selectedSpaceID = selectedSpaceID
    }
    #endif

    // MARK: - Persistence

    private var storageURL: URL {
        if let customStorageURL { return customStorageURL }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Collie", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(Self.fileName)
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode(PersistedSpaceState.self, from: data) else {
            return
        }
        if !decoded.spaces.isEmpty {
            spaces = decoded.spaces
        }
        customAliases = decoded.customAliases
    }

    private func ensureSelectedSpaceValid() {
        if selectedSpaceID == SpaceProfile.allSpaceID { return }
        if !spaces.contains(where: { $0.id == selectedSpaceID }) {
            selectedSpaceID = spaces.first?.id ?? SpaceProfile.personalID
        }
    }

    func cleanupDeletedMachine(_ machineID: UUID) {
        var changed = false
        for idx in spaces.indices {
            if spaces[idx].hqMachineID == machineID {
                spaces[idx].hqMachineID = nil
                changed = true
            }
            if spaces[idx].pinnedHQPaneKey?.machineID == machineID {
                spaces[idx].pinnedHQPaneKey = nil
                changed = true
            }
        }
        if changed {
            save()
        }
    }

    private func save() {
        let payload = PersistedSpaceState(spaces: spaces, customAliases: customAliases)
        let url = storageURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(payload) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}

/// Keeps the most recently active `TerminalSessionController` instances warm in RAM so
/// switching between HQ and parallel worker sessions is instant with zero navigation rebuild.
@MainActor
final class SessionControllerPool {
    private let limit = 6
    private var controllers: [SessionCacheKey: (identity: String?, controller: TerminalSessionController)] = [:]
    private var usage: [SessionCacheKey] = []

    func controller(
        for target: TerminalSessionTarget,
        connectionManager: SSHConnectionManager
    ) -> TerminalSessionController {
        let key = target.cacheKey
        if let existing = controllers[key],
           Self.matches(existing.identity, target.sessionIdentity) {
            existing.controller.updateTarget(target)
            touch(key)
            return existing.controller
        }
        let created = TerminalSessionController(target: target, connectionManager: connectionManager)
        controllers[key] = (target.sessionIdentity, created)
        touch(key)
        while usage.count > limit, let oldest = usage.last {
            if let evicted = controllers.removeValue(forKey: oldest) {
                evicted.controller.teardown()
            }
            usage.removeLast()
        }
        return created
    }

    func evict(machineID: UUID) {
        let keys = controllers.keys.filter { $0.machineID == machineID }
        for key in keys {
            if let removed = controllers.removeValue(forKey: key) {
                removed.controller.teardown()
            }
            usage.removeAll { $0 == key }
        }
    }

    private func touch(_ key: SessionCacheKey) {
        usage.removeAll { $0 == key }
        usage.insert(key, at: 0)
    }

    private static func matches(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return true }
        return lhs == rhs
    }
}
