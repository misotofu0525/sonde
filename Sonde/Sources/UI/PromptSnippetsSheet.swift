import SwiftUI

struct PromptSnippetsSheet: View {
    let cliCode: String?
    let store: PromptSnippetStore
    let onInsert: (String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editingSnippet: PromptSnippet?
    @State private var showCreateSheet = false

    private var visibleSnippets: [PromptSnippet] {
        store.snippets(matching: cliCode)
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("DONE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: "SNIPPETS // 指令模板", color: TE.ink)
            } trailing: {
                Button("+ NEW") {
                    TEHaptics.click()
                    showCreateSheet = true
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if visibleSnippets.isEmpty {
                        TEModuleCard {
                            VStack(alignment: .leading, spacing: 8) {
                                TESilkscreenLabel(text: "SNIPPETS // EMPTY")
                                Text("点击右上角 + NEW 创建常用 Prompt 或 Shell 命令模板。")
                                    .font(.footnote)
                                    .foregroundStyle(TE.inkSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(16)
                        }
                    } else {
                        ForEach(visibleSnippets) { snippet in
                            TEModuleCard {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 6) {
                                        TELEDDot(color: snippet.autoSubmit ? TE.orange : TE.blue, size: 5.5)
                                        Text(snippet.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(TE.ink)
                                            .lineLimit(1)
                                        Spacer(minLength: 4)
                                        Text(snippet.autoSubmit ? "SEND" : "FILL")
                                            .font(TE.silkscreen(8, weight: .bold))
                                            .foregroundStyle(snippet.autoSubmit ? TE.orange : TE.blue)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 2)
                                            .background(
                                                (snippet.autoSubmit ? TE.orangeWash : TE.blueWash),
                                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                            )
                                    }

                                    Text(snippet.body)
                                        .font(TE.mono(11.5))
                                        .foregroundStyle(TE.inkSecondary)
                                        .lineLimit(3)
                                        .lineSpacing(2)

                                    HStack(spacing: 8) {
                                        Button("填入输入框") {
                                            TEHaptics.soft()
                                            onInsert(snippet.body, false)
                                            dismiss()
                                        }
                                        .buttonStyle(TEKeycapButtonStyle(compact: true))

                                        Button("直接发送") {
                                            TEHaptics.click()
                                            onInsert(snippet.body, true)
                                            dismiss()
                                        }
                                        .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))

                                        Spacer()

                                        Button {
                                            TEHaptics.soft()
                                            editingSnippet = snippet
                                        } label: {
                                            Image(systemName: "pencil")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(TE.inkSecondary)
                                                .frame(width: 28, height: 28)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(12)
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .sheet(isPresented: $showCreateSheet) {
            PromptSnippetEditorSheet(existing: nil, store: store)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
        .sheet(item: $editingSnippet) { item in
            PromptSnippetEditorSheet(existing: item, store: store)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }
}

struct PromptSnippetEditorSheet: View {
    let existing: PromptSnippet?
    let store: PromptSnippetStore

    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""
    @State private var autoSubmit = false

    private var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CANCEL") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: existing == nil ? "SNIPPET // NEW" : "SNIPPET // EDIT", color: TE.ink)
            } trailing: {
                Button("SAVE") {
                    TEHaptics.click()
                    let item = PromptSnippet(
                        id: existing?.id ?? UUID(),
                        title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                        body: bodyText.trimmingCharacters(in: .whitespacesAndNewlines),
                        scope: existing?.scope ?? "all",
                        autoSubmit: autoSubmit
                    )
                    store.upsert(item)
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                .disabled(!canSave)
                .opacity(canSave ? 1 : 0.45)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TEModuleCard {
                        VStack(alignment: .leading, spacing: 12) {
                            VStack(alignment: .leading, spacing: 5) {
                                TESilkscreenLabel(text: "TITLE // 模板标题")
                                TextField("例如：跑测试并总结", text: $title)
                                    .font(.body)
                                    .foregroundStyle(TE.ink)
                            }
                            TEHairline()
                            VStack(alignment: .leading, spacing: 5) {
                                TESilkscreenLabel(text: "CONTENT // 指令内容")
                                TextField("输入常用指令或 Prompt…", text: $bodyText, axis: .vertical)
                                    .font(TE.mono(13))
                                    .foregroundStyle(TE.ink)
                                    .lineLimit(3...8)
                            }
                            TEHairline()
                            Toggle(isOn: $autoSubmit) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("标记为默认快捷发送")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(TE.ink)
                                    Text("用于区分直接发送与先填入编辑的模板")
                                        .font(.caption)
                                        .foregroundStyle(TE.inkSecondary)
                                }
                            }
                            .tint(TE.orange)
                        }
                        .padding(14)
                    }

                    if let existing {
                        Button {
                            TEHaptics.click()
                            store.delete(id: existing.id)
                            dismiss()
                        } label: {
                            Text("DELETE SNIPPET")
                                .font(TE.silkscreen(10, weight: .bold))
                                .foregroundStyle(TE.red)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                                        .strokeBorder(TE.red.opacity(0.45), lineWidth: 0.75)
                                )
                        }
                        .buttonStyle(TETactileButtonStyle())
                    }
                }
                .padding(16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            if let existing {
                title = existing.title
                bodyText = existing.body
                autoSubmit = existing.autoSubmit
            }
        }
    }
}
