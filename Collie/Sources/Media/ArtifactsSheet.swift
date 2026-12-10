import SwiftUI

/// Links and files found in the session, grouped so deliverables come before source files.
struct ArtifactsSheet: View {
    let links: [DetectedLink]
    let files: [DetectedRemoteFile]
    let machineID: UUID
    let onOpenLink: (DetectedLink) -> Void
    let onCopyTailscaleLink: (DetectedLink) -> Void
    let onOpenFile: (DetectedRemoteFile) -> Void

    @Environment(\.dismiss) private var dismiss

    private struct Group: Identifiable {
        let title: String
        let files: [DetectedRemoteFile]
        var id: String { title }
    }

    private var groups: [Group] {
        func pick(_ title: String, _ kinds: Set<FileKind>) -> Group {
            Group(title: title, files: files.filter { kinds.contains($0.kind) })
        }
        return [
            pick("IMAGES", [.image]),
            pick("DOCS", [.pdf, .document, .sheet]),
            pick("MEDIA", [.video, .audio]),
            pick("ARCHIVES", [.archive]),
            pick("TEXT", [.text, .other]),
        ].filter { !$0.files.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CLOSE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "ARTIFACTS", color: TE.ink)
            } trailing: {
                TESilkscreenLabel(text: String(format: "%02d ITEMS", links.count + files.count))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !links.isEmpty { linkSection }
                    ForEach(groups) { group in
                        section("\(group.title) // \(String(format: "%02d", group.files.count))") {
                            ForEach(Array(group.files.enumerated()), id: \.element.id) { index, file in
                                RemoteFileRow(file: file, machineID: machineID) { onOpenFile(file) }
                                if index < group.files.count - 1 {
                                    TEHairline().padding(.leading, 60)
                                }
                            }
                        }
                    }
                    if links.isEmpty && files.isEmpty {
                        Text("本会话还没有出现链接或文件。")
                            .font(.footnote)
                            .foregroundStyle(TE.inkSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 24)
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TESilkscreenLabel(text: title)
            TEModuleCard { VStack(spacing: 0) { content() } }
        }
    }

    private var linkSection: some View {
        section("LINKS // \(String(format: "%02d", links.count))") {
            ForEach(Array(links.enumerated()), id: \.element.id) { index, link in
                HStack(spacing: 10) {
                    Button {
                        TEHaptics.click()
                        onOpenLink(link)
                    } label: {
                        HStack(spacing: 10) {
                            TELEDDot(color: link.isLocalService ? TE.orange : TE.green, size: 6, glow: link.isLocalService)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(link.displayHostPort)
                                    .font(TE.mono(13, weight: .semibold))
                                    .foregroundStyle(TE.ink)
                                Text(link.tailscaleURL.absoluteString)
                                    .font(TE.mono(10.5))
                                    .foregroundStyle(TE.inkSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button("COPY") {
                        TEHaptics.soft()
                        onCopyTailscaleLink(link)
                    }
                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                if index < links.count - 1 {
                    TEHairline().padding(.leading, 30)
                }
            }
        }
    }
}

private struct RemoteFileRow: View {
    let file: DetectedRemoteFile
    let machineID: UUID
    let onOpen: () -> Void

    @State private var thumbnail: UIImage?
    @State private var isCached = false

    var body: some View {
        Button {
            TEHaptics.click()
            onOpen()
        } label: {
            HStack(spacing: 12) {
                TEFileGlyph(kind: file.kind, thumbnail: thumbnail, side: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.filename)
                        .font(TE.mono(13, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(file.path)
                        .font(TE.mono(10.5))
                        .foregroundStyle(TE.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 6)
                if isCached { TELEDDot(color: TE.blue, size: 5) }
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(TE.inkMuted)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(TERowButtonStyle())
        // Only what is already on disk: scrolling a list must not start downloads.
        .task(id: file.path) {
            guard let url = await CollieCaches.shared.files.cachedFile(file.path, machineID: machineID) else { return }
            isCached = true
            thumbnail = await FileThumbnail.make(for: url, side: 36)
        }
    }
}

/// Thumbnail when there is one, otherwise a color-coded type tile.
struct TEFileGlyph: View {
    let kind: FileKind
    let thumbnail: UIImage?
    let side: CGFloat

    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                VStack(spacing: 1) {
                    Image(systemName: kind.symbol)
                        .font(.system(size: side * 0.34, weight: .medium))
                    Text(kind.badge)
                        .font(TE.silkscreen(side * 0.2, weight: .bold))
                }
                .foregroundStyle(kind.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(kind.color.opacity(0.12))
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .strokeBorder(TE.hairline, lineWidth: 0.75)
        )
    }
}

/// Composer chip: type or thumbnail, name, size, upload progress, retry and remove.
struct AttachmentChip: View {
    let item: OutgoingAttachment
    let thumbnail: UIImage?
    let onOpen: () -> Void
    let onRetry: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onOpen) {
                HStack(spacing: 7) {
                    TEFileGlyph(kind: item.kind, thumbnail: thumbnail, side: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.filename)
                            .font(TE.mono(11))
                            .foregroundStyle(TE.ink)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: 130, alignment: .leading)
                        Text(status)
                            .font(TE.silkscreen(8.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(statusColor)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("预览 \(item.filename)")

            if case .failed = item.phase {
                iconButton("arrow.clockwise", label: "重试上传", tint: TE.orange, action: onRetry)
            }
            iconButton("xmark", label: "移除附件", tint: TE.inkSecondary, action: onRemove)
        }
        .padding(.leading, 4)
        .padding(.trailing, 4)
        .padding(.vertical, 4)
        .background(alignment: .bottomLeading) {
            if case .uploading(let fraction) = item.phase {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(TE.orange)
                        .frame(width: proxy.size.width * fraction, height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
        }
        .background(TE.well)
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                .strokeBorder(isFailed ? TE.red.opacity(0.6) : TE.hairline, lineWidth: 0.75)
        )
    }

    private var isFailed: Bool {
        if case .failed = item.phase { return true }
        return false
    }

    private var status: String {
        switch item.phase {
        case .queued:
            return "QUEUED"
        case .uploading(let fraction):
            return "TX \(Int(fraction * 100))%"
        case .ready:
            return AttachmentNaming.sizeText(Int64(item.byteCount))
        case .failed(let reason):
            let compact = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return compact.isEmpty ? "FAILED" : "ERR: \(String(compact.prefix(24)))"
        }
    }

    private var statusColor: Color {
        switch item.phase {
        case .queued: TE.inkMuted
        case .uploading: TE.orange
        case .ready: TE.inkSecondary
        case .failed: TE.red
        }
    }

    private func iconButton(_ symbol: String, label: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            TEHaptics.soft()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(tint)
                .frame(width: 24, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}
