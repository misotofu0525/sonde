import SwiftUI

/// Zero-daemon pooled-SFTP Remote File Browser for the active session workspace,
/// supporting directory traversal, native file preview, and one-tap `REF` path insertion into the Composer.
struct WorkspaceInspectorSheet: View {
    let machine: MachineProfile
    let rootPath: String
    let connectionManager: SSHConnectionManager
    let onInsertReference: (String) -> Void
    let onPreviewRemoteFile: (DetectedRemoteFile) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var currentDir: String = ""
    @State private var entries: [RemoteDirectoryEntry] = []
    @State private var isLoadingFiles = false
    @State private var filesError: String?

    private var parentDir: String? {
        guard !currentDir.isEmpty && currentDir != "/" else { return nil }
        let trimmed = currentDir.hasSuffix("/") && currentDir.count > 1 ? String(currentDir.dropLast()) : currentDir
        guard let slash = trimmed.lastIndex(of: "/") else { return nil }
        if slash == trimmed.startIndex { return "/" }
        return String(trimmed[..<slash])
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isLoading: isLoadingFiles, isSheet: true) {
                Button("DONE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                VStack(spacing: 1) {
                    Text("REMOTE FILES")
                        .font(TE.silkscreen(10.5, weight: .bold))
                        .foregroundStyle(TE.ink)
                    Text(machine.name.uppercased())
                        .font(TE.mono(9))
                        .foregroundStyle(TE.inkMuted)
                        .lineLimit(1)
                }
            } trailing: {
                Button {
                    TEHaptics.soft()
                    Task { await loadDirectory(currentDir.isEmpty ? rootPath : currentDir) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            }

            HStack(spacing: 8) {
                Button {
                    guard let parent = parentDir else { return }
                    TEHaptics.soft()
                    Task { await loadDirectory(parent) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.left.up")
                            .font(.caption2.weight(.bold))
                        Text("UP")
                    }
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
                .disabled(parentDir == nil || isLoadingFiles)
                .opacity(parentDir == nil ? 0.45 : 1)

                Text(currentDir.isEmpty ? rootPath : currentDir)
                    .font(TE.mono(11.5, weight: .semibold))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                            .strokeBorder(TE.hairline, lineWidth: 0.75)
                    )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            TEHairline()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if let filesError {
                        TEModuleCard {
                            VStack(alignment: .leading, spacing: 6) {
                                TESilkscreenLabel(text: "SFTP // ERROR", color: TE.red)
                                Text(filesError)
                                    .font(.footnote)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                        }
                    } else if entries.isEmpty && !isLoadingFiles {
                        TEModuleCard {
                            Text("空目录")
                                .font(.footnote)
                                .foregroundStyle(TE.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                        }
                    } else {
                        TEModuleCard {
                            VStack(spacing: 0) {
                                ForEach(Array(entries.enumerated()), id: \.element.id) { idx, entry in
                                    HStack(spacing: 8) {
                                        Button {
                                            TEHaptics.soft()
                                            if entry.isDirectory {
                                                Task { await loadDirectory(entry.fullPath) }
                                            } else {
                                                let file = DetectedRemoteFile(
                                                    path: entry.fullPath,
                                                    kind: FileKind(filename: entry.name)
                                                )
                                                dismiss()
                                                onPreviewRemoteFile(file)
                                            }
                                        } label: {
                                            HStack(spacing: 9) {
                                                Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                                                    .font(.caption)
                                                    .foregroundStyle(entry.isDirectory ? TE.blue : TE.inkSecondary)
                                                    .frame(width: 16)
                                                Text(entry.name)
                                                    .font(TE.mono(12.5, weight: entry.isDirectory ? .semibold : .regular))
                                                    .foregroundStyle(TE.ink)
                                                    .lineLimit(1)
                                                Spacer()
                                                if !entry.isDirectory {
                                                    Text(AttachmentNaming.sizeText(entry.size))
                                                        .font(TE.mono(10))
                                                        .foregroundStyle(TE.inkMuted)
                                                } else {
                                                    Image(systemName: "chevron.right")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(TE.inkMuted)
                                                }
                                            }
                                            .padding(.vertical, 10)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(TERowButtonStyle())

                                        Button("REF") {
                                            TEHaptics.click()
                                            onInsertReference(entry.fullPath)
                                            dismiss()
                                        }
                                        .buttonStyle(TEKeycapButtonStyle(compact: true))
                                    }
                                    .padding(.horizontal, 12)

                                    if idx < entries.count - 1 {
                                        TEHairline().padding(.leading, 36)
                                    }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .task {
            await loadDirectory(rootPath)
        }
    }

    private func loadDirectory(_ path: String) async {
        isLoadingFiles = true
        filesError = nil
        defer { isLoadingFiles = false }
        do {
            let res = try await connectionManager.listSFTPDirectory(at: path, on: machine)
            currentDir = res.resolvedPath
            entries = res.entries
        } catch {
            filesError = SSHErrorFormatter.userMessage(for: error)
        }
    }
}
