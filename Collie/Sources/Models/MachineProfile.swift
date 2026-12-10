import Foundation

enum MachineOSHint: String, Codable, CaseIterable, Sendable, Identifiable {
    case macOS
    case linux
    case windowsWSL

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .macOS: "macOS"
        case .linux: "Linux"
        case .windowsWSL: "Windows / WSL"
        }
    }

    var systemImage: String {
        switch self {
        case .macOS: "desktopcomputer"
        case .linux: "server.rack"
        case .windowsWSL: "pc"
        }
    }
}

enum MachineAuthMethod: Codable, Hashable, Sendable {
    case generatedKey(keyID: UUID)
    case password

    var label: String {
        switch self {
        case .generatedKey: "Ed25519 密钥"
        case .password: "密码"
        }
    }
}

struct MachineProfile: Identifiable, Codable, Hashable, Sendable {
    static let defaultEdgePort = 7420

    var id: UUID
    var name: String
    /// Tailscale IP (e.g. 100.64.0.10) or MagicDNS hostname.
    var host: String
    /// Optional LAN / WireGuard IP (e.g. 192.168.1.10) raced against `host` via Happy Eyeballs.
    var lanHost: String
    /// Optional MagicDNS FQDN for rewriting localhost links (e.g. dev-mac.tail00000.ts.net).
    var tailscaleDomain: String
    var port: Int
    /// Sonde Edge Agent (`sonded`) HTTPS/WSS port; 0 disables Edge transport (SSH only).
    var edgePort: Int
    var username: String
    var authMethod: MachineAuthMethod
    /// Optional explicit herdr binary path on the remote host; empty = auto-detect.
    var herdrPath: String
    var osHint: MachineOSHint
    /// Remote directory for SFTP uploaded images.
    var remoteUploadDir: String
    /// Space (scope) this machine belongs to (defaults to `"personal"` for legacy profiles).
    var spaceID: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case host
        case lanHost
        case tailscaleDomain
        case port
        case edgePort
        case username
        case authMethod
        case herdrPath
        case osHint
        case remoteUploadDir
        case spaceID
    }

    init(
        id: UUID = UUID(),
        name: String,
        host: String,
        lanHost: String = "",
        tailscaleDomain: String = "",
        port: Int = 22,
        edgePort: Int = MachineProfile.defaultEdgePort,
        username: String,
        authMethod: MachineAuthMethod,
        herdrPath: String = "",
        osHint: MachineOSHint = .macOS,
        remoteUploadDir: String = "/tmp/collie-uploads",
        spaceID: String = SpaceProfile.personalID
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.lanHost = lanHost
        self.tailscaleDomain = tailscaleDomain
        self.port = port
        self.edgePort = edgePort
        self.username = username
        self.authMethod = authMethod
        self.herdrPath = herdrPath
        self.osHint = osHint
        self.remoteUploadDir = remoteUploadDir
        self.spaceID = spaceID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        host = try c.decode(String.self, forKey: .host)
        lanHost = try c.decodeIfPresent(String.self, forKey: .lanHost) ?? ""
        tailscaleDomain = try c.decodeIfPresent(String.self, forKey: .tailscaleDomain) ?? ""
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? 22
        edgePort = try c.decodeIfPresent(Int.self, forKey: .edgePort) ?? Self.defaultEdgePort
        username = try c.decode(String.self, forKey: .username)
        authMethod = try c.decode(MachineAuthMethod.self, forKey: .authMethod)
        herdrPath = try c.decodeIfPresent(String.self, forKey: .herdrPath) ?? ""
        osHint = try c.decodeIfPresent(MachineOSHint.self, forKey: .osHint) ?? .macOS
        remoteUploadDir = try c.decodeIfPresent(String.self, forKey: .remoteUploadDir) ?? "/tmp/collie-uploads"
        let decodedSpace = try c.decodeIfPresent(String.self, forKey: .spaceID)?.trimmingCharacters(in: .whitespacesAndNewlines)
        spaceID = (decodedSpace?.isEmpty == false) ? decodedSpace! : SpaceProfile.personalID
    }

    /// Deduplicated candidate hosts for Happy Eyeballs racing (LAN / WireGuard IP first, then primary host).
    var candidateHosts: [String] {
        var result: [String] = []
        let lan = lanHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if !lan.isEmpty { result.append(lan) }
        if !primary.isEmpty && !result.contains(primary) { result.append(primary) }
        return result
    }

    var isEdgeEnabled: Bool {
        edgePort > 0 && edgePort <= 65535
    }

    /// Preferred host for building external Tailscale preview links.
    var effectiveTailscaleHost: String {
        let trimmed = tailscaleDomain.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if !trimmed.isEmpty {
            return trimmed
        }
        return host.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shell snippet that resolves the herdr executable on macOS/Linux/WSL.
    /// POSIX shell assignment that resolves the `herdr` executable path into `$HERDR`.
    var herdrResolveAssignment: String {
        let custom = herdrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return "HERDR=\(ShellEscaping.quote(custom))"
        }
        return #"HERDR=$(command -v herdr || ([ -x /opt/homebrew/bin/herdr ] && echo /opt/homebrew/bin/herdr) || ([ -x "$HOME/.local/bin/herdr" ] && echo "$HOME/.local/bin/herdr") || ([ -x /usr/local/bin/herdr ] && echo /usr/local/bin/herdr))"#
    }

    var herdrCommandPrefix: String {
        let custom = herdrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty {
            return ShellEscaping.quote(custom)
        }
        return #"\#(herdrResolveAssignment); [ -n "$HERDR" ] && "$HERDR""#
    }
}

enum ShellEscaping {
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }
}
