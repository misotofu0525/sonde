import Foundation
import SwiftUI

// MARK: - Industrial Data Table Module

/// Teenage Engineering (OP-1 / OP-XY) industrial data-table module for `ReaderBlock.table(headers:rows:)`.
struct TEReaderTableView: View {
    let headers: [String]
    let rows: [[String]]
    let onCopyMarkdown: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var didCopy = false

    private var layout: TableLayout {
        TableLayout(headers: headers, rows: rows)
    }

    var markdownRepresentation: String {
        Self.markdownTable(headers: headers, rows: rows)
    }

    var body: some View {
        let metrics = layout
        if metrics.columnCount > 0 {
            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    headerBar(metrics: metrics)
                    TEHairline()

                    if metrics.usesHorizontalScroll {
                        ScrollView(.horizontal, showsIndicators: true) {
                            tableGrid(metrics: metrics)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(alignment: .trailing) {
                            LinearGradient(
                                colors: [.clear, TE.panel.opacity(0.85)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: 18)
                            .allowsHitTesting(false)
                        }
                    } else {
                        tableGrid(metrics: metrics)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - Subviews

    private func headerBar(metrics: TableLayout) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                TELEDDot(color: TE.blue, size: 5)
                TESilkscreenLabel(
                    text: "TABLE // \(String(format: "%02d×%02d", metrics.columnCount, rows.count))"
                )
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            if metrics.showsSwipeHint {
                Text("SWIPE ↔")
                    .font(TE.silkscreen(8.5, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(TE.inkMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2.5)
                    .background(
                        TE.panel.opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(TE.hairline, lineWidth: 0.75)
                    )
                    .fixedSize()
            }

            Button {
                TEHaptics.soft()
                onCopyMarkdown(markdownRepresentation)
                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                    didCopy = true
                }
                Task {
                    try? await Task.sleep(for: .milliseconds(1300))
                    TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                        didCopy = false
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 9, weight: didCopy ? .bold : .regular))
                        .foregroundStyle(didCopy ? TE.green : TE.ink)
                        .contentTransition(.symbolEffect(.replace))
                    Text(didCopy ? "COPIED" : "COPY")
                        .font(TE.silkscreen(9.5, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(didCopy ? TE.green : TE.ink)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    TE.keycap,
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(didCopy ? TE.green.opacity(0.6) : TE.hairlineStrong, lineWidth: 0.75)
                )
            }
            .buttonStyle(TETactileButtonStyle(pressedScale: 0.92))
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(TE.well.opacity(0.75))
    }

    private func tableGrid(metrics: TableLayout) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header row
            HStack(alignment: .top, spacing: 0) {
                ForEach(0..<metrics.columnCount, id: \.self) { col in
                    if col > 0 {
                        Rectangle()
                            .fill(TE.hairline)
                            .frame(width: 0.75)
                    }
                    let rawHeader = col < headers.count ? headers[col] : ""
                    headerCell(Self.cleanHeaderText(rawHeader), col: col, metrics: metrics)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(TE.well.opacity(0.45))

            Rectangle()
                .fill(TE.hairlineStrong)
                .frame(height: 0.75)

            // Data rows
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<metrics.columnCount, id: \.self) { col in
                        if col > 0 {
                            Rectangle()
                                .fill(TE.hairline)
                                .frame(width: 0.75)
                        }
                        let cellText = col < row.count ? row[col] : ""
                        dataCell(cellText, col: col, metrics: metrics)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(rowIndex.isMultiple(of: 2) ? TE.panel : TE.well.opacity(0.22))

                if rowIndex < rows.count - 1 {
                    TEHairline()
                }
            }
        }
    }

    @ViewBuilder
    private func headerCell(_ text: String, col: Int, metrics: TableLayout) -> some View {
        let base = Text(text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(TE.ink)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

        applyColumnWidth(base, col: col, metrics: metrics)
    }

    @ViewBuilder
    private func dataCell(_ text: String, col: Int, metrics: TableLayout) -> some View {
        let base = TEInlineText(text, role: .footnote)
            .foregroundStyle(TE.ink)
            .lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 9)

        applyColumnWidth(base, col: col, metrics: metrics)
    }

    @ViewBuilder
    private func applyColumnWidth<Cell: View>(_ cell: Cell, col: Int, metrics: TableLayout) -> some View {
        let width = metrics.columnWidths[col]
        if !metrics.usesHorizontalScroll && col == metrics.expandColumnIndex {
            cell.frame(minWidth: width, maxWidth: .infinity, alignment: .topLeading)
        } else {
            cell.frame(width: width, alignment: .topLeading)
        }
    }

    // MARK: - Markdown Export & Formatting Helpers

    static func markdownTable(headers: [String], rows: [[String]]) -> String {
        ReaderBlock.markdownTable(headers: headers, rows: rows)
    }

    private static func cleanHeaderText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let safe = ReaderInlineStyler.escapeSingleTildes(trimmed)
        if let parsed = try? AttributedString(
            markdown: safe,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        ) {
            return String(parsed.characters)
        }
        return trimmed
    }

    // MARK: - Column Width Metrics

    private struct TableLayout: Sendable {
        let columnCount: Int
        let columnWidths: [CGFloat]
        let totalWidth: CGFloat
        let usesHorizontalScroll: Bool
        let showsSwipeHint: Bool
        let expandColumnIndex: Int

        private static let minColumnWidth: CGFloat = 84
        private static let maxColumnWidth: CGFloat = 230
        private static let compactWidthThreshold: CGFloat = 340
        private static let dividerWidth: CGFloat = 0.75

        init(headers: [String], rows: [[String]]) {
            let count = max(headers.count, rows.map(\.count).max() ?? 0)
            self.columnCount = count
            guard count > 0 else {
                self.columnWidths = []
                self.totalWidth = 0
                self.usesHorizontalScroll = false
                self.showsSwipeHint = false
                self.expandColumnIndex = 0
                return
            }

            var widths: [CGFloat] = []
            widths.reserveCapacity(count)

            for col in 0..<count {
                let headerRaw = col < headers.count ? headers[col] : ""
                var best = Self.estimatedTextWidth(headerRaw, isHeader: true)

                for row in rows {
                    guard col < row.count else { continue }
                    let cellWidth = Self.estimatedTextWidth(row[col], isHeader: false)
                    if cellWidth > best {
                        best = cellWidth
                    }
                    if best >= Self.maxColumnWidth {
                        best = Self.maxColumnWidth
                        break
                    }
                }

                let clamped = min(Self.maxColumnWidth, max(Self.minColumnWidth, best))
                widths.append(clamped)
            }

            let dividers = CGFloat(max(0, count - 1)) * Self.dividerWidth
            let total = widths.reduce(0, +) + dividers

            var widestIndex = count - 1
            var widestValue: CGFloat = -1
            for (idx, w) in widths.enumerated() where w >= widestValue {
                widestValue = w
                widestIndex = idx
            }

            self.columnWidths = widths
            self.totalWidth = total
            self.usesHorizontalScroll = total > Self.compactWidthThreshold || count >= 4
            self.showsSwipeHint = count >= 4 || total > Self.compactWidthThreshold
            self.expandColumnIndex = widestIndex
        }

        private static func estimatedTextWidth(_ raw: String, isHeader: Bool) -> CGFloat {
            let visible = visiblePlainText(raw)
            guard !visible.isEmpty else { return 0 }

            var maxLinePoints: CGFloat = 0
            for line in visible.split(separator: "\n", omittingEmptySubsequences: false) {
                var points: CGFloat = 0
                for scalar in line.unicodeScalars {
                    if isWideScalar(scalar) {
                        points += isHeader ? 12.5 : 13.5
                    } else {
                        points += isHeader ? 7.2 : 7.8
                    }
                }
                if points > maxLinePoints {
                    maxLinePoints = points
                }
            }

            // 20pt horizontal cell padding + 8pt visual breathing margin
            return ceil(maxLinePoints) + 28
        }

        private static func visiblePlainText(_ raw: String) -> String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "" }
            // Fast O(N) marker strip (avoids expensive AttributedString(markdown:) per cell during scroll sizing).
            var result = trimmed
            if result.contains("*") {
                result = result.replacingOccurrences(of: "**", with: "")
                result = result.replacingOccurrences(of: "*", with: "")
            }
            if result.contains("`") {
                result = result.replacingOccurrences(of: "`", with: "")
            }
            return result
        }

        private static func isWideScalar(_ scalar: Unicode.Scalar) -> Bool {
            let v = scalar.value
            return (0x1100...0x115F).contains(v)
                || (0x2E80...0xA4CF).contains(v)
                || (0xAC00...0xD7A3).contains(v)
                || (0xF900...0xFAFF).contains(v)
                || (0xFE10...0xFE19).contains(v)
                || (0xFE30...0xFE6F).contains(v)
                || (0xFF00...0xFF60).contains(v)
                || (0xFFE0...0xFFE6).contains(v)
                || (0x1F300...0x1FAFF).contains(v)
                || (0x20000...0x3FFFF).contains(v)
        }
    }
}

// MARK: - Industrial Subagent Rack Module

/// Teenage Engineering (OP-1 / OP-XY) multi-channel subagent rack module for `ReaderBlock.subagentGroup(agents:)`.
struct TESubagentGroupView: View {
    let agents: [ReaderSubagentItem]

    @Environment(\.teRowExpansion) private var expansion

    var body: some View {
        if !agents.isEmpty {
            TEModuleCard {
                VStack(alignment: .leading, spacing: 0) {
                    rackHeaderBar
                    TEHairline()

                    ForEach(Array(agents.enumerated()), id: \.element.id) { idx, agent in
                        channelRow(agent: agent, slotIndex: idx + 1)

                        if idx < agents.count - 1 {
                            TEHairline()
                                .padding(.leading, 40)
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
            }
        }
    }

    // MARK: - Rack Header

    private var hasRunningAgent: Bool {
        agents.contains { $0.status == .running }
    }

    private var rackLEDColor: Color {
        if agents.contains(where: { $0.status == .running }) {
            return TE.amber
        }
        if agents.contains(where: { $0.status == .blocked }) {
            return TE.orange
        }
        if agents.contains(where: { $0.status == .failed }) {
            return TE.red
        }
        if !agents.isEmpty && agents.allSatisfy({ $0.status == .completed }) {
            return TE.green
        }
        return TE.inkMuted
    }

    private var telemetryPills: [TelemetryPill] {
        var running = 0
        var blocked = 0
        var failed = 0
        var completed = 0
        var queued = 0

        for agent in agents {
            switch agent.status {
            case .running: running += 1
            case .blocked: blocked += 1
            case .failed: failed += 1
            case .completed: completed += 1
            case .queued: queued += 1
            }
        }

        var pills: [TelemetryPill] = []
        if running > 0 {
            pills.append(TelemetryPill(id: "run", label: "\(running) RUN", color: TE.amber, wash: TE.amberWash))
        }
        if blocked > 0 {
            pills.append(TelemetryPill(id: "wait", label: "\(blocked) WAIT", color: TE.orange, wash: TE.orangeWash))
        }
        if failed > 0 {
            pills.append(TelemetryPill(id: "err", label: "\(failed) ERR", color: TE.red, wash: TE.red.opacity(0.14)))
        }
        if completed > 0 {
            pills.append(TelemetryPill(id: "done", label: "\(completed) DONE", color: TE.green, wash: TE.greenWash))
        }
        if queued > 0 {
            pills.append(TelemetryPill(id: "queue", label: "\(queued) QUEUE", color: TE.inkSecondary, wash: TE.well))
        }
        return pills
    }

    private var rackHeaderBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                TEBreathingLED(color: rackLEDColor, size: 6, active: hasRunningAgent)
                TESilkscreenLabel(
                    text: "SUBAGENTS // \(String(format: "%02d", agents.count)) \(agents.count == 1 ? "UNIT" : "UNITS")"
                )
                .lineLimit(1)
            }

            Spacer(minLength: 6)

            HStack(spacing: 4) {
                ForEach(telemetryPills) { pill in
                    Text(pill.label)
                        .font(TE.silkscreen(8.5, weight: .bold))
                        .monospacedDigit()
                        .tracking(0.5)
                        .foregroundStyle(pill.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            pill.wash,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .fixedSize()
                }
            }
            .transaction { $0.animation = nil }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TE.well.opacity(0.75))
    }

    // MARK: - Per-Agent Channel Row

    private func channelRow(agent: ReaderSubagentItem, slotIndex: Int) -> some View {
        let visual = StatusVisual.forStatus(agent.status)
        let isExpandable = !agent.steps.isEmpty

        return VStack(alignment: .leading, spacing: 0) {
            if isExpandable {
                Button {
                    TEHaptics.soft()
                    expansion?.toggle(agent.id)
                } label: {
                    channelRowSummary(
                        agent: agent,
                        slotIndex: slotIndex,
                        visual: visual,
                        isExpandable: true
                    )
                }
                .buttonStyle(TERowButtonStyle())
            } else {
                channelRowSummary(
                    agent: agent,
                    slotIndex: slotIndex,
                    visual: visual,
                    isExpandable: false
                )
            }

            if isExpandable {
                TEReveal(section: agent.id) {
                    stepDrawer(steps: agent.steps, accent: visual.color)
                }
            }
        }
    }

    private func channelRowSummary(
        agent: ReaderSubagentItem,
        slotIndex: Int,
        visual: StatusVisual,
        isExpandable: Bool
    ) -> some View {
        HStack(alignment: .top, spacing: 10) {
            // Left slot index + status LED
            HStack(spacing: 5) {
                Text(String(format: "%02d", slotIndex))
                    .font(TE.silkscreen(9.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(TE.inkMuted)

                if agent.status == .running {
                    TEBreathingLED(color: visual.color, size: 6, active: true)
                } else {
                    TELEDDot(color: visual.color, size: 6, glow: agent.status == .blocked)
                }
            }
            .frame(width: 28, alignment: .leading)
            .padding(.top, 3)

            // Center identity + live summary
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(agent.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)

                    if let role = agent.role?.trimmingCharacters(in: .whitespacesAndNewlines), !role.isEmpty {
                        Text(role.uppercased())
                            .font(TE.silkscreen(8.5, weight: .semibold))
                            .tracking(0.5)
                            .foregroundStyle(TE.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(
                                TE.blueWash,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                            .lineLimit(1)
                    }
                }

                if let summary = agent.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                    Text(summary)
                        .font(TE.mono(11.5))
                        .foregroundStyle(TE.inkSecondary)
                        .lineLimit(2)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .transaction { $0.animation = nil }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right status badge + optional disclosure chevron
            HStack(spacing: 6) {
                Text(visual.badge)
                    .font(TE.silkscreen(9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(visual.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        visual.wash,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .transaction { $0.animation = nil }

                if isExpandable {
                    TEDisclosureChevron(section: agent.id)
                }
            }
            .padding(.top, 1)
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    private func stepDrawer(steps: [String], accent: Color) -> some View {
        HStack(alignment: .top, spacing: 17) {
            Rectangle()
                .fill(accent.opacity(0.55))
                .frame(width: 1.5)
                .padding(.leading, 31.5)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(steps.enumerated()), id: \.offset) { _, step in
                    let cat = ReaderStepCategory.classify(step)
                    HStack(alignment: .top, spacing: 7) {
                        Text(cat.badge)
                            .font(TE.silkscreen(8, weight: .bold))
                            .foregroundStyle(cat.color)
                            .frame(width: 40, alignment: .center)
                            .padding(.vertical, 2)
                            .background(
                                cat.wash,
                                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                            )
                            .padding(.top, 1)
                            .fixedSize()

                        Text(step)
                            .font(TE.mono(11))
                            .foregroundStyle(TE.inkSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(.trailing, 12)
            .padding(.vertical, 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.bottom, 10)
    }

    // MARK: - Supporting Visual Models

    private struct TelemetryPill: Identifiable {
        let id: String
        let label: String
        let color: Color
        let wash: Color
    }

    private struct StatusVisual {
        let badge: String
        let color: Color
        let wash: Color

        static func forStatus(_ status: ReaderSubagentStatus) -> StatusVisual {
            switch status {
            case .running:
                return StatusVisual(badge: "RUN", color: TE.amber, wash: TE.amberWash)
            case .completed:
                return StatusVisual(badge: "DONE", color: TE.green, wash: TE.greenWash)
            case .blocked:
                return StatusVisual(badge: "WAIT", color: TE.orange, wash: TE.orangeWash)
            case .failed:
                return StatusVisual(badge: "ERR", color: TE.red, wash: TE.red.opacity(0.14))
            case .queued:
                return StatusVisual(badge: "QUEUE", color: TE.inkSecondary, wash: TE.well)
            }
        }
    }
}

// MARK: - File Change (Diff) Module

/// Compact diff card for Claude Code Edit/Write results: file + counts up front, hunk preview, tap to expand.
struct TEFileChangeCard: View {
    let change: ReaderFileChange
    var onCopyDiff: ((String) -> Void)? = nil
    var onOpenFile: ((String) -> Void)? = nil

    @Environment(\.teRowExpansion) private var expansion
    @State private var wrapLines = false
    @State private var didCopy = false

    private static let section = "diff"
    private static let previewLimit = 10
    private static let expandedLimit = 2000
    private static let body = Color(red: 0.082, green: 0.082, blue: 0.075) // #151513

    private var fileName: String {
        guard let path = change.path else { return "HEADER OFF-SCREEN" }
        return path.split(separator: "/").last.map(String.init) ?? path
    }

    private var directory: String? {
        guard let path = change.path, let slash = path.lastIndex(of: "/") else { return nil }
        let dir = String(path[..<slash])
        return dir.isEmpty ? nil : dir
    }

    private var plainDiffText: String {
        change.lines.map { line in
            switch line.kind {
            case .added: "+\(line.text)"
            case .removed: "-\(line.text)"
            case .context: " \(line.text)"
            case .gap: "..."
            }
        }.joined(separator: "\n")
    }

    /// The preview opens on the first edited row with two rows of lead-in. Expanding never moves or re-renders
    /// it: the rows before and after it are revealed around it.
    private var previewRange: Range<Int> {
        let count = change.lines.count
        guard count > Self.previewLimit else { return 0..<count }
        let firstEdit = change.lines.firstIndex { $0.kind == .added || $0.kind == .removed } ?? 0
        let start = min(max(0, firstEdit - 2), count - Self.previewLimit)
        return start..<(start + Self.previewLimit)
    }

    private var isExpandable: Bool { change.lines.count > Self.previewLimit }

    private var accent: Color { change.verb == "WRITE" ? TE.green : TE.amber }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            TEHairline()
            Group {
                if wrapLines {
                    diffBodyContent
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                } else {
                    ScrollView(.horizontal, showsIndicators: true) {
                        diffBodyContent
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                    }
                    .overlay(alignment: .trailing) {
                        LinearGradient(
                            colors: [.clear, Self.body.opacity(0.85)],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 18)
                        .allowsHitTesting(false)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Self.body)
            if isExpandable || change.hiddenLineCount > 0 {
                footer
            }
        }
        .background(TE.panel)
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
        )
    }

    private var diffBodyContent: some View {
        let range = previewRange
        return VStack(alignment: .leading, spacing: 0) {
            if range.lowerBound > 0 {
                TEReveal(section: Self.section, slot: "before", edge: .bottom) {
                    rows(max(0, range.lowerBound - Self.expandedLimit / 2)..<range.lowerBound)
                }
            }
            rows(range)
            if range.upperBound < change.lines.count {
                TEReveal(section: Self.section, slot: "after") {
                    rows(range.upperBound..<min(change.lines.count, range.upperBound + Self.expandedLimit))
                }
            }
        }
    }

    private func rows(_ range: Range<Int>) -> some View {
        Text(ReaderDiffStyler.style(
            Array(change.lines[range]),
            within: change.lines,
            cacheKey: "\(range)|\(change.hashValue)"
        ))
        .lineSpacing(2.5)
        .fixedSize(horizontal: !wrapLines, vertical: true)
        .padding(.vertical, 1.25)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(change.verb)
                .font(TE.silkscreen(8, weight: .bold))
                .foregroundStyle(accent)
                .frame(width: 40, alignment: .center)
                .padding(.vertical, 2)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .fixedSize()

            Button {
                guard let path = change.path else { return }
                TEHaptics.soft()
                onOpenFile?(path)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(fileName)
                        .font(TE.mono(12, weight: .semibold))
                        .foregroundStyle(change.path == nil ? TE.inkMuted : TE.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let directory {
                        Text(directory)
                            .font(TE.mono(9.5))
                            .foregroundStyle(TE.inkMuted)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(change.path == nil || onOpenFile == nil)

            HStack(spacing: 5) {
                if change.addedCount > 0 {
                    Text("+\(change.addedCount)").foregroundStyle(TE.green)
                }
                if change.removedCount > 0 {
                    Text("−\(change.removedCount)").foregroundStyle(TE.red)
                }
            }
            .font(TE.mono(11, weight: .semibold))
            .monospacedDigit()
            .fixedSize()

            Button {
                TEHaptics.soft()
                wrapLines.toggle()
            } label: {
                Text(wrapLines ? "WRAP" : "FLAT")
                    .font(TE.silkscreen(8, weight: .bold))
                    .foregroundStyle(wrapLines ? TE.orange : TE.inkMuted)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3)
                    .background(TE.well, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            .buttonStyle(.plain)

            if let onCopyDiff {
                Button {
                    TEHaptics.click()
                    onCopyDiff(plainDiffText)
                    didCopy = true
                    Task {
                        try? await Task.sleep(for: .milliseconds(1200))
                        didCopy = false
                    }
                } label: {
                    Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(didCopy ? TE.green : TE.inkSecondary)
                        .frame(width: 24, height: 22)
                        .background(TE.well, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var footer: some View {
        TEHairline()
        let hidden = change.hiddenLineCount > 0 ? "TUI ELIDED +\(change.hiddenLineCount)" : nil
        if isExpandable {
            Button {
                TEHaptics.soft()
                expansion?.toggle(Self.section)
            } label: {
                HStack(spacing: 6) {
                    Text(expansion?.isExpanded(Self.section) == true ? "COLLAPSE" : "SHOW ALL // \(change.lines.count)L")
                        .font(TE.silkscreen(9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(TE.inkSecondary)
                    Spacer(minLength: 6)
                    if let hidden {
                        Text(hidden).font(TE.silkscreen(8.5)).foregroundStyle(TE.inkMuted)
                    }
                    TEDisclosureChevron(section: Self.section, systemName: "chevron.down", degrees: 180)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(TERowButtonStyle())
        } else if let hidden {
            Text(hidden)
                .font(TE.silkscreen(8.5))
                .foregroundStyle(TE.inkMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
    }
}
