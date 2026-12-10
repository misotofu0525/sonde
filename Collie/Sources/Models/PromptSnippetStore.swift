import Foundation

struct PromptSnippet: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var title: String
    var body: String
    /// Optional CLI scope (`all`, `claude`, `codex`, `agy`, `shell`).
    var scope: String
    var autoSubmit: Bool

    init(
        id: UUID = UUID(),
        title: String,
        body: String,
        scope: String = "all",
        autoSubmit: Bool = false
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.scope = scope
        self.autoSubmit = autoSubmit
    }
}

@MainActor
@Observable
final class PromptSnippetStore {
    static let shared = PromptSnippetStore()
    private static let defaultsKey = "collie.promptSnippets.v1"

    private(set) var snippets: [PromptSnippet] = []
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    static let builtInDefaults: [PromptSnippet] = [
        PromptSnippet(title: "继续推进", body: "继续，按你的方案直接推进并完成验证。", scope: "all", autoSubmit: true),
        PromptSnippet(title: "跑测试并总结", body: "运行测试验证当前改动，总结改了什么、验证结果和剩余风险。", scope: "all", autoSubmit: false),
        PromptSnippet(title: "检查 git diff", body: "用 git status 和 git diff --stat 审查当前全部改动，指出潜在 bug 或遗漏。", scope: "all", autoSubmit: false),
        PromptSnippet(title: "打 OTA 安装包", body: "用 Tailscale 给我更新一下最新 OTA 安装页。", scope: "all", autoSubmit: true),
        PromptSnippet(title: "只分析不改代码", body: "先只读分析根因并给出取舍方案，不要修改任何代码。", scope: "all", autoSubmit: false),
        PromptSnippet(title: "压缩上下文", body: "/compact", scope: "all", autoSubmit: true),
    ]

    func snippets(matching cliCode: String?) -> [PromptSnippet] {
        guard let cli = cliCode?.lowercased(), !cli.isEmpty else { return snippets }
        return snippets.filter { $0.scope == "all" || $0.scope.lowercased() == cli }
    }

    func upsert(_ snippet: PromptSnippet) {
        if let idx = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[idx] = snippet
        } else {
            snippets.insert(snippet, at: 0)
        }
        save()
    }

    func delete(id: UUID) {
        snippets.removeAll { $0.id == id }
        save()
    }

    func resetDefaults() {
        snippets = Self.builtInDefaults
        save()
    }

    private func load() {
        if let data = defaults.data(forKey: Self.defaultsKey),
           let decoded = try? JSONDecoder().decode([PromptSnippet].self, from: data),
           !decoded.isEmpty {
            snippets = decoded
        } else {
            snippets = Self.builtInDefaults
        }
    }

    private func save() {
        if let encoded = try? JSONEncoder().encode(snippets) {
            defaults.set(encoded, forKey: Self.defaultsKey)
        }
    }
}
