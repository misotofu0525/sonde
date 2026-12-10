import SwiftTerm
import SwiftUI
import UIKit

/// Pure helper converting vertical pan deltas into terminal wheel/arrow ticks (iOS natural scrolling).
struct TerminalWheelAccumulator: Sendable {
    let stepPoints: CGFloat
    private(set) var remainder: CGFloat = 0

    init(stepPoints: CGFloat = 24) {
        self.stepPoints = max(4, stepPoints)
    }

    /// Consumes a vertical delta (`dy > 0` = finger dragged down = scroll up / reveal older history).
    /// Returns positive count for Wheel Up (older content) and negative count for Wheel Down (newer content).
    mutating func consume(deltaY: CGFloat) -> Int {
        remainder += deltaY
        let ticks = Int(remainder / stepPoints)
        if ticks != 0 {
            remainder -= CGFloat(ticks) * stepPoints
        }
        return ticks
    }

    mutating func reset() {
        remainder = 0
    }
}

struct SwiftTermContainerView: UIViewRepresentable {
    let controller: TerminalSessionController
    let onOpenLink: @MainActor @Sendable (URL) -> Void
    @Environment(\.colorScheme) private var colorScheme

    private static let fontSizeDefaultsKey = "collie.terminalFontSize"
    private static let defaultFontSize: CGFloat = 13

    func makeUIView(context: Context) -> CollieTerminalView {
        let view = CollieTerminalView(frame: .zero)
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.terminalDelegate = context.coordinator
        let savedSize = CGFloat(UserDefaults.standard.double(forKey: Self.fontSizeDefaultsKey))
        let initialSize = (savedSize >= 9 && savedSize <= 22) ? savedSize : Self.defaultFontSize
        view.applyTerminalFontSize(initialSize)
        view.onFontSizeCommitted = { newSize in
            UserDefaults.standard.set(Double(newSize), forKey: Self.fontSizeDefaultsKey)
        }
        view.allowMouseReporting = true
        view.linkReporting = .implicit
        view.isScrollEnabled = true
        view.alwaysBounceVertical = true
        view.showsVerticalScrollIndicator = true
        applyTheme(to: view, scheme: colorScheme)
        context.coordinator.bind(controller: controller, terminalView: view)
        return view
    }

    func updateUIView(_ uiView: CollieTerminalView, context: Context) {
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.bind(controller: controller, terminalView: uiView)
        applyTheme(to: uiView, scheme: colorScheme)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller, onOpenLink: onOpenLink)
    }

    private func applyTheme(to view: TerminalView, scheme: ColorScheme) {
        if scheme == .dark {
            view.nativeBackgroundColor = UIColor(red: 0.067, green: 0.067, blue: 0.063, alpha: 1) // #111110 OP-XY matte charcoal
            view.nativeForegroundColor = UIColor(red: 0.949, green: 0.949, blue: 0.933, alpha: 1) // #F2F2EE
        } else {
            view.nativeBackgroundColor = UIColor(red: 0.925, green: 0.925, blue: 0.910, alpha: 1) // #ECECE8 OP-1 aluminum
            view.nativeForegroundColor = UIColor(red: 0.082, green: 0.082, blue: 0.075, alpha: 1) // #151513
        }
        view.caretColor = UIColor(red: 1.0, green: 0.302, blue: 0.0, alpha: 1) // TE Safety Orange
    }

    @MainActor
    final class Coordinator: NSObject, TerminalViewDelegate {
        weak var controller: TerminalSessionController?
        var onOpenLink: @MainActor @Sendable (URL) -> Void

        init(controller: TerminalSessionController, onOpenLink: @escaping @MainActor @Sendable (URL) -> Void) {
            self.controller = controller
            self.onOpenLink = onOpenLink
        }

        func bind(controller newController: TerminalSessionController, terminalView: CollieTerminalView) {
            let switched = self.controller !== newController
            if switched {
                if let previous = self.controller, previous.terminalView === terminalView {
                    previous.terminalView = nil
                }
                self.controller = newController
                terminalView.getTerminal().resetToInitialState()
            }
            if newController.terminalView !== terminalView {
                newController.terminalView = terminalView
            }
            if switched {
                let term = terminalView.getTerminal()
                if term.cols > 0 && term.rows > 0 {
                    newController.updateTerminalSize(cols: term.cols, rows: term.rows)
                }
            }
        }

        nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            Task { @MainActor [weak self] in
                self?.controller?.updateTerminalSize(cols: newCols, rows: newRows)
            }
        }

        nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
        nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

        nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
            let bytes = Array(data)
            Task { @MainActor [weak self] in
                self?.controller?.sendBytes(bytes)
            }
        }

        nonisolated func scrolled(source: TerminalView, position: Double) {}

        nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            guard let url = URL(string: link) else { return }
            Task { @MainActor [weak self] in
                self?.onOpenLink(url)
            }
        }

        nonisolated func bell(source: TerminalView) {
            Task { @MainActor in
                let generator = UIImpactFeedbackGenerator(style: .light)
                generator.impactOccurred()
            }
        }

        nonisolated func clipboardCopy(source: TerminalView, content: Data) {
            if let text = String(data: content, encoding: .utf8) {
                Task { @MainActor in
                    UIPasteboard.general.string = text
                }
            }
        }

        nonisolated func clipboardRead(source: TerminalView) -> Data? {
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    UIPasteboard.general.string?.data(using: .utf8)
                }
            }
            return DispatchQueue.main.sync {
                UIPasteboard.general.string?.data(using: .utf8)
            }
        }

        nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
        nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    }
}

/// Subclass of SwiftTerm's `TerminalView`:
/// - Suppresses SwiftTerm's `panMouseGesture` (which hijacks scrolling into left-button drags).
/// - Keeps native 120fps `UIScrollView` scrolling in normal buffer (shell scrollback).
/// - In alternate-screen / mouse-mode TUIs, translates vertical swipes into throttled wheel events
///   (max ~8–10 Hz, capped ticks per burst) to avoid flooding high-RTT relay links with full-screen redraws.
/// - Supports two-finger pinch-to-zoom font sizing (9pt–22pt) with haptic ticks.
final class CollieTerminalView: TerminalView, UIGestureRecognizerDelegate {
    private lazy var wheelPanGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleWheelPan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.cancelsTouchesInView = true
        return pan
    }()

    private lazy var fontPinchGesture: UIPinchGestureRecognizer = {
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handleFontPinch(_:)))
        pinch.delegate = self
        return pinch
    }()

    var onFontSizeCommitted: ((CGFloat) -> Void)?
    private var currentFontSize: CGFloat = 13
    private var pinchBaseFontSize: CGFloat = 13
    private var accumulator = TerminalWheelAccumulator(stepPoints: 26)
    private var lastPanY: CGFloat = 0
    private var pendingTicks = 0
    private var lastFlushTime: CFTimeInterval = 0
    private static let minFlushInterval: CFTimeInterval = 0.11

    override init(frame: CGRect) {
        super.init(frame: frame)
        addGestureRecognizer(wheelPanGesture)
        addGestureRecognizer(fontPinchGesture)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        addGestureRecognizer(wheelPanGesture)
        addGestureRecognizer(fontPinchGesture)
    }

    func applyTerminalFontSize(_ size: CGFloat) {
        let clamped = max(9, min(22, (size * 2).rounded() / 2))
        currentFontSize = clamped
        font = UIFont.monospacedSystemFont(ofSize: clamped, weight: .regular)
    }

    @objc private func handleFontPinch(_ gesture: UIPinchGestureRecognizer) {
        switch gesture.state {
        case .began:
            pinchBaseFontSize = currentFontSize
        case .changed:
            let target = max(9, min(22, (pinchBaseFontSize * gesture.scale * 2).rounded() / 2))
            if abs(target - currentFontSize) >= 0.5 {
                applyTerminalFontSize(target)
                TEHaptics.soft()
            }
        case .ended, .cancelled:
            onFontSizeCommitted?(currentFontSize)
        default:
            break
        }
    }

    override func mouseModeChanged(source: Terminal) {
        // Intentionally suppress SwiftTerm's panMouseGesture.
    }

    private var shouldInterceptForTUIWheel: Bool {
        let term = getTerminal()
        if term.isCurrentBufferAlternate {
            return true
        }
        let hasLocalScrollback = contentSize.height > bounds.height + 4
        return term.mouseMode != .off && !hasLocalScrollback
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === wheelPanGesture {
            guard shouldInterceptForTUIWheel else { return false }
            let velocity = wheelPanGesture.velocity(in: self)
            return abs(velocity.y) >= abs(velocity.x)
        }
        return super.gestureRecognizerShouldBegin(gestureRecognizer)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        false
    }

    @objc private func handleWheelPan(_ gesture: UIPanGestureRecognizer) {
        let location = gesture.location(in: self)
        switch gesture.state {
        case .began:
            accumulator.reset()
            pendingTicks = 0
            lastPanY = gesture.translation(in: self).y
            lastFlushTime = 0

        case .changed:
            let currentY = gesture.translation(in: self).y
            let dy = currentY - lastPanY
            lastPanY = currentY
            pendingTicks += accumulator.consume(deltaY: dy)

            let now = CACurrentMediaTime()
            if pendingTicks != 0 && (now - lastFlushTime) >= Self.minFlushInterval {
                let toSend = max(-4, min(4, pendingTicks))
                pendingTicks = 0
                lastFlushTime = now
                emitWheelTicks(toSend, at: location)
            }

        case .ended:
            if pendingTicks != 0 {
                let toSend = max(-4, min(4, pendingTicks))
                pendingTicks = 0
                emitWheelTicks(toSend, at: location)
            }
            accumulator.reset()

        case .cancelled, .failed:
            pendingTicks = 0
            accumulator.reset()

        default:
            break
        }
    }

    private func emitWheelTicks(_ ticks: Int, at point: CGPoint) {
        guard ticks != 0 else { return }
        let term = getTerminal()
        let isWheelUp = ticks > 0
        let count = min(abs(ticks), 4)

        if term.mouseMode != .off {
            let cols = max(1, term.cols)
            let rows = max(1, term.rows)
            let colWidth = max(1, bounds.width / CGFloat(cols))
            let rowHeight = max(1, bounds.height / CGFloat(rows))
            let gridX = min(max(0, Int(point.x / colWidth)), cols - 1)
            let gridY = min(max(0, Int((point.y - contentOffset.y) / rowHeight)), rows - 1)

            let button = isWheelUp ? 4 : 5
            let flags = term.encodeButton(button: button, release: false, shift: false, meta: false, control: false)
            for _ in 0..<count {
                term.sendEvent(buttonFlags: flags, x: gridX, y: gridY)
            }
        } else {
            let seq: [UInt8] = isWheelUp ? [0x1B, 0x5B, 0x41] : [0x1B, 0x5B, 0x42]
            for _ in 0..<count {
                terminalDelegate?.send(source: self, data: seq[...])
            }
        }
    }
}
