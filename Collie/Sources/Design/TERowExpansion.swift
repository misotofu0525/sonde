import Foundation
import Observation
import SwiftUI

/// Expansion state of one Reader row.
///
/// Owned by the table container and keyed by row ID (never by SwiftUI `@State`), so it survives scrolling
/// off-screen, cannot leak into another block through cell reuse, and is visible to offscreen sizing cells.
/// The container advances `progress` and the row height from the same display-link tick.
@MainActor
@Observable
final class TERowExpansion {
    struct Section: Equatable {
        var isExpanded = false
        /// 0 = fully collapsed, 1 = fully revealed.
        var progress: Double = 0
    }

    private(set) var sections: [String: Section] = [:]
    /// Natural (fully revealed) height per section and slot.
    @ObservationIgnored private var naturalHeights: [String: [String: CGFloat]] = [:]
    /// Installed by the hosting container; without one a toggle applies immediately.
    @ObservationIgnored var onToggle: ((String) -> Void)?

    func isExpanded(_ id: String) -> Bool { sections[id]?.isExpanded ?? false }
    func progress(_ id: String) -> Double { sections[id]?.progress ?? 0 }
    func isMounted(_ id: String) -> Bool { isExpanded(id) || progress(id) > 0 }
    var isAnyMounted: Bool { sections.values.contains { $0.isExpanded || $0.progress > 0 } }

    func toggle(_ id: String) {
        var section = sections[id] ?? Section()
        section.isExpanded.toggle()
        sections[id] = section
        if let onToggle {
            onToggle(id)
        } else {
            setProgress(section.isExpanded ? 1 : 0, for: id)
        }
    }

    /// Re-opens a section without animation (restored reading state).
    func restoreExpanded(_ id: String) {
        sections[id] = Section(isExpanded: true, progress: 1)
    }

    func setProgress(_ progress: Double, for id: String) {
        var section = sections[id] ?? Section()
        guard section.progress != progress else { return }
        section.progress = progress
        sections[id] = section
        if !isMounted(id) { naturalHeights[id] = nil }
    }

    func recordNaturalHeight(_ height: CGFloat, section id: String, slot: String) {
        naturalHeights[id, default: [:]][slot] = height
    }

    /// Nil until every mounted slot has been laid out once.
    func naturalHeight(_ id: String) -> CGFloat? {
        guard let slots = naturalHeights[id], !slots.isEmpty else { return nil }
        return slots.values.reduce(0, +)
    }
}

private struct TERowExpansionKey: EnvironmentKey {
    static let defaultValue: TERowExpansion? = nil
}

extension EnvironmentValues {
    /// Expansion state of the enclosing Reader row. Every collapsible card reads this instead of `@State`.
    var teRowExpansion: TERowExpansion? {
        get { self[TERowExpansionKey.self] }
        set { self[TERowExpansionKey.self] = newValue }
    }
}

/// Reports a fraction of its child's natural height while always laying the child out at full size, so text
/// never re-wraps mid-animation and the clip edge is the only thing that moves.
private struct TERevealLayout: Layout {
    var progress: Double
    var edge: VerticalEdge

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let natural = child.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        return CGSize(width: natural.width, height: natural.height * progress)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(
            at: CGPoint(x: bounds.minX, y: edge == .top ? bounds.minY : bounds.maxY),
            anchor: edge == .top ? .topLeading : .bottomLeading,
            proposal: ProposedViewSize(width: proposal.width, height: nil)
        )
    }
}

/// Collapsible region of a card. `edge` is the side that stays attached to the always-visible content:
/// `.top` reveals downward, `.bottom` reveals rows sitting above a preview.
struct TEReveal<Content: View>: View {
    let section: String
    var slot: String = "body"
    var edge: VerticalEdge = .top
    @ViewBuilder let content: () -> Content

    @Environment(\.teRowExpansion) private var expansion

    var body: some View {
        if let expansion, expansion.isMounted(section) {
            TERevealLayout(progress: expansion.progress(section), edge: edge) {
                content()
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                        expansion.recordNaturalHeight(height, section: section, slot: slot)
                    }
            }
            .clipped()
        }
    }
}

/// Disclosure chevron driven by the same progress as the reveal, so both land on the same frame.
struct TEDisclosureChevron: View {
    let section: String
    var systemName = "chevron.right"
    var degrees: Double = 90

    @Environment(\.teRowExpansion) private var expansion

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 9, weight: .bold))
            .foregroundStyle(TE.inkMuted)
            .rotationEffect(.degrees(degrees * (expansion?.progress(section) ?? 0)))
            .frame(width: 10, alignment: .center)
    }
}
