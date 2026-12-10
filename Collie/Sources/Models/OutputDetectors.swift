import Foundation

enum ANSIScrubber {
    private static let ansiPattern = #"\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\)|[@-Z\\-_])"#
    private static let ansiRegex: NSRegularExpression? = try? NSRegularExpression(pattern: ansiPattern)

    static func strip(_ text: String) -> String {
        guard text.contains("\u{001B}"), let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }
}

struct DetectedLink: Identifiable, Hashable, Sendable {
    let id: String
    let rawURL: URL
    /// Rewritten URL using the machine's Tailscale MagicDNS domain (or original if already external/ts.net).
    let tailscaleURL: URL
    /// True when the original URL targets loopback or wildcard local address (localhost, 127.0.0.1, 0.0.0.0, ::1).
    let isLocalService: Bool
    /// Target remote port when `isLocalService` is true, used for SSH Local Port Forwarding.
    let localPort: Int?

    var displayHostPort: String {
        let host = rawURL.host() ?? rawURL.absoluteString
        if let port = rawURL.port {
            return "\(host):\(port)"
        }
        return host
    }
}

enum LinkDetector {
    private static let urlPattern = #"https?://[^\s\x00-\x1F<>"'`\)\]\}]+"#
    private static let urlRegex: NSRegularExpression? = try? NSRegularExpression(pattern: urlPattern)
    private static let trailingPunctuation = CharacterSet(charactersIn: ".,;:!?\"'’”)]}>")

    static func detect(in rawText: String, machine: MachineProfile, limit: Int = 20) -> [DetectedLink] {
        let clean = ANSIScrubber.strip(rawText)
        guard clean.contains("://"), let regex = urlRegex else { return [] }
        let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
        let matches = regex.matches(in: clean, options: [], range: range)

        var seen = Set<String>()
        var results: [DetectedLink] = []

        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: clean) else { continue }
            var candidate = String(clean[swiftRange])
            while let last = candidate.unicodeScalars.last, trailingPunctuation.contains(last) {
                candidate.removeLast()
            }
            guard let url = URL(string: candidate),
                  let host = url.host()?.lowercased(),
                  !host.isEmpty else { continue }

            guard seen.insert(url.absoluteString).inserted else { continue }

            let isLocal = isLocalHost(host)
            let port = url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80)
            let tsURL = rewriteToTailscale(url: url, isLocal: isLocal, machine: machine)

            results.append(
                DetectedLink(
                    id: url.absoluteString,
                    rawURL: url,
                    tailscaleURL: tsURL,
                    isLocalService: isLocal,
                    localPort: isLocal ? port : nil
                )
            )
            if results.count >= limit { break }
        }

        return results
    }

    static func isLocalHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()
        return normalized == "localhost"
            || normalized == "127.0.0.1"
            || normalized == "0.0.0.0"
            || normalized == "::1"
            || normalized.hasSuffix(".localhost")
    }

    static func rewriteToTailscale(url: URL, isLocal: Bool, machine: MachineProfile) -> URL {
        guard isLocal else { return url }
        let tsHost = machine.effectiveTailscaleHost
        guard !tsHost.isEmpty, var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        components.host = tsHost
        return components.url ?? url
    }
}

struct DetectedImagePath: Identifiable, Hashable, Sendable {
    let id: String
    /// Raw token matched in terminal output (e.g. `output/001.png` or `/tmp/foo.png`).
    let rawToken: String
    /// Resolved remote path ready for SFTP retrieval (note: `~` paths keep leading `~/` for expansion with remote home).
    let resolvedRemotePath: String

    var filename: String {
        URL(fileURLWithPath: resolvedRemotePath).lastPathComponent
    }
}

struct DetectedRemoteFile: Identifiable, Hashable, Sendable {
    /// Resolved remote path (`~` paths keep the leading `~/` until the remote home is known).
    let path: String
    let kind: FileKind

    var id: String { path }
    var filename: String { path.split(separator: "/").last.map(String.init) ?? path }
}

/// Finds previewable files in session output. Source files are named in almost every tool call, so text
/// files have their own cap and never push deliverables (images, PDFs, media) out of the list.
enum RemoteFileDetector {
    private static let deliverables: [FileKind] = [.image, .video, .audio, .pdf, .document, .sheet, .archive]
    private static let regex: NSRegularExpression? = {
        let extensions = FileKind.extensionPattern(for: FileKind.allCases.filter { $0 != .other })
        let pattern = #"(?<![A-Za-z0-9_:/.~-])(?:file:///|~/|/|\.\.?/|[A-Za-z0-9_.-]+/)[\p{L}0-9_./@\-+%]*?\.(?:"# + extensions + #")(?![A-Za-z0-9_]|\.[A-Za-z0-9])"#
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    static func detect(in rawText: String, cwd: String?, homeDir: String? = nil, limit: Int = 30, textLimit: Int = 20) -> [DetectedRemoteFile] {
        let clean = ANSIScrubber.strip(rawText)
        guard let regex else { return [] }
        let source = clean as NSString
        var seen = Set<String>()
        var results: [DetectedRemoteFile] = []
        var textCount = 0
        var deliverableCount = 0

        for match in regex.matches(in: clean, range: NSRange(location: 0, length: source.length)).reversed() {
            let start = match.range.location
            let token = source.substring(with: match.range)
            // Part of an HTTP(S) or non-file URL, which LinkDetector handles.
            if !token.lowercased().hasPrefix("file://") {
                let lookback = source.substring(with: NSRange(location: max(0, start - 8), length: min(8, start)))
                if lookback.contains("://") { continue }
            }
            guard let path = ImagePathDetector.resolvePath(token, cwd: cwd, homeDir: homeDir), seen.insert(path).inserted else { continue }
            let kind = FileKind(filename: path)
            if kind == .text {
                guard textCount < textLimit else { continue }
                textCount += 1
            } else {
                guard deliverableCount < limit else { continue }
                deliverableCount += 1
            }
            results.append(DetectedRemoteFile(path: path, kind: kind))
        }
        return results
    }
}

enum ImagePathDetector {
    /// Matches absolute paths (`/a/b.png`), `file:///` URLs, home-relative (`~/a/b.png`), and relative paths (`./a/b.png`, `dir/img.webp`), including Unicode filenames.
    private static let pathPattern = #"(?:(?<![A-Za-z0-9_:/.~-])(?:file:\/\/\/|~\/|\/|\.\.?\/|[A-Za-z0-9_.-]+\/)[\p{L}0-9_./@\-\+%]+?\.(?:png|jpe?g|webp|gif|heic))(?![A-Za-z0-9_]|\.[A-Za-z0-9])"#

    static func detect(
        in rawText: String,
        cwd: String?,
        homeDir: String? = nil,
        limit: Int = 20
    ) -> [DetectedImagePath] {
        let clean = ANSIScrubber.strip(rawText)
        guard let regex = try? NSRegularExpression(pattern: pathPattern, options: [.caseInsensitive]) else {
            return []
        }
        let range = NSRange(clean.startIndex..<clean.endIndex, in: clean)
        let matches = regex.matches(in: clean, options: [], range: range)

        var seen = Set<String>()
        var results: [DetectedImagePath] = []

        for match in matches.reversed() {
            guard let swiftRange = Range(match.range, in: clean) else { continue }
            let token = String(clean[swiftRange])

            // Ignore HTTP(S) URLs already handled by LinkDetector (e.g. https://example.com/a.png).
            if !token.lowercased().hasPrefix("file://"), swiftRange.lowerBound > clean.startIndex {
                let prefixStart = clean.index(swiftRange.lowerBound, offsetBy: -min(8, clean.distance(from: clean.startIndex, to: swiftRange.lowerBound)))
                let prefix = String(clean[prefixStart..<swiftRange.lowerBound])
                if prefix.contains("://") { continue }
            }

            guard let resolved = resolvePath(token, cwd: cwd, homeDir: homeDir) else { continue }
            guard seen.insert(resolved).inserted else { continue }

            results.append(
                DetectedImagePath(
                    id: resolved,
                    rawToken: token,
                    resolvedRemotePath: resolved
                )
            )
            if results.count >= limit { break }
        }

        return results
    }

    static func resolvePath(_ token: String, cwd: String?, homeDir: String?) -> String? {
        var candidate = token
        if candidate.lowercased().hasPrefix("file://") {
            let stripped = String(candidate.dropFirst("file://".count))
            candidate = stripped.removingPercentEncoding ?? stripped
        }
        if candidate.hasPrefix("/") {
            return normalizePosixPath(candidate)
        }
        if candidate.hasPrefix("~/") {
            if let homeDir, !homeDir.isEmpty {
                let sub = String(candidate.dropFirst(2))
                return normalizePosixPath(homeDir.hasSuffix("/") ? homeDir + sub : homeDir + "/" + sub)
            }
            return candidate
        }
        guard let cwd, !cwd.isEmpty else { return nil }
        let base = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return normalizePosixPath(base + candidate)
    }

    static func normalizePosixPath(_ path: String) -> String {
        let isAbsolute = path.hasPrefix("/")
        var stack: [String] = []
        for part in path.split(separator: "/") {
            switch part {
            case "", ".":
                continue
            case "..":
                if !stack.isEmpty { stack.removeLast() }
            default:
                stack.append(String(part))
            }
        }
        let joined = stack.joined(separator: "/")
        return isAbsolute ? "/" + joined : joined
    }
}
