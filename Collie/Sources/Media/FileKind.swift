import Foundation
import SwiftUI

/// Everything Collie can send, list or preview, keyed by file extension.
enum FileKind: String, Codable, CaseIterable, Sendable {
    case image, video, audio, pdf, document, sheet, text, archive, other

    private static let extensions: [FileKind: Set<String>] = [
        .image: ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "bmp", "tiff", "svg"],
        .video: ["mp4", "mov", "m4v", "webm", "mkv", "avi"],
        .audio: ["mp3", "m4a", "wav", "aac", "flac", "ogg", "aiff"],
        .pdf: ["pdf"],
        .document: ["doc", "docx", "ppt", "pptx", "rtf", "pages", "key", "epub"],
        .sheet: ["csv", "tsv", "xls", "xlsx", "numbers"],
        .text: [
            "md", "markdown", "txt", "log", "json", "jsonl", "yml", "yaml", "toml", "xml", "plist", "ini", "conf", "env",
            "html", "css", "scss", "js", "jsx", "ts", "tsx", "mjs", "vue", "swift", "py", "rs", "go", "rb", "java", "kt",
            "c", "h", "cpp", "hpp", "cs", "php", "sh", "zsh", "bash", "fish", "sql", "lua", "diff", "patch", "srt", "vtt",
        ],
        .archive: ["zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "dmg", "ipa", "apk"],
    ]

    init(filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        self = Self.extensions.first { $0.value.contains(ext) }?.key ?? .other
    }

    /// Alternation for path detection; longest first so "jsonl" is not cut to "json".
    static func extensionPattern(for kinds: [FileKind]) -> String {
        kinds.flatMap { extensions[$0] ?? [] }.sorted { ($0.count, $0) > ($1.count, $1) }.joined(separator: "|")
    }

    var badge: String {
        switch self {
        case .image: "IMG"
        case .video: "VID"
        case .audio: "AUD"
        case .pdf: "PDF"
        case .document: "DOC"
        case .sheet: "CSV"
        case .text: "TXT"
        case .archive: "ZIP"
        case .other: "BIN"
        }
    }

    var symbol: String {
        switch self {
        case .image: "photo"
        case .video: "film"
        case .audio: "waveform"
        case .pdf: "doc.richtext"
        case .document: "doc"
        case .sheet: "tablecells"
        case .text: "doc.plaintext"
        case .archive: "archivebox"
        case .other: "doc"
        }
    }

    var color: Color {
        switch self {
        case .image, .video, .audio: TE.blue
        case .pdf, .document: TE.red
        case .sheet: TE.green
        case .text: TE.amber
        case .archive, .other: TE.inkSecondary
        }
    }
}

enum AttachmentNaming {
    /// Paths are inserted into prompts separated by spaces, so names must survive unquoted.
    static func sanitized(_ filename: String) -> String {
        let ext = (filename as NSString).pathExtension
        let stem = (filename as NSString).deletingPathExtension
        func clean(_ text: String) -> String {
            String(text.map { ch in
                if ch.isLetter || ch.isNumber || ch == "-" || ch == "_" || ch == "." { return ch }
                return "_"
            })
        }
        var base = clean(stem)
        while base.contains("__") { base = base.replacingOccurrences(of: "__", with: "_") }
        base = base.trimmingCharacters(in: CharacterSet(charactersIn: "._-"))
        if base.isEmpty { base = "file" }
        base = String(base.prefix(60))
        let suffix = clean(ext)
        return suffix.isEmpty ? base : "\(base).\(suffix)"
    }

    /// Collision-free: two files picked with the same name must not overwrite each other on the host.
    static func remoteName(for filename: String, token: String = String(UUID().uuidString.prefix(6)).lowercased()) -> String {
        let name = sanitized(filename)
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        return ext.isEmpty ? "\(stem)-\(token)" : "\(stem)-\(token).\(ext)"
    }

    static func sizeText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
