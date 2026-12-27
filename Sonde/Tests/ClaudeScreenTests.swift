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
