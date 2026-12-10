import SwiftUI
import UIKit

/// Teenage Engineering inspired industrial design system:
/// anodized aluminum (light) & matte charcoal (dark), hairline grids,
/// silkscreen monospace labels, crisp tactile keycaps, and international safety orange (#FF4D00).
enum TE {
    // MARK: - Surface Palette (Adaptive Light = OP-1 Aluminum / Dark = OP-XY Matte Charcoal)

    static let chassisUIColor = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.067, green: 0.067, blue: 0.063, alpha: 1) // #111110
            : UIColor(red: 0.925, green: 0.925, blue: 0.910, alpha: 1) // #ECECE8
    }

    static let chassis = Color(chassisUIColor)

    static let panel = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.106, green: 0.106, blue: 0.098, alpha: 1) // #1B1B19
            : UIColor(red: 0.969, green: 0.969, blue: 0.957, alpha: 1) // #F7F7F4
    })

    static let well = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.145, green: 0.145, blue: 0.133, alpha: 1) // #252522
            : UIColor(red: 0.886, green: 0.886, blue: 0.867, alpha: 1) // #E2E2DD
    })

    static let keycap = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.165, green: 0.165, blue: 0.153, alpha: 1) // #2A2A27
            : UIColor(red: 0.985, green: 0.985, blue: 0.976, alpha: 1) // #FBFBF9
    })

    static let ink = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.949, green: 0.949, blue: 0.933, alpha: 1) // #F2F2EE
            : UIColor(red: 0.082, green: 0.082, blue: 0.075, alpha: 1) // #151513
    })

    static let inkSecondary = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.560, green: 0.560, blue: 0.525, alpha: 1) // #8F8F86
            : UIColor(red: 0.420, green: 0.420, blue: 0.396, alpha: 1) // #6B6B65
    })

    static let inkMuted = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.463, green: 0.463, blue: 0.431, alpha: 1) // #76766E (improved dark-mode legibility)
            : UIColor(red: 0.545, green: 0.545, blue: 0.515, alpha: 1) // #8B8B83
    })

    static let hairline = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.11)
            : UIColor(white: 0.0, alpha: 0.11)
    })

    static let hairlineStrong = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 1.0, alpha: 0.22)
            : UIColor(white: 0.0, alpha: 0.22)
    })

    // MARK: - Industrial Signal Colors (OP-1 Four-Encoder Palette)

    /// International Safety Orange — primary action, blocked attention, active indicator.
    static let orange = Color(red: 1.0, green: 0.302, blue: 0.0) // #FF4D00
    /// OP-1 Cobalt / Sky Blue — inline code, paths, read operations, secondary accents.
    static let blue = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.376, green: 0.651, blue: 0.980, alpha: 1) // #60A5FA
            : UIColor(red: 0.114, green: 0.388, blue: 0.839, alpha: 1) // #1D63D6
    })
    /// Signal Ochre — working / edit / standby pulse.
    static let amber = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.945, green: 0.725, blue: 0.200, alpha: 1) // #F1B933
            : UIColor(red: 0.760, green: 0.510, blue: 0.000, alpha: 1) // #C28200
    })
    /// Phosphor Mint — online / SSH tunnel active / run / diff additions.
    static let green = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.240, green: 0.820, blue: 0.520, alpha: 1) // #3DD185
            : UIColor(red: 0.075, green: 0.580, blue: 0.330, alpha: 1) // #139454
    })
    /// Signal Red — connection error / destructive / diff deletions.
    static let red = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.960, green: 0.360, blue: 0.340, alpha: 1)
            : UIColor(red: 0.820, green: 0.170, blue: 0.160, alpha: 1)
    })

    // Subtle translucent semantic washes for compact chips & badges
    static let blueWash = blue.opacity(0.12)
    static let orangeWash = orange.opacity(0.12)
    static let greenWash = green.opacity(0.12)
    static let amberWash = amber.opacity(0.14)

    // MARK: - Geometry

    static let cornerPanel: CGFloat = 10
    static let cornerKeycap: CGFloat = 6

    // MARK: - Typography

    static func silkscreen(_ size: CGFloat = 10.5, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }

    static func mono(_ size: CGFloat = 12.5, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Unified Apple-fluid + Teenage Engineering tactile motion grammar.
/// Every state transition across Collie draws from these tokens so the entire app shares one
/// physical feel: crisp, interruptible, fast on frequent actions, and respectful of Reduce Motion.
enum TEMotion {
    /// Immediate tactile keycap/row press-down and release.
    static let press: Animation = .interactiveSpring(response: 0.18, dampingFraction: 0.86)
    /// Small local state swaps: icon morphs, chevron rotations, LED color/glow, send-button enable.
    static let micro: Animation = .spring(duration: 0.22, bounce: 0.0)
    /// Sliding hardware selector pills (`matchedGeometryEffect`: channel bar, READ/TERM, switches).
    static let switchPill: Animation = .spring(duration: 0.26, bounce: 0.06)
    /// Floating surfaces & drawers: menus, banners, toasts, slash tray, inline tools, address bar.
    static let surface: Animation = .spring(duration: 0.28, bounce: 0.0)
    /// Row expand/collapse, evaluated per display-link tick (same curve as `surface`).
    static let expansion = Spring(duration: 0.28, bounce: 0.0)
    /// Content crossfades & numeric counters: loading -> loaded, empty -> populated, counters.
    static let content: Animation = .easeOut(duration: 0.22)
    /// Continuous ambient pulse (breathing LED, skeleton shimmer — disabled under Reduce Motion).
    static let ambient: Animation = .easeInOut(duration: 1.05)

    /// Resolves an animation respecting `accessibilityReduceMotion` (gentle short cross-dissolve only).
    static func resolve(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.14) : animation
    }

    /// Resolves a transition respecting `accessibilityReduceMotion` (pure opacity when reduced).
    static func transition(_ motion: AnyTransition, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : motion
    }

    /// Executes an explicit state mutation with the unified motion curve & Reduce Motion support.
    @MainActor
    static func animate(_ animation: Animation, reduceMotion: Bool, _ body: () -> Void) {
        withAnimation(resolve(animation, reduceMotion: reduceMotion), body)
    }
}

enum TEHaptics {
    @MainActor
    static func click() {
        let gen = UIImpactFeedbackGenerator(style: .rigid)
        gen.impactOccurred(intensity: 0.7)
    }

    @MainActor
    static func soft() {
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.impactOccurred(intensity: 0.6)
    }
}

// MARK: - Reusable Industrial Primitives

struct TESilkscreenLabel: View {
    let text: String
    var color: Color = TE.inkSecondary

    var body: some View {
        Text(text.uppercased())
            .font(TE.silkscreen(10, weight: .semibold))
            .tracking(1.1)
            .foregroundStyle(color)
    }
}

struct TELEDDot: View {
    let color: Color
    var size: CGFloat = 7
    var glow: Bool = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .shadow(color: glow ? color.opacity(0.65) : .clear, radius: glow ? 4 : 0)
    }
}

struct TEHairline: View {
    var body: some View {
        Rectangle()
            .fill(TE.hairline)
            .frame(height: 0.75)
    }
}

struct TEKeycapButtonStyle: ButtonStyle {
    var accent: Bool = false
    var compact: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(TE.silkscreen(compact ? 10 : 11, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(accent ? Color.white : TE.ink)
            .padding(.horizontal, compact ? 10 : 13)
            .padding(.vertical, compact ? 6 : 8)
            .background(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .fill(accent ? TE.orange : TE.keycap)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap, style: .continuous)
                    .strokeBorder(accent ? Color.clear : TE.hairlineStrong, lineWidth: 0.75)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1.0)
            .opacity(configuration.isPressed ? 0.86 : 1.0)
            .animation(TEMotion.resolve(TEMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Crisp tactile press style for compact hardware icon keycaps, toolbar keys, and mono pills.
struct TETactileButtonStyle: ButtonStyle {
    var pressedScale: CGFloat = 0.93
    var pressedOpacity: Double = 0.82

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? pressedScale : 1.0)
            .opacity(configuration.isPressed ? pressedOpacity : 1.0)
            .animation(TEMotion.resolve(TEMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

/// Subtle Apple/TE highlight press style for full-width list rows, menu items, and tappable cards.
struct TERowButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 0
    var highlightOpacity: Double = 0.55

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(TE.well.opacity(configuration.isPressed ? highlightOpacity : 0))
                    .allowsHitTesting(false)
            )
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.992 : 1.0)
            .animation(TEMotion.resolve(TEMotion.press, reduceMotion: reduceMotion), value: configuration.isPressed)
    }
}

struct TEModuleCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .background(
                RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                    .fill(TE.panel)
            )
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                    .strokeBorder(TE.hairline, lineWidth: 0.75)
            )
    }
}

/// Pure industrial top hardware bar that avoids iOS 26 circular Liquid Glass toolbar truncation.
/// When `isLoading` is true, renders a subtle TE step-sequencer LED sweep along its bottom edge.
struct TETopBar<Leading: View, Center: View, Trailing: View>: View {
    let isLoading: Bool
    let isSheet: Bool
    let showBottomDivider: Bool
    let leading: Leading
    let center: Center
    let trailing: Trailing

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        isLoading: Bool = false,
        isSheet: Bool = false,
        showBottomDivider: Bool = true,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder center: () -> Center = { EmptyView() },
        @ViewBuilder trailing: () -> Trailing = { EmptyView() }
    ) {
        self.isLoading = isLoading
        self.isSheet = isSheet
        self.showBottomDivider = showBottomDivider
        self.leading = leading()
        self.center = center()
        self.trailing = trailing()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                HStack(spacing: 8) {
                    leading
                    Spacer(minLength: 8)
                    trailing
                }
                center
            }
            .padding(.horizontal, 16)
            .padding(.top, isSheet ? 22 : 8)
            .padding(.bottom, isSheet ? 12 : (showBottomDivider ? 10 : 6))
            .background(TE.chassis)

            if showBottomDivider {
                ZStack(alignment: .bottomLeading) {
                    TEHairline()
                    if isLoading {
                        TESequencerBar(color: TE.orange)
                            .transition(.opacity)
                    }
                }
                .frame(height: 2, alignment: .bottom)
                .animation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion), value: isLoading)
            }
        }
    }
}

/// Smoothly breathing hardware LED for live working / connecting / transmitting states.
struct TEBreathingLED: View {
    let color: Color
    var size: CGFloat = 6
    var active: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        let animatePulse = active && !reduceMotion
        Circle()
            .fill(color)
            .frame(width: size, height: size)
            .scaleEffect(animatePulse ? (pulse ? 1.18 : 0.92) : 1.0)
            .opacity(animatePulse ? (pulse ? 1.0 : 0.48) : 1.0)
            .shadow(
                color: active ? color.opacity(animatePulse ? (pulse ? 0.72 : 0.22) : 0.55) : .clear,
                radius: active ? (animatePulse ? (pulse ? 4.5 : 1.5) : 3.5) : 0
            )
            .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: color)
            .onAppear {
                updatePulse(isActive: active)
            }
            .onChange(of: active) { _, nowActive in
                updatePulse(isActive: nowActive)
            }
            .onChange(of: reduceMotion) { _, _ in
                updatePulse(isActive: active)
            }
    }

    private func updatePulse(isActive: Bool) {
        if isActive && !reduceMotion {
            pulse = false
            withAnimation(TEMotion.ambient.repeatForever(autoreverses: true)) {
                pulse = true
            }
        } else {
            withAnimation(TEMotion.resolve(TEMotion.content, reduceMotion: reduceMotion)) {
                pulse = false
            }
        }
    }
}

/// Thin Teenage Engineering step-sequencer sweep bar used during active network I/O.
struct TESequencerBar: View {
    var color: Color = TE.orange

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Rectangle()
                    .fill(color.opacity(0.6))
                    .frame(height: 2)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { timeline in
                    let t = timeline.date.timeIntervalSinceReferenceDate
                    let raw = (t * 0.42).truncatingRemainder(dividingBy: 1.0)
                    // Calm, unhurried glide rather than an anxious rapid scanner.
                    let phase = 0.5 - 0.5 * cos(raw * .pi)
                    GeometryReader { geo in
                        let barWidth = max(64, geo.size.width * 0.28)
                        let travel = geo.size.width + barWidth
                        let x = phase * travel - barWidth
                        Rectangle()
                            .fill(
                                LinearGradient(
                                    colors: [color.opacity(0.0), color.opacity(0.55), color.opacity(0.55), color.opacity(0.0)],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: barWidth, height: 1.5)
                            .offset(x: x)
                    }
                }
            }
        }
        .frame(height: 2)
        .clipped()
    }
}

/// 8-step hardware LED chaser for tunnel setup, SFTP downloads, and remote RPC wait states.
struct TELoaderModule: View {
    let code: String
    let title: String
    var detail: String? = nil
    var accent: Color = TE.orange

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TEModuleCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    TESilkscreenLabel(text: code, color: accent)
                    Spacer()
                    if reduceMotion {
                        HStack(spacing: 4) {
                            ForEach(0..<8, id: \.self) { idx in
                                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                    .fill(idx < 4 ? accent : TE.inkMuted)
                                    .opacity(idx < 4 ? 0.72 : 0.20)
                                    .frame(width: 6, height: 6)
                            }
                        }
                    } else {
                        TimelineView(.animation(minimumInterval: 0.1)) { timeline in
                            let step = Int(timeline.date.timeIntervalSinceReferenceDate * 8) % 8
                            HStack(spacing: 4) {
                                ForEach(0..<8, id: \.self) { idx in
                                    let dist = (step - idx + 8) % 8
                                    let opacity: Double = dist == 0 ? 1.0 : (dist == 1 ? 0.55 : (dist == 2 ? 0.25 : 0.12))
                                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                                        .fill(dist <= 2 ? accent : TE.inkMuted)
                                        .opacity(opacity)
                                        .frame(width: 6, height: 6)
                                }
                            }
                            .animation(.easeOut(duration: 0.11), value: step)
                        }
                    }
                }

                Text(title)
                    .font(TE.mono(14, weight: .semibold))
                    .foregroundStyle(TE.ink)

                if let detail, !detail.isEmpty {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(TE.inkSecondary)
                        .lineSpacing(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
    }
}

/// Calm industrial pulsing skeleton shown while initial Reader pane output is in flight over SSH.
struct TEReaderSkeletonView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shimmer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                TEBreathingLED(color: TE.orange, size: 6)
                TESilkscreenLabel(text: "RX // SYNCING PANE BUFFER…", color: TE.inkSecondary)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: TE.cornerKeycap + 2, style: .continuous)
                    .strokeBorder(TE.hairline, lineWidth: 0.75)
            )

            // Simulated user prompt block
            HStack {
                Spacer(minLength: 70)
                RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                    .fill(TE.well)
                    .frame(height: 52)
            }

            // Simulated prose lines
            VStack(alignment: .leading, spacing: 10) {
                skeletonBar(widthRatio: 0.42, height: 14)
                skeletonBar(widthRatio: 0.96, height: 11)
                skeletonBar(widthRatio: 0.88, height: 11)
                skeletonBar(widthRatio: 0.72, height: 11)
            }

            // Simulated OLED code module
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .fill(TE.well.opacity(0.85))
                .frame(height: 110)

            VStack(alignment: .leading, spacing: 10) {
                skeletonBar(widthRatio: 0.92, height: 11)
                skeletonBar(widthRatio: 0.64, height: 11)
            }

            Spacer()
        }
        .opacity(reduceMotion ? 0.78 : (shimmer ? 0.56 : 0.95))
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(TEMotion.ambient.repeatForever(autoreverses: true)) {
                shimmer = true
            }
        }
    }

    private func skeletonBar(widthRatio: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(TE.well)
                .frame(width: geo.size.width * widthRatio, height: height)
        }
        .frame(height: height)
    }
}

/// Reusable TE industrial port-forwarding sheet replacing native iOS UIAlertController prompts.
struct TEPortForwardSheet: View {
    let machineName: String
    let onOpenPort: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var portText = ""
    @FocusState private var focused: Bool

    private let presets = [3000, 5173, 8000, 8080, 8188]

    private var parsedPort: Int? {
        guard let p = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              p > 0, p <= 65535 else { return nil }
        return p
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
                TESilkscreenLabel(text: "SSH // PORT TUNNEL", color: TE.ink)
            } trailing: {
                Button("OPEN") {
                    guard let port = parsedPort else { return }
                    TEHaptics.click()
                    dismiss()
                    onOpenPort(port)
                }
                .buttonStyle(TEKeycapButtonStyle(accent: true, compact: true))
                .disabled(parsedPort == nil)
                .opacity(parsedPort == nil ? 0.45 : 1)
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: parsedPort != nil)
            }

            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 6) {
                    TELEDDot(color: TE.green, size: 6, glow: true)
                    Text("TARGET // \(machineName.uppercased()) 127.0.0.1")
                        .font(TE.silkscreen(9.5, weight: .bold))
                        .foregroundStyle(TE.inkSecondary)
                }

                HStack(spacing: 10) {
                    Text("PORT")
                        .font(TE.silkscreen(10, weight: .bold))
                        .foregroundStyle(TE.inkMuted)
                    TextField("5173", text: $portText)
                        .font(TE.mono(20, weight: .semibold))
                        .keyboardType(.numberPad)
                        .foregroundStyle(TE.ink)
                        .focused($focused)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(TE.panel, in: RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                        .strokeBorder(focused ? TE.orange.opacity(0.7) : TE.hairlineStrong, lineWidth: 0.75)
                )
                .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: focused)

                VStack(alignment: .leading, spacing: 6) {
                    TESilkscreenLabel(text: "PRESETS")
                    HStack(spacing: 6) {
                        ForEach(presets, id: \.self) { port in
                            Button("\(port)") {
                                TEHaptics.soft()
                                TEMotion.animate(TEMotion.micro, reduceMotion: reduceMotion) {
                                    portText = "\(port)"
                                }
                            }
                            .buttonStyle(TEKeycapButtonStyle(accent: parsedPort == port, compact: true))
                        }
                    }
                    .animation(TEMotion.resolve(TEMotion.micro, reduceMotion: reduceMotion), value: parsedPort)
                }
            }
            .padding(16)

            Spacer(minLength: 0)
        }
        .background(TE.chassis.ignoresSafeArea())
        .onAppear {
            focused = true
        }
    }
}

/// Reusable TE industrial action drawer replacing native iOS translucent `Menu` popovers.
struct TEActionItem: Identifiable {
    let title: String
    var subtitle: String? = nil
    let systemImage: String
    var badge: String? = nil
    var tint: Color = TE.ink
    var isDestructive: Bool = false
    let action: () -> Void

    var id: String { title }
}

struct TEQuickKeyItem: Identifiable {
    let label: String
    let action: () -> Void

    var id: String { label }
}

struct TEActionDrawerSheet: View {
    let code: String
    let title: String
    let actions: [TEActionItem]
    var quickKeys: [TEQuickKeyItem] = []

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            TETopBar(isSheet: true) {
                Button("CLOSE") {
                    TEHaptics.soft()
                    dismiss()
                }
                .buttonStyle(TEKeycapButtonStyle(compact: true))
            } center: {
                TESilkscreenLabel(text: title, color: TE.ink)
            } trailing: {
                TESilkscreenLabel(text: code)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    TEModuleCard {
                        VStack(spacing: 0) {
                            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, item in
                                Button {
                                    TEHaptics.click()
                                    dismiss()
                                    item.action()
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(String(format: "%02d", idx + 1))
                                            .font(TE.silkscreen(9.5, weight: .bold))
                                            .foregroundStyle(TE.inkMuted)
                                            .frame(width: 18, alignment: .leading)

                                        Image(systemName: item.systemImage)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(item.isDestructive ? TE.red : (item.tint == TE.ink ? TE.orange : item.tint))
                                            .frame(width: 20, alignment: .center)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.system(size: 15, weight: .medium))
                                                .foregroundStyle(item.isDestructive ? TE.red : TE.ink)
                                            if let sub = item.subtitle, !sub.isEmpty {
                                                Text(sub)
                                                    .font(TE.mono(11))
                                                    .foregroundStyle(TE.inkSecondary)
                                                    .lineLimit(1)
                                            }
                                        }

                                        Spacer(minLength: 8)

                                        if let badge = item.badge {
                                            Text(badge)
                                                .font(TE.silkscreen(9.5, weight: .bold))
                                                .foregroundStyle(TE.orange)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(TE.orangeWash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        } else {
                                            Image(systemName: "chevron.right")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(TE.inkMuted)
                                        }
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 13)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(TERowButtonStyle())

                                if idx < actions.count - 1 {
                                    TEHairline().padding(.leading, 44)
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
                    }

                    if !quickKeys.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            TESilkscreenLabel(text: "QUICK KEYS // SEND")
                                .padding(.horizontal, 2)
                            HStack(spacing: 8) {
                                ForEach(quickKeys) { key in
                                    Button(key.label) {
                                        TEHaptics.click()
                                        dismiss()
                                        key.action()
                                    }
                                    .frame(maxWidth: .infinity)
                                    .buttonStyle(TEKeycapButtonStyle(compact: true))
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
            }
        }
        .background(TE.chassis.ignoresSafeArea())
    }
}

/// Crisp top-right anchored TE dropdown menu so top-bar `···` actions open directly from where the user tapped.
struct TEFloatingMenuCard: View {
    let header: String
    let actions: [TEActionItem]
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TELEDDot(color: TE.orange, size: 5)
                TESilkscreenLabel(text: header)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(TE.well.opacity(0.7))

            TEHairline()

            ForEach(Array(actions.enumerated()), id: \.element.id) { idx, item in
                Button {
                    TEHaptics.click()
                    onDismiss()
                    item.action()
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.systemImage)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(item.isDestructive ? TE.red : (item.tint == TE.ink ? TE.orange : item.tint))
                            .frame(width: 18, alignment: .center)

                        Text(item.title)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(item.isDestructive ? TE.red : TE.ink)
                            .lineLimit(1)

                        Spacer(minLength: 8)

                        if let badge = item.badge {
                            Text(badge)
                                .font(TE.silkscreen(9, weight: .bold))
                                .foregroundStyle(TE.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(TE.orangeWash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .contentShape(Rectangle())
                }
                .buttonStyle(TERowButtonStyle())

                if idx < actions.count - 1 {
                    TEHairline().padding(.leading, 40)
                }
            }
        }
        .frame(width: 244)
        .background(TE.panel)
        .clipShape(RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TE.cornerPanel, style: .continuous)
                .strokeBorder(TE.hairlineStrong, lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.28), radius: 18, y: 8)
    }
}

/// Re-enables native interactive edge-swipe-back inside `NavigationStack` when the system nav bar is hidden,
/// using a proper `UIGestureRecognizerDelegate` so root-level swipes and fullscreen overlays never freeze the stack.
struct TEInteractivePopEnabler: UIViewControllerRepresentable {
    var isEnabled: Bool = true

    func makeUIViewController(context: Context) -> PopEnablerController {
        let controller = PopEnablerController()
        controller.popEnabled = isEnabled
        return controller
    }

    func updateUIViewController(_ uiViewController: PopEnablerController, context: Context) {
        uiViewController.popEnabled = isEnabled
        uiViewController.syncPopGesture()
    }

    final class PopEnablerController: UIViewController, UIGestureRecognizerDelegate {
        var popEnabled: Bool = true

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            syncPopGesture()
        }

        func syncPopGesture() {
            guard let nav = navigationController,
                  let pop = nav.interactivePopGestureRecognizer else { return }
            pop.isEnabled = popEnabled && nav.viewControllers.count > 1
            pop.delegate = self
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard popEnabled, let nav = navigationController else { return false }
            return nav.viewControllers.count > 1
        }
    }
}
