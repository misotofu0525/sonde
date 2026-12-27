import Foundation
import SwiftUI

// MARK: - Shared OLED & Semantic Helpers

private enum TEOLEDPalette {
    static let bg = Color(red: 0.082, green: 0.082, blue: 0.075) // #151513
    static let ink = Color(red: 0.925, green: 0.925, blue: 0.902) // #ECECE6
    static let muted = Color(red: 0.560, green: 0.560, blue: 0.525) // #8F8F86
    static let border = Color.white.opacity(0.14)
    static let green = Color(red: 0.306, green: 0.878, blue: 0.573) // #4EE092
}

private enum TETUIStatusPalette {
    static func color(for status: ReaderSubagentStatus) -> Color {
        switch status {
        case .running: TE.amber
        case .completed: TE.green
        case .blocked: TE.orange
        case .failed: TE.red
        case .queued: TE.inkMuted
        }
    }

    static func badgeStyle(for rawBadge: String) -> (color: Color, wash: Color) {
        let upper = rawBadge.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper == "AUTHED" || upper == "CONNECTED" || upper == "ONLINE" || upper == "ON"
            || upper == "ENABLED" || upper == "OK" || upper == "READY" || upper == "ACTIVE" {
            return (TE.green, TE.greenWash)
        }
        if upper.contains("NEEDED") || upper.contains("WARN") || upper.contains("PENDING")
            || upper == "LIMITED" || upper == "WAIT" {
            return (TE.amber, TE.amberWash)
        }
        if upper == "FAILED" || upper == "ERROR" || upper == "ERR" || upper == "OFFLINE"
            || upper == "DENIED" || upper == "OFF" || upper == "DISABLED" {
            return (TE.red, TE.red.opacity(0.14))
        }
        if upper == "CURRENT" || upper == "DEFAULT" || upper == "AUTO" {
            return (TE.blue, TE.blueWash)
        }
        if upper == "Y" || upper == "P" || upper == "YES" || upper == "ALLOW" {
            return (TE.orange, TE.orangeWash)
        }
        return (TE.inkSecondary, TE.well)
    }
}

private struct TEActionKeycapDeck: View {
    let actions: [ReaderInteractiveAction]
    let onSendKeys: ([String]) -> Void

    var body: some View {
        Group {
            if actions.count == 1, let action = actions.first {
                HStack(spacing: 8) {
                    actionButton(action, fillWidth: false)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            } else if actions.count == 2 {
                HStack(spacing: 8) {
                    ForEach(actions, id: \.id) { action in
                        actionButton(action, fillWidth: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(actions, id: \.id) { action in
                            actionButton(action, fillWidth: false)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
        }
        .background(TE.well.opacity(0.42))
    }

    private func actionButton(_ action: ReaderInteractiveAction, fillWidth: Bool) -> some View {
        Button {
            TEHaptics.click()
            onSendKeys([action.keyName])
        } label: {
            Text(action.label.uppercased())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: fillWidth ? .infinity : nil)
        }
        .buttonStyle(TEKeycapButtonStyle(accent: action.isPrimary, compact: true))
    }
}

private struct TETUITabsBar: View {
    let tabs: [String]
    let actions: [ReaderInteractiveAction]
    /// Question tabs report progress. Plain text does not say which one is open, so tapping them could go astray.
    var isProgress = false
    let onSendKeys: ([String]) -> Void

    private var activeIndex: Int {
        tabs.firstIndex(where: Self.isMarkedActive) ?? 0
    }

    private var supportsArrowNavigation: Bool {
        actions.contains { action in
            let key = action.keyName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return key == "left" || key == "right"
        }
    }

    var body: some View {
        let currentActiveIndex = activeIndex

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { idx, rawTab in
                    let cleanLabel = Self.cleanedLabel(for: rawTab)
                    let isHighlighted = isProgress ? rawTab.hasSuffix("✔") : idx == currentActiveIndex

                    Button {
                        handleTap(targetIndex: idx, activeIndex: currentActiveIndex)
                    } label: {
                        Text(cleanLabel.uppercased())
                            .font(TE.silkscreen(9, weight: .bold))
                            .tracking(0.6)
                            .lineLimit(1)
                            .foregroundStyle(isHighlighted ? TE.ink : TE.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                isHighlighted ? TE.keycap : TE.panel.opacity(0.55),
                                in: RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                    .strokeBorder(isHighlighted ? TE.orange.opacity(0.55) : TE.hairline, lineWidth: 0.75)
                            )
                            .fixedSize()
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.94))
                    .allowsHitTesting(!isProgress)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
        .background(TE.well.opacity(0.35))
    }

    private func handleTap(targetIndex: Int, activeIndex: Int) {
        guard targetIndex != activeIndex else {
            TEHaptics.soft()
            return
        }
        TEHaptics.soft()
        if supportsArrowNavigation {
            let delta = targetIndex - activeIndex
            let key = delta > 0 ? "right" : "left"
            onSendKeys(Array(repeating: key, count: min(abs(delta), 12)))
        } else {
            onSendKeys(["tab"])
        }
    }

    private static func isMarkedActive(_ rawTab: String) -> Bool {
        let trimmed = rawTab.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2
    }

    private static func cleanedLabel(for rawTab: String) -> String {
        let trimmed = rawTab.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }
}

private struct TEKeyValueRowView: View {
    let kv: ReaderKeyValue

    var body: some View {
        if let status = kv.status {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                TELEDDot(color: TETUIStatusPalette.color(for: status), size: 5.5, glow: status == .blocked)
                Text(kv.key)
                    .font(TE.mono(12, weight: .medium))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(kv.value)
                    .font(TE.mono(11))
                    .foregroundStyle(TE.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(kv.key.uppercased())
                    .font(TE.silkscreen(9, weight: .semibold))
                    .tracking(0.6)
                    .foregroundStyle(TE.inkMuted)
                    .frame(width: 92, alignment: .leading)
                    .lineLimit(2)

                Text(kv.value)
                    .font(TE.mono(11.5))
                    .foregroundStyle(TE.ink)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

// MARK: - 1. Session Banner Card

/// Teenage Engineering OP-1 machined hardware spec plate for CLI startup banners (Claude Code, Codex, Agy, etc.).
struct TESessionBannerCard: View {
    let banner: ReaderSessionBanner

    private var cleanedLogoLines: [String] {
        var lines = banner.logoLines.map { line -> String in
            var s = line
            while let last = s.last, last == " " || last == "\t" {
                s.removeLast()
            }
            return s
        }
        while lines.first?.isEmpty == true {
            lines.removeFirst()
        }
        while lines.last?.isEmpty == true {
            lines.removeLast()
        }
        let minIndent = lines
            .filter { !$0.isEmpty }
            .map { $0.prefix(while: { $0 == " " }).count }
            .min() ?? 0
        if minIndent > 0 {
            lines = lines.map { $0.count >= minIndent ? String($0.dropFirst(minIndent)) : $0 }
        }
        return lines
    }

    private var cleanedMetadata: [String] {
        banner.metadata
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var trimmedVersion: String? {
        guard let v = banner.version?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else {
            return nil
        }
        return v
    }

    private var trimmedNoticeTitle: String? {
        guard let t = banner.noticeTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else {
            return nil
        }
        return t
    }

    private var trimmedNoticeBody: String? {
        guard let b = banner.noticeBody?.trimmingCharacters(in: .whitespacesAndNewlines), !b.isEmpty else {
            return nil
        }
        return b
    }

    private var usesStackedLogoLayout: Bool {
        let maxChars = cleanedLogoLines.map(\.count).max() ?? 0
        return maxChars > 20
    }

    var body: some View {
        TEModuleCard {
            VStack(alignment: .leading, spacing: 0) {
                headerStrip
                TEHairline()
                mainBody

                if trimmedNoticeTitle != nil || trimmedNoticeBody != nil {
                    TEHairline()
                    noticeStrip
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
    }

    private var headerStrip: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                TELEDDot(color: TE.orange, size: 5.5, glow: true)
                Text((banner.brand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "SESSION" : banner.brand).uppercased())
                    .font(TE.silkscreen(10, weight: .bold))
                    .tracking(1.1)
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if let version = trimmedVersion {
                Text(version)
                    .font(TE.silkscreen(9, weight: .bold))
                    .monospacedDigit()
                    .tracking(0.5)
                    .foregroundStyle(TE.blue)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(
                        TE.blueWash,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7.5)
        .background(TE.well.opacity(0.75))
    }

    @ViewBuilder
    private var mainBody: some View {
        if usesStackedLogoLayout {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    oledBadge
                }
                .fixedSize(horizontal: false, vertical: true)
                if !cleanedMetadata.isEmpty {
                    metadataStack
                }
            }
            .padding(12)
        } else {
            HStack(alignment: .center, spacing: 12) {
                oledBadge
                if !cleanedMetadata.isEmpty {
                    metadataStack
                } else {
                    Spacer(minLength: 0)
                }
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var oledBadge: some View {
        if !cleanedLogoLines.isEmpty {
            let maxChars = cleanedLogoLines.map(\.count).max() ?? 0
            let lineCount = cleanedLogoLines.count
            let isCompactMascot = lineCount <= 3 && maxChars <= 12
            let fontSize: CGFloat = {
                if maxChars > 26 { return 6.0 }
                if maxChars > 14 { return 7.0 }
                if isCompactMascot { return 9.0 }
                return 7.5
            }()
            Text(cleanedLogoLines.joined(separator: "\n"))
                .font(.system(size: fontSize, weight: .semibold, design: .monospaced))
                .foregroundStyle(TE.orange)
                .multilineTextAlignment(.leading)
                .lineSpacing(lineCount <= 3 ? 0 : 0.5)
                .fixedSize(horizontal: true, vertical: true)
                .padding(.horizontal, isCompactMascot ? 10 : 8)
                .padding(.vertical, isCompactMascot ? 8 : 7)
                .frame(minWidth: 56, minHeight: 50, alignment: .center)
                .background(
                    TEOLEDPalette.bg,
                    in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(TEOLEDPalette.border, lineWidth: 0.75)
                )
        } else {
            Text(">_")
                .font(.system(size: 16, weight: .bold, design: .monospaced))
                .foregroundStyle(TE.orange)
                .shadow(color: TE.orange.opacity(0.35), radius: 3)
                .frame(width: 46, height: 46)
                .background(
                    TEOLEDPalette.bg,
                    in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                        .strokeBorder(TEOLEDPalette.border, lineWidth: 0.75)
                )
        }
    }

    private var metadataStack: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(cleanedMetadata.enumerated()), id: \.offset) { idx, line in
                metadataRow(line, isPrimary: idx == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func metadataRow(_ line: String, isPrimary: Bool) -> some View {
        if let split = splitMetadataKeyValue(line) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(split.key.uppercased())
                    .font(TE.silkscreen(8.5, weight: .semibold))
                    .tracking(0.5)
                    .foregroundStyle(TE.inkMuted)
                    .fixedSize()

                Text(split.value)
                    .font(TE.mono(11.5, weight: isPrimary ? .medium : .regular))
                    .foregroundStyle(isPathLike(split.value) ? TE.blue : (isPrimary ? TE.ink : TE.inkSecondary))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(line)
                .font(TE.mono(11.5, weight: isPrimary ? .medium : .regular))
                .foregroundStyle(isPathLike(line) ? TE.blue : (isPrimary ? TE.ink : TE.inkSecondary))
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var noticeStrip: some View {
        HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(TE.orange)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 3) {
                if let title = trimmedNoticeTitle {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(TE.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let body = trimmedNoticeBody {
                    TEInlineText(body, role: .caption)
                        .foregroundStyle(TE.inkSecondary)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8.5)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(TE.orangeWash.opacity(0.6))
    }

    private func splitMetadataKeyValue(_ line: String) -> (key: String, value: String)? {
        guard let range = line.range(of: ": ") else { return nil }
        let key = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        let value = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !key.isEmpty, key.count <= 14, !key.contains("/"), !value.isEmpty else { return nil }
        return (key, value)
    }

    private func isPathLike(_ text: String) -> Bool {
        text.hasPrefix("~/") || text.hasPrefix("/") || text.hasPrefix("./")
    }
}

// MARK: - 2. System Event View

/// Compact industrial markers for context compaction, slash-command receipts, turn telemetry, and notices.
struct TESystemEventView: View {
    let event: ReaderSystemEvent

    private var trimmedTitle: String {
        event.title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDetail: String? {
        guard let d = event.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !d.isEmpty else {
            return nil
        }
        return d
    }

    var body: some View {
        switch event.kind {
        case .compacted:
            compactedView
        case .commandReceipt:
            commandReceiptView
        case .turnSummary:
            turnSummaryView
        case .callout:
            calloutView
        }
    }

    private var compactedView: some View {
        VStack(spacing: 5) {
            HStack(spacing: 8) {
                TEHairline()

                HStack(spacing: 5) {
                    TELEDDot(color: TE.blue, size: 5)
                    Text((trimmedTitle.isEmpty ? "CONTEXT COMPACTED" : trimmedTitle).uppercased())
                        .font(TE.silkscreen(9, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(TE.inkSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    TE.panel,
                    in: RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                        .strokeBorder(TE.hairline, lineWidth: 0.75)
                )
                .fixedSize()

                TEHairline()
            }

            if let detail = trimmedDetail {
                Text(detail)
                    .font(TE.mono(10.5))
                    .foregroundStyle(TE.inkMuted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 4)
    }

    private var commandReceiptView: some View {
        HStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(TE.inkMuted)

                Text(trimmedTitle)
                    .font(TE.mono(11))
                    .foregroundStyle(TE.inkSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = trimmedDetail {
                    Text("· \(detail)")
                        .font(TE.mono(10.5))
                        .foregroundStyle(TE.inkMuted)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                TE.well.opacity(0.65),
                in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(TE.hairline, lineWidth: 0.75)
            )

            Spacer(minLength: 0)
        }
    }

    private var turnSummaryView: some View {
        let stamp: String = {
            if let detail = trimmedDetail {
                return "\(trimmedTitle) · \(detail)"
            }
            return trimmedTitle
        }()

        return HStack(spacing: 5) {
            Spacer(minLength: 8)
            TELEDDot(color: TE.green, size: 4.5)
            Text(stamp.uppercased())
                .font(TE.silkscreen(9, weight: .semibold))
                .monospacedDigit()
                .tracking(0.8)
                .foregroundStyle(TE.inkMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.vertical, 2)
    }

    private var isRecap: Bool { trimmedTitle == "Recap" }

    private var calloutAccent: Color {
        let lower = trimmedTitle.lowercased()
        if isRecap { return TE.blue }
        if lower.contains("info") || lower.contains("tip") || lower.contains("update") || lower.contains("note") {
            return TE.blue
        }
        return TE.amber
    }

    private var calloutView: some View {
        let accent = calloutAccent
        return TEModuleCard {
            HStack(alignment: .top, spacing: 0) {
                Rectangle()
                    .fill(accent)
                    .frame(width: 3)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        TELEDDot(color: accent, size: 5)
                        TESilkscreenLabel(text: isRecap ? "RECAP // SESSION" : "NOTICE // SYSTEM", color: accent)
                    }

                    if !trimmedTitle.isEmpty && !isRecap {
                        Text(trimmedTitle)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(TE.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let detail = trimmedDetail {
                        TEInlineText(detail, role: .footnote)
                            .foregroundStyle(TE.inkSecondary)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
    }
}

// MARK: - 3. Metric Panel Card

/// Hardware telemetry meter & KV panel for `/usage`, `/status`, `/context`, `/cost`, and quota sheets.
struct TEMetricPanelCard: View {
    let panel: ReaderMetricPanel
    let onSendKeys: ([String]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var trimmedSubtitle: String? {
        guard let s = panel.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        return s
    }

    private var trimmedFootnote: String? {
        guard let f = panel.footnote?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else {
            return nil
        }
        return f
    }

    var body: some View {
        TEModuleCard {
            VStack(alignment: .leading, spacing: 0) {
                headerStrip

                if !panel.tabs.isEmpty {
                    TEHairline()
                    TETUITabsBar(tabs: panel.tabs, actions: panel.modalActions, onSendKeys: onSendKeys)
                }

                ForEach(Array(panel.sections.enumerated()), id: \.element.id) { _, section in
                    TEHairline()
                    sectionView(section)
                }

                if let footnote = trimmedFootnote {
                    TEHairline()
                    Text(footnote)
                        .font(.caption)
                        .foregroundStyle(TE.inkMuted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8.5)
                        .background(TE.well.opacity(0.3))
                }

                if !panel.modalActions.isEmpty {
                    TEHairline()
                    TEActionKeycapDeck(actions: panel.modalActions, onSendKeys: onSendKeys)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
    }

    private var headerStrip: some View {
        let isShortSubtitle = (trimmedSubtitle?.count ?? 0) <= 24

        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    TELEDDot(color: TE.blue, size: 5.5)
                    Text(panel.title.uppercased())
                        .font(TE.silkscreen(10, weight: .bold))
                        .tracking(1.0)
                        .foregroundStyle(TE.ink)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                if let sub = trimmedSubtitle, isShortSubtitle {
                    Text(sub)
                        .font(TE.silkscreen(8.5, weight: .semibold))
                        .monospacedDigit()
                        .tracking(0.5)
                        .foregroundStyle(TE.inkSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(
                            TE.panel.opacity(0.85),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(TE.hairline, lineWidth: 0.75)
                        )
                        .fixedSize()
                }
            }

            if let sub = trimmedSubtitle, !isShortSubtitle {
                Text(sub)
                    .font(TE.mono(11))
                    .foregroundStyle(TE.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TE.well.opacity(0.75))
    }

    private func sectionView(_ section: ReaderMetricSection) -> some View {
        let title = section.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let subtitle = section.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 10) {
            if (title?.isEmpty == false) || (subtitle?.isEmpty == false) {
                VStack(alignment: .leading, spacing: 2.5) {
                    if let title, !title.isEmpty {
                        Text(title.uppercased())
                            .font(TE.silkscreen(9.5, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(TE.inkSecondary)
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(TE.inkMuted)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if !section.bars.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(section.bars, id: \.id) { bar in
                        metricBarRow(bar)
                    }
                }
            }

            if !section.keyValues.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(section.keyValues, id: \.id) { kv in
                        TEKeyValueRowView(kv: kv)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func metricBarRow(_ bar: ReaderMetricBar) -> some View {
        let clampedPercent = bar.percent.map { min(100.0, max(0.0, $0)) }
        let barColor = Self.meterColor(for: clampedPercent)

        return VStack(alignment: .leading, spacing: 4.5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(bar.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(bar.valueText)
                    .font(TE.mono(11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(clampedPercent == nil ? TE.ink : barColor)
                    .contentTransition(.numericText())
                    .fixedSize()
            }

            if let pct = clampedPercent {
                let fraction = CGFloat(pct / 100.0)
                GeometryReader { geo in
                    let fillWidth = fraction > 0 ? min(geo.size.width, max(4, geo.size.width * fraction)) : 0
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(TE.well)
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(barColor)
                            .frame(width: fillWidth)
                            .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: pct)
                    }
                }
                .frame(height: 6)
            }

            if let detail = bar.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                Text(detail)
                    .font(TE.mono(10.5))
                    .foregroundStyle(TE.inkMuted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func meterColor(for percent: Double?) -> Color {
        guard let percent else { return TE.blue }
        if percent >= 60 { return TE.green }
        if percent >= 25 { return TE.amber }
        return TE.orange
    }
}

// MARK: - 4. Interactive Panel Card

/// Tactile hardware control panel for approvals, model/config pickers, MCP servers, sliders, and viewers.
struct TEInteractivePanelCard: View {
    let panel: ReaderInteractivePanel
    let onSendKeys: ([String]) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var kindVisual: (tag: String, color: Color, wash: Color) {
        switch panel.kind {
        case .approval:
            return ("APPROVAL", TE.orange, TE.orangeWash)
        case .picker:
            let lower = panel.title.lowercased()
            let tag = lower.contains("model") ? "MODEL" : "PANEL"
            return (tag, TE.blue, TE.blueWash)
        case .mcpList:
            return ("MCP", TE.green, TE.greenWash)
        case .settings:
            return ("CONFIG", TE.amber, TE.amberWash)
        case .viewer:
            return ("VIEWER", TE.blue, TE.blueWash)
        case .question:
            return ("ASK", TE.orange, TE.orangeWash)
        }
    }

    private var awaitsAnswer: Bool { panel.kind == .approval || panel.kind == .question }

    private var trimmedSubtitle: String? {
        guard let s = panel.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            return nil
        }
        return s
    }

    private var trimmedCommandPreview: String? {
        guard let raw = panel.commandPreview?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("$ ") {
            return String(raw.dropFirst(2))
        }
        return raw
    }

    private var cleanedBodyLines: [String] {
        panel.bodyLines
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        let isApproval = awaitsAnswer
        TEModuleCard {
            VStack(alignment: .leading, spacing: 0) {
                headerStrip

                if let query = panel.searchQuery {
                    TEHairline()
                    searchStrip(query: query)
                }

                if !panel.tabs.isEmpty {
                    TEHairline()
                    TETUITabsBar(
                        tabs: panel.tabs, actions: panel.actions, isProgress: panel.kind == .question, onSendKeys: onSendKeys
                    )
                }

                if !panel.metadata.isEmpty {
                    TEHairline()
                    metadataSection
                }

                if let command = trimmedCommandPreview {
                    TEHairline()
                    commandPreviewBlock(command)
                }

                if !panel.options.isEmpty {
                    TEHairline()
                    optionsList
                }

                if let slider = panel.slider, !slider.steps.isEmpty {
                    TEHairline()
                    sliderControl(slider)
                }

                if !cleanedBodyLines.isEmpty {
                    TEHairline()
                    bodyLinesSection
                }

                if !panel.actions.isEmpty {
                    TEHairline()
                    TEActionKeycapDeck(actions: panel.actions, onSendKeys: onSendKeys)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .strokeBorder(
                    isApproval ? TE.orange.opacity(0.45) : TE.hairlineStrong,
                    lineWidth: isApproval ? 1.0 : 0.75
                )
                .allowsHitTesting(false)
        )
    }

    // MARK: - Subviews

    private var headerStrip: some View {
        let visual = kindVisual
        let inlineSubtitle: String?
        let stackedSubtitle: String?
        if let subtitle = trimmedSubtitle {
            if panel.kind != .question, subtitle.count <= 18, !subtitle.contains("/") {
                inlineSubtitle = subtitle
                stackedSubtitle = nil
            } else {
                inlineSubtitle = nil
                stackedSubtitle = subtitle
            }
        } else {
            inlineSubtitle = nil
            stackedSubtitle = nil
        }

        return VStack(alignment: .leading, spacing: 3.5) {
            HStack(spacing: 7) {
                TEBreathingLED(
                    color: visual.color,
                    size: 6,
                    active: awaitsAnswer
                )

                Text(visual.tag)
                    .font(TE.silkscreen(8.5, weight: .bold))
                    .tracking(0.7)
                    .foregroundStyle(visual.color)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        visual.wash,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
                    .fixedSize()

                Text(panel.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(TE.ink)
                    .lineLimit(1)
                    .layoutPriority(1)

                Spacer(minLength: 6)

                if let inlineSubtitle {
                    Text(inlineSubtitle)
                        .font(TE.silkscreen(9, weight: .semibold))
                        .monospacedDigit()
                        .tracking(0.5)
                        .foregroundStyle(TE.inkMuted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            if let stackedSubtitle {
                Text(stackedSubtitle)
                    .font(panel.kind == .question ? .system(size: 15, weight: .semibold) : TE.mono(10.5))
                    .foregroundStyle(panel.kind == .question ? TE.ink : TE.inkMuted)
                    .lineSpacing(1.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(TE.well.opacity(0.75))
    }

    private func searchStrip(query: String) -> some View {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(TE.inkMuted)
            Text(trimmed.isEmpty ? "SEARCH FILTER" : trimmed)
                .font(TE.mono(11.5))
                .foregroundStyle(trimmed.isEmpty ? TE.inkMuted : TE.ink)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6.5)
        .background(TE.well.opacity(0.32))
    }

    private var metadataSection: some View {
        VStack(alignment: .leading, spacing: 5.5) {
            ForEach(panel.metadata, id: \.id) { kv in
                TEKeyValueRowView(kv: kv)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func commandPreviewBlock(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                TELEDDot(color: TEOLEDPalette.green, size: 4.5)
                Text("CMD // EXEC")
                    .font(TE.silkscreen(8.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(TEOLEDPalette.muted)
                Spacer(minLength: 0)
            }

            HStack(alignment: .top, spacing: 6) {
                Text("$")
                    .font(TE.mono(12, weight: .bold))
                    .foregroundStyle(TE.orange)

                Text(command)
                    .font(TE.mono(12, weight: .medium))
                    .foregroundStyle(TEOLEDPalette.green)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8.5)
        .background(
            TEOLEDPalette.bg,
            in: RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                .strokeBorder(TEOLEDPalette.border, lineWidth: 0.75)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @State private var pendingOptionID: String?
    @State private var pendingResetTask: Task<Void, Never>?

    private var optionsList: some View {
        VStack(spacing: 0) {
            ForEach(Array(panel.options.enumerated()), id: \.element.id) { idx, option in
                let isLocked = pendingOptionID != nil
                let isThisPending = pendingOptionID == option.id
                Button {
                    guard !isLocked else { return }
                    TEHaptics.click()
                    pendingOptionID = option.id
                    pendingResetTask?.cancel()
                    pendingResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(700))
                        if !Task.isCancelled {
                            pendingOptionID = nil
                        }
                    }
                    onSendKeys(panel.keysForSelectingOption(option))
                } label: {
                    HStack(spacing: 0) {
                        optionRow(option)
                        if isThisPending {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(TE.orange)
                                .padding(.trailing, 12)
                        }
                    }
                    .opacity(isLocked && !isThisPending ? 0.5 : 1.0)
                }
                .buttonStyle(TERowButtonStyle())
                .disabled(isLocked)

                if idx < panel.options.count - 1 {
                    TEHairline()
                        .padding(.leading, option.isSelected ? 3 : 34)
                }
            }
        }
        .onChange(of: panel) { _, _ in
            pendingResetTask?.cancel()
            pendingOptionID = nil
        }
        .onDisappear {
            pendingResetTask?.cancel()
            pendingOptionID = nil
        }
    }

    private func optionRow(_ option: ReaderInteractiveOption) -> some View {
        let badge = option.badge?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortcut = option.shortcutKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = option.detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let usesLeadingShortcut = !option.isSelected && option.status == nil && (shortcut?.isEmpty == false)
        let showTrailingShortcut: Bool = {
            guard let shortcut, !shortcut.isEmpty, !usesLeadingShortcut else { return false }
            if let badge, badge.caseInsensitiveCompare(shortcut) == .orderedSame {
                return false
            }
            return true
        }()

        return HStack(alignment: .top, spacing: 0) {
            Rectangle()
                .fill(option.isSelected ? TE.orange : Color.clear)
                .frame(width: 3)

            HStack(alignment: .top, spacing: 9) {
                Group {
                    if option.isSelected {
                        TELEDDot(color: TE.orange, size: 6, glow: true)
                    } else if let status = option.status {
                        TELEDDot(color: TETUIStatusPalette.color(for: status), size: 6, glow: status == .blocked)
                    } else if let shortcut, !shortcut.isEmpty {
                        Text(shortcut.uppercased())
                            .font(TE.silkscreen(9, weight: .bold))
                            .foregroundStyle(TE.inkMuted)
                    } else {
                        TELEDDot(color: TE.inkMuted.opacity(0.38), size: 4.5)
                    }
                }
                .frame(width: 16, alignment: .center)
                .padding(.top, 5)

                VStack(alignment: .leading, spacing: 2.5) {
                    Text(option.label)
                        .font(.system(size: 13.5, weight: option.isSelected ? .semibold : .medium))
                        .foregroundStyle(TE.ink)
                        // What the user is agreeing to must never be cut off.
                        .lineLimit(awaitsAnswer ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)

                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(TE.mono(11))
                            .foregroundStyle(TE.inkSecondary)
                            .lineLimit(awaitsAnswer ? nil : 2)
                            .lineSpacing(1.5)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if (badge?.isEmpty == false) || showTrailingShortcut {
                    HStack(spacing: 5) {
                        if badge == "☐" || badge == "☑" {
                            Image(systemName: badge == "☑" ? "checkmark.square.fill" : "square")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(badge == "☑" ? TE.orange : TE.inkMuted)
                                .accessibilityLabel(badge == "☑" ? "已选" : "未选")
                        } else if let badge, !badge.isEmpty {
                            let palette = TETUIStatusPalette.badgeStyle(for: badge)
                            Text(badge.uppercased())
                                .font(TE.silkscreen(8.5, weight: .bold))
                                .tracking(0.5)
                                .foregroundStyle(palette.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2.5)
                                .background(
                                    palette.wash,
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                        }

                        if showTrailingShortcut, let shortcut {
                            Text(shortcut.uppercased())
                                .font(TE.silkscreen(8.5, weight: .bold))
                                .foregroundStyle(TE.inkSecondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2.5)
                                .background(
                                    TE.keycap,
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
                                )
                        }
                    }
                    .padding(.top, 1)
                    .fixedSize()
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 12)
            .padding(.vertical, 9)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(option.isSelected ? TE.orangeWash : Color.clear)
        .contentShape(Rectangle())
    }

    private func sliderControl(_ slider: ReaderSliderControl) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                TESilkscreenLabel(text: slider.label)
                Spacer(minLength: 6)
                if slider.steps.indices.contains(slider.selectedIndex) {
                    Text(slider.steps[slider.selectedIndex].uppercased())
                        .font(TE.silkscreen(9, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(TE.orange)
                }
            }

            HStack(spacing: 4) {
                ForEach(Array(slider.steps.enumerated()), id: \.offset) { idx, step in
                    let isSelected = idx == slider.selectedIndex
                    Button {
                        TEHaptics.soft()
                        onSendKeys(panel.keysForSelectingSliderStep(idx))
                    } label: {
                        Text(step.uppercased())
                            .font(TE.silkscreen(9.5, weight: .bold))
                            .tracking(0.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(isSelected ? Color.white : TE.inkSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .padding(.horizontal, 6)
                            .background(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                    .fill(isSelected ? TE.orange : TE.keycap)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: TE.cornerKeycap - 1, style: .continuous)
                                    .strokeBorder(isSelected ? Color.clear : TE.hairlineStrong, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(TETactileButtonStyle(pressedScale: 0.95))
                }
            }
            .padding(3)
            .background(
                TE.well,
                in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 1, style: .continuous)
            )
            .animation(TEMotion.resolve(TEMotion.switchPill, reduceMotion: reduceMotion), value: slider.selectedIndex)

            if let desc = slider.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(TE.inkSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private var bodyLinesSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(cleanedBodyLines.enumerated()), id: \.offset) { _, line in
                TEInlineText(line, role: .mono(11.5))
                    .foregroundStyle(TE.inkSecondary)
                    .lineSpacing(2.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}
