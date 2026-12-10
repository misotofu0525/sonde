import QuickLook
import SwiftUI
import UIKit

/// Renders any local file: native TE viewers for images, text and tables, Quick Look for everything else
/// (PDF, video, audio, Office, animated images).
struct TEFilePreviewBody: View {
    let url: URL

    private var ext: String { url.pathExtension.lowercased() }

    var body: some View {
        switch FileKind(filename: url.lastPathComponent) {
        case .image where ext != "gif" && ext != "svg":
            TEAsyncImagePreview(url: url)
        case .text:
            TETextFilePreview(url: url)
        case .sheet where ext == "csv" || ext == "tsv":
            TETextFilePreview(url: url)
        default:
            TEQuickLookView(url: url)
        }
    }
}

private struct TEAsyncImagePreview: View {
    let url: URL

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                ZoomableImageView(image: image)
            } else if failed {
                TEQuickLookView(url: url)
            } else {
                ProgressView()
                    .tint(TE.orange)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(TE.chassis)
            }
        }
        .task(id: url) {
            let fileURL = url
            let decoded: UIImage? = await Task.detached(priority: .userInitiated) {
                guard let raw = UIImage(contentsOfFile: fileURL.path) else { return nil }
                return raw.preparingForDisplay() ?? raw
            }.value
            if let decoded {
                image = decoded
            } else {
                failed = true
            }
        }
    }
}

struct TEQuickLookView: UIViewControllerRepresentable {
    let url: URL

    func makeCoordinator() -> Coordinator { Coordinator(url: url) }

    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: QLPreviewController, context: Context) {
        guard context.coordinator.url != url else { return }
        context.coordinator.url = url
        controller.reloadData()
    }

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        var url: URL
        init(url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> any QLPreviewItem {
            url as NSURL
        }
    }
}

/// Text split into pieces small enough for one `Text` each, so long logs scroll smoothly.
struct TextFileContent: Sendable {
    static let byteLimit = 400 * 1024
    private static let linesPerChunk = 120

    let text: String
    let chunks: [String]
    let isTruncated: Bool

    init?(url: URL) {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: Self.byteLimit + 1) else {
            text = ""
            chunks = []
            isTruncated = false
            return
        }
        isTruncated = data.count > Self.byteLimit
        let head = data.prefix(Self.byteLimit)
        // Binary in disguise: refuse instead of showing mojibake.
        guard !head.prefix(4096).contains(0) else { return nil }
        text = String(decoding: head, as: UTF8.self)
        let lines = text.components(separatedBy: "\n")
        chunks = stride(from: 0, to: lines.count, by: Self.linesPerChunk).map {
            lines[$0..<min($0 + Self.linesPerChunk, lines.count)].joined(separator: "\n")
        }
    }
}

enum DelimitedText {
    static let rowLimit = 200

    /// Quoted fields, embedded delimiters and doubled quotes; nil when the text is not a table.
    static func parse(_ text: String, delimiter: Character) -> (headers: [String], rows: [[String]], isTruncated: Bool)? {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = text.makeIterator()
        var pending: Character? = nil
        while let ch = pending ?? iterator.next() {
            pending = nil
            if inQuotes {
                if ch == "\"" {
                    let next = iterator.next()
                    if next == "\"" { field.append("\"") } else { inQuotes = false; pending = next }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"", field.isEmpty {
                inQuotes = true
            } else if ch == delimiter {
                row.append(field)
                field = ""
            } else if ch.isNewline {
                row.append(field)
                field = ""
                rows.append(row)
                row = []
                if rows.count > rowLimit + 1 { break }
            } else {
                field.append(ch)
            }
        }
        if !field.isEmpty || !row.isEmpty { rows.append(row + [field]) }
        rows.removeAll { $0.allSatisfy(\.isEmpty) }
        guard let headers = rows.first, headers.count >= 2, rows.count >= 2 else { return nil }
        let body = rows.dropFirst()
        return (headers, body.prefix(rowLimit).map { cells in
            (0..<headers.count).map { $0 < cells.count ? cells[$0] : "" }
        }, body.count > rowLimit)
    }
}

private struct TETextFilePreview: View {
    let url: URL

    private enum Mode { case rendered, source }

    @State private var content: TextFileContent?
    @State private var blocks: [ReaderBlock] = []
    @State private var table: (headers: [String], rows: [[String]], isTruncated: Bool)?
    @State private var didFail = false
    @State private var mode: Mode = .rendered
    @State private var wraps = true

    private var ext: String { url.pathExtension.lowercased() }
    private var isMarkdown: Bool { ext == "md" || ext == "markdown" }
    private var hasRendered: Bool { isMarkdown || table != nil }

    var body: some View {
        VStack(spacing: 0) {
            if let content {
                toolbar(content)
                TEHairline()
                if hasRendered && mode == .rendered {
                    renderedBody
                } else {
                    sourceBody(content)
                }
            } else if didFail {
                TEQuickLookView(url: url)
            } else {
                Spacer()
                ProgressView().tint(TE.orange)
                Spacer()
            }
        }
        .task(id: url) { await load() }
    }

    private func toolbar(_ content: TextFileContent) -> some View {
        HStack(spacing: 6) {
            if hasRendered {
                modeButton("PREVIEW", active: mode == .rendered) { mode = .rendered }
                modeButton("SOURCE", active: mode == .source) { mode = .source }
            }
            if !hasRendered || mode == .source {
                modeButton("WRAP", active: wraps) { wraps.toggle() }
            }
            Spacer(minLength: 6)
            if content.isTruncated || table?.isTruncated == true {
                TESilkscreenLabel(text: "HEAD ONLY", color: TE.amber)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func modeButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button {
            TEHaptics.soft()
            action()
        } label: {
            Text(title)
                .font(TE.silkscreen(9, weight: .bold))
                .foregroundStyle(active ? TE.orange : TE.inkSecondary)
                .padding(.horizontal, 8)
                .frame(height: 26)
                .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(active ? TE.orange.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                )
        }
        .buttonStyle(TETactileButtonStyle())
    }

    private var renderedBody: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let table {
                    TEReaderTableView(headers: table.headers, rows: table.rows) { UIPasteboard.general.string = $0 }
                } else {
                    ForEach(blocks) { block in
                        ReaderBlockRow(
                            block: block,
                            isNewlyInserted: false,
                            allowLiveReveal: false,
                            onCopyCode: { UIPasteboard.general.string = $0 },
                            onCopyTable: { UIPasteboard.general.string = $0 }
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(16)
        }
    }

    private func sourceBody(_ content: TextFileContent) -> some View {
        ScrollView(wraps ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(content.chunks.enumerated()), id: \.offset) { _, chunk in
                    Text(ReaderCodeHighlighter.highlight(chunk).attributed)
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: !wraps, vertical: true)
                        .frame(maxWidth: wraps ? .infinity : nil, alignment: .leading)
                }
            }
            .padding(14)
        }
        .background(Color(red: 0.082, green: 0.082, blue: 0.075))
    }

    private func load() async {
        let url = url
        let ext = ext
        let isMarkdown = isMarkdown
        let result = await Task.detached(priority: .userInitiated) {
            () -> (TextFileContent, [ReaderBlock], (headers: [String], rows: [[String]], isTruncated: Bool)?)? in
            guard let content = TextFileContent(url: url) else { return nil }
            let blocks = isMarkdown ? ReaderFormatter.format(Self.markdownForReader(content.text)) : []
            let table = ext == "csv" ? DelimitedText.parse(content.text, delimiter: ",")
                : ext == "tsv" ? DelimitedText.parse(content.text, delimiter: "\t") : nil
            return (content, blocks, table)
        }.value
        guard let result else {
            didFail = true
            return
        }
        content = result.0
        blocks = result.1
        table = result.2
    }

    /// The Reader treats a leading ">" as a shell prompt; in a document it is a quote.
    nonisolated static func markdownForReader(_ text: String) -> String {
        text.components(separatedBy: "\n").map { $0.hasPrefix("> ") ? "│ " + $0.dropFirst(2) : $0 }.joined(separator: "\n")
    }
}

// MARK: - Remote Preview

struct RemoteFilePreviewView: View {
    let path: String
    let machine: MachineProfile
    let connectionManager: SSHConnectionManager
    let onInsertPath: (String) -> Void

    private static let autoDownloadLimit: Int64 = 25 * 1024 * 1024
    private static let hardLimit: Int64 = 500 * 1024 * 1024

    private enum Phase {
        case loading
        case failed(String, oversized: Bool)
        case ready(CachedRemoteFile)
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: Phase = .loading
    @State private var progress = 0.0
    @State private var limit = Self.autoDownloadLimit
    @State private var attempt = 0
    @State private var didSave = false

    private var filename: String { path.split(separator: "/").last.map(String.init) ?? path }
    private var kind: FileKind { FileKind(filename: filename) }

    private var readyFile: CachedRemoteFile? {
        if case .ready(let file) = phase { return file }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isLoading: readyFile == nil, isSheet: true) {
                Button("CLOSE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                Text(filename)
                    .font(TE.mono(11, weight: .semibold))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 150)
            } trailing: {
                actions
            }

            ZStack {
                TE.chassis
                switch phase {
                case .loading:
                    TELoaderModule(
                        code: progress > 0 ? "SFTP // \(Int(progress * 100))%" : "SFTP // CHECKING",
                        title: filename,
                        detail: "正在通过 SFTP 从 \(machine.name) 读取…"
                    )
                    .padding(.horizontal, 20)
                case .failed(let message, let oversized):
                    failure(message, oversized: oversized)
                        .padding(.horizontal, 20)
                case .ready(let file):
                    TEFilePreviewBody(url: file.localURL)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .background(TE.chassis.ignoresSafeArea())
        .task(id: attempt) { await load() }
    }

    @ViewBuilder
    private var actions: some View {
        if let file = readyFile {
            HStack(spacing: 6) {
                if kind == .image, let image = UIImage(contentsOfFile: file.localURL.path) {
                    iconButton(didSave ? "checkmark" : "square.and.arrow.down", label: "保存到相册", tint: didSave ? TE.green : TE.ink) {
                        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
                        TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) { didSave = true }
                    }
                }
                iconButton("text.insert", label: "引用到输入框", tint: TE.ink) {
                    onInsertPath(file.info.resolvedPath)
                    dismiss()
                }
                ShareLink(item: file.localURL) { iconLabel("square.and.arrow.up", tint: TE.ink) }
                    .buttonStyle(TETactileButtonStyle())
            }
        }
    }

    private func iconButton(_ symbol: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            TEHaptics.click()
            action()
        } label: {
            iconLabel(symbol, tint: tint)
        }
        .buttonStyle(TETactileButtonStyle())
        .accessibilityLabel(label)
    }

    private func iconLabel(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 32, height: 30)
            .background(TE.keycap, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
            )
    }

    private func failure(_ message: String, oversized: Bool) -> some View {
        TEModuleCard {
            VStack(alignment: .leading, spacing: 10) {
                TESilkscreenLabel(text: oversized ? "FILE // LARGE" : "FILE // ERROR", color: oversized ? TE.amber : TE.red)
                Text(path)
                    .font(TE.mono(11))
                    .foregroundStyle(TE.ink)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(TE.inkSecondary)
                Button(oversized ? "DOWNLOAD ANYWAY" : "RETRY") {
                    TEHaptics.click()
                    if oversized { limit = Self.hardLimit }
                    attempt += 1
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }

    private var footer: some View {
        VStack(spacing: 0) {
            TEHairline()
            HStack(spacing: 8) {
                TELEDDot(color: sourceColor, size: 5)
                Text(path)
                    .font(TE.mono(10.5))
                    .foregroundStyle(TE.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 6)
                if let file = readyFile {
                    Text(sourceText(file))
                        .font(TE.silkscreen(9, weight: .semibold))
                        .foregroundStyle(sourceColor)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(TE.chassis)
    }

    private var sourceColor: Color {
        switch readyFile?.source {
        case .remote: TE.green
        case .cache: TE.blue
        case .offline: TE.amber
        case nil: TE.inkMuted
        }
    }

    private func sourceText(_ file: CachedRemoteFile) -> String {
        let size = AttachmentNaming.sizeText(file.info.size)
        switch file.source {
        case .remote: return "\(size) · LIVE"
        case .cache: return "\(size) · CACHE"
        case .offline(let date): return "\(size) · OFFLINE \(CacheAge.label(since: date))"
        }
    }

    private func load() async {
        phase = .loading
        progress = 0
        do {
            let file = try await CollieCaches.shared.files.fetch(
                path,
                machineID: machine.id,
                from: connectionManager.remoteFileProvider(for: machine),
                maxBytes: limit
            ) { fraction in
                Task { @MainActor in progress = max(progress, fraction) }
            }
            phase = .ready(file)
        } catch is CancellationError {
            return
        } catch {
            if case CollieSSHError.fileTooLarge(let bytes) = error {
                phase = .failed(SSHErrorFormatter.userMessage(for: error), oversized: Int64(bytes) <= Self.hardLimit && limit < Self.hardLimit)
            } else {
                phase = .failed(SSHErrorFormatter.userMessage(for: error), oversized: false)
            }
        }
    }
}

enum CacheAge {
    static func label(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "\(seconds)S" }
        if seconds < 3600 { return "\(seconds / 60)M" }
        if seconds < 86_400 { return "\(seconds / 3600)H" }
        return "\(seconds / 86_400)D"
    }
}

/// Preview of something staged in the composer.
struct OutgoingAttachmentPreview: View {
    let item: OutgoingAttachment
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CLOSE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                Text(item.filename)
                    .font(TE.mono(11, weight: .semibold))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 190)
            } trailing: {
                TESilkscreenLabel(text: AttachmentNaming.sizeText(Int64(item.byteCount)))
            }
            if FileManager.default.fileExists(atPath: item.localURL.path) {
                TEFilePreviewBody(url: item.localURL)
            } else {
                Spacer()
                Text("本地副本已不在，远端路径仍可发送。")
                    .font(.footnote)
                    .foregroundStyle(TE.inkSecondary)
                Spacer()
            }
        }
        .background(TE.chassis.ignoresSafeArea())
    }
}
