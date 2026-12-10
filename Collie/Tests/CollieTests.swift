import CryptoKit
import Foundation
import os
import SwiftUI
import Testing
import UIKit
@testable import Collie

@Suite("Collie Core Logic", .serialized)
struct CollieTests {
    private let sampleMachine = MachineProfile(
        name: "Dev Mac",
        host: "100.64.0.10",
        tailscaleDomain: "dev-mac.tail00000.ts.net",
        port: 22,
        username: "dev",
        authMethod: .password
    )

    @Test("Decodes real Herdr 0.9.5 snapshot envelope and falls back leniently on unknown status")
    func decodeHerdrSnapshot() throws {
        let json = """
        {
          "id": "cli:api:snapshot",
          "result": {
            "type": "session_snapshot",
            "snapshot": {
              "version": "0.9.5",
              "protocol": 22,
              "focused_workspace_id": "w5",
              "focused_tab_id": "w5:t1",
              "focused_pane_id": "w5:p1",
              "workspaces": [
                {
                  "workspace_id": "w5",
                  "label": "collie",
                  "number": 1,
                  "active_tab_id": "w5:t1",
                  "focused": true,
                  "pane_count": 1,
                  "tab_count": 1,
                  "agent_status": "blocked"
                }
              ],
              "tabs": [
                {
                  "tab_id": "w5:t1",
                  "workspace_id": "w5",
                  "label": "1",
                  "number": 1,
                  "focused": true,
                  "pane_count": 1,
                  "agent_status": "future_status_v99"
                }
              ],
              "panes": [
                {
                  "pane_id": "w5:p1",
                  "tab_id": "w5:t1",
                  "workspace_id": "w5",
                  "cwd": "/Users/dev/Documents/workspace/collie",
                  "foreground_cwd": "/Users/dev/Documents/workspace/collie/Collie",
                  "focused": true,
                  "agent_status": "blocked"
                }
              ],
              "agents": [
                {
                  "agent": "claude",
                  "name": "collie-v1",
                  "agent_status": "blocked",
                  "pane_id": "w5:p1",
                  "tab_id": "w5:t1",
                  "workspace_id": "w5",
                  "cwd": "/Users/dev/Documents/workspace/collie",
                  "foreground_cwd": "/Users/dev/Documents/workspace/collie/Collie",
                  "focused": true,
                  "state_change_seq": 12
                }
              ]
            }
          }
        }
        """

        let snapshot = try HerdrSessionSnapshot.decode(from: Data(json.utf8))
        #expect(snapshot.protocol == 22)
        #expect(snapshot.workspaces.count == 1)
        #expect(snapshot.tabs.first?.agentStatus == .unknown)
        #expect(snapshot.panes.first?.effectiveCwd == "/Users/dev/Documents/workspace/collie/Collie")
        #expect(snapshot.agents.first?.attachTarget == "collie-v1")
        #expect(snapshot.agents.first?.agentStatus == .blocked)
    }

    @Test("Detects localhost and Tailscale links after stripping ANSI codes and rewrites localhost to MagicDNS")
    func detectAndRewriteLinks() {
        let output = """
        \u{001B}[32m➜\u{001B}[0m  Local:   \u{001B}[36mhttp://localhost:5173/preview?tab=1\u{001B}[0m
        Serving on http://127.0.0.1:8188/api/status.
        External: https://dev-mac.tail00000.ts.net:8443/app
        """

        let links = LinkDetector.detect(in: output, machine: sampleMachine)
        #expect(links.count == 3)

        let vite = links.first { $0.rawURL.port == 5173 }
        #expect(vite?.isLocalService == true)
        #expect(vite?.localPort == 5173)
        #expect(vite?.tailscaleURL.absoluteString == "http://dev-mac.tail00000.ts.net:5173/preview?tab=1")

        let comfy = links.first { $0.rawURL.port == 8188 }
        #expect(comfy?.isLocalService == true)
        #expect(comfy?.rawURL.absoluteString == "http://127.0.0.1:8188/api/status")

        let ts = links.first { $0.rawURL.port == 8443 }
        #expect(ts?.isLocalService == false)
        #expect(ts?.tailscaleURL.absoluteString == "https://dev-mac.tail00000.ts.net:8443/app")
    }

    @Test("Detects absolute, home-relative, and cwd-relative image paths while ignoring HTTP image URLs")
    func detectImagePaths() {
        let output = """
        Saved render to ./output/frame_001.png
        Uploaded preview: /tmp/collie-uploads/shot.webp
        Home capture: ~/Desktop/capture.jpg
        Remote web image: https://example.com/static/banner.png
        """

        let images = ImagePathDetector.detect(
            in: output,
            cwd: "/Users/dev/Documents/workspace/collie",
            homeDir: "/Users/dev"
        )

        let resolved = Set(images.map(\.resolvedRemotePath))
        #expect(resolved.contains("/Users/dev/Documents/workspace/collie/output/frame_001.png"))
        #expect(resolved.contains("/tmp/collie-uploads/shot.webp"))
        #expect(resolved.contains("/Users/dev/Desktop/capture.jpg"))
        #expect(images.count == 3)
    }

    @Test("Detects file:/// URLs and Unicode image/media paths while still skipping HTTP(S) URLs")
    func detectFileURLsAndUnicodePaths() {
        let output = """
        图片：[预览图.png](file:///Users/dev/out/预览图.png)
        带空格：file:///Users/dev/out/my%20shot.jpg
        视频：[demo.mp4](file:///tmp/演示视频.mp4)
        代码锚点：[notes.md](file:///Users/dev/docs/notes.md#L10-L20)
        中文裸路径：~/Desktop/截图_01.webp
        网络图：https://example.com/static/skip.png
        """

        let images = ImagePathDetector.detect(
            in: output,
            cwd: "/Users/dev/workspace",
            homeDir: "/Users/dev"
        )
        let imagePaths = Set(images.map(\.resolvedRemotePath))
        #expect(imagePaths.contains("/Users/dev/out/预览图.png"))
        #expect(imagePaths.contains("/Users/dev/out/my shot.jpg"))
        #expect(imagePaths.contains("/Users/dev/Desktop/截图_01.webp"))
        #expect(!imagePaths.contains { $0.contains("skip.png") })

        let files = RemoteFileDetector.detect(
            in: output,
            cwd: "/Users/dev/workspace",
            homeDir: "/Users/dev"
        )
        let filePaths = Set(files.map(\.path))
        #expect(filePaths.isSuperset(of: [
            "/Users/dev/out/预览图.png",
            "/Users/dev/out/my shot.jpg",
            "/tmp/演示视频.mp4",
            "/Users/dev/docs/notes.md",
            "/Users/dev/Desktop/截图_01.webp",
        ]))
        #expect(!filePaths.contains { $0.contains("skip.png") })
    }

    @Test("Encodes RFC 8709 OpenSSH Ed25519 wire public key format accurately")
    func openSSHEd25519WireEncoding() {
        let key = Curve25519.Signing.PrivateKey()
        let rawPub = key.publicKey.rawRepresentation
        let wire = SSHKeyStore.openSSHEd25519WirePublicKey(rawPub)

        // 4 (len=11) + 11 ("ssh-ed25519") + 4 (len=32) + 32 (pubkey) = 51 bytes
        #expect(wire.count == 51)
        #expect(wire.prefix(4) == Data([0, 0, 0, 11]))
        #expect(String(data: wire[4..<15], encoding: .utf8) == "ssh-ed25519")
        #expect(wire[15..<19] == Data([0, 0, 0, 32]))
        #expect(wire.suffix(32) == rawPub)
    }

    @Test("ShellEscaping quotes single quotes safely")
    func shellEscapingQuotes() {
        #expect(ShellEscaping.quote("hello 'world'") == "'hello '\"'\"'world'\"'\"''")
    }

    @Test("TerminalWheelAccumulator converts vertical pan deltas into natural wheel ticks with remainder carry")
    func wheelAccumulatorTicks() {
        var acc = TerminalWheelAccumulator(stepPoints: 20)
        // Finger drags down (+30pt) -> 1 Wheel Up tick, 10pt remainder
        #expect(acc.consume(deltaY: 30) == 1)
        #expect(acc.consume(deltaY: 12) == 1)
        // Finger pushes up (-45pt) -> 2 Wheel Down ticks
        #expect(acc.consume(deltaY: -45) == -2)
        acc.reset()
        #expect(acc.consume(deltaY: 10) == 0)
    }

    @Test("Parses combined $HOME + herdr api snapshot output in a single SSH round-trip")
    func parseCombinedSnapshotOutput() {
        let raw = """
        __COLLIE_HOME__=/Users/dev
        {"id":"1","result":{"type":"session_snapshot","snapshot":{"protocol":22,"workspaces":[],"tabs":[],"panes":[],"agents":[]}}}
        """
        let parsed = SSHConnectionManager.parseCombinedSnapshotOutput(raw)
        #expect(parsed.homeDir == "/Users/dev")
        #expect(parsed.snapshot?.protocol == 22)

        let sshOnly = "__COLLIE_HOME__=/home/ubuntu\n"
        let parsedSSHOnly = SSHConnectionManager.parseCombinedSnapshotOutput(sshOnly)
        #expect(parsedSSHOnly.homeDir == "/home/ubuntu")
        #expect(parsedSSHOnly.snapshot == nil)
    }

    @Test("ReaderFormatter reflows hard-wrapped TUI lines, strips bottom composer chrome, and classifies blocks")
    func formatReaderOutput() {
        let sample = """
          4. 国内手机直连 Surge 代理的注意点：
              • 如果手机同时开着 Clash/Surge
              代理，要注意别让代理把 Collie 发往 Tailscale
              控制面/UDP
              打洞的流量错误劫持走（一般默认规则对 *.
              tailscale.com 直连）。

          ──────
          我的判断与建议

        ────────────────────────────────────────────────────
        > 阅读模式挺流畅的，
          就是排版太糟糕了

        ○ Thought for 11.5s
        ● Explored 1 file (photo.jpg)
        ───────────────────────────────────────────────────────
        >
        ───────────────────────────────────────────────────────
           No matches

          ↑/↓ Navigate · enter Select · tab Complete
        esc to cancel               auto · Gemini 4 Neon · high
        """

        let blocks = ReaderFormatter.format(sample)

        // Bottom prompt chrome and shortcut footer must be stripped.
        #expect(!blocks.contains { block in
            if case .paragraph(_, let text) = block {
                return text.contains("esc to cancel") || text.contains("No matches")
            }
            return false
        })

        // Numbered item and nested bullet item are reflowed without broken dots/punctuation.
        let bulletTexts = blocks.compactMap { block -> String? in
            if case .bulletItem(_, _, _, let text) = block { return text }
            return nil
        }
        #expect(bulletTexts.count == 2)
        #expect(bulletTexts[1].contains("*.tailscale.com"))
        #expect(!bulletTexts[1].contains("\n"))

        // User prompt and status events are preserved as dedicated structured blocks.
        let prompts = blocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(prompts == ["阅读模式挺流畅的，就是排版太糟糕了"])

        let groupedSteps = blocks.compactMap { block -> [ReaderStatusStep]? in
            if case .statusGroup(_, let steps) = block { return steps }
            return nil
        }
        #expect(groupedSteps.count == 1)
        #expect(groupedSteps[0].count == 2)

        let headings = blocks.compactMap { block -> String? in
            if case .heading(_, _, let title) = block { return title }
            return nil
        }
        #expect(headings.contains("我的判断与建议"))
    }

    @Test("SlashCommandCatalog selects agent-specific command sets (agy, claude, codex) and hides tray on args")
    func slashCommandSuggestions() {
        #expect(AgentCLIProfile.detect(from: "agy") == .antigravity)
        #expect(AgentCLIProfile.detect(from: "claude") == .claude)
        #expect(AgentCLIProfile.detect(from: "codex") == .codex)

        let agyAll = SlashCommandCatalog.suggestions(for: "/", profile: .antigravity)
        #expect(agyAll.contains { $0.command == "/goal" })
        #expect(agyAll.contains { $0.command == "/boost" })
        #expect(agyAll.contains { $0.command == "/grill-me" })
        #expect(agyAll.contains { $0.command == "/swarm" })
        #expect(!agyAll.contains { $0.command == "/doctor" })

        let claudeAll = SlashCommandCatalog.suggestions(for: "/", profile: .claude)
        #expect(claudeAll.contains { $0.command == "/doctor" })
        #expect(claudeAll.contains { $0.command == "/cost" })
        #expect(!claudeAll.contains { $0.command == "/swarm" })

        let codexAll = SlashCommandCatalog.suggestions(for: "/", profile: .codex)
        #expect(codexAll.contains { $0.command == "/approvals" })
        #expect(codexAll.contains { $0.command == "/mention" })
        #expect(!codexAll.contains { $0.command == "/goal" })

        let filtered = SlashCommandCatalog.suggestions(for: "/gr", profile: .antigravity)
        #expect(filtered.first?.command == "/grill-me")

        // Once arguments start after a space, tray should dismiss
        #expect(SlashCommandCatalog.suggestions(for: "/model opus", profile: .antigravity).isEmpty)
        #expect(SlashCommandCatalog.suggestions(for: "hello /compact", profile: .antigravity).isEmpty)
    }

    @Test("ReaderCodeHighlighter detects Swift and Diff languages cleanly")
    func codeHighlighterLanguageDetection() {
        let swiftSample = """
        struct Demo: View {
            var body: some View { Text("ok") }
        }
        """
        #expect(ReaderCodeHighlighter.detectLanguage(swiftSample) == "SWIFT")

        let diffSample = """
        @@ -1,2 +1,2 @@
        -let old = 1
        +let new = 2
        """
        #expect(ReaderCodeHighlighter.detectLanguage(diffSample) == "DIFF")
    }

    @Test("ReaderInlineStyler preserves ~/ home paths without accidental GFM strikethrough")
    func homePathsNoStrikethrough() {
        let text = "对比 ~/Documents/a.swift 与 ~/Documents/b.swift 的改动"
        let styled = ReaderInlineStyler.style(text, role: .body)
        #expect(String(styled.characters) == text)
        for run in styled.runs {
            #expect(run.strikethroughStyle == nil)
        }
    }

    @Test("ReaderFormatter recognizes middle-dot bullets and joins wrapped POSIX paths without spaces")
    func middleDotAndWrappedPathReflow() {
        let raw = """
        · 第一项（~/Documents/workspace/collie/Collie/Sour
          ces/Terminal/View.swift）
        · 第二项正常换行
        """
        let blocks = ReaderFormatter.format(raw)
        let bullets = blocks.compactMap { block -> String? in
            if case .bulletItem(_, _, _, let text) = block { return text }
            return nil
        }
        #expect(bullets.count == 2)
        #expect(bullets[0].contains("Collie/Sources/Terminal/View.swift"))
    }

    @Test("ReaderFormatter generates content-stable block IDs when earlier lines scroll off the top")
    func stableBlockIDsAcrossScroll() {
        let earlier = """
        第一段将被滚动裁掉的历史内容。

        ## 核心结论

        保留在屏幕里的正文内容。
        """
        let later = """
        ## 核心结论

        保留在屏幕里的正文内容。

        新追加的一段输出。
        """
        let beforeBlocks = ReaderFormatter.format(earlier)
        let afterBlocks = ReaderFormatter.format(later)

        let beforeHeadingID = beforeBlocks.first { if case .heading(_, _, "核心结论") = $0 { return true }; return false }?.id
        let afterHeadingID = afterBlocks.first { if case .heading(_, _, "核心结论") = $0 { return true }; return false }?.id
        #expect(beforeHeadingID != nil)
        #expect(beforeHeadingID == afterHeadingID)

        let beforeParaID = beforeBlocks.first { if case .paragraph(_, let t) = $0 { return t.contains("保留在屏幕里") }; return false }?.id
        let afterParaID = afterBlocks.first { if case .paragraph(_, let t) = $0 { return t.contains("保留在屏幕里") }; return false }?.id
        #expect(beforeParaID != nil)
        #expect(beforeParaID == afterParaID)
    }

    @Test("ReaderFormatter strips transient agy Tips instead of classifying them as code blocks while parsing real tables as .table")
    func stripTransientTipsKeepTables() {
        let raw = """
        ○ Working...
        └ Tip: Use /diff to view uncommitted changes in your workspace.

        ┌──────┬───────┐
        │ Key  │ Value │
        └──────┴───────┘
        """
        let blocks = ReaderFormatter.format(raw)
        let tables = blocks.compactMap { block -> ([String], [[String]])? in
            if case .table(_, let headers, let rows) = block { return (headers, rows) }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].0 == ["Key", "Value"])
        #expect(tables[0].1.isEmpty)

        let containsTip = blocks.contains { block in
            block.contentKey.contains("Tip:")
        }
        #expect(!containsTip)
    }

    @Test("ReaderStreamReconciler preserves block IDs across growing paragraphs, code blocks, ticking status timers, and subsequent steady polls")
    func reconcileGrowingStreamBlocks() {
        let poll1 = ReaderFormatter.format("""
        ❯ 请帮我排查一下卡顿原因

        我先看下
        """)

        let poll2 = ReaderFormatter.format("""
        ❯ 请帮我排查一下卡顿原因

        我先看下 Reader 的实现，发现三个问题：

        ```swift
        struct Demo {
            let a = 1
        ```

        ○ Working... (1s • esc to interrupt)
        """)

        let r2 = ReaderStreamReconciler.reconcile(previous: poll1, next: poll2)
        #expect(r2.blocks.count == 4)
        // Existing prompt and growing paragraph keep their exact IDs from poll1 (no view destruction!)
        #expect(r2.blocks[0].id == poll1[0].id)
        #expect(r2.blocks[1].id == poll1[1].id)
        #expect(!r2.insertedBlockIDs.contains(poll1[1].id))
        // Newly added code block & status group are flagged as newly inserted
        #expect(r2.insertedBlockIDs.contains(r2.blocks[2].id))
        #expect(r2.insertedBlockIDs.contains(r2.blocks[3].id))
        #expect(r2.didAppendOrGrowTail)

        let poll3 = ReaderFormatter.format("""
        ❯ 请帮我排查一下卡顿原因

        我先看下 Reader 的实现，发现三个问题：

        ```swift
        struct Demo {
            let a = 1
            let b = 2
        }
        ```

        ○ Working... (3s • esc to interrupt)
        """)

        let r3 = ReaderStreamReconciler.reconcile(previous: r2.blocks, next: poll3)
        #expect(r3.blocks.count == 4)
        // Paragraph stays identical -> LCS keeps carried-over ID from poll1!
        #expect(r3.blocks[1].id == poll1[1].id)
        // Growing code block & ticking status group keep their IDs from r2 (zero blinking!)
        #expect(r3.blocks[2].id == r2.blocks[2].id)
        #expect(r3.blocks[3].id == r2.blocks[3].id)
        #expect(r3.insertedBlockIDs.isEmpty)
        #expect(r3.didAppendOrGrowTail)
        #expect(!r3.mutatedTailBlockIDs.contains(poll1[1].id))
        #expect(r3.mutatedTailBlockIDs.contains(r3.blocks[2].id))
        #expect(r3.mutatedTailBlockIDs.contains(r3.blocks[3].id))
    }

    @Test("ReaderStreamReconciler excludes unchanged middle blocks from mutatedTailBlockIDs even when tail updates")
    func reconcileNeverMarksMiddleBlocksAsMutatedTail() {
        let before = ReaderFormatter.format("""
        第一段历史内容。

        第二段中间内容。

        第三段中间内容。

        末尾输出。
        """)
        let after = ReaderFormatter.format("""
        第一段历史内容。

        第二段中间内容。

        第三段中间内容。

        末尾输出，又追加了一些字。
        """)
        let result = ReaderStreamReconciler.reconcile(previous: before, next: after)
        #expect(result.blocks.count == 4)
        #expect(!result.mutatedTailBlockIDs.contains(result.blocks[0].id))
        #expect(!result.mutatedTailBlockIDs.contains(result.blocks[1].id))
        #expect(!result.mutatedTailBlockIDs.contains(result.blocks[2].id))
        #expect(result.mutatedTailBlockIDs == Set([result.blocks[3].id]))
    }

    @Test("ReaderStreamReconciler suppresses entrance fade on echoed userPrompt replacing optimistic bubble")
    func reconcileSuppressesEchoedPromptEntrance() {
        let before = ReaderFormatter.format("历史回复内容。")
        let after = ReaderFormatter.format("""
        历史回复内容。

        ❯ 帮我修复回复跳变问题
        """)

        let result = ReaderStreamReconciler.reconcile(
            previous: before,
            next: after,
            suppressedPromptProbe: "帮我修复回复跳变问题"
        )
        #expect(result.blocks.count == 2)
        #expect(result.blocks[0].id == before[0].id)
        #expect(!result.insertedBlockIDs.contains(result.blocks[1].id))
    }

    @Test("ReaderFormatter does not misclassify an unfinished streaming line at EOF after a divider as a heading")
    func unfinishedLineAtEOFNotHeading() {
        let streaming = """
        第一段。

        ──────
        接下来的修改方案
        """
        let blocks = ReaderFormatter.format(streaming)
        let hasHeading = blocks.contains {
            if case .heading = $0 { return true }
            return false
        }
        #expect(!hasHeading)
    }

    @Test("ReaderFormatter parses wrapped multi-line TUI box-drawing tables with wrapped separators and mid-word cell reflow")
    func parseWrappedMultiLineTUITable() {
        let raw = """
         路线           │ 代表项目       │ 核心机制        │ 优点           │ 代价 / 失败条件
        ───────────────────────────────┼────────────────────────────────────────
        ──────┼────────────────────────────────────────────────────
        ──────────┼────────────────────────────────────
         A.            │ Apple         │ 输入栏作为 VC    │ 一次性根治：    │ 需要妥善处理页面
         inputAccesso  │ Messages、Si  │ 的              │ 键盘/输入栏/   │ push/pop、弹
         ryView +      │ gnal-         │ inputAccessor   │ 消息列表三者    │ Sheet 时的
         全屏           │ iOS、Message  │ yView；消息列   │ 物理 1:1       │ canBecomeFirst
         UICollection  │ Kit（InputBa  │ 表全屏          │ 同步；支持原生  │ Responder 交接
         View（推荐）   │ rAccessoryVi  │ UICollectionV   │ 交互下拉收     │
                       │ ew）、Stream  │ iew（Cell 用    │ 键盘；横竖屏   │
                       │ Chat UIKit    │ iOS 16+         │ 与前后台不会   │
                       │               │ UIHostingConf   │ 状态漂移       │
                       │               │ iguration       │               │
                       │               │ 嵌现有          │               │
                       │               │ SwiftUI         │               │
                       │               │ 块），靠 KVO    │               │
         B. 全屏        │ ChatLayout（  │ 不用            │ 没有           │ 交互式下拉收
         UICollection  │ ekazaev/Chat  │ UIKeyboardLav   │ firstResponder │ 键盘没法粘手
        """

        let blocks = ReaderFormatter.format(raw)

        // Must emit exactly 1 structured .table and zero stray .divider blocks.
        let dividers = blocks.filter { if case .divider = $0 { return true }; return false }
        #expect(dividers.isEmpty)

        let tables = blocks.compactMap { block -> ([String], [[String]])? in
            if case .table(_, let headers, let rows) = block { return (headers, rows) }
            return nil
        }
        #expect(tables.count == 1)
        guard let (headers, rows) = tables.first else { return }

        #expect(headers == ["路线", "代表项目", "核心机制", "优点", "代价 / 失败条件"])
        #expect(rows.count == 2)

        // Row A: verify mid-word wraps & CamelCase joins are restored cleanly.
        #expect(rows[0][0] == "A. inputAccessoryView + 全屏 UICollectionView（推荐）")
        #expect(rows[0][1].contains("Apple Messages"))
        #expect(rows[0][1].contains("Signal-iOS"))
        #expect(rows[0][1].contains("MessageKit（InputBarAccessoryView）"))
        #expect(rows[0][1].contains("Stream Chat UIKit"))
        #expect(rows[0][2].contains("inputAccessoryView"))
        #expect(rows[0][2].contains("UICollectionView"))
        #expect(rows[0][2].contains("UIHostingConfiguration"))
        #expect(rows[0][3].contains("键盘/输入栏/消息列表三者"))
        #expect(rows[0][4].contains("canBecomeFirstResponder 交接"))

        // Row B: verify clean row split after empty col-0 lines and reflowed continuation.
        #expect(rows[1][0] == "B. 全屏 UICollection")
        #expect(rows[1][1] == "ChatLayout（ekazaev/Chat")
        #expect(rows[1][2] == "不用 UIKeyboardLav")
        #expect(rows[1][3] == "没有 firstResponder")
        #expect(rows[1][4] == "交互式下拉收键盘没法粘手")
    }

    @Test("ReaderFormatter parses Markdown pipe tables while keeping surrounding prose intact")
    func parseMarkdownPipeTable() {
        let raw = """
        比较结果如下：

        | Route | Framework | Pros |
        | :--- | :---: | ---: |
        | A | MessageKit | Native 1:1 |
        | B | ChatLayout | Flexible \\| Fast |

        结论：选 A。
        """

        let blocks = ReaderFormatter.format(raw)
        let tables = blocks.compactMap { block -> ([String], [[String]])? in
            if case .table(_, let headers, let rows) = block { return (headers, rows) }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].0 == ["Route", "Framework", "Pros"])
        #expect(tables[0].1 == [
            ["A", "MessageKit", "Native 1:1"],
            ["B", "ChatLayout", "Flexible | Fast"],
        ])

        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(paragraphs == ["比较结果如下：", "结论：选 A。"])
    }

    @Test("ReaderFormatter preserves single-line box tables and falls back to codeBlock for 1-column box diagrams")
    func parseBorderedAndSingleLineBoxTables() {
        let raw = """
        ┌──────┬───────┐
        │ Key  │ Value │
        ├──────┼───────┤
        │ foo  │ bar   │
        │ baz  │ qux   │
        └──────┴───────┘

        ┌──────────────┐
        │ Single Box   │
        └──────────────┘
        """
        let blocks = ReaderFormatter.format(raw)
        let tables = blocks.compactMap { block -> ([String], [[String]])? in
            if case .table(_, let headers, let rows) = block { return (headers, rows) }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].0 == ["Key", "Value"])
        #expect(tables[0].1 == [["foo", "bar"], ["baz", "qux"]])

        let codeBlocks = blocks.compactMap { block -> String? in
            if case .codeBlock(_, let text) = block { return text }
            return nil
        }
        #expect(codeBlocks.count == 1)
        #expect(codeBlocks[0].contains("Single Box"))
    }

    @Test("ReaderFormatter parses multi-subagent TUI blocks and ReaderStreamReconciler preserves IDs across live status transitions")
    func parseSubagentGroupAndReconcileStatusUpdates() {
        let poll1Raw = """
        ● Running 3 subagents...
        ├─ ⠋ UIKit Chat Core Architect (collie-engineer) · running — creating TEChatContainerView.swift
        │  ⎿ Read 4 files
        ├─ ✓ Reader Table Parser · completed — updated ReaderFormatter.swift
        │  ⎿ Added table & subagent parsers
        └─ ✗ Test Runner · failed — 1 assertion failed
           ⎿ xcodebuild test exited 65

        正在汇总结果...
        """

        let poll1 = ReaderFormatter.format(poll1Raw)
        let groups1 = poll1.compactMap { block -> (Int, [ReaderSubagentItem])? in
            if case .subagentGroup(let id, let agents) = block { return (id, agents) }
            return nil
        }
        #expect(groups1.count == 1)
        let agents1 = groups1[0].1
        #expect(agents1.count == 3)

        #expect(agents1[0].name == "UIKit Chat Core Architect")
        #expect(agents1[0].role == "collie-engineer")
        #expect(agents1[0].status == .running)
        #expect(agents1[0].summary == "creating TEChatContainerView.swift")
        #expect(agents1[0].steps == ["Read 4 files"])

        #expect(agents1[1].name == "Reader Table Parser")
        #expect(agents1[1].status == .completed)
        #expect(agents1[1].summary == "updated ReaderFormatter.swift")
        #expect(agents1[1].steps == ["Added table & subagent parsers"])

        #expect(agents1[2].name == "Test Runner")
        #expect(agents1[2].status == .failed)
        #expect(agents1[2].summary == "1 assertion failed")
        #expect(agents1[2].steps == ["xcodebuild test exited 65"])

        // Poll 2: first subagent transitions running -> completed and appends a step; paragraph below stays.
        let poll2Raw = """
        ● Running 3 subagents...
        ├─ ✓ UIKit Chat Core Architect (collie-engineer) · completed — created TEChatContainerView.swift
        │  ⎿ Read 4 files
        │  ⎿ Wrote TEChatContainerView.swift
        ├─ ✓ Reader Table Parser · completed — updated ReaderFormatter.swift
        │  ⎿ Added table & subagent parsers
        └─ ✗ Test Runner · failed — 1 assertion failed
           ⎿ xcodebuild test exited 65

        正在汇总结果...
        """

        let poll2 = ReaderFormatter.format(poll2Raw)
        let reconciled = ReaderStreamReconciler.reconcile(previous: poll1, next: poll2)

        #expect(reconciled.blocks.count == 2)
        // Subagent group is NOT at the tail (paragraph is anchored below it), yet keeps its exact ID!
        #expect(reconciled.blocks[0].id == poll1[0].id)
        #expect(reconciled.blocks[1].id == poll1[1].id)
        #expect(reconciled.insertedBlockIDs.isEmpty)

        if case .subagentGroup(_, let updatedAgents) = reconciled.blocks[0] {
            #expect(updatedAgents[0].id == agents1[0].id)
            #expect(updatedAgents[0].status == .completed)
            #expect(updatedAgents[0].steps == ["Read 4 files", "Wrote TEChatContainerView.swift"])
        } else {
            Issue.record("Expected first reconciled block to be .subagentGroup")
        }

        // Also verify direct Agent(...)/Explore(...) calls group cleanly without being hijacked as tables.
        let directRaw = """
        ● Agent(Audit SSH reconnect pipeline)
          ⎿ Read 3 files
          └─ Completed in 14.2s
        ⠋ Explore(Find keyboard container references)
          ⎿ Searching Collie/Sources
        """
        let directBlocks = ReaderFormatter.format(directRaw)
        let directGroups = directBlocks.compactMap { block -> [ReaderSubagentItem]? in
            if case .subagentGroup(_, let agents) = block { return agents }
            return nil
        }
        #expect(directGroups.count == 1)
        #expect(directGroups[0].count == 2)
        #expect(directGroups[0][0].name == "Audit SSH reconnect pipeline")
        #expect(directGroups[0][0].status == .completed)
        #expect(directGroups[0][0].steps == ["Read 3 files", "Completed in 14.2s"])
        #expect(directGroups[0][1].name == "Find keyboard container references")
        #expect(directGroups[0][1].role == "Explore")
        #expect(directGroups[0][1].status == .running)
    }

    @Test("ReaderStreamReconciler preserves table ID while rows stream in")
    func reconcileStreamingTableRows() {
        let poll1 = ReaderFormatter.format("""
        | Route | Framework |
        | --- | --- |
        | A | MessageKit |
        """)
        let poll2 = ReaderFormatter.format("""
        | Route | Framework |
        | --- | --- |
        | A | MessageKit |
        | B | ChatLayout |
        """)

        let result = ReaderStreamReconciler.reconcile(previous: poll1, next: poll2)
        #expect(result.blocks.count == 1)
        #expect(result.blocks[0].id == poll1[0].id)
        #expect(result.insertedBlockIDs.isEmpty)
        #expect(result.didAppendOrGrowTail)
    }

    @MainActor
    @Test("TEChatContainerViewController mounts dock synchronously on Frame 0 and keeps it anchored across keyboard open/dismiss")
    func keyboardDismissKeepsDockOnScreen() async throws {
        final class TextViewBox {
            var textView: UITextView?
        }
        struct DockTextView: UIViewRepresentable {
            let box: TextViewBox
            func makeUIView(context: Context) -> UITextView {
                let tv = UITextView()
                tv.font = .systemFont(ofSize: 16)
                box.textView = tv
                return tv
            }
            func updateUIView(_ uiView: UITextView, context: Context) {}
        }

        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else {
            return
        }
        let previousRoot = window.rootViewController
        defer {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }

        let box = TextViewBox()
        let hostParent = UIViewController()
        let chatVC = TEChatContainerViewController(
            isReaderMode: true,
            isLoadingEmpty: false,
            blocks: [],
            insertedBlockIDs: [],
            liveRevealBlockIDs: [],
            liveRevealDeadline: 0,
            pendingOutgoingText: nil,
            streamRevision: 0,
            scrollToBottomToken: 0,
            isModalPresented: false,
            onNearBottomChanged: { _ in },
            onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onRefresh: {},
            onTapReaderBackground: {},
            readerHeader: EmptyView(),
            emptyState: EmptyView(),
            blockRow: { _, _, _ in EmptyView() },
            pendingBubble: { _ in EmptyView() },
            terminalContent: EmptyView(),
            overlay: EmptyView(),
            dock: DockTextView(box: box).frame(height: 100)
        )

        hostParent.addChild(chatVC)
        hostParent.view.addSubview(chatVC.view)
        chatVC.view.frame = hostParent.view.bounds
        chatVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        chatVC.didMove(toParent: hostParent)

        window.rootViewController = hostParent
        window.makeKeyAndVisible()
        hostParent.view.layoutIfNeeded()

        // Frame 0 invariant: dock is already a live subview inside chatVC.view before any viewDidAppear delay,
        // anchored cleanly at the bottom edge so push/pop transitions move it 1:1 with the page.
        #expect(chatVC.dockContainerView.superview === chatVC.view)
        #expect(chatVC.dockContainerView.bounds.height >= 100)
        #expect(abs(chatVC.dockContainerView.frame.maxY - chatVC.view.bounds.maxY) <= 1.0)
        #expect(chatVC.currentKeyboardOverlap == 0)

        try await Task.sleep(for: .milliseconds(150))
        guard let textView = box.textView else {
            Issue.record("Dock UITextView did not mount")
            return
        }

        // Simulate keyboard opening via keyboardWillChangeFrame (330pt keyboard height)
        let screenBounds = window.bounds
        let simulatedKeyboardFrame = CGRect(x: 0, y: screenBounds.height - 330, width: screenBounds.width, height: 330)
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: simulatedKeyboardFrame,
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
                UIResponder.keyboardAnimationCurveUserInfoKey: UInt(7),
            ]
        )
        chatVC.view.layoutIfNeeded()
        #expect(chatVC.currentKeyboardOverlap >= 328)
        #expect(chatVC.dockContainerView.frame.maxY <= chatVC.view.bounds.maxY - 328)

        // Dismiss keyboard: dock returns smoothly to bottom edge (0pt overlap) and never leaves chatVC.view.
        textView.becomeFirstResponder()
        _ = chatVC.dismissKeyboardKeepingDock()
        NotificationCenter.default.post(
            name: UIResponder.keyboardWillHideNotification,
            object: nil,
            userInfo: [
                UIResponder.keyboardFrameEndUserInfoKey: CGRect(x: 0, y: screenBounds.height, width: screenBounds.width, height: 330),
                UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
                UIResponder.keyboardAnimationCurveUserInfoKey: UInt(7),
            ]
        )
        chatVC.view.layoutIfNeeded()
        #expect(chatVC.dockContainerView.superview === chatVC.view)
        #expect(chatVC.currentKeyboardOverlap == 0)
        #expect(abs(chatVC.dockContainerView.frame.maxY - chatVC.view.bounds.maxY) <= 1.0)
    }

    @MainActor
    @Test("TEChatContainerViewController scrolls rapidly across 60 mixed ReaderBlockRow cells without UICollectionView recursion crash")
    func rapidScrollStressDoesNotCrash() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else {
            return
        }
        let previousRoot = window.rootViewController
        defer {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }

        var blocks: [ReaderBlock] = []
        for i in 0..<12 {
            blocks.append(.userPrompt(id: 1000 + i * 10, text: "Prompt \(i): 请检查 ~/Documents/workspace/collie/Collie/Sources/Terminal/TEChatContainerView.swift 里的布局与表格渲染。"))
            blocks.append(.statusGroup(id: 1001 + i * 10, steps: [
                ReaderStatusStep(id: 1, icon: "●", text: "Read TEChatContainerView.swift"),
                ReaderStatusStep(id: 2, icon: "●", text: "Ran xcodebuild test (24 tests passed)"),
            ]))
            blocks.append(.heading(id: 1002 + i * 10, level: 2, text: "Section \(i): 架构复盘"))
            blocks.append(.paragraph(id: 1003 + i * 10, text: "这是一段较长的中文与英文混合测试段落，用来模拟真实 Agent 输出在窄屏上的多行折行、内联代码 `TEChatContainerViewController`、路径 `/tmp/collie-uploads/photo-1795539869.jpg` 以及链接 https://example.com/test/\(i) 的真实高度变化。"))
            blocks.append(.bulletItem(id: 1004 + i * 10, marker: "•", indentLevel: 0, text: "关键不变量：保持 `UICollectionView` 全高不缩框，并在快速上下滑动时绝不触发 `_updateVisibleCellsNow:` 递归崩溃。"))
            blocks.append(.codeBlock(id: 1005 + i * 10, text: """
            func testScrollStress_\(i)() {
                let veryLongHorizontalLine = "abcdefghijklmnopqrstuvwxyz_0123456789_ABCDEFGHIJKLMNOPQRSTUVWXYZ_0123456789"
                for step in 0..<20 {
                    print(veryLongHorizontalLine, step)
                }
            }
            """))
            blocks.append(.table(
                id: 1006 + i * 10,
                headers: ["方案", "开源代表", "核心机制", "横竖屏/切后台抗性"],
                rows: [
                    ["路线 A", "MessageKit / Signal", "inputAccessoryView + UICollectionView", "原生支持 1:1 跟手"],
                    ["路线 B", "Telegram / ChatLayout", "Pinned Subview + Stateless Keyboard Tracking", "零延迟、永不消失"],
                ]
            ))
            blocks.append(.subagentGroup(id: 1007 + i * 10, agents: [
                ReaderSubagentItem(id: "a-\(i)", name: "UIKit Architect", role: "collie-engineer", status: .completed, summary: "Done", steps: ["Read 4 files", "Edited 2 files"]),
                ReaderSubagentItem(id: "b-\(i)", name: "Table Parser", role: "collie-engineer", status: .running, summary: "Parsing TUI tables", steps: ["Scanned ReaderFormatter.swift"]),
            ]))
            blocks.append(.divider(id: 1008 + i * 10))
        }

        let hostParent = UIViewController()
        let chatVC = TEChatContainerViewController(
            isReaderMode: true,
            isLoadingEmpty: false,
            blocks: blocks,
            insertedBlockIDs: [],
            liveRevealBlockIDs: [],
            liveRevealDeadline: 0,
            pendingOutgoingText: nil,
            streamRevision: 1,
            scrollToBottomToken: 0,
            isModalPresented: false,
            onNearBottomChanged: { _ in },
            onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onRefresh: {},
            onTapReaderBackground: {},
            readerHeader: Text("HEADER").padding(8),
            emptyState: EmptyView(),
            blockRow: { block, isFresh, isLive in
                ReaderBlockRow(
                    block: block,
                    isNewlyInserted: isFresh,
                    allowLiveReveal: isLive,
                    onCopyCode: { _ in },
                    onCopyTable: { _ in }
                )
                .equatable()
            },
            pendingBubble: { _ in EmptyView() },
            terminalContent: EmptyView(),
            overlay: EmptyView(),
            dock: Text("DOCK").frame(height: 110)
        )

        hostParent.addChild(chatVC)
        hostParent.view.addSubview(chatVC.view)
        chatVC.view.frame = hostParent.view.bounds
        chatVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        chatVC.didMove(toParent: hostParent)

        window.rootViewController = hostParent
        window.makeKeyAndVisible()
        hostParent.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        func findTableView(in root: UIView) -> UITableView? {
            if let tv = root as? UITableView { return tv }
            for s in root.subviews {
                if let found = findTableView(in: s) { return found }
            }
            return nil
        }
        guard let tv = findTableView(in: chatVC.view) else {
            Issue.record("UITableView not found")
            return
        }

        // Guard critical iOS 26/27 touch-responsiveness & zero-jitter invariants:
        // 1. Implicit self-sizing invalidation stays disabled so EventDispatch never drops touches.
        // 2. Table safeAreaInsets stays zero so UIHostingConfiguration cells never pick up transient 34pt
        //    Home-bar padding while scrolling.
        #expect(tv.selfSizingInvalidation == .disabled)
        #expect(tv.contentInset.top == 0)
        #expect(tv.safeAreaInsets == .zero)
        #expect(tv.insetsContentViewsToSafeArea == false)

        // Rapidly sweep from bottom to top and back down across all 108 mixed rows and verify
        // pre-measured exact row heights keep contentSize stable (zero reverse-jitter drift).
        let initialContentHeight = tv.contentSize.height
        let maxY = max(0, initialContentHeight - tv.bounds.height + tv.contentInset.bottom)
        let steps = 28
        for i in 0...steps {
            let y = maxY * CGFloat(steps - i) / CGFloat(steps)
            tv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            tv.layoutIfNeeded()
        }
        for i in 0...steps {
            let y = maxY * CGFloat(i) / CGFloat(steps)
            tv.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            tv.layoutIfNeeded()
        }
        #expect(tv.numberOfRows(inSection: 0) == blocks.count + 1)
        #expect(abs(tv.contentSize.height - initialContentHeight) <= 12)
    }

    @Test("ReaderFormatter folds '... N more actions ...' into statusGroup, strips ctrl+o hints, and classifies Ran as RUN")
    func statusGroupCompactionAndHints() {
        let raw = """
        ... 2 more actions (1 read, 1 command) ...
        ● Ran (xcodebuild -workspace Collie.xcworkspace) (ctrl+o to expand)
        ● Editing 1 file (TEChatContainerView.swift) (ctrl+...

        正在检查结果。
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 2)
        if case .statusGroup(_, let steps) = blocks[0] {
            #expect(steps.count == 3)
            #expect(steps[0].text == "2 more actions (1 read, 1 command)")
            #expect(steps[1].text == "Ran (xcodebuild -workspace Collie.xcworkspace)")
            #expect(steps[2].text == "Editing 1 file (TEChatContainerView.swift)")
            #expect(ReaderStepCategory.classify(steps[0].text).badge == "MORE")
            #expect(ReaderStepCategory.classify(steps[1].text).badge == "RUN")
            #expect(ReaderStepCategory.classify(steps[2].text).badge == "EDIT")
        } else {
            Issue.record("Expected first block to be .statusGroup")
        }
    }

    @MainActor
    @Test("Overlay passthrough never swallows mid-scroll touches when floating jump button appears")
    func overlayPassthroughAllowsMidScrollTouches() throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else {
            return
        }
        let previousRoot = window.rootViewController
        defer {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }

        let overlayView = ZStack(alignment: .top) {
            Color.clear.allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomTrailing) {
            Button("LIVE") {}
                .frame(width: 64, height: 30)
                .padding(.trailing, 16)
                .padding(.bottom, 10)
        }

        let hostParent = UIViewController()
        let chatVC = TEChatContainerViewController(
            isReaderMode: true,
            isLoadingEmpty: false,
            blocks: [.paragraph(id: 1, text: "Hello")],
            insertedBlockIDs: [],
            liveRevealBlockIDs: [],
            liveRevealDeadline: 0,
            pendingOutgoingText: nil,
            streamRevision: 1,
            scrollToBottomToken: 0,
            isModalPresented: false,
            overlayHitState: TEOverlayHitState(hasBottomTrailingJumpButton: true),
            onNearBottomChanged: { _ in },
            onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onRefresh: {},
            onTapReaderBackground: {},
            readerHeader: EmptyView(),
            emptyState: EmptyView(),
            blockRow: { _, _, _ in Text("Row") },
            pendingBubble: { _ in EmptyView() },
            terminalContent: EmptyView(),
            overlay: overlayView,
            dock: Text("DOCK").frame(height: 110)
        )

        hostParent.addChild(chatVC)
        hostParent.view.addSubview(chatVC.view)
        chatVC.view.frame = hostParent.view.bounds
        chatVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        chatVC.didMove(toParent: hostParent)

        window.rootViewController = hostParent
        window.makeKeyAndVisible()
        hostParent.view.layoutIfNeeded()

        // Touch in the center of the message list MUST hit the UITableView (NOT the overlay host!)
        let midPoint = CGPoint(x: chatVC.view.bounds.midX, y: chatVC.view.bounds.midY - 60)
        let hitView = chatVC.view.hitTest(midPoint, with: nil)
        let isInsideTable = hitView.map { v in
            var cur: UIView? = v
            while let c = cur {
                if c is UITableView { return true }
                cur = c.superview
            }
            return false
        } ?? false
        #expect(isInsideTable)
    }

    @Test("ReaderFormatter strips TUI blockquote vertical rails cleanly across hard-wrapped lines")
    func stripTUIBlockquoteRails() {
        let raw = """
          │ 边界说明：模拟器可以 100% 闭环验证真实 SSH
          │
          轮询、流式排版、表格/状态卡、列表滚动和触控；但微信输入法、蜂
          │ 窝/Tailscale 切网以及真机系统行为差异
          │
          最终仍需在真机上做最后一次复核
          │ 。
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 1)
        if case .blockquote(_, let text) = blocks[0] {
            #expect(!text.contains("│"))
            #expect(text.contains("边界说明：模拟器可以 100% 闭环验证真实 SSH"))
            #expect(text.contains("蜂窝/Tailscale"))
            #expect(text.hasSuffix("复核。"))
        } else {
            Issue.record("Expected single .blockquote block for TUI blockquote")
        }
    }

    @Test("ReaderBlock.plainCopyText and turnCopyText extract clean block and full-turn copy strings")
    func readerBlockAndTurnCopyExtraction() {
        let blocks: [ReaderBlock] = [
            .userPrompt(id: 1, text: "第一问"),
            .paragraph(id: 2, text: "第一轮回复"),
            .userPrompt(id: 3, text: "请总结改动"),
            .statusGroup(id: 4, steps: [
                ReaderStatusStep(id: 1, icon: "●", text: "Read TEChatContainerView.swift"),
                ReaderStatusStep(id: 2, icon: "●", text: "Ran xcodebuild test"),
            ]),
            .heading(id: 5, level: 2, text: "改动清单"),
            .bulletItem(id: 6, marker: "•", indentLevel: 0, text: "支持长按复制"),
            .table(id: 7, headers: ["模块", "状态"], rows: [["Reader", "OK"]]),
            .divider(id: 8),
            .codeBlock(id: 9, text: "let x = 42"),
            .userPrompt(id: 10, text: "下一轮提问"),
            .paragraph(id: 11, text: "下一轮回复"),
        ]

        #expect(blocks[2].plainCopyText == "请总结改动")
        #expect(blocks[5].plainCopyText == "• 支持长按复制")
        #expect(blocks[6].plainCopyText == "| 模块 | 状态 |\n| --- | --- |\n| Reader | OK |")
        #expect(blocks[7].plainCopyText == "")

        // Pressing on a content block copies the entire turn between prompt 3 and prompt 10, excluding status noise.
        let turnFromHeading = ReaderBlock.turnCopyText(aroundBlockID: 5, in: blocks)
        #expect(!turnFromHeading.contains("第一轮回复"))
        #expect(!turnFromHeading.contains("下一轮回复"))
        #expect(!turnFromHeading.contains("Read TEChatContainerView.swift"))
        #expect(turnFromHeading.contains("改动清单"))
        #expect(turnFromHeading.contains("• 支持长按复制"))
        #expect(turnFromHeading.contains("| Reader | OK |"))
        #expect(turnFromHeading.contains("let x = 42"))

        // Pressing on a statusGroup includes tool steps in that turn.
        let turnFromStatus = ReaderBlock.turnCopyText(aroundBlockID: 4, in: blocks)
        #expect(turnFromStatus.contains("Read TEChatContainerView.swift"))
        #expect(turnFromStatus.contains("改动清单"))

        // Pressing on a userPrompt copies only that prompt.
        #expect(ReaderBlock.turnCopyText(aroundBlockID: 3, in: blocks) == "请总结改动")
    }

    @MainActor
    @Test("TerminalSessionController history window steps and buffer-start detection work accurately")
    func readerHistoryWindowProgression() {
        #expect(TerminalSessionController.nextReaderLineWindow(after: 320) == 700)
        #expect(TerminalSessionController.nextReaderLineWindow(after: 700) == 1200)
        #expect(TerminalSessionController.nextReaderLineWindow(after: 1200) == 2000)
        #expect(TerminalSessionController.nextReaderLineWindow(after: 2000) == nil)

        #expect(TerminalSessionController.rawLineCount(in: "") == 0)
        #expect(TerminalSessionController.rawLineCount(in: "a\nb\nc\n") == 3)
        #expect(TerminalSessionController.rawLineCount(in: "a\nb") == 2)

        // Requested 1200 lines, herdr returned 999 -> buffer start reached.
        #expect(TerminalSessionController.reachedHistoryStart(
            requestedLines: 1200,
            loadedLines: 999,
            previousLoadedLines: 700,
            previousFirstContentKey: "p:mid",
            currentFirstContentKey: "p:start"
        ))
        // Requested 700 lines, got 699 -> still full window, more history may exist.
        #expect(!TerminalSessionController.reachedHistoryStart(
            requestedLines: 700,
            loadedLines: 699,
            previousLoadedLines: 319,
            previousFirstContentKey: "p:late",
            currentFirstContentKey: "p:mid"
        ))
        // Requested larger window but line count & top block stayed identical -> buffer start reached.
        #expect(TerminalSessionController.reachedHistoryStart(
            requestedLines: 1200,
            loadedLines: 1195,
            previousLoadedLines: 1195,
            previousFirstContentKey: "p:same",
            currentFirstContentKey: "p:same"
        ))
    }

    @MainActor
    @Test("TEChatContainerViewController preserves reading position when earlier history blocks are prepended")
    func prependEarlierHistoryPreservesScrollAnchor() async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else {
            return
        }
        let previousRoot = window.rootViewController
        defer {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }

        let recentBlocks: [ReaderBlock] = (20..<45).map { i in
            .paragraph(id: 2000 + i, text: "Recent block \(i): 这是一段用于验证历史前插锚点稳定的段落文本，确保顶部加载旧消息后阅读位置不跳回底部。")
        }

        let hostParent = UIViewController()
        let chatVC = TEChatContainerViewController(
            isReaderMode: true,
            isLoadingEmpty: false,
            blocks: recentBlocks,
            insertedBlockIDs: [],
            liveRevealBlockIDs: [],
            liveRevealDeadline: 0,
            pendingOutgoingText: nil,
            streamRevision: 1,
            historyRevision: 1,
            scrollToBottomToken: 0,
            isModalPresented: false,
            onNearBottomChanged: { _ in },
            onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onRefresh: {},
            onTapReaderBackground: {},
            readerHeader: Text("HEADER").frame(height: 60),
            emptyState: EmptyView(),
            blockRow: { block, _, _ in
                ReaderBlockRow(
                    block: block,
                    isNewlyInserted: false,
                    allowLiveReveal: false,
                    onCopyCode: { _ in },
                    onCopyTable: { _ in }
                )
                .equatable()
            },
            pendingBubble: { _ in EmptyView() },
            terminalContent: EmptyView(),
            overlay: EmptyView(),
            dock: Text("DOCK").frame(height: 110)
        )

        hostParent.addChild(chatVC)
        hostParent.view.addSubview(chatVC.view)
        chatVC.view.frame = hostParent.view.bounds
        chatVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        chatVC.didMove(toParent: hostParent)

        window.rootViewController = hostParent
        window.makeKeyAndVisible()
        hostParent.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(150))

        func findTableView(in root: UIView) -> UITableView? {
            if let tv = root as? UITableView { return tv }
            for s in root.subviews {
                if let found = findTableView(in: s) { return found }
            }
            return nil
        }
        guard let tv = findTableView(in: chatVC.view) else {
            Issue.record("UITableView not found")
            return
        }

        // Scroll to the very top of the initial window so recentBlocks[0] (row 1) is the first visible block.
        tv.setContentOffset(.zero, animated: false)
        tv.layoutIfNeeded()
        let anchorRowBefore = IndexPath(row: 1, section: 0)
        let anchorScreenYBefore = tv.rectForRow(at: anchorRowBefore).minY - tv.contentOffset.y

        // Prepend 20 older history blocks above recentBlocks.
        let olderBlocks: [ReaderBlock] = (0..<20).map { i in
            .paragraph(id: 2000 + i, text: "Older history block \(i): 这是通过顶部下拉加载出来的更早历史对话内容。")
        }
        let combinedBlocks = olderBlocks + recentBlocks

        chatVC.applyUpdate(
            isReaderMode: true,
            isLoadingEmpty: false,
            blocks: combinedBlocks,
            insertedBlockIDs: [],
            liveRevealBlockIDs: [],
            liveRevealDeadline: 0,
            pendingOutgoingText: nil,
            streamRevision: 1,
            historyRevision: 2,
            scrollToBottomToken: 0,
            isModalPresented: false,
            onNearBottomChanged: { _ in },
            onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onRefresh: {},
            onTapReaderBackground: {},
            readerHeader: Text("HEADER").frame(height: 60),
            emptyState: EmptyView(),
            blockRow: { block, _, _ in
                ReaderBlockRow(
                    block: block,
                    isNewlyInserted: false,
                    allowLiveReveal: false,
                    onCopyCode: { _ in },
                    onCopyTable: { _ in }
                )
                .equatable()
            },
            pendingBubble: { _ in EmptyView() },
            terminalContent: EmptyView(),
            overlay: EmptyView(),
            dock: Text("DOCK").frame(height: 110)
        )
        tv.layoutIfNeeded()

        // The original top block shifted from row 1 -> row 21, and contentOffset.y shifted by exact prepended height
        // so its screen Y remains pixel-locked (<= 2pt tolerance) with older history smoothly waiting above!
        let anchorRowAfter = IndexPath(row: 1 + olderBlocks.count, section: 0)
        let anchorScreenYAfter = tv.rectForRow(at: anchorRowAfter).minY - tv.contentOffset.y
        #expect(tv.contentOffset.y > 400)
        #expect(abs(anchorScreenYAfter - anchorScreenYBefore) <= 2.0)
    }

    // MARK: - Multi-Agent (`agy` + `codex`) TUI Parsing, Key Navigation & Reconciler Tests

    @Test("ReaderFormatter parses agy startup banner with block logo, version, metadata, and ┃ callout while stripping shell echo and bottom chrome")
    func parseAgyStartupBannerAndCallout() {
        let raw = """
        dev@dev-mac collie % agy --enter
        dev@dev-mac collie % agy

              ▄▀▀▄        Antigravity CLI 1.5.16
             ▀▀▀▀▀▀       dev@example.com (Google AI Ultra)
            ▀▀▀▀▀▀▀▀      Gemini 4 Neon (High)
           ▄▀▀    ▀▀▄     ~/Documents/workspace/collie
          ▄▀▀      ▀▀▄


         ┃ Introducing Gemini 4 Neon
         ┃ Our best balance of intelligence, cost, and latency. Get building today with Neon.
         ┃ esc to dismiss
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        > Auto mode: edits & safe commands auto-approved (shift+tab to cycle)
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ? for shortcuts                                                                                                               auto · Gemini 4 Neon · high
        """

        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 1)

        guard case .sessionBanner(_, let banner) = blocks.first else {
            Issue.record("Expected single .sessionBanner block, got \(blocks)")
            return
        }
        #expect(banner.brand == "Antigravity CLI")
        #expect(banner.version == "1.5.16")
        #expect(banner.logoLines.count == 5)
        #expect(banner.metadata == [
            "dev@example.com (Google AI Ultra)",
            "Gemini 4 Neon (High)",
            "~/Documents/workspace/collie",
        ])
        #expect(banner.noticeTitle == "Introducing Gemini 4 Neon")
        #expect(banner.noticeBody == "Our best balance of intelligence, cost, and latency. Get building today with Neon.")

        let allText = blocks.map(\.plainCopyText).joined(separator: "\n")
        #expect(!allText.contains("esc to dismiss"))
        #expect(!allText.contains("% agy"))
        #expect(!allText.contains("Auto mode:"))
        #expect(!allText.contains("? for shortcuts"))
        #expect(!allText.contains("auto · Gemini 4 Neon · high"))
    }

    @Test("ReaderFormatter parses agy /usage and /context modals into structured .metricPanel blocks with bars, footnotes, sections, and modalActions")
    func parseAgyUsageAndContextMetricPanels() {
        let usageRaw = """
        dev@dev-mac collie % agy

              ▄▀▀▄        Antigravity CLI 1.5.16
             ▀▀▀▀▀▀       dev@example.com (Google AI Ultra)
            ▀▀▀▀▀▀▀▀      Gemini 4 Neon (High)
           ▄▀▀    ▀▀▄     ~/Documents/workspace/collie
          ▄▀▀      ▀▀▄

        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        └ Models & Quota

          Account: dev@example.com

        GEMINI MODELS
          Models within this group: Gemini 4 Neon, Gemini 4 Carbon, Gemini 4 Argon

          Weekly Limit Remaining
            [███████████████████████░░░░░░░░░░░░░░░░░░░░░░░░░░░] 46.73%
            Refreshes in 135h 36m

          Five Hour Limit Remaining
            [█████████████████████████████░░░░░░░░░░░░░░░░░░░░░] 57.45%
            Refreshes in 33m


        CLAUDE AND GPT MODELS
          Models within this group: Claude Opus 5.5, Claude Sonnet 5.5, GPT-OSS 120B

          Weekly Limit Remaining
            [██████████████████████████████████████████████████] 100.00%
            Quota available

          Five Hour Limit Remaining
            [██████████████████████████████████████████████████] 100.00%
            Quota available


          │Within each group, models share a weekly limit and a 5-hour limit. Quota is
          │consumed proportionally to the cost of the tokens.

          ↑/↓ Scroll · pgup/pgdown Page · ctrl+end Bottom · ctrl+home Top · esc Close
                                                                                                                                      auto · Gemini 4 Neon · high
        """

        let usageBlocks = ReaderFormatter.format(usageRaw)
        let usagePanels = usageBlocks.compactMap { block -> ReaderMetricPanel? in
            if case .metricPanel(_, let panel) = block { return panel }
            return nil
        }
        #expect(usagePanels.count == 1)
        if let panel = usagePanels.first {
            #expect(panel.title == "Models & Quota")
            #expect(panel.subtitle == "Account: dev@example.com")
            #expect(panel.sections.count == 2)
            #expect(panel.sections[0].title == "GEMINI MODELS")
            #expect(panel.sections[0].bars.count == 2)
            #expect(panel.sections[0].bars[0].percent == 46.73)
            #expect(panel.sections[0].bars[0].valueText == "46.73%")
            #expect(panel.sections[0].bars[0].detail == "Refreshes in 135h 36m")
            #expect(panel.sections[0].bars[1].percent == 57.45)
            #expect(panel.sections[0].bars[1].valueText == "57.45%")
            #expect(panel.sections[0].bars[1].detail == "Refreshes in 33m")

            #expect(panel.sections[1].title == "CLAUDE AND GPT MODELS")
            #expect(panel.sections[1].bars.count == 2)
            #expect(panel.sections[1].bars[0].percent == 100.0)
            #expect(panel.sections[1].bars[0].valueText == "100.00%")
            #expect(panel.sections[1].bars[0].detail == "Quota available")
            #expect(panel.sections[1].bars[1].percent == 100.0)
            #expect(panel.sections[1].bars[1].valueText == "100.00%")

            #expect(panel.footnote?.contains("Within each group, models share a weekly limit") == true)
            #expect(panel.footnote?.contains("│") == false)
            #expect(panel.modalActions.map(\.label) == ["PGUP", "PGDN", "CLOSE"])
            #expect(panel.modalActions.map(\.keyName) == ["pageup", "pagedown", "esc"])
        }

        let contextRaw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        └ Context Usage
        ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ ◉ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      Gemini 4 Neon (High) · 33.0k/1.0M tokens (3.1%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      Auto-compact at server default
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      To override, set AGY_CLI_AUTO_COMPACT_OVERRIDE (e.g. 800000, 800K, 80%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      Estimated after compaction · updates next turn
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      ◉ User messages: 0 tokens (0.0%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      ◉ Agent responses: 748 tokens (0.1%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      ⛁ System prompt: 4.6k tokens (0.4%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      ⛁ Skills: 13.7k tokens (1.3%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      □ Free space: 1.0M (96.9%)
        □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □ □      ⊠ Checkpoint buffer: 808 tokens (not counted in usage)


        Checkpoints (1) · /rewind
        └ Checkpoint 1 (active, in context): steps 0–3
        System files · auto-loaded
         └ ~/.gemini/skills/
         └ ~/.gemini/antigravity/skills/

        Related: /artifact · /skill · /rewind
          ↑/↓ Scroll · pgup/pgdown Page · ctrl+end Bottom · ctrl+home Top · esc Close
                                                                                                                                      auto · Gemini 4 Neon · high
        """

        let contextBlocks = ReaderFormatter.format(contextRaw)
        #expect(contextBlocks.count == 1)
        guard case .metricPanel(_, let ctxPanel) = contextBlocks.first else {
            Issue.record("Expected single .metricPanel for agy /context, got \(contextBlocks)")
            return
        }
        #expect(ctxPanel.title == "Context Usage")
        #expect(ctxPanel.subtitle == "Gemini 4 Neon (High)")
        #expect(ctxPanel.sections.count == 3)

        let tokenSection = ctxPanel.sections[0]
        #expect(tokenSection.title == "TOKEN BREAKDOWN")
        #expect(tokenSection.bars.count == 1)
        #expect(tokenSection.bars[0].percent == 3.1)
        #expect(tokenSection.bars[0].valueText == "33.0k/1.0M tokens (3.1%)")
        #expect(tokenSection.keyValues.contains { $0.key == "Skills" && $0.value == "13.7k tokens (1.3%)" })
        #expect(tokenSection.keyValues.contains { $0.key == "Free space" && $0.value == "1.0M (96.9%)" })

        let checkpointSection = ctxPanel.sections[1]
        #expect(checkpointSection.title == "Checkpoints (1) · /rewind")
        #expect(checkpointSection.keyValues.count == 1)
        #expect(checkpointSection.keyValues[0].status == .completed)
        #expect(checkpointSection.keyValues[0].value == "steps 0–3")

        let sysFilesSection = ctxPanel.sections[2]
        #expect(sysFilesSection.title == "System files · auto-loaded")
        #expect(sysFilesSection.keyValues.map(\.value) == ["~/.gemini/skills/", "~/.gemini/antigravity/skills/"])

        #expect(ctxPanel.footnote == "Related: /artifact · /skill · /rewind")
        #expect(ctxPanel.modalActions.map(\.label) == ["PGUP", "PGDN", "CLOSE"])
    }

    @Test("ReaderFormatter parses agy /mcp, /model (with Effort slider), /permissions, /config, and /help as .interactivePanel with key navigation and stable reconciler IDs")
    func parseAgyInteractiveModalsAndReconcilerStability() {
        // 1. /mcp
        let mcpRaw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        MCP Servers

        Plugins (~/.gemini/config/plugins)
        >  ✓ XcodeBuildMCP  Tools: build_device, test_device, +27 more
           ✓ context7  [Authed]  Tools: resolve-library-id, query-docs
           ✓ exa  [Auth Needed]  Tools: web_search_exa, web_fetch_exa
           ✗ suno  error: calling "initialize": Unauthorized [Auth Needed]

        Keyboard: ↑/↓ Navigate  enter Actions  esc Exit

                                                                                                                                      auto · Gemini 4 Neon · high
        """
        let mcpBlocks = ReaderFormatter.format(mcpRaw)
        #expect(!mcpBlocks.contains { if case .userPrompt = $0 { return true }; return false })
        guard case .interactivePanel(_, let mcpPanel) = mcpBlocks.last else {
            Issue.record("Expected .interactivePanel for /mcp, got \(mcpBlocks)")
            return
        }
        #expect(mcpPanel.kind == .mcpList)
        #expect(mcpPanel.title == "MCP Servers")
        #expect(mcpPanel.subtitle == "Plugins (~/.gemini/config/plugins)")
        #expect(mcpPanel.options.count == 4)
        #expect(mcpPanel.options[0].label == "XcodeBuildMCP")
        #expect(mcpPanel.options[0].isSelected == true)
        #expect(mcpPanel.options[0].status == .completed)
        #expect(mcpPanel.options[1].badge == "[Authed]")
        #expect(mcpPanel.options[2].badge == "[Auth Needed]")
        #expect(mcpPanel.options[3].label == "suno")
        #expect(mcpPanel.options[3].status == .failed)
        #expect(mcpPanel.options[3].badge == "[Auth Needed]")
        #expect(mcpPanel.options[3].isSelected == false)
        #expect(mcpPanel.keysForSelectingOption(mcpPanel.options[0]) == ["enter"])
        #expect(mcpPanel.keysForSelectingOption(mcpPanel.options[3]) == ["down", "down", "down"])

        // 2. /model with Effort slider + reconciler ID stability when cursor moves 0 -> 2
        let modelPoll1Raw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        Switch Model

          Search:
                  ────────────────────

        > Gemini 4 Neon         (current)
          Gemini 4 Carbon
          Gemini 4 Argon
          Claude Opus 5.5

          Effort  ◂      ●━━━━━━━━━━●━━━━━━━━━━◉──────────○      ▸
                        low      medium      high       xhigh
                    Deeper reasoning for complex problems — slower but stronger

        Keyboard: ↑/↓ Navigate  ←/→ Effort  enter Select  esc Go Back

                                                                                                                                      auto · Gemini 4 Neon · high
        """
        let modelPoll1 = ReaderFormatter.format(modelPoll1Raw)
        #expect(!modelPoll1.contains { if case .userPrompt = $0 { return true }; return false })
        guard case .interactivePanel(let poll1ID, let modelPanel1) = modelPoll1.last else {
            Issue.record("Expected .interactivePanel for /model, got \(modelPoll1)")
            return
        }
        #expect(modelPanel1.kind == .picker)
        #expect(modelPanel1.title == "Switch Model")
        #expect(modelPanel1.options.count == 4)
        #expect(modelPanel1.options[0].label == "Gemini 4 Neon")
        #expect(modelPanel1.options[0].badge == "(current)")
        #expect(modelPanel1.options[0].isSelected == true)
        #expect(modelPanel1.options[2].label == "Gemini 4 Argon")
        #expect(modelPanel1.options[2].isSelected == false)

        #expect(modelPanel1.slider?.label == "Effort")
        #expect(modelPanel1.slider?.steps == ["low", "medium", "high", "xhigh"])
        #expect(modelPanel1.slider?.selectedIndex == 2)
        #expect(modelPanel1.slider?.description?.contains("Deeper reasoning") == true)

        #expect(modelPanel1.keysForSelectingOption(modelPanel1.options[0]) == ["enter"])
        #expect(modelPanel1.keysForSelectingOption(modelPanel1.options[2]) == ["down", "down"])
        #expect(modelPanel1.keysForSelectingSliderStep(0) == ["left", "left"])
        #expect(modelPanel1.keysForSelectingSliderStep(1) == ["left"])
        #expect(modelPanel1.keysForSelectingSliderStep(2) == [])
        #expect(modelPanel1.keysForSelectingSliderStep(3) == ["right"])

        let modelPoll2Raw = modelPoll1Raw
            .replacingOccurrences(of: "> Gemini 4 Neon         (current)", with: "  Gemini 4 Neon         (current)")
            .replacingOccurrences(of: "  Gemini 4 Argon", with: "> Gemini 4 Argon")
        let modelPoll2 = ReaderFormatter.format(modelPoll2Raw)
        let reconciled = ReaderStreamReconciler.reconcile(previous: modelPoll1, next: modelPoll2)
        #expect(reconciled.blocks.count == modelPoll1.count)
        #expect(reconciled.insertedBlockIDs.isEmpty)
        guard case .interactivePanel(let poll2ID, let modelPanel2) = reconciled.blocks.last else {
            Issue.record("Expected reconciled .interactivePanel for /model")
            return
        }
        #expect(poll2ID == poll1ID)
        #expect(modelPanel2.options[0].isSelected == false)
        #expect(modelPanel2.options[2].isSelected == true)
        #expect(modelPanel2.keysForSelectingOption(modelPanel2.options[0]) == ["up", "up"])
        #expect(modelPanel2.keysForSelectingOption(modelPanel2.options[2]) == ["enter"])

        // 3. /permissions
        let permissionsRaw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        Permission Config Editor

        Select a config scope to edit:

        > Project
          Shared with Antigravity
          Global

          Rules that apply only to this project (highest priority)

        Keyboard: ↑/↓ Navigate  enter Save  esc Close

                                                                                                                                      auto · Gemini 4 Neon · high
        """
        let permBlocks = ReaderFormatter.format(permissionsRaw)
        #expect(!permBlocks.contains { if case .userPrompt = $0 { return true }; return false })
        guard case .interactivePanel(_, let permPanel) = permBlocks.last else {
            Issue.record("Expected .interactivePanel for /permissions")
            return
        }
        #expect(permPanel.kind == .picker)
        #expect(permPanel.title == "Permission Config Editor")
        #expect(permPanel.subtitle == "Select a config scope to edit:")
        #expect(permPanel.options.map(\.label) == ["Project", "Shared with Antigravity", "Global"])
        #expect(permPanel.options[0].isSelected == true)
        #expect(permPanel.bodyLines == ["Rules that apply only to this project (highest priority)"])

        // 4. /config
        let configRaw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        Settings

          Search:
                  ────────────────────

        > Agent Mode                    auto
          Animation Speed               medium
          Copy on Select                on
          Notifications                 off

          'default': standard behavior. 'auto': auto-approve edits and safe commands, prompt on
          irreversible actions.

        Keyboard: ↑/↓ Navigate  ←/→ Change  enter Select  esc Clear Search/Exit

                                                                                                                                      auto · Gemini 4 Neon · high
        """
        let configBlocks = ReaderFormatter.format(configRaw)
        #expect(!configBlocks.contains { if case .userPrompt = $0 { return true }; return false })
        guard case .interactivePanel(_, let configPanel) = configBlocks.last else {
            Issue.record("Expected .interactivePanel for /config")
            return
        }
        #expect(configPanel.kind == .settings)
        #expect(configPanel.title == "Settings")
        #expect(configPanel.options.count == 4)
        #expect(configPanel.options[0].label == "Agent Mode")
        #expect(configPanel.options[0].badge == "auto")
        #expect(configPanel.options[0].isSelected == true)
        #expect(configPanel.options[3].label == "Notifications")
        #expect(configPanel.options[3].badge == "off")
        #expect(configPanel.bodyLines.first?.contains("irreversible actions.") == true)

        // 5. /help
        let helpRaw = """
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        Antigravity CLI   general    commands    shortcuts   (←/→ or tab to cycle)
        Antigravity CLI understands your codebase, makes edits with your permission,
        and executes commands — right from your terminal.

        Version 1.5.16
        dev@example.com (Google AI Ultra)
        Workspace:      ~/Documents/workspace/collie
        Project Config: ~/.gemini/config/projects/default-cli-project.json
        Log File:       ~/.gemini/antigravity-cli/log/cli-20261125_123125.log
        Conversation:   00000000-0000-4000-8000-000000000001

        Quick Reference
          /  Type / to see available commands

        Keyboard: ↑/↓ Navigate  ←/→ Switch View  esc Close

                                                                                                                                      auto · Gemini 4 Neon · high
        """
        let helpBlocks = ReaderFormatter.format(helpRaw)
        #expect(!helpBlocks.contains { if case .userPrompt = $0 { return true }; return false })
        guard case .interactivePanel(_, let helpPanel) = helpBlocks.last else {
            Issue.record("Expected .interactivePanel for /help")
            return
        }
        #expect(helpPanel.kind == .viewer)
        #expect(helpPanel.title == "Antigravity CLI")
        #expect(helpPanel.subtitle == "Version 1.5.16")
        #expect(helpPanel.tabs == ["general", "commands", "shortcuts"])
        #expect(helpPanel.metadata.contains { $0.key == "Account" && $0.value == "dev@example.com (Google AI Ultra)" })
        #expect(helpPanel.metadata.contains { $0.key == "Workspace" && $0.value == "~/Documents/workspace/collie" })
        #expect(helpPanel.metadata.contains { $0.key == "Conversation" && $0.value == "00000000-0000-4000-8000-000000000001" })
        #expect(helpPanel.bodyLines.contains("Quick Reference"))
    }

    @Test("ReaderFormatter parses agy compaction banner and command exit receipts without swallowing receipts into .userPrompt")
    func parseAgyCompactionBannerAndCommandReceipt() {
        let raw = """
        dev@dev-mac collie % agy

              ▄▀▀▄        Antigravity CLI 1.5.16
             ▀▀▀▀▀▀       dev@example.com (Google AI Ultra)
            ▀▀▀▀▀▀▀▀      Gemini 4 Neon (High)
           ▄▀▀    ▀▀▄     ~/Documents/workspace/collie
          ▄▀▀      ▀▀▄

        > /model
          ⎿  Exited /model command

        > /config
          ⎿  Exited /config command

        ────────────────────────────────────────────────────────────
        > Reply with exactly: OK

          OK

        ────────────────────────────────────────────────────────────
        > /compact

        ──────────────────────────────────────────────────────────────── Conversation compacted ────────────────────────────────────────────────────────────────
                                                  3 steps summarized · context 24.3k → ~33.0k (741 summary) · took 12s

        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        >
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ? for shortcuts                                                                                                               auto · Gemini 4 Neon · high
        """

        let blocks = ReaderFormatter.format(raw)

        let prompts = blocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(prompts == ["/model", "/config", "Reply with exactly: OK", "/compact"])
        #expect(!prompts.contains { $0.contains("Exited") })

        let receipts = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let event) = block, event.kind == .commandReceipt { return event }
            return nil
        }
        #expect(receipts.map(\.title) == ["Exited /model command", "Exited /config command"])

        let compactions = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let event) = block, event.kind == .compacted { return event }
            return nil
        }
        #expect(compactions.count == 1)
        #expect(compactions[0].title == "Conversation compacted")
        #expect(compactions[0].detail == "3 steps summarized · context 24.3k → ~33.0k (741 summary) · took 12s")

        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(paragraphs == ["OK"])
    }

    @Test("ReaderFormatter parses Codex startup callout and banner while stripping Braille art and bottom status chrome")
    func parseCodexStartupCalloutBannerAndStripBrailleChrome() {
        let raw = """
        ╭──────────────────────────────────────────────────────────────────────────────────────────────────────────────────╮
        │ ✨\u{200A}Update available! 0.170.0 -> 0.172.0                                                                          │
        │ Run sh -c 's=$(curl -fsSL https://chatgpt.com/codex/install.sh) && CODEX_NON_INTERACTIVE=1 eval "$s"' to update. │
        │                                                                                                                  │
        │ See full release notes:                                                                                          │
        │ https://github.com/openai/codex/releases/latest                                                                  │
        ╰──────────────────────────────────────────────────────────────────────────────────────────────────────────────────╯


          >_ OpenAI Codex (v0.170.0)
             ~/Documents/workspace/collie
          permissions: YOLO mode



                                                                               ⣀⣤⣤⣤⣀⣀
                                                                            ⣠⣶⣿⣿⣿⣿⣿⣿⣿⣿⣦⣤⣤⣤⣤⣤⣤⡀
                                                                          ⢀⣾⣿⣿⠿⠋⠉⠉⢉⣭⣿⣿⣿⣿⣿⠿⣿⣿⣿⣿⣷⣄
                                                                           ⠈⠙⠛⠿⠿⠿⠿⠛⠉



        › Ask Codex to do anything

          GPT-6.2-Astra medium fast · ~/Documents/workspace/collie
          ← for agents · ? for shortcuts                                                                                               ⚠ 2 warnings · f2 to view
        """

        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 2)

        guard case .systemEvent(_, let callout) = blocks[0] else {
            Issue.record("Expected first block to be .systemEvent(.callout), got \(blocks[0])")
            return
        }
        #expect(callout.kind == .callout)
        #expect(callout.title == "✨ Update available! 0.170.0 -> 0.172.0")
        #expect(callout.detail?.contains("https://github.com/openai/codex/releases/latest") == true)

        guard case .sessionBanner(_, let banner) = blocks[1] else {
            Issue.record("Expected second block to be .sessionBanner, got \(blocks[1])")
            return
        }
        #expect(banner.brand == "OpenAI Codex")
        #expect(banner.version == "v0.170.0")
        #expect(banner.logoLines.isEmpty)
        #expect(banner.metadata == ["~/Documents/workspace/collie", "permissions: YOLO mode"])

        let allOutput = blocks.map { $0.contentKey + "\n" + $0.plainCopyText }.joined(separator: "\n")
        let hasBraille = allOutput.unicodeScalars.contains { (0x2800...0x28FF).contains($0.value) }
        #expect(!hasBraille)
        #expect(!allOutput.contains("Ask Codex to do anything"))
        #expect(!allOutput.contains("GPT-6.2-Astra medium fast"))
        #expect(!allOutput.contains("← for agents"))
        #expect(!allOutput.contains("f2 to view"))
    }

    @Test("ReaderFormatter parses Codex /status, /mcp, conversation turns, tool sub-results, turn summary, and compaction events")
    func parseCodexStatusMCPAndConversationTurns() {
        let raw = """
          >_ OpenAI Codex (v0.170.0)
             ~/Documents/workspace/collie
          permissions: YOLO mode

        /status

          >_ OpenAI Codex (v0.170.0)

          Visit https://chatgpt.com/settings/usage for up-to-date
          information on rate limits and credits

          Server:              Local background server

          Model:               GPT-6.2-Astra (reasoning medium)
          Model provider:      openai
          Directory:           ~/Documents/workspace/collie
          Permissions:         Full Access
          Account:             dev@example.com (Pro 100)
          Session:             00000000-0000-4000-8000-000000000002

          Context window:      100% left (0 used / 1M)
          Weekly limit:        [████████████░░░░░░░░] 61% left (resets 00:37 on 26 Nov)

        /mcp

        🔌  MCP Tools

          • XcodeBuildMCP: connected (32 tools)
          • blender: connected (15 tools)
          • codex_app: disabled (0 tools)
          • computer-use: disabled (0 tools)

          Use /mcp verbose for tools and resources.


        › Reply with exactly: OK. Then run echo hello.


        • OK.

        • Ran echo hello
          └ hello

          Worked for 7s • 12:36

        • Context compacted · 2s

          Worked for 3s • 12:37


        › Ask Codex to do anything

          GPT-6.2-Astra medium fast · ~/Documents/workspace/collie · Reply OK and run echo
          ← for agents · ? for shortcuts                                                                                                ⚠ 2 warnings · f2 to view
        """

        let blocks = ReaderFormatter.format(raw)

        // /status metric panel
        let metricPanels = blocks.compactMap { block -> ReaderMetricPanel? in
            if case .metricPanel(_, let panel) = block { return panel }
            return nil
        }
        #expect(metricPanels.count == 2)

        let statusPanel = metricPanels[0]
        #expect(statusPanel.title == "OpenAI Codex Status")
        #expect(statusPanel.subtitle == "v0.170.0")
        let limitsSection = statusPanel.sections.first { $0.id == "limits" }
        #expect(limitsSection?.bars.count == 2)
        let weeklyBar = limitsSection?.bars.first { $0.label == "Weekly limit" }
        #expect(weeklyBar?.percent == 61.0)
        #expect(weeklyBar?.valueText == "61% left")
        #expect(weeklyBar?.detail == "resets 00:37 on 26 Nov")
        let ctxBar = limitsSection?.bars.first { $0.label == "Context window" }
        #expect(ctxBar?.percent == 100.0)
        #expect(ctxBar?.valueText == "100% left")
        #expect(ctxBar?.detail == "0 used / 1M")
        #expect(statusPanel.footnote?.contains("https://chatgpt.com/settings/usage") == true)

        // /mcp metric panel with connected/disabled LED statuses
        let mcpPanel = metricPanels[1]
        #expect(mcpPanel.title == "MCP Tools")
        #expect(mcpPanel.subtitle == "2 connected · 4 total")
        let mcpRows = mcpPanel.sections.first?.keyValues ?? []
        #expect(mcpRows.count == 4)
        #expect(mcpRows.first { $0.key == "XcodeBuildMCP" }?.status == .completed)
        #expect(mcpRows.first { $0.key == "blender" }?.status == .completed)
        #expect(mcpRows.first { $0.key == "codex_app" }?.status == .queued)
        #expect(mcpRows.first { $0.key == "computer-use" }?.status == .queued)
        #expect(mcpPanel.footnote == "Use /mcp verbose for tools and resources.")

        // Prompts (`› ` + standalone `/status` and `/mcp` echoes)
        let prompts = blocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(prompts == ["/status", "/mcp", "Reply with exactly: OK. Then run echo hello."])

        // Assistant bullet reply (`• OK.`)
        let bullets = blocks.compactMap { block -> String? in
            if case .bulletItem(_, _, _, let text) = block { return text }
            return nil
        }
        #expect(bullets == ["OK."])

        // Tool execution group (`• Ran echo hello` + `└ hello`)
        let statusGroups = blocks.compactMap { block -> [ReaderStatusStep]? in
            if case .statusGroup(_, let steps) = block { return steps }
            return nil
        }
        #expect(statusGroups.count == 1)
        #expect(statusGroups[0].map(\.text) == ["Ran echo hello", "hello"])

        // Turn summaries & compaction event
        let turnSummaries = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let ev) = block, ev.kind == .turnSummary { return ev }
            return nil
        }
        #expect(turnSummaries.map(\.title) == ["Worked for 7s", "Worked for 3s"])
        #expect(turnSummaries.map(\.detail) == ["12:36", "12:37"])

        let compactions = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let ev) = block, ev.kind == .compacted { return ev }
            return nil
        }
        #expect(compactions.count == 1)
        #expect(compactions[0].title == "Context compacted")
        #expect(compactions[0].detail == "2s")
    }

    @Test("ReaderFormatter parses Codex /model picker, Command Approval modal with shortcuts, and /diff pager stripping ~ fillers")
    func parseCodexInteractiveModalsModelApprovalAndDiff() {
        // 1. Codex `/model` picker + reconciler cursor stability
        let modelRaw1 = """
        /status

          >_ OpenAI Codex (v0.170.0)

          Model:               GPT-6.2-Astra (reasoning medium)
          Weekly limit:        [████████████░░░░░░░░] 61% left (resets 00:37 on 26 Nov)




          Select Model and Effort


          1. GPT-6.2-Sol              Fast, go-to model for coding and everyday work.
        › 2. GPT-6.2-Astra (current)  Our most capable model for complex coding and professional work.
          3. GPT-6.1 Terra            Efficient model that excels at visual understanding and computer use.
          4. GPT-6.1-Sol              Previous generation model for coding and everyday work.
        ↓
          enter select · esc back
        """
        let modelBlocks1 = ReaderFormatter.format(modelRaw1)
        #expect(modelBlocks1.contains { if case .metricPanel = $0 { return true }; return false })
        guard case .interactivePanel(let codexModelID1, let codexModel1) = modelBlocks1.last else {
            Issue.record("Expected trailing .interactivePanel for Codex /model, got \(modelBlocks1)")
            return
        }
        #expect(codexModel1.kind == .picker)
        #expect(codexModel1.title == "Select Model and Effort")
        #expect(codexModel1.options.count == 4)
        #expect(codexModel1.options[0].label == "GPT-6.2-Sol")
        #expect(codexModel1.options[0].isSelected == false)
        #expect(codexModel1.options[0].shortcutKey == "1")
        #expect(codexModel1.options[1].label == "GPT-6.2-Astra")
        #expect(codexModel1.options[1].badge == "(current)")
        #expect(codexModel1.options[1].isSelected == true)
        #expect(codexModel1.options[1].shortcutKey == "2")
        #expect(codexModel1.options[1].detail?.contains("most capable model") == true)
        #expect(codexModel1.keysForSelectingOption(codexModel1.options[1]) == ["enter"])
        #expect(codexModel1.keysForSelectingOption(codexModel1.options[0]) == ["up"])
        #expect(codexModel1.keysForSelectingOption(codexModel1.options[3]) == ["down", "down"])

        let modelRaw2 = modelRaw1
            .replacingOccurrences(of: "  1. GPT-6.2-Sol", with: "› 1. GPT-6.2-Sol")
            .replacingOccurrences(of: "› 2. GPT-6.2-Astra", with: "  2. GPT-6.2-Astra")
        let reconciledModel = ReaderStreamReconciler.reconcile(
            previous: modelBlocks1,
            next: ReaderFormatter.format(modelRaw2)
        )
        guard case .interactivePanel(let codexModelID2, let codexModel2) = reconciledModel.blocks.last else {
            Issue.record("Expected reconciled .interactivePanel for Codex /model")
            return
        }
        #expect(codexModelID2 == codexModelID1)
        #expect(reconciledModel.insertedBlockIDs.isEmpty)
        #expect(codexModel2.options[0].isSelected == true)
        #expect(codexModel2.options[1].isSelected == false)

        // 2. Codex Command Approval modal (`$ cmd`, `(y)` / `(p)` / `(esc)`)
        let approvalRaw = """
          >_ OpenAI Codex (v0.172.0)
             ~/Documents/workspace/collie


        › Please run touch /tmp/codex_approval_probe.txt right now with escalated permissions (request approval).


        • 我现在为这条 touch 命令请求提升权限。

        • Running touch /tmp/codex_approval_probe.txt






          Would you like to run the following command?

          Environment: local

          Reason: 允许在沙箱外执行 touch /tmp/codex_approval_probe.txt 吗？

          $ touch /tmp/codex_approval_probe.txt


        › 1. Yes, proceed (y)
          2. Yes, and don't ask again for commands that start with `touch /tmp/codex_approval_probe.txt` (p)
          3. No, and tell Codex what to do differently (esc)

          Press enter to confirm or esc to cancel
        """
        let approvalBlocks = ReaderFormatter.format(approvalRaw)
        guard case .interactivePanel(_, let approvalPanel) = approvalBlocks.last else {
            Issue.record("Expected trailing .interactivePanel for Codex approval, got \(approvalBlocks)")
            return
        }
        #expect(approvalPanel.kind == .approval)
        #expect(approvalPanel.title == "Would you like to run the following command?")
        #expect(approvalPanel.commandPreview == "$ touch /tmp/codex_approval_probe.txt")
        #expect(approvalPanel.metadata.contains { $0.key == "Environment" && $0.value == "local" })
        #expect(approvalPanel.metadata.contains { $0.key == "Reason" && $0.value.contains("touch /tmp/codex_approval_probe.txt") })
        #expect(approvalPanel.options.count == 3)
        #expect(approvalPanel.options.map(\.shortcutKey) == ["y", "p", "esc"])
        #expect(approvalPanel.options.map(\.badge) == ["Y", "P", "ESC"])
        #expect(approvalPanel.options.map(\.isSelected) == [true, false, false])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[0]) == ["y"])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[1]) == ["p"])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[2]) == ["esc"])

        // 3. Codex `/diff` pager stripping `~` filler lines
        let diffRaw = """
        / D I F F / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / / /
        No changes detected.
        ~
        ~
        ~
        ~
        ~
        ~
        ────────────────────────────────────────────────────────────────────────────────────── 100% ─
         ↑/↓ to scroll · pgup/pgdn to page · home/end to jump
         q close
        """
        let diffBlocks = ReaderFormatter.format(diffRaw)
        #expect(diffBlocks.count == 1)
        guard case .interactivePanel(_, let diffPanel) = diffBlocks.first else {
            Issue.record("Expected single .interactivePanel for Codex /diff, got \(diffBlocks)")
            return
        }
        #expect(diffPanel.kind == .viewer)
        #expect(diffPanel.title == "Diff")
        #expect(diffPanel.bodyLines == ["No changes detected."])
        #expect(!diffPanel.bodyLines.contains("~"))
        #expect(!diffBlocks.map(\.plainCopyText).joined().contains("~"))
        #expect(diffPanel.actions.map(\.keyName) == ["pageup", "pagedown", "q"])
    }

    @Test("ReaderFormatter strips bare launch echo, deep Codex idle placeholder, and parses Codex Loading status steps")
    func stripBareLaunchEchoAndDeepCodexIdlePlaceholder() {
        let agyRaw = """
        agy
        dev@dev-mac collie % agy

              ▄▀▀▄        Antigravity CLI 1.5.16
             ▀▀▀▀▀▀       dev@example.com (Google AI Ultra)
            ▀▀▀▀▀▀▀▀      Gemini 4 Neon (High)
           ▄▀▀    ▀▀▄     ~/Documents/workspace/collie
          ▄▀▀      ▀▀▄
        """
        let agyBlocks = ReaderFormatter.format(agyRaw)
        #expect(agyBlocks.count == 1)
        guard case .sessionBanner(_, let agyBanner) = agyBlocks.first else {
            Issue.record("Expected single .sessionBanner with zero leading shell echo, got \(agyBlocks)")
            return
        }
        #expect(agyBanner.brand == "Antigravity CLI")

        let deepPadding = String(repeating: "\n", count: 26)
        let codexRaw = """
        codex
        dev@dev-mac collie % codex

          >_ OpenAI Codex (v0.170.0)
             ~/Documents/workspace/collie
          permissions: YOLO mode

        • Loading MCP inventory...
        › Ask Codex to do anything\(deepPadding)
          GPT-6.2-Astra medium fast · ~/Documents/workspace/collie
        """
        let codexBlocks = ReaderFormatter.format(codexRaw)
        #expect(codexBlocks.count == 2)
        if case .sessionBanner(_, let codexBanner) = codexBlocks[0] {
            #expect(codexBanner.brand == "OpenAI Codex")
        } else {
            Issue.record("Expected .sessionBanner first, got \(codexBlocks)")
        }
        if case .statusGroup(_, let steps) = codexBlocks[1] {
            #expect(steps.map(\.text) == ["Loading MCP inventory..."])
        } else {
            Issue.record("Expected .statusGroup for Loading MCP inventory..., got \(codexBlocks)")
        }
        #expect(!codexBlocks.contains { if case .userPrompt = $0 { return true }; return false })
    }

    @Test("ReaderFormatter parses Claude Code startup banner, splits Code Mode notice, strips launch echo and bottom chrome")
    func parseClaudeStartupBannerNoticeAndStripBottomChrome() {
        let raw = """
        claude
        dev@dev-mac collie % claude

         ▐▛███▛█   Claude Code v2.1.329
        ▝▜██████▀  Opus 5.5 with medium effort · Claude Pro
         ▝▝   ▝▝   ~/Documents/workspace/collie

        ⚠ Code Mode (experimental) is on · this session can be resumed only with Code Mode on







                                                                                                                                     ◐ medium · /effort
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯\u{00A0}Try "fix typecheck errors"
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

          ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents
        """

        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 1)

        guard case .sessionBanner(_, let banner) = blocks.first else {
            Issue.record("Expected single .sessionBanner for Claude Code startup, got \(blocks)")
            return
        }
        #expect(banner.brand == "Claude Code")
        #expect(banner.version == "v2.1.329")
        #expect(banner.logoLines.count == 3)
        #expect(banner.metadata == [
            "Opus 5.5 with medium effort · Claude Pro",
            "~/Documents/workspace/collie",
        ])
        #expect(banner.noticeTitle == "Code Mode (experimental) is on")
        #expect(banner.noticeBody == "this session can be resumed only with Code Mode on")

        let allOutput = blocks.map { $0.contentKey + "\n" + $0.plainCopyText }.joined(separator: "\n")
        #expect(!allOutput.contains("% claude"))
        #expect(!allOutput.contains("/effort"))
        #expect(!allOutput.contains("Try \"fix typecheck errors\""))
        #expect(!allOutput.contains("auto mode on"))
        #expect(!allOutput.contains("← for agents"))
        #expect(!blocks.contains { if case .userPrompt = $0 { return true }; return false })
    }

    @Test("ReaderFormatter parses Claude Code /context 10-row visual token grid into a structured .metricPanel with zero grid glyphs")
    func parseClaudeContextUsageGridIntoStructuredMetricPanel() {
        let raw = """
        ❯ /context
          ⎿ \u{00A0}Context usage
             ⛀ ⛀ ⛁ ⛁ ⛁ ⛀ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   Opus 5.5
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   claude-opus-5-5
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   22.2k/1m tokens (2%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   Estimated usage by category
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ System prompt: 3.2k tokens (0.3%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ MCP server instructions: 3.5k tokens (0.3%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ Memory files: 5.5k tokens (0.6%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ Skills: 10k tokens (1%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝ ⛝   ⛁ Messages: 10 tokens (<0.1%)
                                                       ⛶ Free space: 944.8k tokens (94%)
                                                       ⛝ Autocompact buffer: 33k tokens (3%)

             Auto-compact window:  1m tokens

             MCP tools · /mcp
             └ 90 tools

             Memory files · /memory
             └ 3 files · 5.5k tokens

             Skills · /skills
             └ 83 skills · 10k tokens

             /context all to expand




                                                                                                                 ✔ Update installed · /restart to apply
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

          ⏵⏵ auto mode on (shift+tab to cycle)
        """

        let blocks = ReaderFormatter.format(raw)
        #expect(blocks.count == 2)

        if case .userPrompt(_, let promptText) = blocks[0] {
            #expect(promptText == "/context")
        } else {
            Issue.record("Expected first block to be .userPrompt(\"/context\"), got \(blocks[0])")
        }

        guard case .metricPanel(_, let panel) = blocks[1] else {
            Issue.record("Expected second block to be .metricPanel for /context, got \(blocks[1])")
            return
        }
        #expect(panel.title == "Context Usage")
        #expect(panel.subtitle?.contains("Opus 5.5") == true)
        #expect(panel.subtitle == "Opus 5.5 · claude-opus-5-5")
        #expect(panel.footnote == "/context all to expand")

        let usageSection = panel.sections.first { $0.id == "usage" }
        #expect(usageSection?.bars.count == 1)
        let usageBar = usageSection?.bars.first
        #expect(usageBar?.label == "Context window")
        #expect(usageBar?.percent == 2.0)
        #expect(usageBar?.valueText == "22.2k/1m tokens (2%)")
        #expect(usageBar?.detail == "Auto-compact window: 1m tokens")

        let categoriesSection = panel.sections.first { $0.id == "categories" }
        #expect(categoriesSection?.title == "CATEGORIES")
        #expect(categoriesSection?.keyValues.count == 7)
        #expect(categoriesSection?.keyValues.first { $0.key == "System prompt" }?.value == "3.2k tokens (0.3%)")
        #expect(categoriesSection?.keyValues.first { $0.key == "Skills" }?.value == "10k tokens (1%)")
        #expect(categoriesSection?.keyValues.first { $0.key == "Free space" }?.value == "944.8k tokens (94%)")
        #expect(categoriesSection?.keyValues.first { $0.key == "Autocompact buffer" }?.value == "33k tokens (3%)")

        let loadedSection = panel.sections.first { $0.title == "LOADED" }
        #expect(loadedSection?.keyValues.count == 3)
        #expect(loadedSection?.keyValues.first { $0.key == "MCP tools" }?.value == "90 tools")
        #expect(loadedSection?.keyValues.first { $0.key == "Memory files" }?.value == "3 files · 5.5k tokens")
        #expect(loadedSection?.keyValues.first { $0.key == "Skills" }?.value == "83 skills · 10k tokens")

        let allOutput = blocks.map { $0.contentKey + "\n" + $0.plainCopyText }.joined(separator: "\n")
        for glyph in ["⛀", "⛁", "⛶", "⛝"] {
            #expect(!allOutput.contains(glyph))
        }
    }

    @Test("ReaderFormatter parses Claude Code Settings tabs (Usage/Cost, Status, Stats, Config) and reconciler preserves IDs across tab switches")
    func parseClaudeSettingsTabsUsageCostStatusStatsConfigAndReconciler() {
        let sharedPrefix = """
          ⎿ \u{00A0}Kept model as Opus 5.5
        ▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔▔
        """

        // 1. Settings -> Status
        let statusRaw = """
        \(sharedPrefix)
          Settings  Status   Config   Usage   Stats

          Version:           2.1.329
          Session name:      /rename to add a name
          Session ID:        00000000-0000-4000-8000-000000000003
          Session kind:      interactive
          cwd:               /Users/dev/Documents/workspace/collie
          Login method:      Claude Pro account
          Proxy:             http://127.0.0.1:7900

          Model:             opus (claude-opus-5-5)
          MCP servers:       9 connected, 1 need auth · /mcp
          Setting sources:   User settings
          Auto mode server:  Enabled
          Code Mode:         on (experimental) · CLAUDE_CODE_EXPERIMENTAL_CODE_MODE in user settings

          ←/→ to switch · Esc to close
        """
        let statusBlocks = ReaderFormatter.format(statusRaw)
        guard case .metricPanel(let statusPanelID, let statusPanel) = statusBlocks.last else {
            Issue.record("Expected trailing .metricPanel for Settings Status, got \(statusBlocks)")
            return
        }
        #expect(statusPanel.title == "Settings")
        #expect(statusPanel.subtitle == "Status")
        #expect(statusPanel.tabs == ["[Status]", "Config", "Usage", "Stats"])
        #expect(statusPanel.sections.map(\.title) == ["SESSION", "RUNTIME"])
        let sessionKVs = statusPanel.sections[0].keyValues
        let runtimeKVs = statusPanel.sections[1].keyValues
        #expect(sessionKVs.first { $0.key == "Version" }?.value == "2.1.329")
        #expect(sessionKVs.first { $0.key == "Login method" }?.value == "Claude Pro account")
        #expect(runtimeKVs.first { $0.key == "Model" }?.value == "opus (claude-opus-5-5)")
        #expect(runtimeKVs.first { $0.key == "MCP servers" }?.status == .blocked)
        #expect(runtimeKVs.first { $0.key == "Auto mode server" }?.status == .completed)

        // 2. Settings -> Usage (/cost) with 3% bar, 0% whitespace-only bar, and Session KVs
        let usageRaw = """
        \(sharedPrefix)
          Settings  Status   Config   Usage   Stats

          Session
          Estimated cost:         $0.4363
          Total duration (API):   23s
          Total duration (wall):  4m 20s
          Total code changes:     0 lines added, 0 lines removed
          Usage by model:
          claude-haiku-5-5:       1.2k input, 15 output, 0 cache read, 0 cache write ($0.0001)
          claude-opus-5-5:        3.5k input, 2.0k output, 282.7k cache read, 40.7k cache write ($0.4362)
          Prompt cache (main):    5 requests · 80% of input tokens from cache · no misses · warm (1h TTL, last activity 31s ago)

          Current session
          █▌                                                 3% used
          Resets 6:19pm (Asia/Shanghai)

          Current week (all models)
                                                             0% used
          Resets Dec 2 at 10:59am (Asia/Shanghai)

          What's contributing to your usage?
          Approximate · sessions on this computer only

          Last 24h · shares overlap

          Nothing over 10% in this period — try the other window.

          Usage credits
          Usage credits are off · /usage-credits to turn them on

          ←/→ to switch · d to show day · w to show week · Esc to close
        """
        let usageBlocks = ReaderFormatter.format(usageRaw)
        guard case .metricPanel(_, let usagePanel) = usageBlocks.last else {
            Issue.record("Expected trailing .metricPanel for Settings Usage, got \(usageBlocks)")
            return
        }
        #expect(usagePanel.title == "Settings")
        #expect(usagePanel.subtitle == "Usage")
        #expect(usagePanel.tabs == ["Status", "Config", "[Usage]", "Stats"])

        let usageBars = usagePanel.sections.first { $0.id == "usage" }?.bars ?? []
        #expect(usageBars.count == 2)
        #expect(usageBars[0].label == "Current session")
        #expect(usageBars[0].percent == 3.0)
        #expect(usageBars[0].valueText == "3% used")
        #expect(usageBars[0].detail == "Resets 6:19pm (Asia/Shanghai)")
        #expect(usageBars[1].label == "Current week (all models)")
        #expect(usageBars[1].percent == 0.0)
        #expect(usageBars[1].valueText == "0% used")
        #expect(usageBars[1].detail == "Resets Dec 2 at 10:59am (Asia/Shanghai)")

        let costKVs = usagePanel.sections.first { $0.id == "session" }?.keyValues ?? []
        #expect(costKVs.first { $0.key == "Estimated cost" }?.value == "$0.4363")
        #expect(costKVs.first { $0.key == "Total duration (API)" }?.value == "23s")
        #expect(costKVs.first { $0.key == "claude-opus-5-5" }?.value.contains("$0.4362") == true)
        #expect(usagePanel.modalActions.map(\.keyName) == ["left", "right", "d", "w", "esc"])

        // 3. Settings -> Stats (strips heatmap & extracts 2-column KVs + footnote)
        let statsRaw = """
        \(sharedPrefix)
          Settings  Status   Config   Usage   Stats

           Overview   Models


              Nov Dec Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov
              ···············································▒····
          Mon ···············································░··▒·
              ················································▓▒█·
          Wed ···············································░▓██░
              ················································▓██
          Fri ···················································
              ···············································▓▒░·

              Less ░ ▒ ▓ █ More

          All time · Last 7 days · Last 30 days

          Favorite model: Opus 5.5        Total tokens: 1.2b

          Sessions: 35                    Longest session: 4d 13h 2m
          Active days: 17/32              Longest streak: 4 days
          Most active day: Nov 11         Current streak: 1 day
          Input 357.2k · Output 7.6m · Cache read 1.1b · Cache write 20.8m

          Your input and output are ~32x the tokens in Dune

          ↓ to navigate · ←/→ to switch · Esc to close
        """
        let statsBlocks = ReaderFormatter.format(statsRaw)
        guard case .metricPanel(_, let statsPanel) = statsBlocks.last else {
            Issue.record("Expected trailing .metricPanel for Settings Stats, got \(statsBlocks)")
            return
        }
        #expect(statsPanel.title == "Settings")
        #expect(statsPanel.subtitle == "Stats")
        #expect(statsPanel.tabs == ["Status", "Config", "Usage", "[Stats]"])
        let statsSection = statsPanel.sections.first { $0.id == "stats" }
        #expect(statsSection?.subtitle == "All time · Last 7 days · Last 30 days")
        let statsKVs = statsSection?.keyValues ?? []
        #expect(statsKVs.first { $0.key == "Favorite model" }?.value == "Opus 5.5")
        #expect(statsKVs.first { $0.key == "Total tokens" }?.value == "1.2b")
        #expect(statsKVs.first { $0.key == "Sessions" }?.value == "35")
        #expect(statsKVs.first { $0.key == "Longest session" }?.value == "4d 13h 2m")
        #expect(statsKVs.first { $0.key == "Active days" }?.value == "17/32")
        #expect(statsKVs.first { $0.key == "Current streak" }?.value == "1 day")
        #expect(statsKVs.first { $0.key == "Tokens" }?.value.contains("Cache read 1.1b") == true)
        #expect(statsPanel.footnote == "Your input and output are ~32x the tokens in Dune")

        let statsOutput = statsBlocks.map { $0.contentKey + "\n" + $0.plainCopyText }.joined(separator: "\n")
        for heatmapGlyph in ["····", "░", "▒", "▓", "█"] {
            #expect(!statsOutput.contains(heatmapGlyph))
        }

        // Reconciler preserves .metricPanel ID across Settings tab switches: Status -> Usage -> Stats
        let recUsage = ReaderStreamReconciler.reconcile(previous: statusBlocks, next: usageBlocks)
        #expect(recUsage.insertedBlockIDs.isEmpty)
        #expect(recUsage.blocks.last?.id == statusPanelID)
        let recStats = ReaderStreamReconciler.reconcile(previous: recUsage.blocks, next: statsBlocks)
        #expect(recStats.insertedBlockIDs.isEmpty)
        #expect(recStats.blocks.last?.id == statusPanelID)

        // 4. Settings -> Config (.interactivePanel(.settings) with Search settings… + toggles + badge)
        let configRaw = """
        \(sharedPrefix)
          Settings  Status   Config   Usage   Stats

          ╭───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╮
          │ ⌕ Search settings…                                                                                                                                │
          ╰───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╯
          ❯ Auto-compact                                    on
            Idle compaction                                 on
            Switch models when a message is flagged         Not asked yet ›
            Reduce motion                                   off
            Thinking mode                                   on
            Thinking can't be turned off for Opus 5.5
            Theme                                           Light mode ›
            ↓ 9 more

          ↓ to navigate · ↑ to switch tabs · Esc to go back
        """
        let configBlocks = ReaderFormatter.format(configRaw)
        guard case .interactivePanel(_, let configPanel) = configBlocks.last else {
            Issue.record("Expected trailing .interactivePanel for Settings Config, got \(configBlocks)")
            return
        }
        #expect(configPanel.kind == .settings)
        #expect(configPanel.title == "Settings")
        #expect(configPanel.subtitle == "Config")
        #expect(configPanel.tabs == ["Status", "[Config]", "Usage", "Stats"])
        #expect(configPanel.searchQuery == "")
        #expect(configPanel.options.count == 6)
        #expect(configPanel.options[0].label == "Auto-compact")
        #expect(configPanel.options[0].badge == "on")
        #expect(configPanel.options[0].isSelected == true)
        #expect(configPanel.options[2].label == "Switch models when a message is flagged")
        #expect(configPanel.options[2].badge == "Not asked yet ›")
        #expect(configPanel.options[3].label == "Reduce motion")
        #expect(configPanel.options[3].badge == "off")
        #expect(configPanel.options[4].label == "Thinking mode")
        #expect(configPanel.options[4].badge == "on")
        #expect(configPanel.options[4].detail == "Thinking can't be turned off for Opus 5.5")
        #expect(configPanel.options[5].label == "Theme")
        #expect(configPanel.options[5].badge == "Light mode ›")
        #expect(configPanel.footerHint?.contains("↓ 9 more") == true)
    }

    @Test("ReaderFormatter parses Claude Code /mcp list & detail, /model picker + slider, /permissions, /memory, and Bash approval modal")
    func parseClaudeInteractiveModalsMCPModelPermissionsMemoryAndApproval() {
        let overline = String(repeating: "▔", count: 120)

        // 1. /mcp list
        let mcpListRaw = """
        \(overline)
          MCP servers
          10 servers

            User MCPs (/Users/dev/.claude.json)
          ❯ ✔ blender                       10 tools
            ✔ codex-cu                      2 tools
            ⚠ suno                          needs sign-in
            ✔ XcodeBuildMCP                 32 tools

            claude.ai
            ✔ claude.ai Claude Docs         9 tools

            Built-in MCPs (always available)
            ✔ easel                         1 tool

          Learn more: https://code.claude.com/docs/en/mcp

          ↑/↓ to navigate · Enter to view · Esc to close
        """
        let mcpListBlocks = ReaderFormatter.format(mcpListRaw)
        guard case .interactivePanel(_, let mcpListPanel) = mcpListBlocks.last else {
            Issue.record("Expected .interactivePanel for Claude /mcp list, got \(mcpListBlocks)")
            return
        }
        #expect(mcpListPanel.kind == .mcpList)
        #expect(mcpListPanel.title == "MCP Servers")
        #expect(mcpListPanel.subtitle == "10 servers")
        let blenderOpt = mcpListPanel.options.first { $0.label == "blender" }
        #expect(blenderOpt?.status == .completed)
        #expect(blenderOpt?.badge == "10 tools")
        #expect(blenderOpt?.isSelected == true)
        #expect(blenderOpt?.detail == "User MCPs")
        let sunoOpt = mcpListPanel.options.first { $0.label == "suno" }
        #expect(sunoOpt?.status == .blocked)
        #expect(sunoOpt?.badge == "needs sign-in")
        let claudeDocsOpt = mcpListPanel.options.first { $0.label == "claude.ai Claude Docs" }
        #expect(claudeDocsOpt?.status == .completed)
        #expect(claudeDocsOpt?.badge == "9 tools")
        #expect(claudeDocsOpt?.detail == "claude.ai")
        #expect(mcpListPanel.bodyLines.contains("Learn more: https://code.claude.com/docs/en/mcp"))

        // 2. /mcp detail
        let mcpDetailRaw = """
        \(overline)
          blender
          MCP server

          Status:           ✔ connected
          Command:          /Users/dev/.local/bin/uvx mcp-for-blender
          Config location:  /Users/dev/.claude.json
          Capabilities:     10 tools · 1 resource

          ❯ View tools
            Reconnect
            Disable in this project
            Back

          ↑/↓ to navigate · Enter to select · Esc to go back
        """
        let mcpDetailBlocks = ReaderFormatter.format(mcpDetailRaw)
        guard case .interactivePanel(_, let mcpDetailPanel) = mcpDetailBlocks.last else {
            Issue.record("Expected .interactivePanel for Claude /mcp detail, got \(mcpDetailBlocks)")
            return
        }
        #expect(mcpDetailPanel.kind == .mcpList)
        #expect(mcpDetailPanel.title == "blender")
        #expect(mcpDetailPanel.subtitle == "MCP server")
        #expect(mcpDetailPanel.metadata.first { $0.key == "Status" }?.value == "connected")
        #expect(mcpDetailPanel.metadata.first { $0.key == "Status" }?.status == .completed)
        #expect(mcpDetailPanel.metadata.first { $0.key == "Command" }?.value == "/Users/dev/.local/bin/uvx mcp-for-blender")
        #expect(mcpDetailPanel.metadata.first { $0.key == "Capabilities" }?.value == "10 tools · 1 resource")
        #expect(mcpDetailPanel.options.map(\.label) == ["View tools", "Reconnect", "Disable in this project", "Back"])
        #expect(mcpDetailPanel.options[0].isSelected == true)

        // 3. /model picker + 4-step effort slider
        let modelRaw = """
        \(overline)
          Select model
          Your pick is the default for new sessions. For other models, use --model.

            1.  Default (recommended)  Opus 5.5 · Best for everyday, complex tasks
          ❯ 2.  Opus 5.5 ✔             For complex work and everyday tasks
            3.  Sonnet 5.5             Most efficient for simpler tasks
            4.  Fable 5.2              For your toughest challenges
            5.  Haiku 5.5              Fastest for quick answers
            ▸   More models

          ◐ Medium effort (default) ←/→ to adjust

          s to use this session only · Enter to save · Esc to cancel
        """
        let modelBlocks = ReaderFormatter.format(modelRaw)
        guard case .interactivePanel(_, let modelPanel) = modelBlocks.last else {
            Issue.record("Expected .interactivePanel for Claude /model, got \(modelBlocks)")
            return
        }
        #expect(modelPanel.kind == .picker)
        #expect(modelPanel.title == "Select model")
        #expect(modelPanel.options.count == 6)
        #expect(modelPanel.options[0].label == "Default (recommended)")
        #expect(modelPanel.options[0].shortcutKey == "1")
        #expect(modelPanel.options[1].label == "Opus 5.5")
        #expect(modelPanel.options[1].badge == "(current)")
        #expect(modelPanel.options[1].isSelected == true)
        #expect(modelPanel.options[1].shortcutKey == "2")
        #expect(modelPanel.options[1].detail == "For complex work and everyday tasks")
        #expect(modelPanel.options[5].label == "▸ More models")
        #expect(modelPanel.options[5].shortcutKey == nil)

        #expect(modelPanel.slider?.label == "Effort")
        #expect(modelPanel.slider?.steps == ["Low", "Medium", "High", "Max"])
        #expect(modelPanel.slider?.selectedIndex == 1)
        #expect(modelPanel.keysForSelectingSliderStep(0) == ["left"])
        #expect(modelPanel.keysForSelectingSliderStep(1) == [])
        #expect(modelPanel.keysForSelectingSliderStep(2) == ["right"])
        #expect(modelPanel.keysForSelectingSliderStep(3) == ["right", "right"])

        // 4. /permissions 6-tab panel
        let permissionsRaw = """
        \(overline)
          Permissions  Recently blocked   Allow   Ask   Deny   Auto mode   Workspace

          Claude Code won't ask for these. Rules off in auto mode aren't listed.

          ╭───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╮
          │ ⌕ Search…                                                                                                                                         │
          ╰───────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╯
          ❯ Add a new rule…
            Bash(ssh dev-cloud:*)
            mcp__computer-use__computer_batch
            ↓ 17 more

          ↓ to navigate · ←/→ to switch · / to search · Esc to close
        """
        let permBlocks = ReaderFormatter.format(permissionsRaw)
        guard case .interactivePanel(_, let permPanel) = permBlocks.last else {
            Issue.record("Expected .interactivePanel for Claude /permissions, got \(permBlocks)")
            return
        }
        #expect(permPanel.kind == .picker)
        #expect(permPanel.title == "Permissions")
        #expect(permPanel.tabs == ["Recently blocked", "[Allow]", "Ask", "Deny", "Auto mode", "Workspace"])
        #expect(permPanel.searchQuery == "")
        #expect(permPanel.options.map(\.label) == [
            "Add a new rule…",
            "Bash(ssh dev-cloud:*)",
            "mcp__computer-use__computer_batch",
        ])
        #expect(permPanel.options[0].isSelected == true)
        #expect(permPanel.footerHint?.contains("↓ 17 more") == true)

        // 5. /memory modal
        let memoryRaw = """
        \(overline)
          Memory

          ❯ Auto-memory  on

          ❯ User instructions      Saved in ~/.claude/CLAUDE.md
            Project instructions   Checked in at ./CLAUDE.md
            L AGENTS.md            @-imported
            Open auto-memory folder

          Learn more: https://code.claude.com/docs/en/memory

          ↑/↓ to navigate · Enter to select · Esc to close
        """
        let memoryBlocks = ReaderFormatter.format(memoryRaw)
        guard case .interactivePanel(_, let memoryPanel) = memoryBlocks.last else {
            Issue.record("Expected .interactivePanel for Claude /memory, got \(memoryBlocks)")
            return
        }
        #expect(memoryPanel.kind == .settings)
        #expect(memoryPanel.title == "Memory")
        #expect(memoryPanel.options.count == 5)
        #expect(memoryPanel.options[0].label == "Auto-memory")
        #expect(memoryPanel.options[0].badge == "on")
        #expect(memoryPanel.options[1].label == "User instructions")
        #expect(memoryPanel.options[1].detail == "Saved in ~/.claude/CLAUDE.md")
        #expect(memoryPanel.options[3].label == "↳ AGENTS.md")
        #expect(memoryPanel.options[3].badge == "@-imported")
        #expect(memoryPanel.options[4].label == "Open auto-memory folder")
        #expect(memoryPanel.bodyLines.contains("Learn more: https://code.claude.com/docs/en/memory"))

        // 6. Bash permission approval modal (`╌╌╌` fence + 4 numbered options)
        let approvalRaw = """
        ❯ Run bash command: python3 -c 'print(123)'

        ⏺ Running python3 print command · 3s
          ⎿  $ python3 -c 'print(123)'

        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
         Bash command
         Tip: auto mode handles these prompts for you — choose "switch to auto mode" below
         Run shell command
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         python3 -c 'print(123)'
        ╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌╌
         This command requires approval

         Do you want to proceed?
         ❯ 1. Yes
           2. Yes, and don’t ask again for: python3 *
           3. Yes, and switch to auto mode · auto mode handles these prompts for you
           4. No

         Esc to cancel · Tab to amend
        """
        let approvalBlocks = ReaderFormatter.format(approvalRaw)
        guard case .interactivePanel(_, let approvalPanel) = approvalBlocks.last else {
            Issue.record("Expected trailing .interactivePanel for Claude Bash approval, got \(approvalBlocks)")
            return
        }
        #expect(approvalPanel.kind == .approval)
        #expect(approvalPanel.title == "Bash command")
        #expect(approvalPanel.subtitle == "Run shell command")
        #expect(approvalPanel.commandPreview == "$ python3 -c 'print(123)'")
        #expect(approvalPanel.metadata.first { $0.key == "Reason" }?.value == "This command requires approval")
        #expect(approvalPanel.metadata.first { $0.key == "Reason" }?.status == .blocked)
        #expect(approvalPanel.options.count == 4)
        #expect(approvalPanel.options[0].label == "Yes")
        #expect(approvalPanel.options[0].isSelected == true)
        #expect(approvalPanel.options[2].label == "Yes, and switch to auto mode")
        #expect(approvalPanel.options[2].detail == "auto mode handles these prompts for you")
        #expect(approvalPanel.options[3].label == "No")
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[0]) == ["1"])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[1]) == ["2"])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[2]) == ["3"])
        #expect(approvalPanel.keysForSelectingOption(approvalPanel.options[3]) == ["4"])
    }

    @Test("ReaderFormatter parses Claude Code turns, tool steps, compaction hook stripping, receipts, and SlashCommandCatalog includes Claude commands")
    func parseClaudeTurnsToolsCompactionReceiptsAndSlashCatalog() {
        let raw = """
        ❯ Reply with exactly: OK. Then run echo hello.

        ⏺ OK

          Ran 1 shell command

        ⏺ echo hello 已运行，输出 hello。

        ✻ Brewed for 3s · done 1:31 PM

        ❯ Run bash command: python3 -c 'print(123)'

        ⏺ Running python3 print command · 3s
          ⎿  $ python3 -c 'print(123)'

        ❯ /compact
          ⎿ \u{00A0}Compacted (ctrl+o to see full summary)
             PostCompact [if [ -n "${HOME-}" ] && [ -f "${HOME-}/.orca/agent-hooks/claude-hook.sh" ] && [ -r "${HOME-}/.orca/agent-hooks/claude-hook.sh" ] && [
             -x "${HOME-}/.orca/agent-hooks/claude-hook.sh" ]; then ORCA_HOOK_AGENT_PID="${PPID:-}"; export ORCA_HOOK_AGENT_PID; /bin/sh
             "${HOME-}/.orca/agent-hooks/claude-hook.sh"; else { command -p cat 2>/dev/null || cat; } >/dev/null 2>&1 || :; fi] completed successfully: {}
          ⎿ \u{00A0}Read AGENTS.md (69 lines)
                                                                                                                         ✔ Update installed · /restart to apply
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────
        ❯
        ─────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

          ⏸ manual mode on
        """

        let blocks = ReaderFormatter.format(raw)

        // Assistant prose lines (`⏺ OK`, `⏺ echo hello 已运行，输出 hello。`) parse as .paragraph, NOT .statusGroup
        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(paragraphs == ["OK", "echo hello 已运行，输出 hello。"])

        // Tool summaries & active tool calls parse as .statusGroup
        let statusGroups = blocks.compactMap { block -> [ReaderStatusStep]? in
            if case .statusGroup(_, let steps) = block { return steps }
            return nil
        }
        #expect(statusGroups.count == 2)
        #expect(statusGroups[0].map(\.text) == ["Ran 1 shell command"])
        #expect(statusGroups[0].first?.icon == "circle.fill")
        #expect(statusGroups[1].map(\.text) == [
            "Running python3 print command · 3s",
            "$ python3 -c 'print(123)'",
        ])
        #expect(statusGroups[1].first?.icon == "ellipsis.circle")

        // `✻ Brewed for 3s · done 1:31 PM` parses as .systemEvent(.turnSummary)
        let turnSummaries = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let event) = block, event.kind == .turnSummary { return event }
            return nil
        }
        #expect(turnSummaries.count == 1)
        #expect(turnSummaries[0].title == "Brewed for 3s")
        #expect(turnSummaries[0].detail == "done 1:31 PM")

        // `⎿ Compacted ...` + multi-line PostCompact hook dump parses cleanly as .systemEvent(.compacted)
        let compactions = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let event) = block, event.kind == .compacted { return event }
            return nil
        }
        #expect(compactions.count == 1)
        #expect(compactions[0].title == "Conversation compacted")

        let receipts = blocks.compactMap { block -> ReaderSystemEvent? in
            if case .systemEvent(_, let event) = block, event.kind == .commandReceipt { return event }
            return nil
        }
        #expect(receipts.map(\.title) == ["Read AGENTS.md (69 lines)"])

        // Zero shell hook noise leaked into any block
        let allOutput = blocks.map { $0.contentKey + "\n" + $0.plainCopyText }.joined(separator: "\n")
        #expect(!allOutput.contains("PostCompact"))
        #expect(!allOutput.contains("ORCA_HOOK_AGENT_PID"))
        #expect(!allOutput.contains("claude-hook.sh"))

        // SlashCommandCatalog includes Claude-specific commands (/usage, /config, /stats)
        let claudeCommands = Set(SlashCommandCatalog.commands(for: .claude).map(\.command))
        #expect(claudeCommands.contains("/usage"))
        #expect(claudeCommands.contains("/config"))
        #expect(claudeCommands.contains("/stats"))
    }

    @Test("ReaderFormatter handles narrow-pane Claude Code startup update/warning wraps and wrapped /usage bars & KV values")
    func parseNarrowPaneClaudeStartupAndUsage() {
        let overline = String(repeating: "▔", count: 60)

        let startupRaw = """
         ▐▛███▛█   Claude Code v2.1.332
        ▝▜██████▀  Opus 5.5 with medium effort · Claude Pro
         ▝▝   ▝▝   ~/Documents/workspace/collie

        Updated: 30 features, 194 fixes, 53 other changes
        code.claude.com/docs/en/changelog for details

        ⚠ Code Mode (experimental) is on · this session can be
        resumed only with Code Mode on
        """
        let startupBlocks = ReaderFormatter.format(startupRaw)
        #expect(startupBlocks.count == 1)
        guard case .sessionBanner(_, let banner) = startupBlocks[0] else {
            Issue.record("Expected single .sessionBanner, got \(startupBlocks)")
            return
        }
        #expect(banner.version == "v2.1.332")
        #expect(banner.noticeTitle == "Code Mode (experimental) is on")
        #expect(banner.noticeBody?.contains("this session can be resumed only with Code Mode on") == true)
        #expect(banner.noticeBody?.contains("Updated: 30 features") == true)

        // Scrolled-off standalone `⚠ Code Mode` + narrow-pane wrapped `/usage` modal
        let narrowUsageRaw = """
        ⚠ Code Mode (experimental) is on · this session can be
        resumed only with Code Mode on
        \(overline)
          Settings  Status   Config   Usage   Stats

          Current session
          ██
          3% used
          Resets 6:20pm (Asia/Shanghai)

          Current week (all models)

          0% used
          Resets Dec 2 at 11am
          (Asia/Shanghai)

          What's contributing to your usage?
          Approximate · sessions on this computer only

          Last 24h · shares overlap

          Nothing over 10% in this period — try the other
          window.

          Usage credits
          Usage credits are off · /usage-credits to turn them
          on

          Session
          Estimated cost:         $0.0000
          Total duration (API):   0s
          Total duration (wall):  5s
          Total code changes:     0 lines added, 0 lines
          removed
          Usage:                  0 input, 0 output, 0 cache
          read, 0 cache write

          ←/→ to switch · d to show day · w to show week · Esc to close
        """
        let blocks = ReaderFormatter.format(narrowUsageRaw)
        #expect(blocks.count == 2)
        if case .systemEvent(_, let callout) = blocks[0] {
            #expect(callout.kind == .callout)
            #expect(callout.title == "Code Mode (experimental) is on")
            #expect(callout.detail == "this session can be resumed only with Code Mode on")
        } else {
            Issue.record("Expected standalone .systemEvent(.callout) first, got \(blocks[0])")
        }

        guard case .metricPanel(_, let panel) = blocks[1] else {
            Issue.record("Expected .metricPanel second, got \(blocks[1])")
            return
        }
        let usageBars = panel.sections.first { $0.id == "usage" }?.bars ?? []
        #expect(usageBars.count == 2)
        #expect(usageBars[0].label == "Current session")
        #expect(usageBars[0].percent == 3.0)
        #expect(usageBars[0].detail == "Resets 6:20pm (Asia/Shanghai)")
        #expect(usageBars[1].label == "Current week (all models)")
        #expect(usageBars[1].percent == 0.0)
        #expect(usageBars[1].detail == "Resets Dec 2 at 11am (Asia/Shanghai)")

        let sessionKVs = panel.sections.first { $0.id == "session" }?.keyValues ?? []
        #expect(sessionKVs.first { $0.key == "Total code changes" }?.value == "0 lines added, 0 lines removed")
        #expect(sessionKVs.first { $0.key == "Usage" }?.value == "0 input, 0 output, 0 cache read, 0 cache write")
        #expect(panel.footnote?.contains("try the other window.") == true)
        #expect(panel.footnote?.contains("turn them on") == true)

        // Compact Claude Code v2.1.332 `/context` summary line (`90 MCP tools · 3 memory files · 86 skills`)
        let compactContextRaw = """
        ❯ /context
          ⎿ \u{00A0}Context usage
             ⛀ ⛀ ⛁ ⛁ ⛁ ⛀ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   Opus 5.5
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   claude-opus-5-5
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   24.3k/1m tokens (2%)
             ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶ ⛶   ⛁ Skills: 10k (1%)

             Auto-compact window:  1m tokens

             90 MCP tools · 3 memory files · 86 skills

             /context all to expand
        """
        let compactCtxBlocks = ReaderFormatter.format(compactContextRaw)
        #expect(compactCtxBlocks.count == 2)
        if case .metricPanel(_, let ctxPanel) = compactCtxBlocks[1] {
            let loaded = ctxPanel.sections.first { $0.id == "resources" }?.keyValues ?? []
            #expect(loaded.first?.value == "90 MCP tools · 3 memory files · 86 skills")
            #expect(ctxPanel.footnote == "/context all to expand")
        } else {
            Issue.record("Expected .metricPanel for compact Claude /context, got \(compactCtxBlocks)")
        }
    }

    private func statusTexts(_ blocks: [ReaderBlock]) -> [[String]] {
        blocks.compactMap { if case .statusGroup(_, let steps) = $0 { steps.map(\.text) } else { nil } }
    }

    private func fileChanges(_ blocks: [ReaderBlock]) -> [ReaderFileChange] {
        blocks.compactMap { if case .fileChange(_, let change) = $0 { change } else { nil } }
    }

    private func paragraphTexts(_ blocks: [ReaderBlock]) -> [String] {
        blocks.compactMap { if case .paragraph(_, let text) = $0 { text } else { nil } }
    }

    private static let claudePromptBox = """
    ──────────────────────────────────────────────────────────────────────────────────────────
    ❯
    ──────────────────────────────────────────────────────────────────────────────────────────

      ⏵⏵ bypass permissions on · 1 background task · esc to interrupt · ↓ to manage
    """

    @Test("Claude Edit/Write results become fileChange blocks, including a diff whose header scrolled off the viewport")
    func claudeDiffsBecomeFileChanges() throws {
        let raw = """
              2166              let pending = try await repository.pendingAssets()
              2168 -            items = pending.filter {
              2169 -                !hidden.contains($0.id)
              2168 +            items = pending.filter { _ in
              2169 +                true
              2170              }.map { entry in

          Called XcodeBuildMCP · 1 failed

        ⏺ Update(~/work/App/Store.swift)
          ⎿  Added 1 line, removed 1 line
              1889
              1890 -            consume(targets.count)
              1890 +            consume(deleted.count)
             ...
              2165          do {

          Ran 1 shell command
          ⎿  Found 1 new diagnostic issue in 1 file (ctrl+o to expand)

        ⏺ Write(~/work/App/Probe.swift)
          ⎿  Wrote 76 lines to ~/work/App/Probe.swift
               1 import Photos
               2
               3 - not a removal in a preview
             … +73 lines

        ⏺ 全部通过。

        ✢ Improvising… (26m 1s · ↓ 30.1k tokens)

        \(Self.claudePromptBox)
        """
        let blocks = ReaderFormatter.format(raw)
        let changes = fileChanges(blocks)
        try #require(changes.count == 3)

        #expect(changes[0].verb == "DIFF")
        #expect(changes[0].path == nil)
        #expect(changes[0].addedCount == 2 && changes[0].removedCount == 2)

        #expect(changes[1].verb == "EDIT")
        #expect(changes[1].path == "~/work/App/Store.swift")
        #expect(changes[1].lines.map(\.kind) == [.context, .removed, .added, .gap, .context])
        #expect(changes[1].lines[2].number == 1890)
        #expect(changes[1].lines[2].text == "            consume(deleted.count)")

        #expect(changes[2].verb == "WRITE")
        #expect(changes[2].addedCount == 76 && changes[2].removedCount == 0)
        #expect(changes[2].hiddenLineCount == 73)
        #expect(changes[2].lines.allSatisfy { $0.kind == .context })

        // Line-numbered code never leaks into prose; the live spinner stays an active status step.
        #expect(paragraphTexts(blocks) == ["全部通过。"])
        #expect(statusTexts(blocks) == [
            ["Called XcodeBuildMCP · 1 failed"],
            ["Ran 1 shell command", "Found 1 new diagnostic issue in 1 file"],
            ["Improvising… (26m 1s · ↓ 30.1k tokens)"],
        ])
        guard case .statusGroup(_, let tail)? = blocks.last else {
            Issue.record("spinner should be the tail block")
            return
        }
        #expect(tail.last?.icon == "ellipsis.circle")
    }

    @Test("Claude diff rows wrapped by a narrow pane rejoin without inventing rows or dropping the wrapped space")
    func claudeNarrowDiffWraps() throws {
        let raw = """
        ⏺ Write(~/work/dem…/Codes.txt)
          ⎿  Wrote 12 lines to ~/work/demo-review
             -missing/Codes.txt
               3 Batch: 00000000-0000-4000-8000-000000000004 (50
                 0 codes; first 10 below)
               4 Expires: 2027-02-24

        ⏺ Update(a.swift)
          ⎿  Added 3 lines
              391 +    func testReviewHidesQueuedItemsMissingFr
                  +omLibrary() async throws {
              392 +        let (store, library, runtime) = try
                  +await makeStore()
              393 +        let ids = (0..<3).map { asset($0).id
                  + }
              394              cache.removeObject(forKey:
                    identifier as NSString)

        ⏺ ok

        \(Self.claudePromptBox)
        """
        let changes = fileChanges(ReaderFormatter.format(raw))
        try #require(changes.count == 2)
        #expect(changes[0].path == "~/work/demo-review-missing/Codes.txt")
        #expect(changes[0].lines.map(\.number) == [3, 4])
        #expect(changes[0].lines[0].text == "Batch: 00000000-0000-4000-8000-000000000004 (500 codes; first 10 below)")
        #expect(changes[1].lines.map(\.text) == [
            "    func testReviewHidesQueuedItemsMissingFromLibrary() async throws {",
            "        let (store, library, runtime) = try await makeStore()",
            "        let ids = (0..<3).map { asset($0).id }",
            "            cache.removeObject(forKey: identifier as NSString)",
        ])
    }

    @Test("Claude tool output, compound summaries and wrapped arguments fold into one statusGroup; prose stays prose")
    func claudeToolRunsFold() {
        let raw = """
        ⏺ 我先查配置。 · summary

          Searched for 4 patterns, read 1 file, listed 1
          directory, ran 15 shell commands · 1 failed

        ⏺ Bash(tool one --help 2>&1; tool two --help 2>&1; tool three values
              --help 2>&1)
          ⎿  DESCRIPTION
               Manage codes.
             … +51 lines
          ⎿  (another command ran in this repository at the same time; a change made by either may show under either result)

        ⏺ Stop Task
          ⎿  Server/test_sim · stopped

        ⏺ 处理完了，Update(x) 这类写法在正文里不算工具。
          · summary

          Read the notes, then ran into trouble.

        ⏺ Bash(false)
          ⎿  Error: Exit code 1

             details after a blank row

        \(Self.claudePromptBox)
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(statusTexts(blocks) == [
            [
                "Searched for 4 patterns, read 1 file, listed 1 directory, ran 15 shell commands · 1 failed",
                "Bash(tool one --help 2>&1; tool two --help 2>&1; tool three values --help 2>&1)",
                "DESCRIPTION\n  Manage codes.\n… +51 lines",
                "Stop Task",
                "Server/test_sim · stopped",
            ],
            ["Bash(false)", "Error: Exit code 1\ndetails after a blank row"],
        ])
        #expect(paragraphTexts(blocks) == [
            "我先查配置。",
            "处理完了，Update(x) 这类写法在正文里不算工具。",
            "Read the notes, then ran into trouble.",
        ])
    }

    @Test("A running tool is still a tool on the frame where its blinking bullet is hidden")
    func claudeBlinkingBullet() {
        let raw = """
        ⏺ 开始。

          Running xcrun simctl install
              3FC9AF01…
          ⎿  $ xcrun simctl install
             3FC9AF01…

        ✢ Enchanting… (2m · ↓ 1k tokens)
          ⎿  ◻ Verify

        \(Self.claudePromptBox)
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(paragraphTexts(blocks) == ["开始。"])
        #expect(statusTexts(blocks) == [[
            "Running xcrun simctl install 3FC9AF01…", "$ xcrun simctl install 3FC9AF01…",
            "Enchanting… (2m · ↓ 1k tokens)", "Verify",
        ]])
    }

    @Test("Claude prose keeps real line breaks, rejoins forced wraps, nests lists, and drops prompt-box notices and drafts")
    func claudeProseLayout() {
        let raw = """
        ⏺ This sentence is long enough that the pane had to wrap it before reaching its
          final words here.

          AAAA-1111
          BBBB-2222

          改了什么
          - 第一项：
            - 子项
          ▎ 引用一行
          ▎ - 引用列表

        ✻ Cooked for 32s · done 2:22 PM

        ※ recap: 已经提交。 (disable recaps in /config)

                    No Chrome or computer use: exit and run a new session without Code Mode here
        ──────────────────────────────────────────────────────────────────────────────────────────
        ❯ 桌面上没发出去的草稿
        ──────────────────────────────────────────────────────────────────────────────────────────
          ⏵⏵ bypass permissions on
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(paragraphTexts(blocks) == [
            "This sentence is long enough that the pane had to wrap it before reaching its final words here.",
            "AAAA-1111\nBBBB-2222",
        ])
        let quotes = blocks.compactMap { if case .blockquote(_, let text) = $0 { text } else { nil } }
        #expect(quotes == ["引用一行"])
        let headings = blocks.compactMap { if case .heading(_, _, let text) = $0 { text } else { nil } }
        #expect(headings == ["改了什么"])
        let indents = blocks.compactMap { if case .bulletItem(_, _, let level, _) = $0 { level } else { nil } }
        #expect(indents == [0, 1, 0])
        let recap = blocks.compactMap { block -> String? in
            if case .systemEvent(_, let event) = block, event.kind == .callout { event.detail } else { nil }
        }
        #expect(recap == ["已经提交。"])
        #expect(!blocks.contains { if case .userPrompt = $0 { true } else { false } })
        #expect(!blocks.contains { $0.plainCopyText.contains("No Chrome") })
    }

    @Test("fileChange keeps its block ID while later transcript output streams in")
    func claudeFileChangeIDStability() throws {
        let edit = """
        ⏺ Update(a.swift)
          ⎿  Added 1 line
              10 +let a = 1

        """
        let before = ReaderFormatter.format(edit)
        let after = ReaderStreamReconciler.reconcile(
            previous: before,
            next: ReaderFormatter.format(edit + "\n⏺ 完成。\n")
        )
        #expect(before.count == 1)
        #expect(after.blocks.first?.id == before.first?.id)
        #expect(after.blocks.count == 2)
    }

    /// Samples every display frame while a card expands/collapses inside the real table.
    @MainActor
    private final class FrameSampler: NSObject {
        struct Sample { let cellHeight: CGFloat; let contentHeight: CGFloat; let contentTop: CGFloat }
        var samples: [Sample] = []
        var read: () -> Sample?
        private var link: CADisplayLink?
        init(read: @escaping () -> Sample?) { self.read = read }
        func start() {
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            self.link = link
        }
        func stop() { link?.invalidate(); link = nil }
        @objc private func tick() { if let s = read() { samples.append(s) } }
    }

    @MainActor
    private final class GeometryProbe { var frame: CGRect = .zero }

    /// Finds the accessibility element whose label contains `text` and activates it like a tap.
    @MainActor
    private func activate(_ text: String, in root: NSObject) -> Bool {
        let label = root.accessibilityLabel ?? ""
        if root.accessibilityTraits.contains(.button), label.contains(text), root.accessibilityActivate() { return true }
        if let elements = root.accessibilityElements {
            for case let element as NSObject in elements where activate(text, in: element) { return true }
        }
        let count = root.accessibilityElementCount()
        if count != NSNotFound && count > 0 {
            for idx in 0..<count {
                if let child = root.accessibilityElement(at: idx) as? NSObject, activate(text, in: child) {
                    return true
                }
            }
        }
        if let view = root as? UIView {
            for sub in view.subviews where activate(text, in: sub) { return true }
        }
        return false
    }

    @MainActor
    @Test("Expanding any collapsible card keeps row height, content height and header position locked together on every frame",
          arguments: ["status", "diff", "subagent"])
    func cardExpansionIsFrameCoherent(kind: String) async throws {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else { return }
        let previousRoot = window.rootViewController
        defer {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }

        let card: ReaderBlock
        let tapLabel: String
        switch kind {
        case "status":
            card = .statusGroup(id: 2, steps: (0..<9).map { ReaderStatusStep(id: $0, icon: "circle.fill", text: "Ran command \($0)") })
            tapLabel = "Ran command 8"
        case "diff":
            card = .fileChange(id: 2, change: ReaderFileChange(
                verb: "EDIT", path: "a/b.swift", addedCount: 1, removedCount: 0,
                lines: (1...30).map { ReaderDiffLine(kind: $0 == 15 ? .added : .context, number: $0, text: "    let v\($0) = \($0)") },
                hiddenLineCount: 0
            ))
            tapLabel = "SHOW ALL"
        default:
            card = .subagentGroup(id: 2, agents: [
                ReaderSubagentItem(id: "a", name: "Explorer", role: nil, status: .completed, summary: "Done", steps: (0..<6).map { "Read file \($0)" }),
            ])
            tapLabel = "Explorer"
        }
        let blocks: [ReaderBlock] = [.paragraph(id: 1, text: "before"), card, .paragraph(id: 3, text: "after")]

        let probe = GeometryProbe()
        let vc = TEChatContainerViewController(
            isReaderMode: true, isLoadingEmpty: false, blocks: blocks, insertedBlockIDs: [], liveRevealBlockIDs: [],
            liveRevealDeadline: 0, pendingOutgoingText: nil, streamRevision: 1, scrollToBottomToken: 0, isModalPresented: false,
            onNearBottomChanged: { _ in }, onKeyboardVisibilityChanged: { _ in }, onBindDismissKeyboard: { _ in },
            onRefresh: {}, onTapReaderBackground: {},
            readerHeader: Text("HEADER").padding(8), emptyState: EmptyView(),
            blockRow: { block, _, _ in
                ReaderBlockRow(block: block, isNewlyInserted: false, allowLiveReveal: false, onCopyCode: { _ in }, onCopyTable: { _ in })
                    .equatable()
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                        if block.id == 2 { probe.frame = frame }
                    }
            },
            pendingBubble: { _ in EmptyView() }, terminalContent: EmptyView(), overlay: EmptyView(),
            dock: Text("DOCK").frame(height: 110)
        )
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))

        func findTable(_ root: UIView) -> UITableView? {
            (root as? UITableView) ?? root.subviews.lazy.compactMap { findTable($0) }.first
        }
        let table = try #require(findTable(vc.view))
        let path = IndexPath(row: 2, section: 0)
        let cell = try #require(table.cellForRow(at: path))
        let margins = cell.bounds.height - probe.frame.height
        let restingTop = probe.frame.minY
        let restingHeight = cell.bounds.height

        for phase in ["expand", "collapse"] {
            let sampler = FrameSampler {
                guard let cell = table.cellForRow(at: path) else { return nil }
                let shown = cell.layer.presentation()?.bounds.height ?? cell.bounds.height
                return .init(cellHeight: shown, contentHeight: probe.frame.height + margins, contentTop: probe.frame.minY)
            }
            let label = phase == "collapse" && kind == "diff" ? "COLLAPSE" : tapLabel
            sampler.start()
            let tapped = activate(label, in: cell)
            #expect(tapped, "\(kind)/\(phase): no tappable element '\(label)'")
            try await Task.sleep(for: .milliseconds(700))
            sampler.stop()

            let heights = sampler.samples.map(\.cellHeight)
            let worstGap = sampler.samples.map { abs($0.cellHeight - $0.contentHeight) }.max() ?? 0
            let worstDrift = sampler.samples.map { abs($0.contentTop - restingTop) }.max() ?? 0
            let distinct = Set(heights.map { Int($0) }).count
            let biggestStep = zip(heights, heights.dropFirst()).map { abs($0 - $1) }.max() ?? 0
            let travel = (heights.max() ?? 0) - (heights.min() ?? 0)
            print("[EXPANSION] \(kind)/\(phase) gap=\(worstGap) drift=\(worstDrift) frames=\(distinct) step=\(biggestStep) travel=\(travel)")

            #expect(travel > 30, "\(kind)/\(phase): row never resized")
            #expect(worstGap <= 1.5, "\(kind)/\(phase): row and content sizes disagree by \(worstGap)pt")
            #expect(worstDrift <= 1, "\(kind)/\(phase): card header moved by \(worstDrift)pt")
            #expect(distinct >= 5, "\(kind)/\(phase): resize was not animated (\(distinct) distinct heights)")
        }
        #expect(abs((table.cellForRow(at: path)?.bounds.height ?? 0) - restingHeight) <= 0.5)
    }

    @MainActor
    private final class ReaderTableHarness {
        let vc: TEChatContainerViewController<Text, EmptyView, AnyView, EmptyView, EmptyView, EmptyView, AnyView>
        let table: UITableView
        private let window: UIWindow
        private let previousRoot: UIViewController?
        private var revision = 1

        private static func row(_ block: ReaderBlock, _: Bool, _: Bool) -> AnyView {
            AnyView(ReaderBlockRow(block: block, isNewlyInserted: false, allowLiveReveal: false, onCopyCode: { _ in }, onCopyTable: { _ in }).equatable())
        }

        init?(blocks: [ReaderBlock], viewState: ReaderViewState = ReaderViewState()) {
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            guard let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first else { return nil }
            self.window = window
            previousRoot = window.rootViewController
            vc = TEChatContainerViewController(
                isReaderMode: true, isLoadingEmpty: false, blocks: blocks, insertedBlockIDs: [], liveRevealBlockIDs: [],
                liveRevealDeadline: 0, pendingOutgoingText: nil, streamRevision: 1, scrollToBottomToken: 0, isModalPresented: false,
                viewState: viewState,
                onNearBottomChanged: { _ in }, onKeyboardVisibilityChanged: { _ in }, onBindDismissKeyboard: { _ in },
                onRefresh: {}, onTapReaderBackground: {}, readerHeader: Text("HEADER"), emptyState: EmptyView(),
                blockRow: Self.row, pendingBubble: { _ in EmptyView() }, terminalContent: EmptyView(), overlay: EmptyView(),
                dock: AnyView(Text("DOCK").frame(height: 110))
            )
            window.rootViewController = vc
            window.makeKeyAndVisible()
            vc.view.layoutIfNeeded()
            func find(_ root: UIView) -> UITableView? {
                (root as? UITableView) ?? root.subviews.lazy.compactMap { find($0) }.first
            }
            guard let table = find(vc.view) else { return nil }
            self.table = table
        }

        func update(_ blocks: [ReaderBlock]) {
            revision += 1
            vc.applyUpdate(
                isReaderMode: true, isLoadingEmpty: false, blocks: blocks, insertedBlockIDs: [], liveRevealBlockIDs: [],
                liveRevealDeadline: 0, pendingOutgoingText: nil, streamRevision: revision, scrollToBottomToken: 0, isModalPresented: false,
                onNearBottomChanged: { _ in }, onKeyboardVisibilityChanged: { _ in }, onBindDismissKeyboard: { _ in },
                onRefresh: {}, onTapReaderBackground: {}, readerHeader: Text("HEADER"), emptyState: EmptyView(),
                blockRow: Self.row, pendingBubble: { _ in EmptyView() }, terminalContent: EmptyView(), overlay: EmptyView(),
                dock: AnyView(Text("DOCK").frame(height: 110))
            )
        }

        func height(_ row: Int) -> CGFloat { table.rectForRow(at: IndexPath(row: row, section: 0)).height }
        func tearDown() {
            window.rootViewController = previousRoot
            window.makeKeyAndVisible()
        }
    }

    private static func statusCard(_ id: Int, label: String, count: Int = 8) -> ReaderBlock {
        .statusGroup(id: id, steps: (0..<count).map {
            ReaderStatusStep(id: $0, icon: "circle.fill", text: $0 == count - 1 ? label : "Ran command \($0)")
        })
    }

    @MainActor
    @Test("An expanded card stays expanded after scrolling away and never leaks its state into a reused cell")
    func expansionSurvivesScrollAndReuse() async throws {
        let blocks: [ReaderBlock] = (0..<40).map { Self.statusCard($0 + 1, label: "Card \($0) end") }
        let harness = try #require(ReaderTableHarness(blocks: blocks))
        defer { harness.tearDown() }
        // Let the initial jump to the bottom happen first.
        try await Task.sleep(for: .milliseconds(300))
        harness.table.setContentOffset(.zero, animated: false)
        harness.table.layoutIfNeeded()

        let collapsed = harness.height(1)
        let cell = try #require(harness.table.cellForRow(at: IndexPath(row: 1, section: 0)))
        #expect(activate("Card 0 end", in: cell))
        try await Task.sleep(for: .milliseconds(600))
        let expanded = harness.height(1)
        #expect(expanded > collapsed + 60)

        for y in stride(from: 0, through: Int(harness.table.contentSize.height), by: 200) {
            harness.table.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            harness.table.layoutIfNeeded()
            for path in harness.table.indexPathsForVisibleRows ?? [] where path.row > 1 {
                #expect(abs(harness.height(path.row) - collapsed) <= 0.5, "row \(path.row) inherited expansion")
                let text = harness.table.cellForRow(at: path)?.bounds.height ?? collapsed
                #expect(abs(text - collapsed) <= 0.5)
            }
        }
        harness.table.setContentOffset(.zero, animated: false)
        harness.table.layoutIfNeeded()
        #expect(abs(harness.height(1) - expanded) <= 0.5)
    }

    @MainActor
    @Test("Reversing a toggle mid-flight and streaming new content during an expansion both land on exact heights")
    func expansionSurvivesInterruptions() async throws {
        let card = Self.statusCard(1, label: "Target end")
        let tail = ReaderBlock.paragraph(id: 2, text: "tail")
        let harness = try #require(ReaderTableHarness(blocks: [card, tail]))
        defer { harness.tearDown() }
        try await Task.sleep(for: .milliseconds(200))
        let path = IndexPath(row: 1, section: 0)
        let collapsed = harness.height(1)

        // Reverse halfway.
        #expect(activate("Target end", in: try #require(harness.table.cellForRow(at: path))))
        try await Task.sleep(for: .milliseconds(90))
        #expect(activate("Target end", in: try #require(harness.table.cellForRow(at: path))))
        try await Task.sleep(for: .milliseconds(600))
        #expect(abs(harness.height(1) - collapsed) <= 0.5)

        // Stream while expanding: the animation keeps going and the new row shows up once it has landed.
        #expect(activate("Target end", in: try #require(harness.table.cellForRow(at: path))))
        try await Task.sleep(for: .milliseconds(90))
        let midway = harness.height(1)
        harness.update([card, tail, .paragraph(id: 3, text: "streamed")])
        let afterUpdate = harness.height(1)
        #expect(abs(afterUpdate - midway) <= 60, "stream update snapped the expansion")
        try await Task.sleep(for: .milliseconds(700))
        #expect(harness.table.numberOfRows(inSection: 0) == 4)
        let expanded = harness.height(1)
        #expect(expanded > collapsed + 60)

        // A content change while expanded re-measures to the new natural height.
        harness.update([Self.statusCard(1, label: "Target end", count: 14), tail, .paragraph(id: 3, text: "streamed")])
        harness.table.layoutIfNeeded()
        #expect(harness.height(1) > expanded + 60)
    }

    @MainActor
    @Test("Inline tokens never make a line taller than the plain sentence, in any role and Dynamic Type size",
          arguments: [TETextRole.body, .footnote, .caption, .mono(11.5)])
    func inlineTokensFollowBaseSize(role: TETextRole) {
        func height(_ text: String, _ size: DynamicTypeSize) -> CGFloat {
            UIHostingController(rootView: TEInlineText(text, role: role).lineLimit(1).fixedSize().dynamicTypeSize(size))
                .sizeThatFits(in: CGSize(width: 10_000, height: 10_000)).height
        }
        for size in [DynamicTypeSize.large, .xSmall, .accessibility2] {
            let plain = height("plain words only", size)
            for token in ["TestFlight build", "on iPhone now", "see `code` here", "run /review now", "--flag on", "a.swift file",
                          "~/a/b/c path", "https://example.com x", "10/10 VALID", "**bold** words"] {
                let styled = height(token, size)
                #expect(styled <= plain + 0.5, "\(role) @\(size): '\(token)' is \(styled)pt vs \(plain)pt")
            }
        }
    }

    // MARK: - Cache tiers

    private func temporaryRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("collie-tests-\(UUID().uuidString)", isDirectory: true)
    }

    private func scratchDefaults() -> UserDefaults {
        UserDefaults(suiteName: "collie-tests-\(UUID().uuidString)")!
    }

    @MainActor
    private func makeCaches(_ root: URL, defaults: UserDefaults) -> CollieCaches {
        CollieCaches(cacheRoot: root.appendingPathComponent("caches"), dataRoot: root.appendingPathComponent("data"), defaults: defaults)
    }

    private func record(_ text: String, identity: String?, checksum: String? = "1:1", at date: Date = Date()) -> CachedSessionRecord {
        CachedSessionRecord(identity: identity, rawText: text, checksum: checksum, lineWindow: 320, stateSeq: 1, capturedAt: date)
    }

    @Test("Disk tier evicts least recently used entries at its cap and drops a whole machine at once")
    func diskStoreCapAndScope() async {
        let store = ProtectedDiskStore(root: temporaryRoot(), byteLimit: 1000)
        let machine = UUID(), other = UUID()
        for index in 0..<4 {
            await store.store(Data(repeating: 1, count: 300), for: .init(scope: machine, name: "\(index)"))
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(await store.totalBytes() <= 1000)
        #expect(await store.data(for: .init(scope: machine, name: "3")) != nil)
        #expect(await store.data(for: .init(scope: machine, name: "0")) == nil)
        await store.store(Data([1]), for: .init(scope: other, name: "keep"))
        await store.removeScope(machine)
        #expect(await store.data(for: .init(scope: machine, name: "3")) == nil)
        #expect(await store.data(for: .init(scope: other, name: "keep")) != nil)
    }

    @MainActor
    @Test("Session content survives a relaunch, but never shows up under a different conversation in the same pane")
    func sessionCacheIdentity() async {
        let root = temporaryRoot(), defaults = scratchDefaults()
        let key = SessionCacheKey(machineID: UUID(), paneID: "w1:p1")
        let first = makeCaches(root, defaults: defaults)
        first.sessions.store(record("⏺ hello", identity: "claude:A"), blocks: ReaderFormatter.format("⏺ hello"), for: key)
        await first.sessions.flush()

        let relaunched = makeCaches(root, defaults: defaults)
        #expect(await relaunched.sessions.load(key, identity: "claude:A")?.record.rawText == "⏺ hello")
        #expect(relaunched.sessions.memoryEntry(for: key, identity: "claude:B") == nil)

        let other = makeCaches(root, defaults: defaults)
        #expect(await other.sessions.load(key, identity: "claude:B") == nil)
        // The stale record is gone for good, not merely hidden.
        #expect(await makeCaches(root, defaults: defaults).sessions.load(key, identity: "claude:A") == nil)
    }

    @MainActor
    @Test("Turning persistence off stops writing and deletes what was stored; clearing the cache keeps drafts")
    func cachePrivacyControls() async {
        let root = temporaryRoot(), defaults = scratchDefaults()
        let key = SessionCacheKey(machineID: UUID(), paneID: "p")
        let caches = makeCaches(root, defaults: defaults)
        caches.sessions.store(record("secret", identity: nil), blocks: [], for: key)
        caches.drafts.setText("unsent", for: key)
        await caches.flush()
        #expect(await caches.sessions.diskBytes() > 0)

        defaults.set(false, forKey: SessionContentCache.persistDefaultsKey)
        await caches.sessions.removePersisted()
        caches.sessions.store(record("secret 2", identity: nil), blocks: [], for: key)
        await caches.flush()
        #expect(await caches.sessions.diskBytes() == 0)

        await caches.clear()
        #expect(makeCaches(root, defaults: defaults).drafts.draft(for: key).text == "unsent")
        await caches.removeMachine(key.machineID)
        #expect(makeCaches(root, defaults: defaults).drafts.draft(for: key).isEmpty)
    }

    @Test("Cached content never offers live choices or a running spinner")
    func cachedPresentationIsInert() {
        let panel = ReaderInteractivePanel(
            kind: .approval, title: "Bash", subtitle: nil, searchQuery: nil, tabs: [], metadata: [], commandPreview: nil,
            options: [], slider: nil, bodyLines: [], footerHint: nil, actions: [], hasCursorNavigation: false
        )
        let blocks: [ReaderBlock] = [
            .paragraph(id: 1, text: "text"),
            .statusGroup(id: 2, steps: [
                ReaderStatusStep(id: 0, icon: "circle.fill", text: "Ran 1 shell command"),
                ReaderStatusStep(id: 1, icon: "ellipsis.circle", text: "Improvising… (3s)"),
            ]),
            .interactivePanel(id: 3, panel: panel),
        ]
        #expect(CachedSessionPresentation.isAwaitingChoice(blocks))
        let shown = CachedSessionPresentation.blocks(from: blocks)
        #expect(shown.map(\.id) == [1, 2])
        guard case .statusGroup(_, let steps)? = shown.last else {
            Issue.record("status group should remain")
            return
        }
        #expect(steps.map(\.text) == ["Ran 1 shell command"])
    }

    @Test("Conditional pane reads parse all answers and keep the pane text byte-exact")
    func conditionalReads() {
        #expect(SSHConnectionManager.parseConditionalRead("COLLIE_SAME:12:34") == .unchanged)
        #expect(SSHConnectionManager.parseConditionalRead("COLLIE_SUM:12:34\n⏺ a\n\n") == .content("⏺ a\n\n", checksum: "12:34"))
        // A shell that cannot run the probe still yields plain text.
        #expect(SSHConnectionManager.parseConditionalRead("plain") == .content("plain", checksum: nil))
        let command = SSHConnectionManager.conditionalReadCommand(herdr: "herdr", paneId: "w1:p'1", lines: 320, checksum: "1:2")
        #expect(command.contains(ShellEscaping.quote("w1:p'1")))
        #expect(command.contains("'1:2'"))
    }

    @Test("Prefetch takes blocked agents first, then recent sessions, without duplicates")
    func prefetchOrder() {
        let machine = MachineProfile(name: "m", host: "h", username: "u", authMethod: .password)
        func item(_ pane: String, _ status: HerdrAgentStatus) -> AggregatedAgentItem {
            AggregatedAgentItem(machine: machine, workspaceLabel: "", tabLabel: "", agent: HerdrAgent(
                agent: "claude", agentStatus: status, paneId: pane, tabId: "", workspaceId: ""
            ), pane: nil)
        }
        let agents = [item("a", .idle), item("b", .blocked), item("c", .working), item("d", .idle)]
        let recents = ["c", "b", "a", "d"].map { SessionCacheKey(machineID: machine.id, paneID: $0) }
        #expect(SSHConnectionManager.prefetchCandidates(agents: agents, recents: recents).map(\.agent.paneId) == ["b", "c", "a"])
    }

    @Test("Herdr agent session decodes into an identity that changes with the conversation")
    func agentSessionIdentity() throws {
        let json = #"{"agent":"claude","pane_id":"w1:p1","agent_status":"idle","terminal_id":"t1","agent_session":{"agent":"claude","kind":"id","source":"herdr:claude","value":"abc"}}"#
        #expect(try JSONDecoder().decode(HerdrAgent.self, from: Data(json.utf8)).sessionIdentity == "claude:abc")
        let plain = #"{"agent":"agy","pane_id":"w1:p1","agent_status":"idle","terminal_id":"t1"}"#
        #expect(try JSONDecoder().decode(HerdrAgent.self, from: Data(plain.utf8)).sessionIdentity == "agy:t1")
    }

    private actor FakeRemote: RemoteFileProvider {
        var content: Data?
        var modifiedAt = Date(timeIntervalSince1970: 100)
        var isOnline = true
        private(set) var downloads = 0

        init(_ text: String) { content = Data(text.utf8) }
        func set(_ text: String?, modifiedAt date: Date) { content = text.map { Data($0.utf8) }; modifiedAt = date }
        func setOnline(_ value: Bool) { isOnline = value }

        func stat(_ path: String) async throws -> RemoteFileInfo {
            guard isOnline else { throw CollieSSHError.timedOut }
            guard let content else { throw CollieSSHError.remoteFileMissing(path) }
            return RemoteFileInfo(resolvedPath: path, size: Int64(content.count), modifiedAt: modifiedAt)
        }

        func download(_ info: RemoteFileInfo, to url: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
            downloads += 1
            try (content ?? Data()).write(to: url)
            progress(1)
        }
    }

    @Test("Remote files are revalidated: reused when unchanged, refetched when overwritten in place, kept when offline")
    func remoteFileCacheValidation() async throws {
        let cache = RemoteFileCache(root: temporaryRoot())
        let remote = FakeRemote("v1")
        let machine = UUID()
        func fetch(max: Int64 = 1000) async throws -> CachedRemoteFile {
            try await cache.fetch("/tmp/shot.png", machineID: machine, from: remote, maxBytes: max)
        }
        #expect(try await fetch().source == .remote)
        #expect(try await fetch().source == .cache)
        #expect(await remote.downloads == 1)

        // Same size, newer mtime: an agent overwrote its screenshot.
        await remote.set("v2", modifiedAt: Date(timeIntervalSince1970: 200))
        let refreshed = try await fetch()
        #expect(refreshed.source == .remote)
        #expect(try String(contentsOf: refreshed.localURL, encoding: .utf8) == "v2")
        #expect(refreshed.localURL.lastPathComponent == "shot.png")

        await remote.setOnline(false)
        guard case .offline = try await fetch().source else {
            Issue.record("offline copy expected")
            return
        }
        await remote.setOnline(true)

        // A deleted file must not be resurrected from cache.
        await remote.set(nil, modifiedAt: Date())
        await #expect(throws: CollieSSHError.self) { try await fetch() }

        await remote.set("a much longer body", modifiedAt: Date(timeIntervalSince1970: 300))
        await #expect(throws: CollieSSHError.self) { try await fetch(max: 5) }
        await cache.removeMachine(machine)
        #expect(await cache.totalBytes() == 0)
    }

    @Test("Remote file cache stays under its cap and never evicts the file it just fetched")
    func remoteFileCacheCap() async throws {
        let cache = RemoteFileCache(root: temporaryRoot(), byteLimit: 5_000)
        let machine = UUID()
        for index in 0..<6 {
            let remote = FakeRemote(String(repeating: "x", count: 1_000))
            _ = try await cache.fetch("/f\(index).txt", machineID: machine, from: remote, maxBytes: 10_000)
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await cache.totalBytes() <= 5_000)
        #expect(await cache.cachedFile("/f5.txt", machineID: machine) != nil)
        #expect(await cache.cachedFile("/f0.txt", machineID: machine) == nil)
    }

    // MARK: - Attachments

    @MainActor
    private final class FakeUploader {
        var failures = 0
        private(set) var started: [String] = []
        private(set) var peak = 0
        private var running = 0

        func upload(_ url: URL, _ name: String, _ progress: @Sendable (Double) -> Void) async throws -> String {
            started.append(name)
            running += 1
            peak = max(peak, running)
            defer { running -= 1 }
            try await Task.sleep(for: .milliseconds(40))
            if failures > 0 {
                failures -= 1
                throw CollieSSHError.timedOut
            }
            progress(1)
            return "/remote/\(name)"
        }
    }

    @MainActor
    private func waitUntil(_ timeout: Duration = .seconds(3), _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    @MainActor
    @Test("Attachments upload two at a time, survive failure and relaunch, and leave nothing behind once sent")
    func attachmentQueueLifecycle() async throws {
        let root = temporaryRoot()
        let key = SessionCacheKey(machineID: UUID(), paneID: "p")
        let drafts = DraftStore(root: root)
        let uploader = FakeUploader()
        uploader.failures = 1
        let queue = AttachmentQueue(key: key, drafts: drafts, upload: uploader.upload)
        for index in 0..<4 { try await queue.stage(data: Data("x".utf8), filename: "file \(index).pdf") }
        await waitUntil { !queue.isUploading }

        #expect(uploader.peak <= 2)
        #expect(queue.hasFailures)
        let failed = try #require(queue.items.first { if case .failed = $0.phase { true } else { false } })
        drafts.flush()

        // Relaunch: uploaded ones keep their remote path, the failed one is queued again from its local copy.
        let restored = AttachmentQueue(key: key, drafts: DraftStore(root: root), upload: uploader.upload)
        #expect(restored.items.count == 4)
        #expect(restored.items.first { $0.id == failed.id }?.phase == .queued)
        restored.resume()
        await waitUntil { !restored.isUploading }
        #expect(!restored.hasFailures)
        #expect(restored.items.allSatisfy { $0.remotePath != nil })

        let ids = restored.items.map(\.id)
        restored.setHidden(ids, true)
        #expect(restored.visibleItems.isEmpty)
        restored.clearSent(ids)
        #expect(restored.items.isEmpty)
        #expect(ids.allSatisfy { !FileManager.default.fileExists(atPath: drafts.fileURL(for: $0, filename: "").path) })
    }

    @Test("Attachment names are safe to paste unquoted, keep CJK, and never collide")
    func attachmentNaming() {
        #expect(AttachmentNaming.sanitized("my report (final).PDF") == "my_report_final.PDF")
        #expect(AttachmentNaming.sanitized("设计稿 v2.png") == "设计稿_v2.png")
        #expect(AttachmentNaming.sanitized("../../etc/passwd") == "etc_passwd")
        #expect(AttachmentNaming.sanitized("$(rm -rf).sh") == "rm_-rf.sh")
        #expect(AttachmentNaming.sanitized("....") == "file")
        #expect(AttachmentNaming.remoteName(for: "a.png", token: "x1") == "a-x1.png")
        #expect(AttachmentNaming.remoteName(for: "a.png") != AttachmentNaming.remoteName(for: "a.png"))
    }

    @Test("Remote file detection covers deliverables and text, skips URLs, and source files cannot crowd out deliverables")
    func remoteFileDetection() {
        let code = (0..<60).map { "Read Sources/App/File\($0).swift" }.joined(separator: "\n")
        let raw = """
        已生成 ~/out/报告.pdf 和 ./demo/clip.mp4，数据在 /tmp/data.jsonl
        见 https://example.com/files/skip.pdf ，归档 build/app.tar.gz
        \(code)
        """
        let files = RemoteFileDetector.detect(in: raw, cwd: "/w", homeDir: "/home/u")
        let paths = Set(files.map(\.path))
        #expect(paths.isSuperset(of: ["/home/u/out/报告.pdf", "/w/demo/clip.mp4", "/w/build/app.tar.gz"]))
        #expect(!paths.contains { $0.contains("skip.pdf") })
        #expect(files.count { $0.kind == .text } == 20)
        #expect(FileKind(filename: "a.JSONL") == .text)
        #expect(FileKind(filename: "a.unknown") == .other)
    }

    @Test("Delimited text parses quoted fields; text preview refuses binary and caps large files")
    func textPreviewContent() throws {
        let table = try #require(DelimitedText.parse("name,note\n\"a, b\",\"say \"\"hi\"\"\"\nc\n", delimiter: ","))
        #expect(table.headers == ["name", "note"])
        #expect(table.rows == [["a, b", "say \"hi\""], ["c", ""]])
        #expect(DelimitedText.parse("just one line", delimiter: ",") == nil)

        let root = temporaryRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let binary = root.appendingPathComponent("b.txt")
        try Data([0x41, 0x00, 0x42]).write(to: binary)
        #expect(TextFileContent(url: binary) == nil)
        let big = root.appendingPathComponent("big.log")
        try Data(String(repeating: "line\n", count: 200_000).utf8).write(to: big)
        let content = try #require(TextFileContent(url: big))
        #expect(content.isTruncated)
        #expect(content.text.utf8.count <= TextFileContent.byteLimit)
    }

    // MARK: - Controller on cached content

    @MainActor
    private func offlineController(_ caches: CollieCaches, machine: MachineProfile) -> TerminalSessionController {
        let store = MachineStore()
        let manager = SSHConnectionManager(machineStore: store, keyStore: SSHKeyStore())
        let agent = HerdrAgent(agent: "claude", agentStatus: .idle, paneId: "w1:p1", tabId: "", workspaceId: "", terminalId: "t1")
        return TerminalSessionController(
            target: .herdrAgent(machine: machine, agent: agent, workspaceLabel: "ws"), connectionManager: manager, caches: caches
        )
    }

    @MainActor
    @Test("A revisited session shows cached content on its first frame, refuses blind keys, and gives undelivered text back")
    func cachedSessionIsReadableButInert() async throws {
        let caches = makeCaches(temporaryRoot(), defaults: scratchDefaults())
        // Nothing listens here and there is no password, so every connection attempt fails fast.
        let machine = MachineProfile(name: "gone", host: "127.0.0.1", port: 1, username: "u", authMethod: .password)
        let key = SessionCacheKey(machineID: machine.id, paneID: "w1:p1")
        let raw = "⏺ 上次的回复。"
        caches.sessions.store(record(raw, identity: "claude:t1"), blocks: ReaderFormatter.format(raw), for: key)

        let controller = offlineController(caches, machine: machine)
        #expect(controller.readerBlocks.count == 1)
        guard case .cached = controller.contentState else {
            Issue.record("expected cached content")
            return
        }

        controller.sendKeySequence(["enter"])
        #expect(controller.bannerMessage != nil)

        try await controller.attachments.stage(data: Data("x".utf8), filename: "a.pdf")
        await waitUntil { !controller.attachments.isUploading }
        #expect(controller.attachments.hasFailures)

        var restored: String?
        controller.onRestoreDraft = { restored = controller.recoverSubmission($0) }
        controller.submitComposer(text: "继续")
        await waitUntil(.seconds(10)) { restored != nil }
        #expect(restored == "继续")
        #expect(controller.pendingOutgoingText == nil)
        #expect(controller.attachments.visibleItems.count == 1)
        #expect(controller.readerBlocks.count == 1, "failing to connect must not wipe what is on screen")
    }

    @MainActor
    @Test("Reopening a session restores reading position and expanded cards")
    func readerViewStateRestores() async throws {
        let blocks: [ReaderBlock] = (0..<60).map { Self.statusCard($0 + 1, label: "Card \($0) end") }
        let state = ReaderViewState()
        state.isNearBottom = false
        state.anchor = .init(blockID: 21, offset: 40)
        state.expandedSections = [23: ["steps"]]
        let harness = try #require(ReaderTableHarness(blocks: blocks, viewState: state))
        defer { harness.tearDown() }
        try await Task.sleep(for: .milliseconds(300))

        let anchorY = harness.table.rectForRow(at: IndexPath(row: 21, section: 0)).minY - harness.table.contentOffset.y
        #expect(abs(anchorY - 40) <= 1)
        #expect(harness.height(23) > harness.height(22) + 60)
        #expect(abs(harness.height(24) - harness.height(22)) <= 0.5)

        harness.table.setContentOffset(CGPoint(x: 0, y: 300), animated: false)
        harness.table.layoutIfNeeded()
        harness.vc.viewWillDisappear(false)
        let saved = try #require(state.anchor)
        let savedY = harness.table.rectForRow(at: IndexPath(row: saved.blockID, section: 0)).minY - 300
        #expect(abs(savedY - saved.offset) <= 1)
    }

    // MARK: - Stitching live screens onto history

    private static func screen(_ rows: [String], working: Bool = true) -> String {
        (rows + ["", working ? "✢ Improvising… (12s · ↓ 1k tokens)" : "✻ Worked for 12s", "",
                 String(repeating: "─", count: 80), "❯", String(repeating: "─", count: 80), "  ⏵⏵ bypass permissions on"]).joined(separator: "\n")
    }

    private static func history(_ range: Range<Int>) -> [String] {
        range.map { "  - finding number \($0): value \($0 * 7)" }
    }

    @Test("A one-screen live read extends known history instead of replacing it, even under a pinned prompt row")
    func stitchOverlap() {
        let deep = Self.screen(["⏺ start"] + Self.history(0..<200), working: false)
        let live = Self.screen(["❯ pinned prompt at the top of the view"] + Self.history(170..<215))
        let merged = TranscriptStitcher.merge(previous: deep, next: live, isWorking: true, maxLines: 1000)
        let rows = merged.components(separatedBy: "\n")
        for number in 0..<215 {
            #expect(rows.count { $0.hasPrefix("  - finding number \(number):") } == 1, "row \(number)")
        }
        #expect(!merged.contains("pinned prompt"))
        #expect(!merged.contains("Worked for 12s"), "old bottom chrome must not survive in the middle")
        #expect(merged.contains("Improvising"))
    }

    @Test("Output that scrolled past is marked and healed by the next deep read; an idle screen without overlap starts fresh")
    func stitchGap() {
        let deep = Self.screen(["⏺ start"] + Self.history(0..<100), working: false)
        let far = Self.screen(Self.history(400..<440))
        let gapped = TranscriptStitcher.merge(previous: deep, next: far, isWorking: true, maxLines: 1000)
        #expect(gapped.contains(TranscriptStitcher.gapLine))
        #expect(gapped.contains("finding number 99:") && gapped.contains("finding number 439:"))

        let full = Self.screen(["⏺ start"] + Self.history(0..<440), working: false)
        let healed = TranscriptStitcher.merge(previous: gapped, next: full, isWorking: false, maxLines: 1000)
        #expect(!healed.contains(TranscriptStitcher.gapLine))
        #expect(healed.components(separatedBy: "\n").count { $0.contains("finding number 250:") } == 1)

        let cleared = Self.screen(["⏺ brand new conversation", "  with different words entirely"], working: false)
        #expect(TranscriptStitcher.merge(previous: deep, next: cleared, isWorking: false, maxLines: 1000) == cleared)
        #expect(TranscriptStitcher.merge(previous: "", next: far, isWorking: true, maxLines: 1000) == far)
        let capped = TranscriptStitcher.merge(previous: deep, next: Self.screen(Self.history(80..<120)), isWorking: true, maxLines: 60)
        #expect(capped.components(separatedBy: "\n").count <= 60)
    }

    @Test("Diff rows below a pinned prompt at the top of a fullscreen view are still a diff")
    func pinnedPromptThenOrphanDiff() {
        let raw = """
        ❯ [Image #1] 看一下这个问题
              397 +        XCTAssertEqual(a, b)
              398 +        XCTAssertEqual(c, d)
              399 +

        ⏺ 完成。

        \(Self.claudePromptBox)
        """
        let blocks = ReaderFormatter.format(raw)
        #expect(fileChanges(blocks).map(\.addedCount) == [3])
        #expect(paragraphTexts(blocks) == ["完成。"])
    }

    @Test("Agent cards decode terminal titles, avoid repeating bare CLI names, and surface live previews")
    func agentCardTitlesAndPreviews() throws {
        let machine = MachineProfile(name: "dev-mac", host: "100.1.1.1", username: "u", authMethod: .password)

        // 1. Claude with terminal_title_stripped -> uses task title, context shows host · project
        let claudeJSON = #"{"agent":"claude","pane_id":"w9:p1","agent_status":"idle","cwd":"/Users/u/workspace/demo-app","terminal_title":"✳ 修复登录状态同步","terminal_title_stripped":"修复登录状态同步"}"#
        let claudeAgent = try JSONDecoder().decode(HerdrAgent.self, from: Data(claudeJSON.utf8))
        let claudeItem = AggregatedAgentItem(machine: machine, workspaceLabel: "demo-app", tabLabel: "1", agent: claudeAgent, pane: nil)
        #expect(claudeItem.primaryTitle == "修复登录状态同步")
        #expect(claudeItem.cliShortLabel == "CLAUDE")
        #expect(claudeItem.contextSubtitle == "dev-mac · demo-app")

        // 2. Bare agy with no name/title -> promotes project folder instead of repeating `agy AGY`
        let agyAgent = HerdrAgent(agent: "agy", name: nil, agentStatus: .working, paneId: "w5:p1", tabId: "t1", workspaceId: "w5", cwd: "/Users/u/workspace/dev-notes")
        let agyItem = AggregatedAgentItem(machine: machine, workspaceLabel: "dev-notes", tabLabel: "1", agent: agyAgent, pane: nil)
        #expect(agyItem.primaryTitle == "dev-notes")
        #expect(agyItem.cliShortLabel == "AGY")
        #expect(agyItem.contextSubtitle == "dev-mac")

        // 3. Explicit non-generic name -> preserved as primaryTitle
        let namedAgent = HerdrAgent(agent: "claude", name: "collie-claude", agentStatus: .idle, paneId: "wB:p2", tabId: "t2", workspaceId: "wB", cwd: "/Users/u/workspace/collie")
        let namedItem = AggregatedAgentItem(machine: machine, workspaceLabel: "collie", tabLabel: "2", agent: namedAgent, pane: nil)
        #expect(namedItem.primaryTitle == "collie-claude")
        #expect(namedItem.contextSubtitle == "dev-mac · collie")

        // 4. Preview summary extraction prioritizes active step when working and conclusion when done
        let blocks: [ReaderBlock] = [
            .userPrompt(id: 1, text: "帮我查一下首页交互怎么改"),
            .statusGroup(id: 2, steps: [ReaderStatusStep(id: 1, icon: "terminal", text: "Bash xcodebuild test")]),
            .paragraph(id: 3, text: "73 项单元测试全部通过，可以发 TestFlight。")
        ]
        let summary = SessionPreviewSummary.extract(from: blocks, capturedAt: Date(timeIntervalSince1970: 1000))
        #expect(summary.lastUserPrompt == "帮我查一下首页交互怎么改")
        #expect(summary.resolvedPreview(status: .done, agentMessage: nil) == "73 项单元测试全部通过，可以发 TestFlight。")
        #expect(summary.resolvedPreview(status: .blocked, agentMessage: "是否允许执行 git push？") == "是否允许执行 git push？")
    }

    @Test("Agent launch command builder resolves CLI flags, extra args, shell paths, and Herdr responses")
    func agentLaunchCommandBuilder() throws {
        // 1. Per-CLI resolved arguments
        let claudeOpts = AgentLaunchOptions(
            modeChoiceID: "plan",
            effortChoiceID: "high",
            enabledToggleIDs: ["continue", "worktree"],
            model: "opus",
            extraArgsText: "--add-dir '../my shared dir' --append-system-prompt \"be concise\""
        )
        #expect(claudeOpts.resolvedArguments(for: .claude) == [
            "--model", "opus",
            "--permission-mode", "plan",
            "--effort", "high",
            "--continue",
            "--worktree",
            "--add-dir", "../my shared dir",
            "--append-system-prompt", "be concise"
        ])

        let codexOpts = AgentLaunchOptions(
            modeChoiceID: "auto",
            effortChoiceID: "xhigh",
            enabledToggleIDs: ["search", "no-alt-screen"],
            model: "gpt-5.4"
        )
        #expect(codexOpts.resolvedArguments(for: .codex) == [
            "--model", "gpt-5.4",
            "--approve-for-me",
            "-c", "model_reasoning_effort=xhigh",
            "--search",
            "--no-alt-screen"
        ])

        let agyOpts = AgentLaunchOptions(
            modeChoiceID: "accept-edits",
            effortChoiceID: "max",
            enabledToggleIDs: ["skip-perms", "sandbox"]
        )
        #expect(agyOpts.resolvedArguments(for: .agy) == [
            "--mode", "accept-edits",
            "--effort", "max",
            "--dangerously-skip-permissions",
            "--sandbox"
        ])

        let geminiOpts = AgentLaunchOptions(
            modeChoiceID: "yolo",
            enabledToggleIDs: ["skip-trust", "resume"],
            model: "gemini-2.5-pro"
        )
        #expect(geminiOpts.resolvedArguments(for: .gemini) == [
            "--model", "gemini-2.5-pro",
            "--yolo",
            "--skip-trust",
            "--resume", "latest"
        ])

        // 2. Shell path expression safely expands ~ without breaking spaces or quotes
        #expect(AgentLaunchCommandBuilder.shellPathExpression("~") == "\"$HOME\"")
        #expect(AgentLaunchCommandBuilder.shellPathExpression("~/workspace/my app") == "\"$HOME/\"'workspace/my app'")
        #expect(AgentLaunchCommandBuilder.shellPathExpression("/tmp/it's here") == "'/tmp/it'\"'\"'s here'")
        #expect(AgentLaunchCommandBuilder.displayPath("/Users/u/workspace/collie", remoteHome: "/Users/u") == "~/workspace/collie")

        // 3. Name generator produces Herdr-valid unique names (^[a-z][a-z0-9_-]{0,31}$)
        #expect(AgentLaunchNameGenerator.isValid("claude-collie"))
        #expect(!AgentLaunchNameGenerator.isValid("123-bad"))
        #expect(!AgentLaunchNameGenerator.isValid("UPPER"))
        #expect(!AgentLaunchNameGenerator.isValid(String(repeating: "a", count: 33)))
        let unique = AgentLaunchNameGenerator.generateUnique(
            kind: .claude,
            directory: "~/workspace/My App.v2",
            existingNames: ["claude-my-app-v2"]
        )
        #expect(unique == "claude-my-app-v2-2")
        #expect(AgentLaunchNameGenerator.isValid(unique))

        // 4. Wrapped command output & Herdr JSON decoding
        let wrappedErr = "__SONDE_RC__=1\n{\"error\":{\"code\":\"agent_not_ready\",\"message\":\"waiting for trust prompt\"}}"
        let parsedErr = AgentLaunchCommandBuilder.parseWrappedOutput(wrappedErr)
        #expect(parsedErr.exitCode == 1)
        let rpcErr = AgentLaunchCommandBuilder.decodeRPCError(from: parsedErr.body)
        #expect(rpcErr?.code == "agent_not_ready")

        let tabJSON = """
        {"id":"cli:tab:create","result":{"type":"tab_created","tab":{"tab_id":"w5:t2","workspace_id":"w5","label":"claude","number":2,"focused":false,"pane_count":1,"agent_status":"idle"},"root_pane":{"pane_id":"w5:p2","tab_id":"w5:t2","workspace_id":"w5","cwd":"/Users/u/workspace/collie","focused":false,"agent_status":"idle"}}}
        """
        let tabResp = try JSONDecoder().decode(HerdrTabCreatedResponse.self, from: Data(tabJSON.utf8))
        #expect(tabResp.result?.rootPane.paneId == "w5:p2")

        // 5. Remote directory listing parser
        let listing = try AgentLaunchCommandBuilder.parseDirectoryListing("__SONDE_PWD__=/Users/u/workspace\ncollie\nalpha proj\n")
        #expect(listing.resolvedPath == "/Users/u/workspace")
        #expect(listing.subdirectories == ["alpha proj", "collie"])
    }

    @Test("MachineProfile backward-compatible spaceID decoding, SpaceStore HQ rules, and topic title priority")
    @MainActor
    func spaceModelHQAndTitleResolution() throws {
        // 1. Legacy MachineProfile JSON without spaceID defaults cleanly to personal
        let legacyJSON = """
        {"id":"11111111-1111-1111-1111-111111111111","name":"DEV-MAC","host":"100.1.1.1","tailscaleDomain":"","port":22,"username":"u","authMethod":{"password":{}},"herdrPath":"","osHint":"macOS","remoteUploadDir":"/tmp/collie-uploads"}
        """
        let decodedLegacy = try JSONDecoder().decode(MachineProfile.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.spaceID == SpaceProfile.personalID)

        // 2. Topic prompt skips trivial acks and slash commands, cleans attachment tags, and stays sticky across shallow visible peeks
        let blocks: [ReaderBlock] = [
            .userPrompt(id: 1, text: "[Image #1] 讨论标题识别与多任务卡片切换方案"),
            .paragraph(id: 2, text: "已给出网格与大卡两套方案。"),
            .userPrompt(id: 3, text: "/model"),
            .userPrompt(id: 4, text: "开干吧")
        ]
        let fullSummary = SessionPreviewSummary.extract(
            from: blocks,
            capturedAt: Date(timeIntervalSince1970: 100),
            stateSeq: 10,
            sessionIdentity: "agy:s1"
        )
        #expect(fullSummary.topicPrompt == "讨论标题识别与多任务卡片切换方案")
        #expect(fullSummary.lastUserPrompt == "开干吧")

        // Shallow visible-only peek loses the scrolled-off userPrompt -> sticky merge retains topic for same sessionIdentity
        let shallowSame = SessionPreviewSummary.extract(
            from: [.paragraph(id: 10, text: "正在编译 SpaceDeckView.swift…")],
            capturedAt: Date(timeIntervalSince1970: 120),
            stateSeq: 11,
            sessionIdentity: "agy:s1"
        ).mergingStickyTopic(from: fullSummary)
        #expect(shallowSame.topicPrompt == "讨论标题识别与多任务卡片切换方案")

        // Different conversation in same pane must NOT inherit old topic
        let shallowNewConv = SessionPreviewSummary.extract(
            from: [.paragraph(id: 11, text: "全新会话输出")],
            capturedAt: Date(timeIntervalSince1970: 140),
            stateSeq: 12,
            sessionIdentity: "agy:s2"
        ).mergingStickyTopic(from: fullSummary)
        #expect(shallowNewConv.topicPrompt == nil)

        // 3. SpaceStore HQ matching & title resolution priority (alias > terminalTitle > topicPrompt > customName > project)
        let suiteName = "collie.test.space.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let tempFile = FileManager.default.temporaryDirectory.appendingPathComponent("spaces-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tempFile) }

        let store = SpaceStore(defaults: defaults, storageURL: tempFile)
        let personalMachine = MachineProfile(name: "DEV-MAC", host: "100.1.1.1", username: "dev", authMethod: .password, spaceID: SpaceProfile.personalID)
        let workMachine = MachineProfile(name: "WORK-LAPTOP", host: "100.1.1.2", username: "dev", authMethod: .password, spaceID: SpaceProfile.workID)

        let hqAgent = HerdrAgent(agent: "agy", name: nil, agentStatus: .done, paneId: "wC:p1", tabId: "t1", workspaceId: "wC", cwd: "/Users/dev/workspace")
        let workerAgent = HerdrAgent(agent: "agy", name: "agy-collie", agentStatus: .working, paneId: "wD:p2", tabId: "t2", workspaceId: "wD", cwd: "/Users/dev/workspace/collie")
        let workAgent = HerdrAgent(agent: "claude", name: nil, agentStatus: .blocked, paneId: "w1:p1", tabId: "t1", workspaceId: "w1", cwd: "/Users/dev/work/demo-api")

        let hqItem = AggregatedAgentItem(machine: personalMachine, workspaceLabel: "workspace", tabLabel: "1", agent: hqAgent, pane: nil)
        let workerItem = AggregatedAgentItem(machine: personalMachine, workspaceLabel: "collie", tabLabel: "2", agent: workerAgent, pane: nil)
        let workItem = AggregatedAgentItem(machine: workMachine, workspaceLabel: "demo-api", tabLabel: "1", agent: workAgent, pane: nil)
        let all = [hqItem, workerItem, workItem]

        // Directory rule `~/workspace` auto-matches personal HQ without manual pinning
        #expect(store.resolvedHQ(for: SpaceProfile.personalID, in: all, remoteHomeLookup: { _ in "/Users/dev" })?.cacheKey == hqItem.cacheKey)
        #expect(store.resolvedHQ(for: SpaceProfile.workID, in: all, remoteHomeLookup: { _ in "/Users/dev" }) == nil)

        // Manual pin overrides rule, and clearing pin restores directory rule
        store.pinHQ(workerItem, remoteHomeDir: "/Users/dev")
        #expect(store.resolvedHQ(for: SpaceProfile.personalID, in: all, remoteHomeLookup: { _ in "/Users/dev" })?.cacheKey == workerItem.cacheKey)
        store.clearHQPin(for: SpaceProfile.personalID)

        // Topic prompt beats bare auto-generated `agy-collie`, and local custom alias beats topic prompt
        #expect(store.resolvedTitle(for: workerItem, summary: fullSummary) == "讨论标题识别与多任务卡片切换方案")
        store.setAlias("自定义中文备注", machineID: personalMachine.id, paneID: workerAgent.paneId, sessionIdentity: workerAgent.sessionIdentity)
        #expect(store.resolvedTitle(for: workerItem, summary: fullSummary) == "自定义中文备注")
        store.setAlias("", machineID: personalMachine.id, paneID: workerAgent.paneId, sessionIdentity: workerAgent.sessionIdentity)
        #expect(store.resolvedTitle(for: workerItem, summary: fullSummary) == "讨论标题识别与多任务卡片切换方案")
    }

    // MARK: - SSH Error Formatting, Real-World Reader Fidelity & Inline Links

    @Test("SSHErrorFormatter classifies cancellation/retriable transport errors and formats readable Chinese messages")
    func sshErrorFormatterClassification() {
        #expect(SSHErrorFormatter.isCancellation(CancellationError()))
        #expect(!SSHErrorFormatter.isRetriableTransportError(CancellationError()))

        #expect(SSHErrorFormatter.isRetriableTransportError(CollieSSHError.timedOut))
        #expect(!SSHErrorFormatter.isRetriableTransportError(CollieSSHError.missingPassword))
        #expect(!SSHErrorFormatter.isRetriableTransportError(CollieSSHError.remoteFileMissing("/tmp/x.png")))

        let hostMismatch = KnownHostMismatchError(host: "100.1.1.1:22", expected: "SHA256:aaa", actual: "SHA256:bbb")
        #expect(!SSHErrorFormatter.isRetriableTransportError(hostMismatch))
        #expect(SSHErrorFormatter.userMessage(for: hostMismatch).contains("主机密钥变更"))

        let opaque = NSError(domain: "NIOCore.ChannelError", code: 5, userInfo: [
            NSLocalizedDescriptionKey: "The operation couldn’t be completed. (NIOCore.ChannelError error 5.)"
        ])
        #expect(SSHErrorFormatter.isRetriableTransportError(opaque))
        let msg = SSHErrorFormatter.userMessage(for: opaque)
        #expect(!msg.contains("The operation couldn"))
        #expect(!msg.isEmpty)
    }

    @Test("ReaderFormatter preserves agy headings, nested lists, thinking steps, footnotes, and post-table blockquotes")
    func agyRealWorldTranscriptFidelity() {
        let promptRule = String(repeating: "─", count: 120)
        let raw = """
        ○ Thought for 2m 10s (Analyzing network routes...)
        ● Ran (ls -la ~/workspace)
        ▸ Thought for 52s
          判断

          瓶颈不在本地链路，而在选路策略：

          1. 第一条配置：
              • 二级子项 A
                  • 三级子项 B
              • 二级子项 C

          节点实测：
           节点组 │ 解锁 │ 说明
          ────────┼──────┼──────
           HK 组  │ Full │ 正常
           SG 组  │ Full │ 稳定
          │ 验证边界说明：此处紧跟表格下方，不应被吞进表格。
          │ 实机测试后确认。
          ──────
          拟执行的优化方案（先向你确认）
          因为涉及修改配置，确认后我会按以下步骤做：

          [1]: Suno https://suno.com/song/111
          [2]: Suno https://suno.com/song/222

          待确认与风险

          • 回滚方式：把 yaml_bak/MC_nexiantys.yaml.bak-20261130 覆盖回原文件。

        \(promptRule)
        >
        \(promptRule)
        ? for shortcuts                                               auto · Gemini 4 Neon · high
        """

        let blocks = ReaderFormatter.format(raw)

        // 1. `▸ Thought for 52s` folds into statusGroup (never a bullet!)
        let statusGroups = blocks.compactMap { block -> [ReaderStatusStep]? in
            if case .statusGroup(_, let steps) = block { return steps }
            return nil
        }
        #expect(statusGroups.count == 1)
        #expect(statusGroups[0].contains { $0.text == "Thought for 52s" })

        // 2. Standalone & divider-preceded headings recognized cleanly
        let headings = blocks.compactMap { block -> String? in
            if case .heading(_, _, let text) = block { return text }
            return nil
        }
        #expect(headings.contains("判断"))
        #expect(headings.contains("节点实测"))
        #expect(headings.contains("拟执行的优化方案（先向你确认）"))
        #expect(headings.contains("待确认与风险"))

        // 3. Multi-level nested list levels (0 -> 1 -> 2 -> 1) preserved
        let bulletIndents = blocks.compactMap { block -> (String, Int)? in
            if case .bulletItem(_, _, let indent, let text) = block { return (text, indent) }
            return nil
        }
        #expect(bulletIndents.contains { $0.0.contains("第一条配置") && $0.1 == 0 })
        #expect(bulletIndents.contains { $0.0.contains("二级子项 A") && $0.1 == 1 })
        #expect(bulletIndents.contains { $0.0.contains("三级子项 B") && $0.1 == 2 })
        #expect(bulletIndents.contains { $0.0.contains("二级子项 C") && $0.1 == 1 })

        // 4. Table ends cleanly before blockquote, and blockquote is emitted as `.blockquote`
        let tables = blocks.compactMap { block -> [[String]]? in
            if case .table(_, _, let rows) = block { return rows }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].count == 2)
        let quotes = blocks.compactMap { block -> String? in
            if case .blockquote(_, let text) = block { return text }
            return nil
        }
        #expect(quotes.count == 1)
        #expect(quotes[0].contains("验证边界说明"))
        #expect(quotes[0].contains("实机测试后确认"))

        // 5. Footnotes stay separated on distinct blocks (not mashed into one line)
        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(paragraphs.contains { $0 == "[1]: Suno https://suno.com/song/111" })
        #expect(paragraphs.contains { $0 == "[2]: Suno https://suno.com/song/222" })
    }

    @Test("ReaderInlineStyler links URLs/file paths, preserves suffixed paths, and avoids false fraction hits on 01/07/14")
    func inlineStylerLinksAndPathIntegrity() {
        let styledPath = ReaderInlineStyler.style(
            "把 yaml_bak/MC_nexiantys.yaml.bak-20261130 覆盖，访问 http://127.0.0.1:5173 测试",
            role: .body
        )
        let links = styledPath.runs.compactMap { run -> (String, URL)? in
            guard let link = run.link else { return nil }
            return (String(styledPath[run.range].characters), link)
        }
        #expect(links.contains { $0.0 == "yaml_bak/MC_nexiantys.yaml.bak-20261130" && ReaderInlineStyler.extractFilePath(from: $0.1) == "yaml_bak/MC_nexiantys.yaml.bak-20261130" })
        #expect(links.contains { $0.0 == "http://127.0.0.1:5173" && $0.1.absoluteString == "http://127.0.0.1:5173" })

        // `01/07/14` must NOT be partially colored green as `01/07`
        let styledNodes = ReaderInlineStyler.style("HK 01/07/14 与 10/10 通过", role: .footnote)
        let greenTokens = styledNodes.runs.compactMap { run -> String? in
            guard run.foregroundColor == TE.green else { return nil }
            return String(styledNodes[run.range].characters)
        }
        #expect(greenTokens == ["10/10"])

        // Standalone ` /` alternation separator keeps its space instead of creating a fake `/video` slash command
        #expect(ReaderFormatter.joinReflowed("甚至还把 chiptune /", "video game synth") == "甚至还把 chiptune / video game synth")
        #expect(ReaderFormatter.joinReflowed("目录 /Users/dev/", "workspace") == "目录 /Users/dev/workspace")

        // Numbered list item directly followed by CJK (`4.微信输入法`) still splits as its own ordinal bullet, while `4.5` stays prose
        let compactOrdered = ReaderFormatter.format("1. 第一项\n4.微信输入法手感\n版本号 4.5 保持正文")
        let ordinals = compactOrdered.compactMap { block -> String? in
            if case .bulletItem(_, let marker, _, _) = block { return marker }
            return nil
        }
        #expect(ordinals == ["1.", "4."])
    }

    @Test("SSHConnectionManager.sendTextCommand prefers herdr agent prompt and falls back to bracketed paste with settle")
    func sendTextCommandUsesAgentPromptWithBracketedPasteFallback() {
        let multiline = "- 第一行问题\r\n第二行补充\u{001B}[201~尾部\r第三行"
        let cmd = SSHConnectionManager.sendTextCommand(
            herdr: "herdr",
            paneId: "w1:p3",
            agentTarget: "w1:p3",
            text: multiline,
            submit: true
        )
        // Primary path uses `agent prompt` with normalized newlines and stripped stray paste-end escape.
        #expect(cmd.contains("herdr agent prompt 'w1:p3' '- 第一行问题\n第二行补充尾部\n第三行'"))
        // Fallback wraps multiline agent input in bracketed paste with a settle pause before Enter.
        #expect(cmd.contains("herdr pane send-text 'w1:p3' '\u{001B}[200~- 第一行问题\n第二行补充尾部\n第三行\u{001B}[201~'"))
        #expect(cmd.contains("sleep 0.15 && herdr pane send-keys 'w1:p3' enter"))
        #expect(cmd.contains("agent_blocked"))

        // Long single-line prompt (>120 bytes) also gets bracketed-paste fallback + settle.
        let longText = String(repeating: "测试长文本", count: 25)
        let longCmd = SSHConnectionManager.sendTextCommand(
            herdr: "herdr",
            paneId: "w1:p3",
            agentTarget: "w1:p3",
            text: longText,
            submit: true
        )
        #expect(longCmd.contains("herdr agent prompt 'w1:p3'"))
        #expect(longCmd.contains("\u{001B}[200~\(longText)\u{001B}[201~"))
        #expect(longCmd.contains("sleep 0.15 && herdr pane send-keys 'w1:p3' enter"))

        // Single-line slash commands preserve the autocomplete settle path without `agent prompt`.
        let slashCmd = SSHConnectionManager.sendTextCommand(
            herdr: "herdr",
            paneId: "w1:p3",
            agentTarget: "w1:p3",
            text: "/model",
            submit: true
        )
        #expect(!slashCmd.contains("agent prompt"))
        #expect(!slashCmd.contains("\u{001B}[200~"))
        #expect(slashCmd == "herdr pane send-text 'w1:p3' '/model' && sleep 0.15 && herdr pane send-keys 'w1:p3' enter")

        // Plain non-agent Herdr panes do not inject bracketed paste sequences.
        let plainPaneCmd = SSHConnectionManager.sendTextCommand(
            herdr: "herdr",
            paneId: "w1:p1",
            agentTarget: nil,
            text: "echo hi\necho bye",
            submit: true
        )
        #expect(!plainPaneCmd.contains("agent prompt"))
        #expect(!plainPaneCmd.contains("\u{001B}[200~"))
        #expect(plainPaneCmd.contains("herdr pane send-text 'w1:p1' 'echo hi\necho bye'"))
    }

    @Test("ReaderFormatter keeps multiline structured prompts inside .userPrompt and strips multiline bottom drafts")
    func readerFormatterKeepsMultilineStructuredPromptsInsidePromptBox() {
        let fullRule = String(repeating: "─", count: 120)
        let agyRaw = """
        ────────────────────────────────────────────────────────────
        > 帮我检查下面几个问题：
          1. 输入框多行文本发送后是否完整
          2. 列表项不要掉出 prompt 框外
          - 包括无序列表

          第二段补充背景：
          这里还有一行说明。

        ○ Thought for 6s (Inspecting multiline prompt parsing...)
        ● Explored 1 file (ReaderFormatter.swift)

          已完成排查。
        \(fullRule)
        > 未发送草稿第一行
          未发送草稿第二行
        \(fullRule)
        ? for shortcuts                                                                                       auto · Gemini · high
        """

        let agyBlocks = ReaderFormatter.format(agyRaw)
        let agyPrompts = agyBlocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(agyPrompts.count == 1)
        #expect(agyPrompts[0].contains("帮我检查下面几个问题："))
        #expect(agyPrompts[0].contains("\n1. 输入框多行文本发送后是否完整"))
        #expect(agyPrompts[0].contains("\n2. 列表项不要掉出 prompt 框外"))
        #expect(agyPrompts[0].contains("\n- 包括无序列表"))
        #expect(agyPrompts[0].contains("\n\n第二段补充背景：\n这里还有一行说明。"))
        #expect(!agyPrompts[0].contains("未发送草稿"))

        // Nothing from the user prompt leaked into assistant bullets or paragraphs.
        let agyBullets = agyBlocks.compactMap { block -> String? in
            if case .bulletItem(_, _, _, let text) = block { return text }
            return nil
        }
        #expect(agyBullets.isEmpty)
        let agyParagraphs = agyBlocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(agyParagraphs == ["已完成排查。"])

        // Claude multiline prompt with blank line + bullets stays inside `.userPrompt`, while `⏺` reply stays outside.
        let claudeRaw = """
        ❯ 第一段需求：
          1. 修正换行
          2. 修正长文本

          第二段要求

        ⏺ 收到，马上改。
        \(fullRule)
        ❯
        \(fullRule)
        """
        let claudeBlocks = ReaderFormatter.format(claudeRaw)
        let claudePrompts = claudeBlocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(claudePrompts.count == 1)
        #expect(claudePrompts[0].contains("1. 修正换行"))
        #expect(claudePrompts[0].contains("第二段要求"))
        #expect(!claudePrompts[0].contains("收到，马上改"))

        // Freshly submitted agy prompt directly above an empty bottom input box must NOT be stripped.
        let freshlySubmitted = """
        ────────────────────────────────────────────────────────────
        > 刚发出去的第一行
          刚发出去的第二行
        \(fullRule)
        >
        \(fullRule)
        ? for shortcuts                                                                                       auto · Gemini · high
        """
        let freshBlocks = ReaderFormatter.format(freshlySubmitted)
        let freshPrompts = freshBlocks.compactMap { block -> String? in
            if case .userPrompt(_, let text) = block { return text }
            return nil
        }
        #expect(freshPrompts == ["刚发出去的第一行\n刚发出去的第二行"])
    }

    @Test("ReaderFormatter handles narrow-pane orphan bullets, wrapped more-actions, full Braille spinners, and live checklists")
    func readerFormatterLiveNarrowStatusAndOrphanBullets() {
        let raw = """
          验证结果

          • 模拟器交互验证（iPhone 17 Pro）：
              • 点选无参命令 /compact 后，输入框填入 /compact，命令面板立即消失。
              •
              在键盘展开态向下滑动底部切换条，键盘平滑收起无残影或跳动。

          风险 / 待真机确认项

          •
          微信输入法真机手势冲突：模拟器无法跑第三方输入法。

        ──────────────────────────────────────────────
        > 之前还会有一个问题：当输入框输入较多文本或者有换行的时候

        ○ Thought for 6m 18s (Initial assumption about dou...)
        ● Ran (herdr pane send-text --help; echo "---"; he...)
        ● Explored 2 files (SSHConnectionManager.swift, Te...)
        … 59 more actions (22 reads, 8 edits, 29 commands: 2
        f...
        ● Called 1 MCP tool (XcodeBuildMCP/test_sim)
        ● Ran 2 commands (1 failed) (ctrl+o to expand)
        ⣿ 2/4 steps · Running command... 2s
        └ ✓ Fix Herdr multiline and long prompt sending
          ✓ Fix Reader multiline prompt box parsing
          ● Add regression tests and run suite
          ○ Verify on herdr CLI and install to iPhone
        ──────────────────────────────────────────────
        >
        ──────────────────────────────────────────────
        esc to cancel             auto · Gemini · high
        """

        let blocks = ReaderFormatter.format(raw)

        // 1. Orphan `•` lines merge cleanly into proper bullet items (zero stray `•` paragraphs, zero swallowed `•` inside previous item).
        let paragraphs = blocks.compactMap { block -> String? in
            if case .paragraph(_, let text) = block { return text }
            return nil
        }
        #expect(paragraphs.isEmpty)

        let bullets = blocks.compactMap { block -> (Int, String)? in
            if case .bulletItem(_, _, let indent, let text) = block { return (indent, text) }
            return nil
        }
        #expect(bullets.count == 4)
        #expect(!bullets[1].1.contains("在键盘展开态"))
        #expect(bullets[2].1.hasPrefix("在键盘展开态"))
        #expect(bullets[3].1.hasPrefix("微信输入法真机手势冲突"))

        // 2. Wrapped `… 59 more actions ... 2\nf...` and `⣿` (U+28FF) stay inside ONE unbroken status group.
        let statusGroups = blocks.compactMap { block -> [ReaderStatusStep]? in
            if case .statusGroup(_, let steps) = block { return steps }
            return nil
        }
        #expect(statusGroups.count == 1)
        let steps = statusGroups[0]
        #expect(steps.contains { $0.text.contains("59 more actions") && $0.icon == "ellipsis" })
        #expect(steps.contains { $0.text == "2/4 steps · Running command... 2s" && $0.icon == "ellipsis.circle" })

        // 3. All 4 checklist rows preserve their exact done/active/pending states.
        let checklistSteps = steps.filter(\.isChecklistItem)
        #expect(checklistSteps.map(\.icon) == [
            ReaderStatusStep.checklistDoneIcon,
            ReaderStatusStep.checklistDoneIcon,
            ReaderStatusStep.checklistActiveIcon,
            ReaderStatusStep.checklistPendingIcon,
        ])
        #expect(checklistSteps.map(\.text) == [
            "Fix Herdr multiline and long prompt sending",
            "Fix Reader multiline prompt box parsing",
            "Add regression tests and run suite",
            "Verify on herdr CLI and install to iPhone",
        ])

        // 4. Category badges distinguish failed runs, warnings, live steps, and archived action counts.
        #expect(ReaderStepCategory.classify("Ran (set -e ...) failed").badge == "ERR")
        #expect(ReaderStepCategory.classify("Ran 2 commands (1 failed)").badge == "WARN")
        #expect(ReaderStepCategory.classify("2/4 steps · Running command... 2s").badge == "LIVE")
        #expect(ReaderStepCategory.classify("59 more actions (22 reads, 8 edits, 29 commands: 2 failed)").badge == "MORE")

        // 5. Everyday brand/OS names (`iPhone`, `iOS`) stay prose ink while real code symbols stay blue.
        let styled = ReaderInlineStyler.style("已为 iPhone (2)（iOS 27.2.1）修复 ReaderFormatter", role: .body)
        let blueTokens = styled.runs.compactMap { run -> String? in
            guard run.foregroundColor == TE.blue else { return nil }
            return String(styled[run.range].characters)
        }
        #expect(blueTokens == ["ReaderFormatter"])
    }

    @Test("TEChatContainerViewController.syncComposerTextView unmarks IME composition and clears composer text")
    @MainActor
    func syncComposerTextViewClearsMarkedIMEInput() async throws {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
        var boundSync: (@MainActor (String) -> Void)?
        var textBinding = "/usage"

        let vc = TEChatContainerViewController(
            isReaderMode: true, isLoadingEmpty: false, blocks: [], insertedBlockIDs: [], liveRevealBlockIDs: [],
            liveRevealDeadline: 0, pendingOutgoingText: nil, streamRevision: 0, scrollToBottomToken: 0, isModalPresented: false,
            onNearBottomChanged: { _ in }, onKeyboardVisibilityChanged: { _ in },
            onBindDismissKeyboard: { _ in },
            onBindSyncComposerText: { boundSync = $0 },
            onRefresh: {}, onTapReaderBackground: {},
            readerHeader: EmptyView(), emptyState: EmptyView(),
            blockRow: { _, _, _ in EmptyView() },
            pendingBubble: { _ in EmptyView() }, terminalContent: EmptyView(), overlay: EmptyView(),
            dock: TextField("输入指令", text: Binding(get: { textBinding }, set: { textBinding = $0 }), axis: .vertical)
                .frame(height: 44)
        )
        window.rootViewController = vc
        window.makeKeyAndVisible()
        vc.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(120))

        func findTextView(_ root: UIView) -> UITextView? {
            if let tv = root as? UITextView { return tv }
            return root.subviews.lazy.compactMap { findTextView($0) }.first
        }
        let tv = try #require(findTextView(vc.view))
        tv.becomeFirstResponder()
        tv.setMarkedText("/usage", selectedRange: NSRange(location: 6, length: 0))
        #expect(tv.markedTextRange != nil)

        let sync = try #require(boundSync)
        sync("")
        #expect(tv.markedTextRange == nil)
        #expect(tv.text == "")

        // Also verify replacing marked `/com` with `/compact` leaves clean unmarked text.
        tv.setMarkedText("/com", selectedRange: NSRange(location: 4, length: 0))
        #expect(tv.markedTextRange != nil)
        sync("/compact")
        #expect(tv.markedTextRange == nil)
        #expect(tv.text == "/compact")
        tv.resignFirstResponder()
    }

    @Test("SSHConnectionManager parses combined $HOME, resolved herdr path, and snapshot JSON")
    func combinedSnapshotWithResolvedHerdrPath() {
        let autoMachine = MachineProfile(name: "dev-mac", host: "dev-mac.ts.net", username: "dev", authMethod: .generatedKey(keyID: UUID()), herdrPath: "")
        let autoCmd = SSHConnectionManager.combinedSnapshotCommand(for: autoMachine)
        #expect(!autoCmd.contains("H=HERDR="))
        #expect(autoCmd.contains("HERDR=$(command -v herdr"))
        #expect(autoCmd.contains("printf '__COLLIE_HERDR__=%s\\n' \"$HERDR\""))
        #expect(autoCmd.contains("(\"$HERDR\" api snapshot)"))

        let customMachine = MachineProfile(name: "box", host: "box.ts.net", username: "dev", authMethod: .generatedKey(keyID: UUID()), herdrPath: "/custom/bin/herdr")
        let customCmd = SSHConnectionManager.combinedSnapshotCommand(for: customMachine)
        #expect(customCmd.contains("HERDR='/custom/bin/herdr'"))
        #expect(!customCmd.contains("H=HERDR="))

        let raw = """
        __COLLIE_HOME__=/Users/dev
        __COLLIE_HERDR__=/opt/homebrew/bin/herdr
        {"id":"1","result":{"type":"session_snapshot","snapshot":{"version":"0.9.5","protocol":22,"workspaces":[],"tabs":[],"panes":[],"agents":[]}}}
        """
        let parsed = SSHConnectionManager.parseCombinedSnapshotWithHerdr(raw)
        #expect(parsed.homeDir == "/Users/dev")
        #expect(parsed.resolvedHerdr == "/opt/homebrew/bin/herdr")
        #expect(parsed.snapshot?.protocol == 22)

        // Legacy output without __COLLIE_HERDR__ remains backward compatible.
        let legacy = """
        __COLLIE_HOME__=/home/dev
        {"id":"1","result":{"type":"session_snapshot","snapshot":{"version":"0.9.5","protocol":22,"workspaces":[],"tabs":[],"panes":[],"agents":[]}}}
        """
        let legacyParsed = SSHConnectionManager.parseCombinedSnapshotOutput(legacy)
        #expect(legacyParsed.homeDir == "/home/dev")
        #expect(legacyParsed.snapshot?.version == "0.9.5")
    }

    @Test("SSHConnectionManager batch visible peek command and parser round-trip multiple panes")
    func batchVisiblePeekRoundTrip() {
        let cmd = SSHConnectionManager.batchVisibleReadCommand(herdr: "/opt/homebrew/bin/herdr", paneIds: ["p1", "p2"])
        #expect(cmd.contains("pane read 'p1' --source visible"))
        #expect(cmd.contains("pane read 'p2' --source visible"))

        let raw = """
        __COLLIE_PANE_START__:p1
        hello from pane 1
        line 2
        __COLLIE_PANE_END__
        __COLLIE_PANE_START__:p2
        waiting for approval
        __COLLIE_PANE_END__
        """
        let parsed = SSHConnectionManager.parseBatchVisibleOutput(raw)
        #expect(parsed["p1"] == "hello from pane 1\nline 2")
        #expect(parsed["p2"] == "waiting for approval")
    }

    @Test("SondeDeepLink parses sonde:// and collie:// session, feed, and nodes URLs")
    func sondeDeepLinkParsing() throws {
        #expect(SondeDeepLink.parse(try #require(URL(string: "sonde://feed"))) == .feed)
        #expect(SondeDeepLink.parse(try #require(URL(string: "collie://nodes"))) == .nodes)
        #expect(
            SondeDeepLink.parse(try #require(URL(string: "sonde://session?machine=m4&pane=p3")))
                == .session(machineQuery: "m4", paneID: "p3")
        )
        #expect(
            SondeDeepLink.parse(try #require(URL(string: "collie://pane/p9?host=mac-mini")))
                == .session(machineQuery: "mac-mini", paneID: "p9")
        )
        #expect(SondeDeepLink.parse(try #require(URL(string: "https://example.com"))) == nil)
    }

    @Test("PromptSnippetStore persists custom snippets and filters by CLI scope")
    @MainActor
    func promptSnippetStoreCrud() {
        let suiteName = "collie.test.snippets.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PromptSnippetStore(defaults: defaults)
        #expect(!store.snippets.isEmpty)

        let custom = PromptSnippet(title: "Claude Review", body: "/review", scope: "claude", autoSubmit: true)
        store.upsert(custom)
        #expect(store.snippets(matching: "claude").contains(where: { $0.id == custom.id }))
        #expect(!store.snippets(matching: "codex").contains(where: { $0.id == custom.id }))

        let reloaded = PromptSnippetStore(defaults: defaults)
        #expect(reloaded.snippets.contains(where: { $0.id == custom.id }))

        reloaded.delete(id: custom.id)
        #expect(!reloaded.snippets.contains(where: { $0.id == custom.id }))
    }

    @Test("TerminalSessionController.rawTailLooksWorking detects spinners and interrupt hints quickly")
    func rawTailWorkingHeuristic() {
        #expect(TerminalSessionController.rawTailLooksWorking("done\n⠋ Thinking…"))
        #expect(TerminalSessionController.rawTailLooksWorking("output\nesc to interrupt"))
        #expect(!TerminalSessionController.rawTailLooksWorking("All tests passed.\n❯ "))
    }

    @Test("ReaderStreamReconciler prefix/suffix trimming preserves stable block IDs during streaming")
    func reconcilerTrimmedLCSPreservesIDs() {
        let initial: [ReaderBlock] = (0..<50).map { .paragraph(id: 1000 + $0, text: "Paragraph \($0) stable content") }
            + [.paragraph(id: 2000, text: "Streaming tail")]
        let next: [ReaderBlock] = (0..<50).map { .paragraph(id: 9000 + $0, text: "Paragraph \($0) stable content") }
            + [.paragraph(id: 9999, text: "Streaming tail with more tokens arrived")]

        let result = ReaderStreamReconciler.reconcile(previous: initial, next: next)
        #expect(result.blocks.count == 51)
        for i in 0..<50 {
            #expect(result.blocks[i].id == 1000 + i)
        }
        #expect(result.blocks[50].id == 2000)
        #expect(result.didAppendOrGrowTail)
    }

    @Test("TEChannelSwipeMath protects left-edge back pop, vertical scrolling, and nested horizontal scroll views")
    func inPageChannelSwipeArbitration() {
        // Left-edge right-swipe must always yield to iOS interactive back-pop.
        #expect(!TEChannelSwipeMath.shouldBegin(
            startX: 16,
            translation: CGPoint(x: 24, y: 0),
            velocity: CGPoint(x: 320, y: 0),
            canScrollHorizontalRight: false,
            canScrollHorizontalLeft: false
        ))
        // Mid-screen right-swipe is allowed for previous channel.
        #expect(TEChannelSwipeMath.shouldBegin(
            startX: 140,
            translation: CGPoint(x: 24, y: 2),
            velocity: CGPoint(x: 320, y: 15),
            canScrollHorizontalRight: false,
            canScrollHorizontalLeft: false
        ))
        // Vertical scroll must not be hijacked.
        #expect(!TEChannelSwipeMath.shouldBegin(
            startX: 180,
            translation: CGPoint(x: 14, y: 30),
            velocity: CGPoint(x: 90, y: 260),
            canScrollHorizontalRight: false,
            canScrollHorizontalLeft: false
        ))
        // Nested horizontal code/table scroll view keeps control until it reaches its edge.
        #expect(!TEChannelSwipeMath.shouldBegin(
            startX: 200,
            translation: CGPoint(x: -24, y: 0),
            velocity: CGPoint(x: -300, y: 0),
            canScrollHorizontalRight: true,
            canScrollHorizontalLeft: false
        ))
        #expect(TEChannelSwipeMath.shouldBegin(
            startX: 200,
            translation: CGPoint(x: -24, y: 0),
            velocity: CGPoint(x: -300, y: 0),
            canScrollHorizontalRight: false,
            canScrollHorizontalLeft: true
        ))
        // Commit direction: left swipe -> next (+1), right swipe -> prev (-1), short drag -> nil.
        #expect(TEChannelSwipeMath.committedDelta(translationX: -72, velocityX: -120) == 1)
        #expect(TEChannelSwipeMath.committedDelta(translationX: 72, velocityX: 120) == -1)
        #expect(TEChannelSwipeMath.committedDelta(translationX: -24, velocityX: -520) == 1)
        #expect(TEChannelSwipeMath.committedDelta(translationX: -20, velocityX: -80) == nil)
    }

    @Test("TEChannelRingResolver loops across all channels from ALL and isolates strictly within a Space otherwise")
    @MainActor
    func channelRingScopeIsolationAndWrapAround() {
        let mPersonal = MachineProfile(name: "dev-mac", host: "dev-mac.ts.net", username: "dev", authMethod: .generatedKey(keyID: UUID()), spaceID: SpaceProfile.personalID)
        let mWork = MachineProfile(name: "gpu-box", host: "gpu-box.ts.net", username: "dev", authMethod: .generatedKey(keyID: UUID()), spaceID: SpaceProfile.workID)

        let spaceStore = SpaceStore()
        spaceStore.replaceForDemo(spaces: [.defaultPersonal, .defaultWork], selectedSpaceID: SpaceProfile.allSpaceID)

        func makeItem(_ machine: MachineProfile, pane: String) -> AggregatedAgentItem {
            AggregatedAgentItem(
                machine: machine,
                workspaceLabel: "ws",
                tabLabel: "tab",
                agent: HerdrAgent(
                    agent: "claude",
                    name: pane,
                    agentStatus: .idle,
                    paneId: pane,
                    tabId: "t1",
                    workspaceId: "w1",
                    cwd: "/tmp/\(pane)",
                    foregroundCwd: nil,
                    focused: false,
                    stateChangeSeq: 1,
                    message: nil,
                    terminalId: nil
                ),
                pane: nil
            )
        }

        let p1 = makeItem(mPersonal, pane: "p1")
        let p2 = makeItem(mPersonal, pane: "p2")
        let w1 = makeItem(mWork, pane: "w1")
        let all = [p1, p2, w1]

        // From ALL: every channel across all spaces, wrap-around loops w1 -> p1 and p1 -> w1.
        let allRing = TEChannelRingResolver.ring(
            scopeSpaceID: SpaceProfile.allSpaceID,
            allAgents: all,
            spaceStore: spaceStore,
            remoteHomeLookup: { _ in nil }
        )
        #expect(allRing.map { $0.agent.paneId } == ["p1", "p2", "w1"])
        #expect(TEChannelRingResolver.adjacent(in: allRing, currentKey: w1.cacheKey, delta: 1)?.item.agent.paneId == "p1")
        #expect(TEChannelRingResolver.adjacent(in: allRing, currentKey: p1.cacheKey, delta: -1)?.item.agent.paneId == "w1")

        // From PERSONAL: strictly personal channels only, never leaks into WORK.
        let personalRing = TEChannelRingResolver.ring(
            scopeSpaceID: "personal",
            allAgents: all,
            spaceStore: spaceStore,
            remoteHomeLookup: { _ in nil }
        )
        #expect(personalRing.map { $0.agent.paneId } == ["p1", "p2"])
        #expect(TEChannelRingResolver.adjacent(in: personalRing, currentKey: p2.cacheKey, delta: 1)?.item.agent.paneId == "p1")
        #expect(TEChannelRingResolver.adjacent(in: personalRing, currentKey: p1.cacheKey, delta: -1)?.item.agent.paneId == "p2")

        // From WORK (only 1 channel): adjacent is nil (cannot swipe into PERSONAL).
        let workRing = TEChannelRingResolver.ring(
            scopeSpaceID: "work",
            allAgents: all,
            spaceStore: spaceStore,
            remoteHomeLookup: { _ in nil }
        )
        #expect(workRing.map { $0.agent.paneId } == ["w1"])
        #expect(TEChannelRingResolver.adjacent(in: workRing, currentKey: w1.cacheKey, delta: 1) == nil)
    }

    // MARK: - Sonde Edge Auth, Delta Reconstruction & Happy Eyeballs Invariants

    @Test("SondeEdgeAuth produces valid Ed25519 signature verifiable with raw public key")
    func sondeEdgeAuthSigningAndVerification() throws {
        let priv = Curve25519.Signing.PrivateKey()
        let fixedNow = Date(timeIntervalSince1970: 1_760_000_123)
        let header = try SondeEdgeAuth.authorizationHeader(
            privateKey: priv,
            method: "get",
            path: "/v1/ws",
            now: fixedNow
        )

        #expect(header.hasPrefix("SondeEd25519 1760000123."))
        let parts = header.dropFirst("SondeEd25519 ".count).split(separator: ".").map(String.init)
        #expect(parts.count == 3)
        #expect(parts[0] == "1760000123")

        func decodeBase64URL(_ s: String) -> Data? {
            var base64 = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let rem = base64.count % 4
            if rem > 0 { base64 += String(repeating: "=", count: 4 - rem) }
            return Data(base64Encoded: base64)
        }

        let pubData = try #require(decodeBase64URL(parts[1]))
        let sigData = try #require(decodeBase64URL(parts[2]))
        let pub = try Curve25519.Signing.PublicKey(rawRepresentation: pubData)
        let msg = SondeEdgeAuth.signingMessage(timestamp: 1_760_000_123, method: "GET", path: "/v1/ws")
        #expect(pub.isValidSignature(sigData, for: msg))
    }

    @Test("SondeEdgeDeltaReconstructor reconstructs multi-byte CJK UTF-8 prefix deltas and rejects base mismatches")
    func sondeEdgeDeltaReconstruction() {
        let prefix = String(repeating: "中文日志 line ok\n", count: 25)
        let prev = prefix + "正在构建…"
        let next = prefix + "构建完成 ✓\n"
        let prefixByteCount = Data(prefix.utf8).count

        let delta = SondeEdgePanePush(
            paneId: "w1:p1",
            checksum: "sum2",
            baseChecksum: "sum1",
            lines: 320,
            revision: 9,
            mode: "delta",
            text: nil,
            prefixBytes: prefixByteCount,
            appendText: "构建完成 ✓\n"
        )
        let reconstructed = SondeEdgeDeltaReconstructor.apply(
            previousText: prev,
            previousChecksum: "sum1",
            update: delta
        )
        #expect(reconstructed == next)

        // Mismatched base checksum must return nil so client triggers clean full sync.
        let rejected = SondeEdgeDeltaReconstructor.apply(
            previousText: prev,
            previousChecksum: "stale-sum",
            update: delta
        )
        #expect(rejected == nil)
    }

    @Test("MachineProfile decodes legacy profiles without lanHost/edgePort and orders candidateHosts LAN-first")
    func machineProfileLegacyDecodingAndCandidateOrder() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "name": "DEV-MAC",
          "host": "100.64.0.10",
          "tailscaleDomain": "dev-mac.tail00000.ts.net",
          "port": 22,
          "username": "dev",
          "authMethod": { "password": {} },
          "herdrPath": "",
          "osHint": "macOS",
          "remoteUploadDir": "/tmp/collie-uploads",
          "spaceID": "personal"
        }
        """
        let decoded = try JSONDecoder().decode(MachineProfile.self, from: Data(legacyJSON.utf8))
        #expect(decoded.lanHost.isEmpty)
        #expect(decoded.edgePort == MachineProfile.defaultEdgePort)
        #expect(decoded.isEdgeEnabled)
        #expect(decoded.candidateHosts == ["100.64.0.10"])

        var withLAN = decoded
        withLAN.lanHost = "192.168.1.10"
        #expect(withLAN.candidateHosts == ["192.168.1.10", "100.64.0.10"])

        // Deduplicates when lanHost == host
        withLAN.lanHost = "100.64.0.10"
        #expect(withLAN.candidateHosts == ["100.64.0.10"])
    }

    @Test("KnownHostsStore pins and resets Edge TLS fingerprint independently per machineID")
    func knownHostsEdgePinning() {
        let store = KnownHostsStore.shared
        let id = UUID()
        defer { store.resetEdgeFingerprint(for: id) }

        let key = store.edgeIdentifier(for: id)
        if case .accepted = store.verifyOrRecord(fingerprint: "SHA256:abc123", for: key) {
            // expected
        } else {
            Issue.record("First Edge cert should be accepted via TOFU")
        }
        #expect(store.edgeFingerprint(for: id) == "SHA256:abc123")

        if case .mismatch(let expected, let actual) = store.verifyOrRecord(fingerprint: "SHA256:tampered", for: key) {
            #expect(expected == "SHA256:abc123")
            #expect(actual == "SHA256:tampered")
        } else {
            Issue.record("Changed Edge cert should fail TOFU verification")
        }

        store.resetEdgeFingerprint(for: id)
        #expect(store.edgeFingerprint(for: id) == nil)
    }

    @Test("Live Swift <-> Go sonded end-to-end over TLS 1.3, Ed25519 auth, WebSocket push, HTTP/2 file API, and PTY")
    func liveSwiftToGoSondedEndToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let portStr = env["SONDE_E2E_PORT"],
              let port = Int(portStr),
              let privB64 = env["SONDE_E2E_PRIV_B64"],
              let privRaw = Data(base64Encoded: privB64) else {
            return
        }

        let machineID = UUID()
        defer { KnownHostsStore.shared.resetEdgeFingerprint(for: machineID) }

        let priv = try Curve25519.Signing.PrivateKey(rawRepresentation: privRaw)

        // 1. Happy Eyeballs race (dead IP + live host) — live host must win cleanly.
        let e2eHost = env["SONDE_E2E_HOST"] ?? "127.0.0.1"
        let endpoint = try await SondeEdgeClient.raceEndpoints(
            machineID: machineID,
            hosts: [e2eHost],
            port: port,
            timeoutSeconds: 2.0
        )
        #expect(endpoint.host == e2eHost)
        #expect(KnownHostsStore.shared.edgeFingerprint(for: machineID) != nil)

        // 2. Persistent WebSocket connect + Ed25519 auth + initial hello/snapshot from real herdr.sock.
        let client = SondeEdgeClient(machineID: machineID, endpoint: endpoint, privateKey: priv)
        defer { client.close() }
        let hello = try await client.connect()
        #expect(client.isConnected)
        #expect(hello.homeDir?.isEmpty == false)
        #expect(await client.ping(timeoutSeconds: 1.0))

        // 3. Subscribe to a real pane if herdr is running on this host.
        if hello.herdrAvailable, let firstPane = hello.snapshot?.agents.first?.paneId ?? hello.snapshot?.panes.first?.paneId {
            let push = try await client.subscribePane(paneId: firstPane, lines: 120, knownChecksum: nil) { _ in }
            #expect(push.paneId == firstPane)
            #expect(push.mode == "full")
            client.unsubscribePane(paneId: firstPane)
        }

        // 4. HTTP/2 upload -> stat -> download round-trip.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("sonde-swift-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let uploadSrc = tmpDir.appendingPathComponent("sample.txt")
        let payload = Data("Sonde Edge Swift<->Go TLS 1.3 中文测试 payload!\n".utf8)
        try payload.write(to: uploadSrc)

        let remoteUploadDir = env["SONDE_E2E_UPLOAD_DIR"] ?? "/tmp/sonde-e2e-uploads"
        let uploadedPath = try await client.uploadFile(
            localURL: uploadSrc,
            directory: remoteUploadDir,
            filename: "swift-e2e.txt",
            progress: { _ in }
        )
        let statInfo = try await client.statFile(path: uploadedPath)
        #expect(statInfo.size == Int64(payload.count))

        let downloadDst = tmpDir.appendingPathComponent("downloaded.txt")
        try await client.downloadFile(path: uploadedPath, expectedSize: statInfo.size, to: downloadDst, progress: { _ in })
        let downloaded = try Data(contentsOf: downloadDst)
        #expect(downloaded == payload)

        // 5. Native PTY over WebSocket
        let ptyOutputBox = OSAllocatedUnfairLock<String>(initialState: "")
        try await client.openPTY(
            ptyId: "e2e-pty",
            agentTarget: nil,
            command: "echo SONDE_SWIFT_GO_PTY_OK",
            cwd: nil,
            cols: 80,
            rows: 24,
            onOutput: { bytes in
                let chunk = String(decoding: bytes, as: UTF8.self)
                ptyOutputBox.withLock { $0 += chunk }
            },
            onExit: { _ in }
        )
        for _ in 0..<30 {
            if ptyOutputBox.withLock({ $0.contains("SONDE_SWIFT_GO_PTY_OK") }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(ptyOutputBox.withLock { $0.contains("SONDE_SWIFT_GO_PTY_OK") })
        client.closePTY(ptyId: "e2e-pty")

        // 6. Native `sessions_v2` protocol negotiation + live agy session list & replay over TLS/WS
        if hello.supportsSessionsV2 {
            let (providers, sessions) = try await client.listV2Sessions(limit: 5)
            #expect(providers.contains(where: { $0.id == "agy" }))
            if let v2SID = env["SONDE_E2E_V2_SID"], !v2SID.isEmpty {
                let sub = try await client.subscribeV2Session(sessionId: v2SID, cwd: "/tmp", sinceSeq: 0) { _ in }
                var reducer = StructuredSessionReducer()
                reducer.hydrate(detail: sub.session, events: sub.events, snapshotSeq: sub.snapshotSeq, truncated: sub.truncated)
                let blocks = reducer.renderBlocks()
                #expect(!sub.events.isEmpty)
                #expect(!blocks.isEmpty)
                client.unsubscribeV2Session(sessionId: v2SID)
            } else {
                _ = sessions
            }
        }
    }

    // MARK: - Sonde Edge v2 Structured Sessions & Reducer

    @Test("EdgeWireJSON decodes Go RFC3339 fractional-second timestamps and v2 events cleanly")
    func edgeV2EventWireDecoding() throws {
        let json = """
        {
          "session_id": "agy:test-1",
          "seq": 7,
          "timestamp": "2026-12-09T13:14:35.123456789Z",
          "type": "tool_call",
          "payload": {
            "call_id": "c1",
            "kind": "edit",
            "name": "edit_file",
            "title": "File hello.txt",
            "status": "completed",
            "locations": ["/tmp/hello.txt"],
            "diff": {
              "path": "/tmp/hello.txt",
              "old_text": "hello world\\nline2",
              "new_text": "hi world\\nline2"
            }
          }
        }
        """
        let ev = try EdgeWireJSON.makeDecoder().decode(EdgeSessionEvent.self, from: Data(json.utf8))
        #expect(ev.sessionId == "agy:test-1")
        #expect(ev.seq == 7)
        if case .toolCall(let tc) = ev.payload {
            #expect(tc.callId == "c1")
            #expect(tc.diff?.path == "/tmp/hello.txt")
            #expect(tc.diff?.oldText == "hello world\nline2")
            #expect(tc.diff?.newText == "hi world\nline2")
        } else {
            Issue.record("Expected toolCall payload, got \(ev.payload)")
        }
    }

    @Test("StructuredSessionReducer preserves multi-row Markdown tables, streams deltas, renders diffs & approvals, and deduplicates seq")
    func structuredSessionReducerInvariants() {
        var reducer = StructuredSessionReducer()
        let sid = "agy:s1"

        // 1. User prompt + streaming markdown reply with a 3-row wide GFM table + fenced code
        let a1 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 1, type: "user_message",
            payload: .userMessage(itemId: "u1", text: "Compare providers", attachments: [])
        ))
        #expect(a1)
        let a2 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 2, type: "assistant_delta",
            payload: .assistantDelta(itemId: "a1", delta: "## Summary\n\n| CLI | Protocol | Approvals |\n| --- | --- | --- |\n")
        ))
        #expect(a2)
        let a3 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 3, type: "assistant_delta",
            payload: .assistantDelta(itemId: "a1", delta: "| agy | ACP v1 | Native |\n| codex | app-server | Native |\n| claude | stream-json | Control |\n\n```go\nfmt.Println(\"ok\")\n```")
        ))
        #expect(a3)
        // Duplicate seq <= lastSeq must be rejected cleanly (reconnect idempotency).
        let dup3 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 3, type: "assistant_delta",
            payload: .assistantDelta(itemId: "a1", delta: "DUPLICATE")
        ))
        #expect(!dup3)

        // 2. Native diff tool call + interactive approval request
        let a4 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 4, type: "tool_call",
            payload: .toolCall(EdgeToolCallEvent(
                callId: "call-1", kind: "edit", name: "edit_file", title: "Edit App.swift", status: "completed",
                diff: EdgeDiffContent(path: "/work/App.swift", oldText: "let x = 1\nlet y = 2", newText: "let x = 42\nlet y = 2")
            ))
        ))
        #expect(a4)
        let a5 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 5, type: "approval_requested",
            payload: .approvalRequested(EdgeApprovalRequest(
                approvalId: "perm-9",
                callId: "call-2",
                kind: "execute",
                title: "Run tests",
                commandPreview: "go test ./...",
                options: [
                    EdgeApprovalOption(id: "allow", label: "Allow", kind: "allow_once"),
                    EdgeApprovalOption(id: "deny", label: "Deny", kind: "reject_once"),
                ]
            ))
        ))
        #expect(a5)
        #expect(reducer.status == .blocked)
        #expect(reducer.pendingApprovals.count == 1)

        let blocksWithApproval = reducer.renderBlocks()
        // Verify exact table rows (never merged!)
        let tables = blocksWithApproval.compactMap { block -> ([String], [[String]])? in
            if case .table(_, let h, let r) = block { return (h, r) }
            return nil
        }
        #expect(tables.count == 1)
        #expect(tables[0].0 == ["CLI", "Protocol", "Approvals"])
        #expect(tables[0].1.count == 3)
        #expect(tables[0].1[0] == ["agy", "ACP v1", "Native"])
        #expect(tables[0].1[1] == ["codex", "app-server", "Native"])
        #expect(tables[0].1[2] == ["claude", "stream-json", "Control"])

        // Verify native fileChange diff card
        let fileChanges = blocksWithApproval.compactMap { block -> ReaderFileChange? in
            if case .fileChange(_, let c) = block { return c }
            return nil
        }
        #expect(fileChanges.count == 1)
        #expect(fileChanges[0].addedCount == 1)
        #expect(fileChanges[0].removedCount == 1)

        // Verify interactive approval card encodes native v2 RPC keys
        let approvalPanels = blocksWithApproval.compactMap { block -> ReaderInteractivePanel? in
            if case .interactivePanel(_, let p) = block, p.kind == .approval { return p }
            return nil
        }
        #expect(approvalPanels.count == 1)
        #expect(approvalPanels[0].actions.count == 2)
        let decodedAllow = EdgeV2ApprovalKey.decode(approvalPanels[0].actions[0].keyName)
        #expect(decodedAllow?.approvalId == "perm-9")
        #expect(decodedAllow?.optionId == "allow")

        // 3. Resolving approval removes the panel and switches status back to working -> done
        let a6 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 6, type: "approval_resolved",
            payload: .approvalResolved(approvalId: "perm-9", selectedOptionId: "allow", outcome: "selected")
        ))
        #expect(a6)
        #expect(reducer.status == .working)
        #expect(reducer.pendingApprovals.isEmpty)

        let a7 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 7, type: "evidence_attached",
            payload: .evidenceAttached(EdgeEvidenceBundle(
                runId: "run-1", title: "CI Checks", status: "pass",
                checks: [EdgeEvidenceCheck(name: "go test -race", passed: true, summary: "6/6 PASS")],
                previewURLs: ["http://127.0.0.1:3000"]
            ))
        ))
        #expect(a7)
        let a8 = reducer.apply(EdgeSessionEvent(
            sessionId: sid, seq: 8, type: "turn_completed",
            payload: .turnCompleted(stopReason: "end_turn", error: nil, usage: nil)
        ))
        #expect(a8)
        #expect(reducer.status == .done)
        #expect(reducer.plainTextForDetection.contains("http://127.0.0.1:3000"))

        let finalBlocks = reducer.renderBlocks()
        #expect(!finalBlocks.contains { if case .interactivePanel = $0 { return true }; return false })
        #expect(finalBlocks.contains { if case .metricPanel(_, let p) = $0 { return p.title == "CI Checks" }; return false })
    }

    @Test("EdgeSessionSummary and StructuredSessionReducer track per-session skip_permissions across hydration and live config updates")
    func edgeV2SkipPermissionsMetadataAndConfigSync() throws {
        let decoder = EdgeWireJSON.makeDecoder()

        // 1. Legacy summary without skip_permissions defaults safely to false.
        let legacyJSON = #"{"id":"agy:s1","provider":"agy","native_id":"s1","status":"idle","updated_at":"2026-12-10T12:00:00Z"}"#
        let legacy = try decoder.decode(EdgeSessionSummary.self, from: Data(legacyJSON.utf8))
        #expect(legacy.skipPermissions == false)

        // 2. Detail with skip_permissions=true and virtual config option hydrates reducer cleanly.
        let detailJSON = """
        {
          "id": "agy:s2",
          "provider": "agy",
          "native_id": "s2",
          "status": "idle",
          "active": true,
          "mode": "auto",
          "skip_permissions": true,
          "updated_at": "2026-12-10T12:00:00Z",
          "config_options": [
            {"id":"mode","name":"Mode","category":"mode","current_value":"auto","options":[{"value":"auto","name":"Auto"},{"value":"plan","name":"Plan"}]},
            {"id":"skip_permissions","name":"Skip Permissions","category":"permissions","current_value":"on","options":[{"value":"off","name":"Prompt"},{"value":"on","name":"Auto-Approve All"}]}
          ]
        }
        """
        let detail = try decoder.decode(EdgeSessionDetail.self, from: Data(detailJSON.utf8))
        #expect(detail.summary.skipPermissions == true)

        var reducer = StructuredSessionReducer()
        reducer.hydrate(detail: detail, events: [], snapshotSeq: 0, truncated: false)
        #expect(reducer.skipPermissions == true)
        #expect(reducer.mode == "auto")

        // 3. Live config_options meta update toggles skipPermissions off and back on.
        let offOpt = EdgeConfigOption(id: EdgeConfigOption.skipPermissionsID, name: "Skip Permissions", category: "permissions", currentValue: "off")
        let appliedOff = reducer.apply(EdgeSessionEvent(
            sessionId: "agy:s2",
            seq: 1,
            type: "session_meta",
            payload: .sessionMeta(EdgeSessionMetaUpdate(
                title: nil, status: nil, model: nil, mode: nil, skipPermissions: nil,
                configOptions: [offOpt], commands: nil
            ))
        ))
        #expect(appliedOff)
        #expect(reducer.skipPermissions == false)

        let onOpt = EdgeConfigOption(id: EdgeConfigOption.skipPermissionsID, name: "Skip Permissions", category: "permissions", currentValue: "on")
        let appliedOn = reducer.apply(EdgeSessionEvent(
            sessionId: "agy:s2",
            seq: 2,
            type: "session_meta",
            payload: .sessionMeta(EdgeSessionMetaUpdate(
                title: nil, status: nil, model: nil, mode: nil, skipPermissions: nil,
                configOptions: [onOpt], commands: nil
            ))
        ))
        #expect(appliedOn)
        #expect(reducer.skipPermissions == true)
    }
}
