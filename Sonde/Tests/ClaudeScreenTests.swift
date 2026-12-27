import Foundation
import Testing
@testable import Sonde

/// Claude Code 2.1.358 screens, reduced to their layout.
@Suite("Claude Code screens")
struct ClaudeScreenTests {
    private let rule = String(repeating: "─", count: 80)
    private let overline = String(repeating: "▔", count: 80)

    private func box(_ footer: String = "  ⏸ manual mode on") -> String { "\n\(rule)\n❯ \n\(rule)\n\(footer)" }

    private func panel(_ text: String) -> ReaderInteractivePanel? {
        guard case .interactivePanel(_, let panel)? = ReaderFormatter.format(text).last else { return nil }
        return panel
    }

    private func snowScreen(_ a: String, _ b: String) -> String {
        """
         ▐▛███▛█   Claude Code v2.1.358   \(a)    *
        ▝▜██████▀  Opus 5.6 with medium effort · Claude Pro  \(b)
         ▝▝   ▝▝   ~/demo    ✻     \(a)

         \(b)     \(a)       *
        ✉ You've got mail · a letter from the Claude Code team · /letter to open
          \(a)
                                                              /snow to turn off
        """ + box("  updated to 2.1.358 · /changelog")
    }

    @Test("Snow, the snow hint and the update footer never reach the transcript")
    func snow() {
        let blocks = ReaderFormatter.format(snowScreen("⠂", "⠐"))
        #expect(blocks.count == 2)
        guard case .sessionBanner(_, let banner)? = blocks.first, case .systemEvent(_, let mail)? = blocks.last else {
            Issue.record("expected banner and mail, got \(blocks)")
            return
        }
        #expect(banner.version == "v2.1.358")
        #expect(banner.metadata == ["Opus 5.6 with medium effort · Claude Pro", "~/demo"])
        #expect(mail.title == "You've got mail")
    }

    @Test("Two snow frames of one screen stitch into a single copy and do not look busy")
    @MainActor
    func snowStitching() {
        let first = snowScreen("⠂", "⠐")
        let next = snowScreen("⠈", " ")
        let merged = TranscriptStitcher.merge(previous: first, next: next, isWorking: false, maxLines: 500)
        #expect(merged.components(separatedBy: "Claude Code v2.1.358").count == 2)
        #expect(!TerminalSessionController.rawTailLooksWorking("⠂ \(next)"))
    }

    @Test("Stars and spinners outside the snow stay")
    func starsSurvive() {
        let text = "⏺ 2 * 3 is 6\n\n✻ Worked for 3s · done 9:28 AM"
        #expect(ClaudeScreen.flatten(text) == text)
    }

    @Test("A question becomes an ASK panel whose options answer with one digit")
    func question() throws {
        let screen = """
        ⏺ Ask about the format

        \(rule)
         Ask  Format ✔   Extras   Submit

         Which extras?

         ❯ 1. [ ] Tests
                  Add unit tests
           2. [✔] Docs
                  Extend the README
           3. [ ] Type something else
              Next

         ↑/↓ to navigate · ←/→ to switch · space to toggle · esc to cancel
        """
        let panel = try #require(panel(screen))
        #expect(panel.kind == .question)
        #expect(panel.subtitle == "Which extras?")
        #expect(panel.tabs == ["Format ✔", "Extras", "Submit"])
        #expect(panel.options.map(\.label) == ["Tests", "Docs", "Type something else"])
        #expect(panel.options[1].detail == "Extend the README")
        #expect(panel.options[1].badge == "☑")
        #expect(panel.keysForSelectingOption(panel.options[1]) == ["2"])
        #expect(panel.actions.map(\.keyName) == ["left", "right", "esc"])
    }

    @Test("Folder trust is an approval, not a user prompt")
    func trust() throws {
        let screen = """
        \(rule)
         Trust this folder?

         ~/demo

         Files here can run code without asking.

           No, exit
         ❯ Yes, I trust this folder

         enter to confirm · esc to cancel
        """
        let panel = try #require(panel(screen))
        #expect(panel.kind == .approval)
        #expect(panel.options.map(\.label) == ["No, exit", "Yes, I trust this folder"])
        #expect(panel.keysForSelectingOption(panel.options[0]) == ["up"])
        #expect(panel.keysForSelectingOption(panel.options[1]) == ["enter"])
    }

    @Test("Plan approval shows the plan as text and joins the wrapped footer")
    func planApproval() throws {
        let dashes = String(repeating: "╌", count: 55)
        let blocks = ReaderFormatter.format("""
        \(String(repeating: "▔", count: 55))
          Ready to code?

          Here is Claude's plan:
        \(dashes)
         Add subtract()

         - Add subtract(a, b) to calc.py
         - Run it once
        \(dashes)

          ─────────────────────────────
          Would you like to proceed?

          ❯ 1. Yes, and use auto mode
            2. Yes, manually approve edits
            3. Tell Claude what to change

          ctrl+g to edit in Vim · ~/.claude/plans/a.md · esc to
          cancel
        """)
        #expect(blocks.contains { if case .heading(_, 2, "Add subtract()") = $0 { true } else { false } })
        #expect(blocks.contains { if case .bulletItem(_, _, _, "Run it once") = $0 { true } else { false } })
        guard case .interactivePanel(_, let panel)? = blocks.last else {
            Issue.record("no panel")
            return
        }
        #expect(panel.options.count == 3)
        #expect(panel.footerHint?.hasSuffix("esc to cancel") == true)
    }

    @Test("The side-by-side plan is separated from the transcript")
    func sidePanel() {
        func row(_ left: String, _ right: String) -> String {
            left.padding(toLength: 44, withPad: " ", startingAt: 0) + "│" + right
        }
        let text = [
            row("❯ /plan add subtract", "                                  ✕"),
            row("", ""),
            row("⏺ The plan is ready for your comments.", " Add subtract()"),
            row("", ""),
            row("✻ Worked for 4s · done 9:28 AM", " - Add the function"),
            row("", " - Run it once"),
            row("", ""),
            row("", " [ Start ]  enter to start · → to comment"),
        ].joined(separator: "\n") + "\n\(rule)\n❯ \n\(rule)\n  ⏸ plan mode on"
        let blocks = ReaderFormatter.format(text)
        #expect(!blocks.contains { if case .table = $0 { true } else { false } })
        #expect(blocks.contains { if case .paragraph(_, "The plan is ready for your comments.") = $0 { true } else { false } })
        #expect(blocks.contains { if case .bulletItem(_, _, _, "Add the function") = $0 { true } else { false } })
        guard case .interactivePanel(_, let panel)? = blocks.last else {
            Issue.record("no start panel")
            return
        }
        #expect(panel.actions.map(\.keyName) == ["enter"])
    }

    @Test("Effort is a slider positioned by its pointer")
    func effort() throws {
        let panel = try #require(panel("""
        \(overline)
          Effort

          Faster                              Smarter
                           ▲
          low    medium    high    xhigh    max

          ←/→ to adjust · s to use this session only · enter to save · esc to cancel
        """))
        #expect(panel.slider?.steps == ["low", "medium", "high", "xhigh", "max"])
        #expect(panel.slider?.selectedIndex == 2)
        #expect(panel.keysForSelectingSliderStep(4) == ["right", "right"])
        #expect(panel.actions.map(\.keyName) == ["s", "enter", "esc"])
    }

    @Test("A check mark beside the cursor does not hide the other rows, even after another dialog's notice")
    func themePicker() throws {
        let panel = try #require(panel("""
        \(String(repeating: "▔", count: 50)) Effort dismissed ▔
          Theme

              Dark mode
          ❯ ✔ Light mode
              New custom theme…

          ↑/↓ to navigate · enter to select · esc to cancel
        """))
        #expect(panel.options.map(\.label) == ["Dark mode", "Light mode", "New custom theme…"])
        #expect(panel.keysForSelectingOption(panel.options[2]) == ["down"])
    }

    @Test("Creating a file shows the content as a change above the approval")
    func pendingFile() {
        let dashes = String(repeating: "╌", count: 80)
        let blocks = ReaderFormatter.format("""
        ⏺ Writing notes
          ⎿  Write(notes.txt)

        \(rule)
         Create file
         notes.txt

        \(dashes)
          1 one
          2 two
        \(dashes)

         Do you want to create notes.txt?
         ❯ 1. Yes
           2. Yes, and switch to accept edits (auto-approve
              file edits) for this session (shift+tab)
           3. No

         tab to amend · esc to cancel
        """)
        guard blocks.count >= 2, case .fileChange(_, let change) = blocks[blocks.count - 2],
              case .interactivePanel(_, let panel)? = blocks.last else {
            Issue.record("expected change and panel, got \(blocks)")
            return
        }
        #expect(change.path == "notes.txt")
        #expect(change.addedCount == 2)
        #expect(panel.commandPreview == nil)
        #expect(panel.options[1].label.hasSuffix("for this session (shift+tab)"))
    }

    @Test("Background agents under the prompt box become a rack, and the turn still reads as working")
    func agentRoster() {
        let blocks = ReaderFormatter.format("""
        ❯ look around

        ⏺ Both agents are running in the background now.

        ✻ Waiting for 2 background agents to finish
        """ + box("""
          ⏸ manual mode on · ↓ to manage
          ⏺ main
          ◯ Explore  Read calc.py     2s · ↓ 20.2k tokens
          ◯ Explore  Read README.md   2s · ↓ 20.2k tokens
        """))
        guard case .subagentGroup(_, let agents)? = blocks.dropLast().last, case .statusGroup(_, let steps)? = blocks.last else {
            Issue.record("expected rack then status, got \(blocks)")
            return
        }
        #expect(agents.map(\.name) == ["Read calc.py", "Read README.md"])
        #expect(steps.last?.icon == "ellipsis.circle")
    }

    @Test("Tool rows directly below a prompt are not part of the prompt")
    func promptBoundary() {
        let blocks = ReaderFormatter.format("""
        ❯ fix the bug

          Read 2 files, ran 1 shell command

        ⏺ Fixed: add() subtracted instead of adding.
        """ + box())
        guard case .userPrompt(_, let prompt)? = blocks.first else {
            Issue.record("no prompt")
            return
        }
        #expect(prompt == "fix the bug")
        #expect(blocks.contains { if case .statusGroup = $0 { true } else { false } })
    }

    @Test("A spinner wrapped inside its parenthesis is one status step")
    func wrappedSpinner() {
        let blocks = ReaderFormatter.format("""
        ⏺ Everything is copied, committing now.

          Working…

        ✻ Symbioting… (
        Verify live phone connection, commit migration · 5m 36s
        · ↓ 10.6k tokens)
          ⎿  Tip: ctrl+v to paste images

        """ + box())
        guard blocks.count == 2, case .statusGroup(_, let steps)? = blocks.last else {
            Issue.record("expected prose and status, got \(blocks)")
            return
        }
        #expect(steps.first?.text == "Symbioting… (Verify live phone connection, commit migration · 5m 36s · ↓ 10.6k tokens)")
        #expect(!steps.contains { $0.text == "Working…" })
    }

    @Test("The collapsed status row keeps the elapsed time")
    func spinnerHeadline() throws {
        let named = try #require(ClaudeTranscriptParser.spinnerHeadline("Symbioting… (Verify connection · 5m 36s · ↓ 1k tokens)"))
        #expect(named.title == "Verify connection" && named.elapsed == "5m 36s")
        let plain = try #require(ClaudeTranscriptParser.spinnerHeadline("Cooking… (47s · ↓ 1k tokens)"))
        #expect(plain.title == "Cooking…" && plain.elapsed == "47s")
        #expect(ClaudeTranscriptParser.spinnerHeadline("Cooking…") == nil)
    }

    @Test("A screen that starts inside a wrapped diff row is still a diff while the agent works")
    func orphanDiff() {
        let blocks = ReaderFormatter.format("""
                  +tail of a wrapped row
              330 +    }
              331 +
              332 +    func answers() {

          Running the tests

        ✻ Cooking… (47s · ↓ 1k tokens)
        """ + box())
        guard case .fileChange(_, let change)? = blocks.first else {
            Issue.record("expected a diff, got \(blocks)")
            return
        }
        #expect(change.addedCount == 3)
    }

    @Test("Narrow-pane tables come back as tables, and the terminal survey is dropped")
    func narrowTables() {
        let stacked = ReaderFormatter.format("""
        ⏺ One of these:

          Chat: Codex Upgrade
          Project: context
          Why: it was open before the restart, so it
            left the feed
          ────────────────────────────────────────
          Chat: Creation Preferences
          Project: studio
          Why: its pane was closed: yesterday

          Both are listed.

        ● How is Claude doing this session? (optional)
          1: Bad    2: Fine   3: Good   0: Dismiss
        """ + box())
        #expect(stacked.count == 3)
        guard stacked.count > 1, case .table(_, let headers, let rows) = stacked[1] else {
            Issue.record("expected a table, got \(stacked)")
            return
        }
        #expect(headers == ["Chat", "Project", "Why"])
        #expect(rows == [
            ["Codex Upgrade", "context", "it was open before the restart, so it left the feed"],
            ["Creation Preferences", "studio", "its pane was closed: yesterday"],
        ])

        let clipped = ReaderFormatter.format("""
        ⏺ Here:

          ┌──────────┬──────────┬───────…
          │   Chat   │ Project  │       …
          ├──────────┼──────────┼───────…
          │ Upgrade  │ context  │ it was…
          ├──────────┼──────────┼───────…
          │ Creation │ studio   │ closed…
          └──────────┴──────────┴───────…
        """ + box())
        guard clipped.count == 2, case .table(_, let names, let cells) = clipped[1] else {
            Issue.record("expected one table, got \(clipped)")
            return
        }
        #expect(names.prefix(2) == ["Chat", "Project"])
        #expect(cells.map { $0.first } == ["Upgrade", "Creation"])
        #expect(cells.first?.last == "it was…")
    }

    @Test("A sent prompt stays until the agent itself shows it")
    func outgoingQueue() {
        let old: [ReaderBlock] = [.userPrompt(id: 1, text: "改"), .paragraph(id: 2, text: "要改的话回我「改」就行")]
        var queue = OutgoingQueue()
        let first = queue.append("改", over: old)
        let second = queue.append("改", over: old)
        queue.markDelivered(first, at: Date(timeIntervalSince1970: 0))

        // The same word in older output is not an echo, however long it takes while the agent works.
        #expect(queue.settle(with: old, isWorking: true, now: Date(timeIntervalSince1970: 600)).isEmpty)
        #expect(queue.messages.map(\.id) == [first, second])

        // One echo settles one message, also when the next screen still shows it.
        let echoed = old + [.userPrompt(id: 3, text: "改")]
        #expect(queue.settle(with: echoed, isWorking: true) == [3])
        #expect(queue.settle(with: echoed, isWorking: true).isEmpty)
        #expect(queue.messages.map(\.id) == [second])
        #expect(queue.settle(with: echoed + [.userPrompt(id: 4, text: "改")], isWorking: true) == [4])
        #expect(queue.isEmpty)

        // Wrapped rows, reused positional IDs, and CLIs that never echo.
        _ = queue.append("one two three", over: old)
        #expect(queue.settle(with: old + [.userPrompt(id: 9, text: "one two\nthree")], isWorking: false) == [9])
        _ = queue.append("改", over: old)
        #expect(queue.settle(with: [.paragraph(id: 1, text: "x"), .userPrompt(id: 2, text: "改"), .userPrompt(id: 1, text: "改")], isWorking: false).count == 1)
        let lost = queue.append("never shown", over: old)
        queue.markDelivered(lost, at: Date(timeIntervalSince1970: 0))
        #expect(queue.settle(with: old, isWorking: false, now: Date(timeIntervalSince1970: 60)).isEmpty)
        #expect(queue.isEmpty)
    }

    @Test("A long answer flows in block by block without keeping the reader waiting")
    func revealPace() {
        let answer = (0..<20).map { ReaderBlock.paragraph(id: $0, text: String(repeating: "字", count: 80)) }
        let total = answer.reduce(0) { $0 + ReaderRevealPace.interval(for: $1) } * ReaderRevealPace.scale(for: answer)
        #expect(abs(total - ReaderRevealPace.longestBacklog) < 0.01)
        #expect(ReaderRevealPace.scale(for: Array(answer.prefix(2))) == 1)
        #expect(ReaderRevealPace.duration(characters: 20) < ReaderRevealPace.duration(characters: 80))
    }

    @Test("Missed output leaves a gap without a frozen spinner or orphaned diff rows")
    func gap() {
        let old = "⏺ Committing the migration now.\n\n⏺ Running git add AGENTS.md\n\n✻ Symbioting… (5m 41s · ↓ 1k tokens)\n  ⎿  Tip: x" + box()
        let new = "        /v2 + HTTP/2 file transfer), EdgeTCPTunnel.\n\n  Made 1 scratchpad edit +7, pushed to main\n\n⏺ The new build is on your phone.\n\n✻ Worked for 5m 46s · done 10:00 AM" + box()
        let merged = TranscriptStitcher.merge(previous: old, next: new, isWorking: true, maxLines: 500)
        #expect(merged.contains(TranscriptStitcher.gapLine))
        #expect(!merged.contains("Symbioting"))
        #expect(!merged.contains("EdgeTCPTunnel"))
        let active = ReaderFormatter.format(merged).contains { block in
            if case .statusGroup(_, let steps) = block { steps.contains { $0.icon == "ellipsis.circle" } } else { false }
        }
        #expect(!active)
    }

    @Test("A blank line in a file preview keeps its own number")
    func blankPreviewLine() {
        let blocks = ReaderFormatter.format("""
        ⏺ Write(a.swift)
          ⎿  Wrote 3 lines to a.swift
              4 @testable import Sonde
              5
              6 @Suite("x")
        """ + box())
        guard case .fileChange(_, let change)? = blocks.first else {
            Issue.record("no change")
            return
        }
        #expect(change.lines.map(\.text) == ["@testable import Sonde", "", "@Suite(\"x\")"])
    }

    @Test("Attachment paths on separate rows stay separate")
    func attachmentPaths() {
        #expect(ReaderFormatter.joinReflowed("/tmp/a.jpg", "/tmp/b.jpg") == "/tmp/a.jpg /tmp/b.jpg")
        #expect(ReaderFormatter.joinReflowed("/tmp/collie/Sour", "ces/View.swift") == "/tmp/collie/Sources/View.swift")
    }

    @Test("Files reloaded after compacting fold into one card, and the idle notice into its marker")
    func restoredContext() {
        let blocks = ReaderFormatter.format("""
        ✻ Cooked for 18m 43s · done 10:55 AM
          ⎿  Referenced file ../../../../private/tmp/claude-501
             /s/330749929645/scratchpad/msg6.txt
          ⎿  Referenced file AGENTS.md
          ⎿  Referenced file
             Sonde/Sources/Terminal/TEChatContainerView.swift
          ⎿  Read Sonde/Tests/Son
             deTests.swift (69 lines)

        ∷ Compacted while idle, before the prompt cache
          expired · turn off with "idleCompaction":
          false in settings.json

        ❯ next
        """ + box())
        #expect(blocks.count == 4)
        guard blocks.count == 4, case .statusGroup(_, let steps) = blocks[1], case .systemEvent(_, let event) = blocks[2] else {
            Issue.record("unexpected blocks: \(blocks)")
            return
        }
        #expect(steps.map(\.text) == [
            "Restored context · 4 items", "Referenced …/scratchpad/msg6.txt", "Referenced AGENTS.md",
            "Referenced …/Terminal/TEChatContainerView.swift", "Read Sonde/Tests/SondeTests.swift (69 lines)",
        ])
        #expect(event.kind == .compacted)

        let single = ReaderFormatter.format("⏺ Done.\n\n  ⎿  Referenced file\n     Sonde/A.swift" + box())
        guard case .systemEvent(_, let receipt)? = single.last else {
            Issue.record("no receipt: \(single)")
            return
        }
        #expect(receipt.title == "Referenced Sonde/A.swift")
    }

    @Test("Answered questions collapse into one receipt")
    func answers() {
        let blocks = ReaderFormatter.format("""
        ⏺ Answered Claude's questions:
          ⎿  · Which format? → JSON
             · Which extras? → Tests

        ⏺ Going with JSON and tests.
        """ + box())
        guard case .systemEvent(_, let event)? = blocks.first else {
            Issue.record("no receipt")
            return
        }
        #expect(event.detail == "• Which format? → JSON\n• Which extras? → Tests")
    }

    @Test("Usage reads the current limit layout")
    func usage() {
        let blocks = ReaderFormatter.format("""
        \(overline)
          Settings  Status   Config   Usage   Stats

          ⠉⠒⠢⡤⠤⢄⣀●⣀⣀

          Current session · 2x · Resets 2:20pm
          (Asia/Shanghai)
          █┃█                      ▌
          6% used · 11m of 5h

          50%  Start fresh when you switch tasks

          Session
          Estimated cost:        $0.24                      ↓
        """)
        guard case .metricPanel(_, let panel)? = blocks.last else {
            Issue.record("no usage panel")
            return
        }
        let bar = panel.sections.first?.bars.first
        #expect(bar?.label == "Current session")
        #expect(bar?.percent == 6)
        #expect(bar?.detail == "11m of 5h · 2x · Resets 2:20pm (Asia/Shanghai)")
        #expect(panel.sections.last?.keyValues.first?.value == "$0.24")
    }

    #if os(macOS) || targetEnvironment(simulator)
    @Test("The probe hashes the same start screen to the same sum whatever the snow does")
    func probeCommand() {
        let command = SSHConnectionManager.conditionalReadCommand(herdr: "herdr", paneId: "p", lines: 10, checksum: nil)
        #expect(command.contains("*'/snow to turn off'*)"))
        #expect(command.contains("tr -cd '[:alnum:]'"))
    }
    #endif
}
