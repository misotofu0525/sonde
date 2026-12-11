import Foundation
import SwiftUI
import UIKit

enum ReaderStepCategory {
    struct Visual {
        let badge: String
        let color: Color
        let wash: Color
    }

    static func classify(_ text: String) -> Visual {
        let lower = text.trimmingCharacters(in: .whitespaces).lowercased()
        if lower.hasPrefix("did not run") || lower.hasPrefix("shellerror") || lower.hasPrefix("interrupted")
            || lower.hasPrefix("blocked by") || lower.hasPrefix("exit code") {
            return Visual(badge: "ERR", color: TE.red, wash: TE.red.opacity(0.14))
        }
        if lower.contains("more action") {
            return Visual(badge: "MORE", color: TE.inkMuted, wash: TE.well)
        }
        if lower.hasSuffix(" failed") {
            return Visual(badge: "ERR", color: TE.red, wash: TE.red.opacity(0.14))
        }
        if lower.range(of: #"(?:·|\()\s*\d+\s+failed\)?$"#, options: .regularExpression) != nil {
            return Visual(badge: "WARN", color: TE.amber, wash: TE.amberWash)
        }
        if lower.range(of: #"^\d+/\d+\s+steps?\b"#, options: .regularExpression) != nil {
            return Visual(badge: "LIVE", color: TE.orange, wash: TE.orangeWash)
        }
        if lower.hasPrefix("called ") || lower.hasPrefix("calling ") || lower.hasPrefix("mcp")
            || lower.hasPrefix("skill(") || lower.hasPrefix("agent(") {
            return Visual(badge: "CALL", color: TE.blue, wash: TE.blueWash)
        }
        if lower.hasPrefix("web search") || lower.hasPrefix("websearch") || lower.hasPrefix("fetch")
            || lower.hasPrefix("webfetch") {
            return Visual(badge: "WEB", color: TE.blue, wash: TE.blueWash)
        }
        if lower.hasPrefix("committed") || lower.hasPrefix("pushed") {
            return Visual(badge: "GIT", color: TE.amber, wash: TE.amberWash)
        }
        if lower.hasPrefix("wrote") || lower.hasPrefix("writing") {
            return Visual(badge: "EDIT", color: TE.amber, wash: TE.amberWash)
        }
        if lower.hasPrefix("read") || lower.hasPrefix("explored") || lower.hasPrefix("search")
            || lower.hasPrefix("grep") || lower.hasPrefix("glob") || lower.hasPrefix("list")
            || lower.contains("查看") || lower.contains("读取") {
            return Visual(badge: "READ", color: TE.blue, wash: TE.blueWash)
        }
        if lower.hasPrefix("edit") || lower.hasPrefix("write") || lower.hasPrefix("update")
            || lower.hasPrefix("create") || lower.hasPrefix("patch") || lower.contains("修改") {
            return Visual(badge: "EDIT", color: TE.amber, wash: TE.amberWash)
        }
        if lower.hasPrefix("bash") || lower.hasPrefix("run") || lower.hasPrefix("ran")
            || lower.hasPrefix("exec") || lower.hasPrefix("test") || lower.hasPrefix("build")
            || lower.hasPrefix("xcodebuild") || lower.contains("运行") || lower.contains("测试") {
            return Visual(badge: "RUN", color: TE.green, wash: TE.greenWash)
        }
        if lower.hasPrefix("error") || lower.hasPrefix("fail") || lower.contains("失败") {
            return Visual(badge: "ERR", color: TE.red, wash: TE.red.opacity(0.14))
        }
        if lower.hasPrefix("thought") || lower.hasPrefix("thinking") || lower.hasPrefix("plan") {
            return Visual(badge: "THINK", color: TE.inkSecondary, wash: TE.well)
        }
        if lower.contains("more action") {
            return Visual(badge: "MORE", color: TE.inkMuted, wash: TE.well)
        }
        return Visual(badge: "STEP", color: TE.inkSecondary, wash: TE.well)
    }
}

private final class BoxedAttributedString: NSObject {
    let value: AttributedString
    init(_ value: AttributedString) { self.value = value }
}

private final class BoxedCodeHighlight: NSObject {
    let language: String
    let attributed: AttributedString
    init(language: String, attributed: AttributedString) {
        self.language = language
        self.attributed = attributed
    }
}

/// Base size of a run of Reader text. Inline tokens (code, paths, symbols, links, bold) derive their font from
/// it, so a token can never be larger than the sentence around it in any card or at any Dynamic Type size.
enum TETextRole: Hashable {
    case body
    case footnote
    case caption
    /// Monospaced detail text at a fixed point size (TE panels do not scale with Dynamic Type).
    case mono(CGFloat)

    var pointSize: CGFloat {
        switch self {
        case .body: UIFont.preferredFont(forTextStyle: .body).pointSize
        case .footnote: UIFont.preferredFont(forTextStyle: .footnote).pointSize
        case .caption: UIFont.preferredFont(forTextStyle: .caption1).pointSize
        case .mono(let size): size
        }
    }

    var font: Font {
        switch self {
        case .body: .body
        case .footnote: .footnote
        case .caption: .caption
        case .mono(let size): TE.mono(size)
        }
    }

    /// SF Mono looks larger than SF Pro at the same size; 0.82 matches their x-heights in running prose.
    func token(_ weight: Font.Weight) -> Font {
        switch self {
        case .mono(let size): TE.mono(size, weight: weight)
        default: .system(size: pointSize * 0.82, weight: weight, design: .monospaced)
        }
    }

    var emphasis: Font { font.weight(.semibold) }
}

/// The only way cards should render styled inline text: role sets the base font and every token font together.
struct TEInlineText: View {
    let text: String
    let role: TETextRole
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    init(_ text: String, role: TETextRole) {
        self.text = text
        self.role = role
    }

    var body: some View {
        let _ = dynamicTypeSize
        Text(ReaderInlineStyler.style(text, role: role))
            .font(role.font)
    }
}

/// Applies OP-1 semantic typography & color accents onto both Markdown and rendered TUI text:
/// - Escapes single `~` (e.g. `~/Documents/...`) so GFM never turns home paths into strikethrough!
/// - Inline code (`...`), POSIX paths, filenames, CamelCase symbols, and `--flags` -> OP-1 Cobalt Blue
/// - URLs & `/slash-commands` -> International Safety Orange
/// - Positive status tokens (`10/10`, `VALID`, `PASSED`) -> OP-1 Phosphor Mint
/// - Bullet lead-in titles before `：` -> Crisp semibold ink for rapid scanning
enum ReaderInlineStyler {
    private nonisolated(unsafe) static let cache: NSCache<NSString, BoxedAttributedString> = {
        let c = NSCache<NSString, BoxedAttributedString>()
        c.countLimit = 2000
        c.totalCostLimit = 2_000_000
        return c
    }()
    private static let urlRegex = try? NSRegularExpression(pattern: #"https?://[^\s<>\"'`\)\]\}]+"#)
    private static let slashCmdRegex = try? NSRegularExpression(
        pattern: #"(?:^|(?<=[\s（(]))\/[a-z][a-z0-9_-]{1,20}(?=$|[\s，。、）)!?.,;:])"#
    )
    /// Matches real paths (`~/a/b`, `/tmp/foo.jpg`, `./foo/bar.swift`, `yaml_bak/MC_nexiantys.yaml.bak-20261130`)
    /// while ignoring `//` separators and URL schemes.
    private static let pathRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_:/.-])(?:~\/[A-Za-z0-9_./@\-\+%]+|\.\.?\/[A-Za-z0-9_./@\-\+%]+|\/[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_./@\-\+%]+)+|[A-Za-z0-9_.-]+(?:\/[A-Za-z0-9_.-]+)+\.[A-Za-z0-9_-]+(?:\.[A-Za-z0-9_-]+)*)"#
    )
    /// Matches standalone source/config filenames (`TEDesign.swift`, `machines.json`, `SKILL.md`)
    /// without chopping middle fragments out of longer paths or `.bak` suffixed names.
    private static let filenameRegex = try? NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_./-])[A-Za-z0-9_-]+\.(?:swift|ts|tsx|js|jsx|py|rs|go|sh|json|md|yml|yaml|toml|plist|png|jpe?g|webp|ipa|mp3|mp4|wav|pdf|csv|tsv)(?![A-Za-z0-9_.-])"#
    )
    static let fileLinkScheme = "sonde-file"

    static func fileLinkURL(for path: String) -> URL? {
        var comps = URLComponents()
        comps.scheme = fileLinkScheme
        comps.host = "open"
        comps.queryItems = [URLQueryItem(name: "path", value: path)]
        return comps.url
    }

    static func extractFilePath(from url: URL) -> String? {
        guard url.scheme?.lowercased() == fileLinkScheme,
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let path = comps.queryItems?.first(where: { $0.name == "path" })?.value,
              !path.isEmpty else {
            return nil
        }
        return path
    }
    /// Matches CamelCase / PascalCase engineering identifiers (`TEModuleCard`, `UIScrollView`, `isLoadingReader`).
    private static let symbolRegex = try? NSRegularExpression(
        pattern: #"\b(?:[A-Z]{2,}[a-z][A-Za-z0-9_]*|[A-Z][a-z]+[A-Z][A-Za-z0-9_]*|[a-z]+[A-Z][A-Za-z0-9_]*)\b"#
    )
    /// Everyday OS/product brand names that happen to be camelCased and should stay prose ink.
    private static let nonSymbolBrands: Set<String> = [
        "iPhone", "iPad", "iOS", "iPadOS", "macOS", "watchOS", "tvOS", "visionOS",
        "iCloud", "AirDrop", "TestFlight", "AppStore", "WeChat", "YouTube",
        "GitHub", "GitLab", "ChatGPT", "OpenAI", "TikTok", "WhatsApp", "LinkedIn",
    ]
    private static let flagRegex = try? NSRegularExpression(
        pattern: #"(?:^|(?<=\s))--[a-zA-Z][a-zA-Z0-9_-]+"#
    )
    private static let successRegex = try? NSRegularExpression(
        pattern: #"(?:\b(?:VALID|PASSED|SUCCEEDED)\b|(?<![/\d])\d+\/\d+(?![/\d]))"#
    )
    private static let singleTildeRegex = try? NSRegularExpression(pattern: #"(?<!~)~(?!~)"#)

    /// `role` has no default on purpose: every caller must say what size the surrounding text is.
    /// Pass `isStreaming` for text that is still growing: its intermediate versions are never shown again and
    /// would push finished paragraphs out of the cache.
    static func style(_ text: String, role: TETextRole, emphasizeLeadIn: Bool = false, isStreaming: Bool = false) -> AttributedString {
        let cacheKey = "\(emphasizeLeadIn ? "1" : "0"):\(role):\(role.pointSize):\(text)" as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return cached.value
        }

        // Escape single `~` (such as `~/Documents/...`) so Swift's GFM parser never treats two home paths as strikethrough.
        let safeMarkdown = escapeSingleTildes(text)

        var result: AttributedString
        if let parsed = try? AttributedString(
            markdown: safeMarkdown,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            result = parsed
        } else {
            result = AttributedString(text)
        }

        // 1. Style Markdown inline code, links, and bold runs
        for run in result.runs {
            let range = run.range
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    let token = String(result[range].characters).trimmingCharacters(in: .whitespaces)
                    let isSlashCmd = token.hasPrefix("/") && !token.contains(" ") && !token.dropFirst().contains("/")
                    result[range].font = role.token(isSlashCmd ? .semibold : .medium)
                    result[range].foregroundColor = isSlashCmd ? TE.orange : TE.blue
                    result[range].backgroundColor = isSlashCmd ? TE.orangeWash : TE.blueWash
                } else if intent.contains(.stronglyEmphasized) {
                    result[range].font = role.emphasis
                    result[range].foregroundColor = TE.ink
                }
            }
            if run.link != nil {
                result[range].foregroundColor = TE.orange
                result[range].font = role.token(.medium)
            }
        }

        let plain = String(result.characters)

        // 2. For bullet items from rendered TUI text (where Markdown `**` was already stripped),
        //    bold the concise Chinese/English lead-in title before `：` / `（` / `(` for instant scanability.
        if emphasizeLeadIn, let leadRange = findLeadInTitleRange(in: plain),
           let attrLead = Range(leadRange, in: result),
           result[attrLead].font == nil {
            result[attrLead].font = role.emphasis
            result[attrLead].foregroundColor = TE.ink
        }

        // 3. Highlight un-fenced technical tokens (URLs, slash commands, paths, filenames, flags, code symbols)
        let fullNSRange = NSRange(plain.startIndex..<plain.endIndex, in: plain)

        applyTokenStyle(
            regex: urlRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.orange,
            font: role.token(.medium),
            background: nil,
            linkBuilder: { URL(string: $0) }
        )
        applyTokenStyle(
            regex: slashCmdRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.orange,
            font: role.token(.semibold),
            background: TE.orangeWash
        )
        applyTokenStyle(
            regex: pathRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.blue,
            font: role.token(.regular),
            background: nil,
            linkBuilder: { token in
                // Only attach tap-to-preview link when the path has a file extension (avoids making bare dirs tappable).
                let last = token.split(separator: "/").last.map(String.init) ?? ""
                guard last.contains("."), !last.hasPrefix("."), !last.hasSuffix(".") else { return nil }
                return fileLinkURL(for: token)
            }
        )
        applyTokenStyle(
            regex: filenameRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.blue,
            font: role.token(.medium),
            background: TE.blueWash
        )
        applyTokenStyle(
            regex: flagRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.blue,
            font: role.token(.medium),
            background: nil
        )
        applyTokenStyle(
            regex: symbolRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.blue,
            font: role.token(.medium),
            background: nil,
            shouldSkip: { nonSymbolBrands.contains($0) }
        )
        applyTokenStyle(
            regex: successRegex,
            in: plain,
            fullRange: fullNSRange,
            to: &result,
            color: TE.green,
            font: role.token(.semibold),
            background: TE.greenWash
        )

        if !isStreaming {
            cache.setObject(BoxedAttributedString(result), forKey: cacheKey, cost: text.utf16.count)
        }
        return result
    }

    static func escapeSingleTildes(_ text: String) -> String {
        guard let regex = singleTildeRegex, text.contains("~") else { return text }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: #"\\~"#)
    }

    private static func findLeadInTitleRange(in plain: String) -> Range<String.Index>? {
        guard let colonIdx = plain.firstIndex(of: "：") else { return nil }
        let prefix = plain[..<colonIdx]
        // Stop before parenthetical file reference if present (`标题（path/to/file.swift）：...`)
        let titleEnd = prefix.firstIndex(where: { $0 == "（" || $0 == "(" }) ?? colonIdx
        let candidate = plain[..<titleEnd].trimmingCharacters(in: .whitespaces)
        guard candidate.count >= 2, candidate.count <= 26 else { return nil }
        return plain.startIndex..<titleEnd
    }

    private static func applyTokenStyle(
        regex: NSRegularExpression?,
        in plain: String,
        fullRange: NSRange,
        to attributed: inout AttributedString,
        color: Color,
        font: Font,
        background: Color?,
        linkBuilder: ((String) -> URL?)? = nil,
        shouldSkip: ((String) -> Bool)? = nil
    ) {
        guard let regex else { return }
        for match in regex.matches(in: plain, options: [], range: fullRange) {
            guard let stringRange = Range(match.range, in: plain),
                  let attrRange = Range(stringRange, in: attributed) else { continue }
            let token = String(plain[stringRange])
            if let shouldSkip, shouldSkip(token) { continue }
            // Skip tokens already colored by Markdown inline code, links, or earlier higher-priority rules
            if attributed[attrRange].foregroundColor != nil { continue }
            if let linkBuilder, let url = linkBuilder(token) {
                attributed[attrRange].link = url
            }
            attributed[attrRange].foregroundColor = color
            attributed[attrRange].font = font
            if let background {
                attributed[attrRange].backgroundColor = background
            }
        }
    }
}

/// Lightweight OP-1 OLED syntax highlighter for Swift, Shell, JS/TS, Python, JSON, and unified diffs.
enum ReaderCodeHighlighter {
    private nonisolated(unsafe) static let cache: NSCache<NSString, BoxedCodeHighlight> = {
        let c = NSCache<NSString, BoxedCodeHighlight>()
        c.countLimit = 120
        return c
    }()
    private static let oledInk = Color(red: 0.925, green: 0.925, blue: 0.902) // #ECECE6
    private static let oledOrange = Color(red: 1.0, green: 0.420, blue: 0.169) // #FF6B2B
    private static let oledBlue = Color(red: 0.369, green: 0.698, blue: 1.0) // #5EB2FF
    private static let oledGreen = Color(red: 0.306, green: 0.878, blue: 0.573) // #4EE092
    private static let oledAmber = Color(red: 0.961, green: 0.761, blue: 0.259) // #F5C242
    private static let oledMuted = Color(red: 0.510, green: 0.510, blue: 0.475) // #828279
    private static let oledRed = Color(red: 1.0, green: 0.420, blue: 0.420) // #FF6B6B

    private static let keywordRegex = try? NSRegularExpression(
        pattern: #"\b(?:func|struct|class|enum|protocol|extension|actor|let|var|if|else|guard|switch|case|default|for|while|in|return|import|async|await|try|catch|throw|throws|private|public|internal|static|final|override|some|any|where|def|from|const|function|export|sudo|echo|cd|git|xcodebuild|tuist|true|false|nil|null|None|True|False)\b"#
    )
    private static let typeRegex = try? NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]{1,}\b"#)
    private static let numberRegex = try? NSRegularExpression(pattern: #"\b\d+(?:\.\d+)?\b"#)
    private static let stringRegex = try? NSRegularExpression(pattern: #""(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'"#)
    private static let commentRegex = try? NSRegularExpression(pattern: #"//.*$|(?<=^|\s)#.*$"#, options: [.anchorsMatchLines])

    static func highlight(_ code: String) -> (language: String, attributed: AttributedString) {
        let cacheKey = code as NSString
        if let cached = cache.object(forKey: cacheKey) {
            return (cached.language, cached.attributed)
        }

        let language = detectLanguage(code)
        var attributed = AttributedString(code)
        attributed.font = .system(size: 12.5, design: .monospaced)
        attributed.foregroundColor = oledInk

        if language == "DIFF" {
            highlightDiff(code, into: &attributed)
            cache.setObject(BoxedCodeHighlight(language: language, attributed: attributed), forKey: cacheKey)
            return (language, attributed)
        }

        let fullRange = NSRange(code.startIndex..<code.endIndex, in: code)

        // Apply in priority order (later passes override earlier ones so comments & strings stay clean)
        paint(numberRegex, in: code, fullRange: fullRange, into: &attributed, color: oledAmber)
        paint(typeRegex, in: code, fullRange: fullRange, into: &attributed, color: oledBlue)
        paint(keywordRegex, in: code, fullRange: fullRange, into: &attributed, color: oledOrange)
        paint(stringRegex, in: code, fullRange: fullRange, into: &attributed, color: oledGreen)
        paint(commentRegex, in: code, fullRange: fullRange, into: &attributed, color: oledMuted)

        cache.setObject(BoxedCodeHighlight(language: language, attributed: attributed), forKey: cacheKey)
        return (language, attributed)
    }

    static func detectLanguage(_ code: String) -> String {
        let lines = code.components(separatedBy: "\n")
        let diffHits = lines.filter {
            $0.hasPrefix("@@ ") || $0.hasPrefix("+++ ") || $0.hasPrefix("--- ") || $0.hasPrefix("diff --git")
        }.count
        let plusMinusHits = lines.filter {
            ($0.hasPrefix("+") && !$0.hasPrefix("+++")) || ($0.hasPrefix("-") && !$0.hasPrefix("---"))
        }.count
        if diffHits >= 1 || (plusMinusHits >= 2 && lines.count <= 80) {
            return "DIFF"
        }

        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}")) || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            return "JSON"
        }
        if code.contains("struct ") || code.contains("func ") || code.contains("some View") || code.contains("@State") {
            return "SWIFT"
        }
        if code.contains("def ") || code.contains("import ") && code.contains(":") && !code.contains("{") {
            return "PYTHON"
        }
        if code.contains("const ") || code.contains("function ") || code.contains("=>") {
            return "TS/JS"
        }
        if lines.first?.hasPrefix("$ ") == true || code.contains("xcodebuild") || code.contains("git ") || code.contains("ssh ") {
            return "SHELL"
        }
        return "CODE"
    }

    private static func highlightDiff(_ code: String, into attributed: inout AttributedString) {
        var cursor = code.startIndex
        while cursor < code.endIndex {
            let lineEnd = code[cursor...].firstIndex(of: "\n") ?? code.endIndex
            let lineRange = cursor..<lineEnd
            let line = code[lineRange]
            if let attrRange = Range(lineRange, in: attributed) {
                if line.hasPrefix("@@") {
                    attributed[attrRange].foregroundColor = oledBlue
                } else if line.hasPrefix("+") && !line.hasPrefix("+++") {
                    attributed[attrRange].foregroundColor = oledGreen
                    attributed[attrRange].backgroundColor = oledGreen.opacity(0.14)
                } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                    attributed[attrRange].foregroundColor = oledRed
                    attributed[attrRange].backgroundColor = oledRed.opacity(0.14)
                } else if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") {
                    attributed[attrRange].foregroundColor = oledAmber
                }
            }
            cursor = lineEnd < code.endIndex ? code.index(after: lineEnd) : code.endIndex
        }
    }

    private static func paint(
        _ regex: NSRegularExpression?,
        in source: String,
        fullRange: NSRange,
        into attributed: inout AttributedString,
        color: Color
    ) {
        guard let regex else { return }
        for match in regex.matches(in: source, options: [], range: fullRange) {
            guard let range = Range(match.range, in: source),
                  let attrRange = Range(range, in: attributed) else { continue }
            attributed[attrRange].foregroundColor = color
        }
    }
}

/// Renders a `ReaderFileChange` as one monospaced attributed block (line-number gutter + marker + code).
enum ReaderDiffStyler {
    private nonisolated(unsafe) static let cache: NSCache<NSString, BoxedAttributedString> = {
        let c = NSCache<NSString, BoxedAttributedString>()
        c.countLimit = 80
        return c
    }()
    private static let ink = Color(red: 0.925, green: 0.925, blue: 0.902)
    private static let muted = Color(red: 0.510, green: 0.510, blue: 0.475)
    private static let green = Color(red: 0.306, green: 0.878, blue: 0.573)
    private static let red = Color(red: 1.0, green: 0.420, blue: 0.420)

    /// Indentation and gutter width come from the whole change so every slice of it lines up.
    static func style(_ lines: [ReaderDiffLine], within all: [ReaderDiffLine], cacheKey: String) -> AttributedString {
        let key = cacheKey as NSString
        if let cached = cache.object(forKey: key) { return cached.value }

        // Shared indentation is dead space on a phone.
        let shared = all
            .filter { $0.kind != .gap && !$0.text.allSatisfy(\.isWhitespace) }
            .map { $0.text.prefix { $0 == " " }.count }
            .min() ?? 0
        let digits = all.compactMap(\.number).max().map { String($0).count } ?? 1

        var out = AttributedString()
        for (index, line) in lines.enumerated() {
            let newline = index == lines.count - 1 ? "" : "\n"
            if line.kind == .gap {
                var row = AttributedString(String(repeating: " ", count: digits) + " ⋯" + newline)
                row.foregroundColor = muted
                out += row
                continue
            }
            let number = line.number.map(String.init) ?? ""
            var gutter = AttributedString(String(repeating: " ", count: max(0, digits - number.count)) + number + " ")
            gutter.foregroundColor = muted
            let marker = line.kind == .added ? "+" : (line.kind == .removed ? "-" : " ")
            let code = line.text.dropFirst(min(shared, line.text.prefix { $0 == " " }.count))
            var body = AttributedString(marker + " " + code)
            switch line.kind {
            case .added:
                body.foregroundColor = green
                body.backgroundColor = green.opacity(0.14)
            case .removed:
                body.foregroundColor = red
                body.backgroundColor = red.opacity(0.14)
            case .context, .gap:
                body.foregroundColor = ink.opacity(0.72)
            }
            out += gutter + body + AttributedString(newline)
        }
        out.font = .system(size: 11.5, design: .monospaced)
        cache.setObject(BoxedAttributedString(out), forKey: key)
        return out
    }
}
