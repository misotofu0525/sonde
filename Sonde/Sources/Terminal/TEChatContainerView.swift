import QuartzCore
import SwiftUI
import UIKit

/// Production UIKit chat container implementing the Telegram / WhatsApp architecture:
/// - The composer dock (`dockContainerView`) is a real subview of `TEChatContainerViewController.view`,
///   so it renders on Frame 0 during navigation push and slides away 1:1 with the page on pop / edge-swipe-back
///   with zero delay and zero `UITextEffectsWindow` ghosting.
/// - Full-screen `UITableView` (never shrinks its frame) with `UIHostingConfiguration` cells,
///   `UITableViewDiffableDataSource`, `.reconfigureItems` (preserving `@State` inside streaming
///   views), per-kind reuse identifiers, exact row-height caching (zero upward-scroll jump), and
///   native `.interactive` finger-tracking keyboard dismissal. Uses `UITableView` instead of
///   `UICollectionViewCompositionalLayout` to eliminate UIKit's `_didPerformUpdateVisibleCellsPassWithLayoutOffset:`
///   100-depth recursion crash on iOS 26/27.
/// - Stateless keyboard synchronization: `keyboardWillChangeFrameNotification` animates `dockBottomConstraint`,
///   `dockInnerBottomConstraint`, and `tableView.contentInset.bottom` + `contentOffset` in the same
///   UIKit animation block (exact keyboard curve & duration), while a 1pt non-interactive `inputAccessoryView`
///   tracker drives 120Hz KVO tracking during active interactive scroll drags. Never uses `UIKeyboardLayoutGuide`,
///   eliminating permanent rotation drift and background-resume gaps with third-party keyboards (e.g. WeChat Keyboard).
/// Describes which regions of the SwiftUI overlay are currently interactive so hit-testing is O(1)
/// with zero CPU `CALayer.render(in:)` bitmap probes on touch-down.
struct TEOverlayHitState: Equatable, Sendable {
    var hasFullScreenMenu = false
    var hasTopBanner = false
    var hasBottomSlashTray = false
    var slashTrayHeight: CGFloat = 240
    var hasBottomTrailingJumpButton = false

    var isAnyActive: Bool {
        hasFullScreenMenu || hasTopBanner || hasBottomSlashTray || hasBottomTrailingJumpButton
    }
}

/// Pure gesture geometry & arbitration rules for in-page horizontal channel swiping,
/// keeping iOS left-edge interactive pop, vertical list scroll, and nested horizontal tables/code blocks conflict-free.
enum TEChannelSwipeMath {
    /// Width of the left screen edge reserved exclusively for iOS interactive back-pop when swiping right.
    static let leftEdgeBackExclusionWidth: CGFloat = 44
    static let commitDistanceThreshold: CGFloat = 62
    static let commitVelocityThreshold: CGFloat = 460

    static func shouldBegin(
        startX: CGFloat,
        translation: CGPoint,
        velocity: CGPoint,
        canScrollHorizontalRight: Bool,
        canScrollHorizontalLeft: Bool
    ) -> Bool {
        // 1. Always yield right-swipes starting from the left edge to iOS native interactive back-pop.
        if startX < leftEdgeBackExclusionWidth && (velocity.x > 0 || translation.x > 0) {
            return false
        }
        // 2. Require clear horizontal intent so vertical scrolling is never hijacked.
        let absVX = abs(velocity.x)
        let absVY = abs(velocity.y)
        let absTX = abs(translation.x)
        let absTY = abs(translation.y)
        guard absVX > 40 || absTX > 8 else { return false }
        if absVY > 10 {
            guard absVX > absVY * 1.6 else { return false }
        }
        if absTY > 6 {
            guard absTX > absTY * 1.4 else { return false }
        }
        // 3. Yield to nested horizontal scroll views (wide tables, non-wrapped code blocks) until they hit their edge.
        let isSwipingLeft = (velocity.x < 0) || (velocity.x == 0 && translation.x < 0)
        if isSwipingLeft && canScrollHorizontalRight {
            return false
        }
        if !isSwipingLeft && canScrollHorizontalLeft {
            return false
        }
        return true
    }

    /// Left swipe (dx < 0) moves to next channel (+1); right swipe (dx > 0) moves to previous channel (-1).
    static func committedDelta(translationX: CGFloat, velocityX: CGFloat) -> Int? {
        if translationX <= -commitDistanceThreshold || (velocityX <= -commitVelocityThreshold && translationX < -18) {
            return 1
        }
        if translationX >= commitDistanceThreshold || (velocityX >= commitVelocityThreshold && translationX > 18) {
            return -1
        }
        return nil
    }

    static func rubberBandOffset(for translationX: CGFloat, maxOffset: CGFloat = 42) -> CGFloat {
        let sign: CGFloat = translationX < 0 ? -1 : 1
        return sign * maxOffset * (1 - exp(-abs(translationX) / 110))
    }
}

struct TEChatSessionContainer<
    Header: View,
    EmptyState: View,
    BlockCell: View,
    PendingBubble: View,
    TerminalContent: View,
    Overlay: View,
    Dock: View
>: UIViewControllerRepresentable {
    let sessionSwitchKey: String
    let isReaderMode: Bool
    let isLoadingEmpty: Bool
    let blocks: [ReaderBlock]
    let insertedBlockIDs: Set<Int>
    let liveRevealBlockIDs: Set<Int>
    let liveRevealDeadline: CFTimeInterval
    let pendingOutgoingText: String?
    let streamRevision: Int
    let historyRevision: Int
    let scrollToBottomToken: Int
    let isModalPresented: Bool
    let canSwipeChannels: Bool
    let overlayHitState: TEOverlayHitState
    let viewState: ReaderViewState
    let onNearBottomChanged: @MainActor (Bool) -> Void
    let onKeyboardVisibilityChanged: @MainActor (Bool) -> Void
    let onBindDismissKeyboard: @MainActor (@escaping @MainActor () -> Bool) -> Void
    let onBindSyncComposerText: @MainActor (@escaping @MainActor (String) -> Void) -> Void
    let onRefresh: @MainActor () async -> Void
    let onTapReaderBackground: @MainActor () -> Void
    let onCopyBlockText: @MainActor (String, String) -> Void
    let onSelectBlockText: @MainActor (String, String) -> Void
    let onChannelSwipeChanged: (@MainActor (Int, CGFloat, Bool) -> Void)?
    let onChannelSwipeEnded: (@MainActor (Int?) -> Void)?
    let readerHeader: Header
    let emptyState: EmptyState
    let blockRow: (ReaderBlock, Bool, Bool) -> BlockCell
    let pendingBubble: (String) -> PendingBubble
    let terminalContent: TerminalContent
    let overlay: Overlay
    let dock: Dock

    init(
        sessionSwitchKey: String = "",
        isReaderMode: Bool,
        isLoadingEmpty: Bool,
        blocks: [ReaderBlock],
        insertedBlockIDs: Set<Int>,
        liveRevealBlockIDs: Set<Int>,
        liveRevealDeadline: CFTimeInterval,
        pendingOutgoingText: String?,
        streamRevision: Int,
        historyRevision: Int = 0,
        scrollToBottomToken: Int,
        isModalPresented: Bool,
        canSwipeChannels: Bool = false,
        overlayHitState: TEOverlayHitState = TEOverlayHitState(),
        viewState: ReaderViewState,
        onNearBottomChanged: @escaping @MainActor (Bool) -> Void,
        onKeyboardVisibilityChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        onBindDismissKeyboard: @escaping @MainActor (@escaping @MainActor () -> Bool) -> Void = { _ in },
        onBindSyncComposerText: @escaping @MainActor (@escaping @MainActor (String) -> Void) -> Void = { _ in },
        onRefresh: @escaping @MainActor () async -> Void,
        onTapReaderBackground: @escaping @MainActor () -> Void = {},
        onCopyBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onSelectBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onChannelSwipeChanged: (@MainActor (Int, CGFloat, Bool) -> Void)? = nil,
        onChannelSwipeEnded: (@MainActor (Int?) -> Void)? = nil,
        @ViewBuilder readerHeader: () -> Header,
        @ViewBuilder emptyState: () -> EmptyState,
        @ViewBuilder blockRow: @escaping (ReaderBlock, Bool, Bool) -> BlockCell,
        @ViewBuilder pendingBubble: @escaping (String) -> PendingBubble,
        @ViewBuilder terminalContent: () -> TerminalContent,
        @ViewBuilder overlay: () -> Overlay,
        @ViewBuilder dock: () -> Dock
    ) {
        self.sessionSwitchKey = sessionSwitchKey
        self.isReaderMode = isReaderMode
        self.isLoadingEmpty = isLoadingEmpty
        self.blocks = blocks
        self.insertedBlockIDs = insertedBlockIDs
        self.liveRevealBlockIDs = liveRevealBlockIDs
        self.liveRevealDeadline = liveRevealDeadline
        self.pendingOutgoingText = pendingOutgoingText
        self.streamRevision = streamRevision
        self.historyRevision = historyRevision
        self.scrollToBottomToken = scrollToBottomToken
        self.isModalPresented = isModalPresented
        self.canSwipeChannels = canSwipeChannels
        self.overlayHitState = overlayHitState
        self.viewState = viewState
        self.onNearBottomChanged = onNearBottomChanged
        self.onKeyboardVisibilityChanged = onKeyboardVisibilityChanged
        self.onBindDismissKeyboard = onBindDismissKeyboard
        self.onBindSyncComposerText = onBindSyncComposerText
        self.onRefresh = onRefresh
        self.onTapReaderBackground = onTapReaderBackground
        self.onCopyBlockText = onCopyBlockText
        self.onSelectBlockText = onSelectBlockText
        self.onChannelSwipeChanged = onChannelSwipeChanged
        self.onChannelSwipeEnded = onChannelSwipeEnded
        self.readerHeader = readerHeader()
        self.emptyState = emptyState()
        self.blockRow = blockRow
        self.pendingBubble = pendingBubble
        self.terminalContent = terminalContent()
        self.overlay = overlay()
        self.dock = dock()
    }

    func makeUIViewController(context: Context) -> TEChatContainerViewController<
        Header,
        EmptyState,
        BlockCell,
        PendingBubble,
        TerminalContent,
        Overlay,
        Dock
    > {
        TEChatContainerViewController(
            sessionSwitchKey: sessionSwitchKey,
            isReaderMode: isReaderMode,
            isLoadingEmpty: isLoadingEmpty,
            blocks: blocks,
            insertedBlockIDs: insertedBlockIDs,
            liveRevealBlockIDs: liveRevealBlockIDs,
            liveRevealDeadline: liveRevealDeadline,
            pendingOutgoingText: pendingOutgoingText,
            streamRevision: streamRevision,
            historyRevision: historyRevision,
            scrollToBottomToken: scrollToBottomToken,
            isModalPresented: isModalPresented,
            canSwipeChannels: canSwipeChannels,
            overlayHitState: overlayHitState,
            viewState: viewState,
            onNearBottomChanged: onNearBottomChanged,
            onKeyboardVisibilityChanged: onKeyboardVisibilityChanged,
            onBindDismissKeyboard: onBindDismissKeyboard,
            onBindSyncComposerText: onBindSyncComposerText,
            onRefresh: onRefresh,
            onTapReaderBackground: onTapReaderBackground,
            onCopyBlockText: onCopyBlockText,
            onSelectBlockText: onSelectBlockText,
            onChannelSwipeChanged: onChannelSwipeChanged,
            onChannelSwipeEnded: onChannelSwipeEnded,
            readerHeader: readerHeader,
            emptyState: emptyState,
            blockRow: blockRow,
            pendingBubble: pendingBubble,
            terminalContent: terminalContent,
            overlay: overlay,
            dock: dock
        )
    }

    func updateUIViewController(
        _ uiViewController: TEChatContainerViewController<
            Header,
            EmptyState,
            BlockCell,
            PendingBubble,
            TerminalContent,
            Overlay,
            Dock
        >,
        context: Context
    ) {
        uiViewController.applyUpdate(
            sessionSwitchKey: sessionSwitchKey,
            isReaderMode: isReaderMode,
            isLoadingEmpty: isLoadingEmpty,
            blocks: blocks,
            insertedBlockIDs: insertedBlockIDs,
            liveRevealBlockIDs: liveRevealBlockIDs,
            liveRevealDeadline: liveRevealDeadline,
            pendingOutgoingText: pendingOutgoingText,
            streamRevision: streamRevision,
            historyRevision: historyRevision,
            scrollToBottomToken: scrollToBottomToken,
            isModalPresented: isModalPresented,
            canSwipeChannels: canSwipeChannels,
            overlayHitState: overlayHitState,
            viewState: viewState,
            onNearBottomChanged: onNearBottomChanged,
            onKeyboardVisibilityChanged: onKeyboardVisibilityChanged,
            onBindDismissKeyboard: onBindDismissKeyboard,
            onBindSyncComposerText: onBindSyncComposerText,
            onRefresh: onRefresh,
            onTapReaderBackground: onTapReaderBackground,
            onCopyBlockText: onCopyBlockText,
            onSelectBlockText: onSelectBlockText,
            onChannelSwipeChanged: onChannelSwipeChanged,
            onChannelSwipeEnded: onChannelSwipeEnded,
            readerHeader: readerHeader,
            emptyState: emptyState,
            blockRow: blockRow,
            pendingBubble: pendingBubble,
            terminalContent: terminalContent,
            overlay: overlay,
            dock: dock
        )
    }
}

// MARK: - Invisible Interactive Keyboard Tracker

/// 1pt non-interactive view attached to the composer `UITextView.inputAccessoryView` solely so we can
/// observe `superview.center` / `bounds` during active `.interactive` scroll-to-dismiss drags at 120Hz.
/// The visible composer dock lives inside `TEChatContainerViewController.view` and never enters
/// `UITextEffectsWindow`, so navigation push/pop and keyboard dismissal have zero delay or disappearance.
@MainActor
private final class TEKeyboardTrackerView: UIView {
    static let trackerHeight: CGFloat = 1
    var onSuperviewChanged: ((UIView?) -> Void)?

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: Self.trackerHeight))
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: UIView.noIntrinsicMetric, height: Self.trackerHeight)
    }

    override func willMove(toSuperview newSuperview: UIView?) {
        super.willMove(toSuperview: newSuperview)
        if newSuperview == nil {
            onSuperviewChanged?(nil)
        }
    }

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        onSuperviewChanged?(superview)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onSuperviewChanged?(superview)
    }
}

// MARK: - Passthrough Overlay Host Wrapper

/// Wraps the SwiftUI overlay `UIHostingController.view` so empty transparent areas pass touches
/// directly through to the `UICollectionView` or `SwiftTerm` underneath in O(1) time with zero
/// CPU `CALayer.render(in:)` bitmap probes.
@MainActor
private final class TEOverlayPassthroughView: UIView {
    private weak var hostedView: UIView?
    var hitState = TEOverlayHitState()

    init(hostedView: UIView) {
        self.hostedView = hostedView
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        hostedView.backgroundColor = .clear
        hostedView.isOpaque = false
        hostedView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostedView)
        NSLayoutConstraint.activate([
            hostedView.topAnchor.constraint(equalTo: topAnchor),
            hostedView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostedView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostedView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, alpha > 0.01, isUserInteractionEnabled, bounds.contains(point),
              hitState.isAnyActive,
              let hostedView else {
            return nil
        }

        let converted = convert(point, to: hostedView)
        guard hostedView.bounds.contains(converted) else { return nil }

        // Full-screen dimmed menu backdrop absorbs all touches.
        if hitState.hasFullScreenMenu {
            return hostedView.hitTest(converted, with: event)
        }

        // Strict O(1) geometric hit zones ONLY — never delegate arbitrary screen points to
        // `hostedView.hitTest`, because SwiftUI's `_UIHostingView` wraps `.overlay(...)` in
        // full-screen internal container views that would swallow touches meant for `tableView`
        // as soon as any compact overlay (like the jump-to-bottom button) appears mid-scroll.
        if hitState.hasTopBanner && converted.y <= 88 {
            return hostedView.hitTest(converted, with: event)
        }
        if hitState.hasBottomSlashTray {
            let trayZone = max(72, min(320, hitState.slashTrayHeight))
            if converted.y >= hostedView.bounds.height - trayZone {
                return hostedView.hitTest(converted, with: event)
            }
        }
        if hitState.hasBottomTrailingJumpButton
            && converted.x >= hostedView.bounds.width - 136
            && converted.y >= hostedView.bounds.height - 62 {
            return hostedView.hitTest(converted, with: event)
        }

        return nil
    }
}

// MARK: - Chat Collection Identifiers

/// `UITableView` subclass configured for instant chat scrolling even when a swipe starts on top of
/// interactive SwiftUI controls (collapsible status cards, subagent rows, telemetry strip).
@MainActor
private final class TEChatTableView: UITableView {
    // Table cells sit behind a pinned dock + top bar; `contentInset.bottom` handles all bottom clearance.
    // Returning `.zero` prevents UIHostingConfiguration cells from picking up transient 34pt Home-bar
    // safe-area padding while scrolling through the bottom edge (which caused 33-34pt height deltas
    // and micro reverse-jitter on every newly entering row).
    override var safeAreaInsets: UIEdgeInsets { .zero }

    override func touchesShouldCancel(in view: UIView) -> Bool {
        true
    }
}

private enum ChatCellID: Hashable, Sendable {
    case header
    case empty
    case block(Int)
    case pending
}

private enum ChatRowReuseID {
    static let header = "sonde.chat.header"
    static let empty = "sonde.chat.empty"
    static let pending = "sonde.chat.pending"
    static let textBlock = "sonde.chat.block.text"
    static let statusBlock = "sonde.chat.block.status"
    static let codeBlock = "sonde.chat.block.code"
    static let tableBlock = "sonde.chat.block.table"
    static let subagentBlock = "sonde.chat.block.subagent"
    static let bannerBlock = "sonde.chat.block.banner"
    static let eventBlock = "sonde.chat.block.event"
    static let metricBlock = "sonde.chat.block.metric"
    static let interactiveBlock = "sonde.chat.block.interactive"
    static let changeBlock = "sonde.chat.block.change"
    static let all = [
        header, empty, pending,
        textBlock, statusBlock, codeBlock, tableBlock, subagentBlock,
        bannerBlock, eventBlock, metricBlock, interactiveBlock, changeBlock,
    ]
}

private struct ExpansionKey: Hashable {
    let cellID: ChatCellID
    let section: String
}

private struct ActiveExpansion {
    let from: Double
    let to: Double
    /// Nil until the freshly mounted content has reported its natural height.
    var startTime: CFTimeInterval?
    var waitedTicks = 0
}

/// `CADisplayLink` retains its target; this keeps the generic view controller out of that cycle.
@MainActor
private final class DisplayLinkProxy: NSObject {
    let onTick: (CADisplayLink) -> Void
    init(onTick: @escaping (CADisplayLink) -> Void) { self.onTick = onTick }
    @objc func tick(_ link: CADisplayLink) { onTick(link) }
}

private struct BlockRevealFlags: Equatable {
    let isFreshInsert: Bool
    let isLiveReveal: Bool
}

// MARK: - Core UIKit ViewController

@MainActor
final class TEChatContainerViewController<
    Header: View,
    EmptyState: View,
    BlockCell: View,
    PendingBubble: View,
    TerminalContent: View,
    Overlay: View,
    Dock: View
>: UIViewController, UITableViewDelegate, UIGestureRecognizerDelegate {
    private static var nearBottomThreshold: CGFloat { 72 }

    // Hosted SwiftUI controllers
    private let emptyStateHost: UIHostingController<EmptyState>
    private let terminalHost: UIHostingController<TerminalContent>
    private let overlayHost: UIHostingController<Overlay>
    private let dockHost: UIHostingController<Dock>
    private lazy var overlayPassthroughView = TEOverlayPassthroughView(hostedView: overlayHost.view)

    private final class TEObservableDockContainerView: UIView {
        var onHeightChanged: (() -> Void)?
        private var lastReportedHeight: CGFloat = 0

        override func layoutSubviews() {
            super.layoutSubviews()
            let h = bounds.height
            if h > 1, abs(h - lastReportedHeight) > 0.5 {
                lastReportedHeight = h
                onHeightChanged?()
            }
        }
    }

    // Pinned subview dock container — lives directly inside `self.view` for Frame-0 push/pop & zero disappear bugs.
    private let observableDockContainerView: TEObservableDockContainerView = {
        let v = TEObservableDockContainerView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.backgroundColor = TE.chassisUIColor
        return v
    }()

    var dockContainerView: UIView { observableDockContainerView }

    // 1pt invisible tracker attached to composer UITextView.inputAccessoryView for 120Hz interactive drags.
    private let keyboardTrackerView = TEKeyboardTrackerView()
    private weak var trackedComposerTextView: UITextView?
    private var trackerSuperviewObservations: [NSKeyValueObservation] = []

    // Dynamic dock constraints
    private var dockBottomConstraint: NSLayoutConstraint!
    private var dockInnerBottomConstraint: NSLayoutConstraint!

    // Reader UITableView (1D vertical list — immune to UICollectionViewCompositionalLayout recursion crashes)
    private lazy var tableView: TEChatTableView = {
        let tv = TEChatTableView(frame: .zero, style: .plain)
        tv.translatesAutoresizingMaskIntoConstraints = false
        tv.backgroundColor = TE.chassisUIColor
        tv.separatorStyle = .none
        tv.allowsSelection = false
        tv.alwaysBounceVertical = true
        tv.showsHorizontalScrollIndicator = false
        tv.delaysContentTouches = false
        tv.canCancelContentTouches = true
        tv.keyboardDismissMode = .interactive
        tv.contentInsetAdjustmentBehavior = .never
        tv.insetsContentViewsToSafeArea = false
        tv.insetsLayoutMarginsFromSafeArea = false
        tv.sectionHeaderTopPadding = 0
        tv.rowHeight = UITableView.automaticDimension
        tv.estimatedRowHeight = 96
        // Keep contentInset.top strictly 0 so UIRefreshControl never fights manual top insets.
        tv.contentInset = .zero
        // CRITICAL (iOS 26/27): keep selfSizingInvalidation disabled! Enabling automatic self-sizing
        // invalidation on UIHostingConfiguration cells triggers non-interactive invalidation passes
        // during scroll deceleration and after pull-to-refresh that make UIKit EventDispatch silently
        // drop touches (shouldSend: 0). Expand/collapse goes through `TERowExpansion` (explicit per-frame
        // row heights), and streaming updates use `reconfigureItems`.
        tv.selfSizingInvalidation = .disabled
        tv.delegate = self
        return tv
    }()

    private lazy var refreshControl: UIRefreshControl = {
        let rc = UIRefreshControl()
        rc.tintColor = UIColor(TE.orange)
        rc.addTarget(self, action: #selector(handlePullToRefresh), for: .valueChanged)
        return rc
    }()

    private var dataSource: UITableViewDiffableDataSource<Int, ChatCellID>!
    private var cachedRowHeights: [ChatCellID: CGFloat] = [:]
    private var measuredHeightByContentKey: [String: CGFloat] = [:]
    // Expand/collapse: one display link advances reveal progress and row heights together.
    private var rowExpansions: [ChatCellID: TERowExpansion] = [:]
    private var activeExpansions: [ExpansionKey: ActiveExpansion] = [:]
    private var liveRowHeights: [ChatCellID: CGFloat] = [:]
    nonisolated(unsafe) private var expansionLink: CADisplayLink?
    /// Reading position and expanded cards; outlives this controller.
    private var viewState: ReaderViewState
    private var sizingCellsByReuseID: [String: UITableViewCell] = [:]

    // Current SwiftUI state snapshot
    private var sessionSwitchKey: String
    private var isReaderMode: Bool
    private var isLoadingEmpty: Bool
    private var currentBlocks: [ReaderBlock]
    private var blocksByID: [Int: ReaderBlock] = [:]
    private var revealFlagsByID: [Int: BlockRevealFlags] = [:]
    private var currentInsertedBlockIDs: Set<Int>
    private var currentLiveRevealBlockIDs: Set<Int>
    private var currentLiveRevealDeadline: CFTimeInterval
    private var currentPendingOutgoingText: String?
    private var currentStreamRevision: Int
    private var currentHistoryRevision: Int
    private var currentScrollToBottomToken: Int
    private var isModalPresented: Bool
    private var canSwipeChannels: Bool

    private var onNearBottomChanged: @MainActor (Bool) -> Void
    private var onKeyboardVisibilityChanged: @MainActor (Bool) -> Void
    private var onRefresh: @MainActor () async -> Void
    private var onTapReaderBackground: @MainActor () -> Void
    private var onCopyBlockText: @MainActor (String, String) -> Void
    private var onSelectBlockText: @MainActor (String, String) -> Void
    private var onChannelSwipeChanged: (@MainActor (Int, CGFloat, Bool) -> Void)?
    private var onChannelSwipeEnded: (@MainActor (Int?) -> Void)?
    private var readerBackgroundTapRecognizer: UITapGestureRecognizer?
    private var channelSwipePanRecognizer: UIPanGestureRecognizer?
    private var channelSwipeStartPoint: CGPoint = .zero
    private weak var activeHorizontalScrollView: UIScrollView?
    private var channelSwipeThresholdHapticFired = false
    private var currentReaderHeader: Header
    private var currentEmptyState: EmptyState
    private var currentBlockRow: (ReaderBlock, Bool, Bool) -> BlockCell
    private var currentPendingBubble: (String) -> PendingBubble

    // Lifecycle & scroll synchronization state
    private var isDisappearing = false
    private var isNearBottom = true
    private var isSoftKeyboardVisible = false
    private var didInitialScrollToBottom = false
    private var pendingInitialScrollToBottom = false
    private var hasDeferredSnapshotUpdate = false
    private var deferredForceScrollToBottom = false
    private var deferredAnimatedScroll = false
    private var lastAppliedStreamRevision = -1
    private var lastAppliedHistoryRevision = -1
    private var lastAppliedPendingText: String?
    private var lastAppliedInsertedBlockIDs: Set<Int> = []
    private var lastAppliedLiveRevealBlockIDs: Set<Int> = []
    private var isAdjustingInsetsOrOffset = false
    private var isInLayoutSubviews = false
    private var pendingPostAnimationBottomSnap = false
    private(set) var currentKeyboardOverlap: CGFloat = 0
    private var currentTotalBottomInset: CGFloat = 0
    private var lastLaidOutWidth: CGFloat = 0
    nonisolated(unsafe) private var refreshTask: Task<Void, Never>?
    private var pendingEndRefreshing = false

    // MARK: - Init

    init(
        sessionSwitchKey: String = "",
        isReaderMode: Bool,
        isLoadingEmpty: Bool,
        blocks: [ReaderBlock],
        insertedBlockIDs: Set<Int>,
        liveRevealBlockIDs: Set<Int>,
        liveRevealDeadline: CFTimeInterval,
        pendingOutgoingText: String?,
        streamRevision: Int,
        historyRevision: Int = 0,
        scrollToBottomToken: Int,
        isModalPresented: Bool,
        canSwipeChannels: Bool = false,
        overlayHitState: TEOverlayHitState = TEOverlayHitState(),
        viewState: ReaderViewState = ReaderViewState(),
        onNearBottomChanged: @escaping @MainActor (Bool) -> Void,
        onKeyboardVisibilityChanged: @escaping @MainActor (Bool) -> Void,
        onBindDismissKeyboard: @escaping @MainActor (@escaping @MainActor () -> Bool) -> Void,
        onBindSyncComposerText: @escaping @MainActor (@escaping @MainActor (String) -> Void) -> Void = { _ in },
        onRefresh: @escaping @MainActor () async -> Void,
        onTapReaderBackground: @escaping @MainActor () -> Void,
        onCopyBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onSelectBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onChannelSwipeChanged: (@MainActor (Int, CGFloat, Bool) -> Void)? = nil,
        onChannelSwipeEnded: (@MainActor (Int?) -> Void)? = nil,
        readerHeader: Header,
        emptyState: EmptyState,
        blockRow: @escaping (ReaderBlock, Bool, Bool) -> BlockCell,
        pendingBubble: @escaping (String) -> PendingBubble,
        terminalContent: TerminalContent,
        overlay: Overlay,
        dock: Dock
    ) {
        self.sessionSwitchKey = sessionSwitchKey
        self.isReaderMode = isReaderMode
        self.isLoadingEmpty = isLoadingEmpty
        self.currentBlocks = blocks
        self.currentInsertedBlockIDs = insertedBlockIDs
        self.currentLiveRevealBlockIDs = liveRevealBlockIDs
        self.currentLiveRevealDeadline = liveRevealDeadline
        self.currentPendingOutgoingText = pendingOutgoingText
        self.currentStreamRevision = streamRevision
        self.currentHistoryRevision = historyRevision
        self.currentScrollToBottomToken = scrollToBottomToken
        self.isModalPresented = isModalPresented
        self.canSwipeChannels = canSwipeChannels
        self.viewState = viewState
        self.onNearBottomChanged = onNearBottomChanged
        self.onKeyboardVisibilityChanged = onKeyboardVisibilityChanged
        self.onRefresh = onRefresh
        self.onTapReaderBackground = onTapReaderBackground
        self.onCopyBlockText = onCopyBlockText
        self.onSelectBlockText = onSelectBlockText
        self.onChannelSwipeChanged = onChannelSwipeChanged
        self.onChannelSwipeEnded = onChannelSwipeEnded
        self.currentReaderHeader = readerHeader
        self.currentEmptyState = emptyState
        self.currentBlockRow = blockRow
        self.currentPendingBubble = pendingBubble

        self.emptyStateHost = UIHostingController(rootView: emptyState)
        self.terminalHost = UIHostingController(rootView: terminalContent)
        self.overlayHost = UIHostingController(rootView: overlay)
        self.dockHost = UIHostingController(rootView: dock)

        super.init(nibName: nil, bundle: nil)

        overlayPassthroughView.hitState = overlayHitState
        channelSwipePanRecognizer?.isEnabled = canSwipeChannels && !isModalPresented
        onBindDismissKeyboard { [weak self] in
            self?.dismissKeyboardKeepingDock() ?? false
        }
        onBindSyncComposerText { [weak self] newText in
            self?.syncComposerTextView(newText)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        refreshTask?.cancel()
        if let link = expansionLink {
            DispatchQueue.main.async {
                link.invalidate()
            }
        }
    }

    private func configureChannelSwipeGesture() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleChannelSwipePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = true
        pan.delegate = self
        pan.isEnabled = canSwipeChannels && !isModalPresented
        view.addGestureRecognizer(pan)
        channelSwipePanRecognizer = pan
    }

    private func bindInteractivePopFailureRequirement() {
        guard let pan = channelSwipePanRecognizer else { return }
        var cursor: UIViewController? = self
        while let vc = cursor {
            if let pop = vc.navigationController?.interactivePopGestureRecognizer {
                pan.require(toFail: pop)
                break
            }
            cursor = vc.parent
        }
    }

    private var activeChannelContentView: UIView {
        if !isReaderMode {
            return terminalHost.view
        }
        return isLoadingEmpty ? emptyStateHost.view : tableView
    }

    private func resetChannelContentTransform(animated: Bool) {
        let views: [UIView] = [tableView, emptyStateHost.view, terminalHost.view].compactMap { $0 }
        if animated {
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                usingSpringWithDamping: 0.86,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) {
                for v in views {
                    v.transform = .identity
                }
            }
        } else {
            for v in views {
                v.transform = .identity
            }
        }
    }

    @objc private func handleChannelSwipePan(_ pan: UIPanGestureRecognizer) {
        guard canSwipeChannels, !isModalPresented else {
            resetChannelContentTransform(animated: true)
            channelSwipeThresholdHapticFired = false
            onChannelSwipeEnded?(nil)
            return
        }
        let translation = pan.translation(in: view)
        let velocity = pan.velocity(in: view)
        let dx = translation.x

        switch pan.state {
        case .began, .changed:
            let delta = dx < 0 ? 1 : -1
            let progress = min(1, abs(dx) / TEChannelSwipeMath.commitDistanceThreshold)
            let willCommit = TEChannelSwipeMath.committedDelta(translationX: dx, velocityX: velocity.x) != nil
            if willCommit && !channelSwipeThresholdHapticFired {
                channelSwipeThresholdHapticFired = true
                TEHaptics.soft()
            } else if !willCommit {
                channelSwipeThresholdHapticFired = false
            }
            let offset = TEChannelSwipeMath.rubberBandOffset(for: dx)
            activeChannelContentView.transform = CGAffineTransform(translationX: offset, y: 0)
            onChannelSwipeChanged?(delta, progress, willCommit)

        case .ended:
            let committed = TEChannelSwipeMath.committedDelta(translationX: dx, velocityX: velocity.x)
            channelSwipeThresholdHapticFired = false
            if let delta = committed {
                onChannelSwipeEnded?(delta)
                let incomingOffset: CGFloat = delta > 0 ? 28 : -28
                let content = activeChannelContentView
                content.transform = CGAffineTransform(translationX: incomingOffset, y: 0)
                resetChannelContentTransform(animated: true)
            } else {
                resetChannelContentTransform(animated: true)
                onChannelSwipeEnded?(nil)
            }

        case .cancelled, .failed:
            channelSwipeThresholdHapticFired = false
            resetChannelContentTransform(animated: true)
            onChannelSwipeEnded?(nil)

        default:
            break
        }
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        bindInteractivePopFailureRequirement()
    }

    // MARK: - View Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = TE.chassisUIColor

        observableDockContainerView.onHeightChanged = { [weak self] in
            guard let self, !self.isInLayoutSubviews, !self.isAdjustingInsetsOrOffset else { return }
            self.syncDockAndListInsets(duration: 0, curveOption: [])
        }

        configureChildHosts()
        configureTableView()
        configureTrackerCallbacks()
        configureChannelSwipeGesture()
        bindInteractivePopFailureRequirement()
        registerNotifications()
        updateModeVisibility()

        // Apply initial snapshot synchronously before first display.
        applyTableSnapshot(
            blocks: currentBlocks,
            pendingOutgoingText: currentPendingOutgoingText,
            forceScrollToBottom: false,
            animatedScroll: false
        )
        if isReaderMode && !isLoadingEmpty && (!currentBlocks.isEmpty || currentPendingOutgoingText != nil) {
            pendingInitialScrollToBottom = true
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        isDisappearing = false
        bindInteractivePopFailureRequirement()
        attachKeyboardTrackerIfNeeded()
        reconcileKeyboardStateIfIdle()
        syncDockAndListInsets(duration: 0, curveOption: [])
        if isNearBottom && isReaderMode && !isLoadingEmpty && (!currentBlocks.isEmpty || currentPendingOutgoingText != nil) {
            scrollToExactBottom(animated: false)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        rememberReadingPosition()
        isDisappearing = true
        if hasActiveTextInputFirstResponder() {
            view.endEditing(true)
        }

        transitionCoordinator?.notifyWhenInteractionChanges { [weak self] context in
            guard let self, context.isCancelled else { return }
            self.isDisappearing = false
            self.reconcileKeyboardStateIfIdle()
            self.syncDockAndListInsets(duration: 0, curveOption: [])
        }
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        syncDockAndListInsets(duration: 0, curveOption: [])
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard view.bounds.height > 0 else { return }
        isInLayoutSubviews = true
        defer { isInLayoutSubviews = false }

        if abs(view.bounds.width - lastLaidOutWidth) > 0.5 {
            lastLaidOutWidth = view.bounds.width
            cachedRowHeights.removeAll()
            measuredHeightByContentKey.removeAll()
            premeasureVisibleSnapshotIfNeeded(width: view.bounds.width)
        }

        attachKeyboardTrackerIfNeeded()
        syncDockAndListInsets(duration: 0, curveOption: [])

        if pendingInitialScrollToBottom && !didInitialScrollToBottom && tableView.bounds.height > 0 {
            pendingInitialScrollToBottom = false
            didInitialScrollToBottom = true
            performInitialScroll()
        }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        let wasPinnedAtBottom = isNearBottom
        cachedRowHeights.removeAll()
        measuredHeightByContentKey.removeAll()
        coordinator.animate { [weak self] _ in
            guard let self else { return }
            if !self.hasActiveTextInputFirstResponder() {
                self.currentKeyboardOverlap = 0
                self.updateSoftKeyboardVisibility(false)
            }
            self.syncDockAndListInsets(duration: 0, curveOption: [])
        } completion: { [weak self] _ in
            guard let self else { return }
            self.reconcileKeyboardStateIfIdle()
            self.syncDockAndListInsets(duration: 0, curveOption: [])
            if wasPinnedAtBottom && self.isReaderMode && !self.isLoadingEmpty {
                self.scrollToExactBottom(animated: false)
            }
        }
    }

    // MARK: - SwiftUI Update Bridge

    func applyUpdate(
        sessionSwitchKey: String = "",
        isReaderMode: Bool,
        isLoadingEmpty: Bool,
        blocks: [ReaderBlock],
        insertedBlockIDs: Set<Int>,
        liveRevealBlockIDs: Set<Int>,
        liveRevealDeadline: CFTimeInterval,
        pendingOutgoingText: String?,
        streamRevision: Int,
        historyRevision: Int = 0,
        scrollToBottomToken: Int,
        isModalPresented: Bool,
        canSwipeChannels: Bool = false,
        overlayHitState: TEOverlayHitState = TEOverlayHitState(),
        viewState newViewState: ReaderViewState? = nil,
        onNearBottomChanged: @escaping @MainActor (Bool) -> Void,
        onKeyboardVisibilityChanged: @escaping @MainActor (Bool) -> Void,
        onBindDismissKeyboard: @escaping @MainActor (@escaping @MainActor () -> Bool) -> Void,
        onBindSyncComposerText: @escaping @MainActor (@escaping @MainActor (String) -> Void) -> Void = { _ in },
        onRefresh: @escaping @MainActor () async -> Void,
        onTapReaderBackground: @escaping @MainActor () -> Void,
        onCopyBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onSelectBlockText: @escaping @MainActor (String, String) -> Void = { _, _ in },
        onChannelSwipeChanged: (@MainActor (Int, CGFloat, Bool) -> Void)? = nil,
        onChannelSwipeEnded: (@MainActor (Int?) -> Void)? = nil,
        readerHeader: Header,
        emptyState: EmptyState,
        blockRow: @escaping (ReaderBlock, Bool, Bool) -> BlockCell,
        pendingBubble: @escaping (String) -> PendingBubble,
        terminalContent: TerminalContent,
        overlay: Overlay,
        dock: Dock
    ) {
        let didSwitchSession = !sessionSwitchKey.isEmpty
            && !self.sessionSwitchKey.isEmpty
            && sessionSwitchKey != self.sessionSwitchKey

        if didSwitchSession {
            if isViewLoaded {
                rememberReadingPosition()
            }
            expansionLink?.invalidate()
            expansionLink = nil
            activeExpansions.removeAll()
            rowExpansions.removeAll()
            liveRowHeights.removeAll()
            cachedRowHeights.removeAll()
            blocksByID.removeAll()
            revealFlagsByID.removeAll()
            hasDeferredSnapshotUpdate = false
            deferredForceScrollToBottom = false
            deferredAnimatedScroll = false
            lastAppliedStreamRevision = -1
            lastAppliedHistoryRevision = -1
            lastAppliedPendingText = nil
            lastAppliedInsertedBlockIDs = []
            lastAppliedLiveRevealBlockIDs = []
            didInitialScrollToBottom = false
            pendingInitialScrollToBottom = false
            if let newViewState {
                self.viewState = newViewState
            }
        } else if let newViewState, self.viewState !== newViewState {
            self.viewState = newViewState
        }

        let wasReaderMode = self.isReaderMode
        let wasLoadingEmpty = self.isLoadingEmpty
        let previousPendingText = self.currentPendingOutgoingText
        let previousStreamRevision = self.currentStreamRevision
        let previousScrollToken = self.currentScrollToBottomToken
        let wasModalPresented = self.isModalPresented

        self.sessionSwitchKey = sessionSwitchKey
        self.isReaderMode = isReaderMode
        self.isLoadingEmpty = isLoadingEmpty
        self.currentBlocks = blocks
        self.currentInsertedBlockIDs = insertedBlockIDs
        self.currentLiveRevealBlockIDs = liveRevealBlockIDs
        self.currentLiveRevealDeadline = liveRevealDeadline
        self.currentPendingOutgoingText = pendingOutgoingText
        self.currentStreamRevision = streamRevision
        self.currentHistoryRevision = historyRevision
        self.currentScrollToBottomToken = scrollToBottomToken
        self.isModalPresented = isModalPresented
        self.canSwipeChannels = canSwipeChannels
        self.onNearBottomChanged = onNearBottomChanged
        self.onKeyboardVisibilityChanged = onKeyboardVisibilityChanged
        self.onRefresh = onRefresh
        self.onTapReaderBackground = onTapReaderBackground
        self.onCopyBlockText = onCopyBlockText
        self.onSelectBlockText = onSelectBlockText
        self.onChannelSwipeChanged = onChannelSwipeChanged
        self.onChannelSwipeEnded = onChannelSwipeEnded
        self.currentReaderHeader = readerHeader
        self.currentEmptyState = emptyState
        self.currentBlockRow = blockRow
        self.currentPendingBubble = pendingBubble
        overlayPassthroughView.hitState = overlayHitState
        channelSwipePanRecognizer?.isEnabled = canSwipeChannels && !isModalPresented
        onBindDismissKeyboard { [weak self] in
            self?.dismissKeyboardKeepingDock() ?? false
        }
        onBindSyncComposerText { [weak self] newText in
            self?.syncComposerTextView(newText)
        }

        // Update child SwiftUI hosts (skip invisible inactive mode hosts to reduce SwiftUI diffing on keystrokes).
        if isLoadingEmpty || didSwitchSession || wasLoadingEmpty != isLoadingEmpty {
            emptyStateHost.rootView = emptyState
        }
        if !isReaderMode || didSwitchSession || wasReaderMode != isReaderMode {
            terminalHost.rootView = terminalContent
        }
        overlayHost.rootView = overlay
        dockHost.rootView = dock

        if wasModalPresented != isModalPresented {
            if isModalPresented {
                view.endEditing(true)
            } else {
                reconcileKeyboardStateIfIdle()
                syncDockAndListInsets(duration: 0, curveOption: [])
            }
        }

        guard isViewLoaded else { return }

        if didSwitchSession {
            setIsNearBottom(self.viewState.isNearBottom, notify: true)
            updateModeVisibility(animated: false)
            syncDockAndListInsets(duration: 0, curveOption: [])
            applyTableSnapshot(
                blocks: blocks,
                pendingOutgoingText: pendingOutgoingText,
                forceScrollToBottom: false,
                animatedScroll: false
            )
            if isReaderMode && !isLoadingEmpty && (!blocks.isEmpty || pendingOutgoingText != nil) {
                didInitialScrollToBottom = true
                performInitialScroll()
            }
            return
        }

        if wasReaderMode != isReaderMode || wasLoadingEmpty != isLoadingEmpty {
            updateModeVisibility(animated: wasReaderMode != isReaderMode)
        }
        if !tableView.isDragging && !tableView.isDecelerating {
            syncDockAndListInsets(duration: 0, curveOption: [])
        }

        let hasContent = !blocks.isEmpty || pendingOutgoingText != nil
        let scrollTokenChanged = scrollToBottomToken != previousScrollToken
        // Also true for a second message sent while the first one still waits for its echo.
        let pendingBecameNonNil = (pendingOutgoingText?.count ?? 0) > (previousPendingText?.count ?? 0)
        let streamAdvancedWhilePinned = streamRevision != previousStreamRevision
            && isNearBottom
            && !tableView.isDragging

        let needsInitialBottom = isReaderMode && !isLoadingEmpty && hasContent && !didInitialScrollToBottom
        let shouldForceAnimatedBottom = isReaderMode && !isLoadingEmpty && (
            scrollTokenChanged || pendingBecameNonNil || streamAdvancedWhilePinned
        )

        if scrollTokenChanged || pendingBecameNonNil {
            setIsNearBottom(true, notify: true)
        }

        let snapshotInputsChanged = streamRevision != lastAppliedStreamRevision
            || historyRevision != lastAppliedHistoryRevision
            || pendingOutgoingText != lastAppliedPendingText
            || insertedBlockIDs != lastAppliedInsertedBlockIDs
            || liveRevealBlockIDs != lastAppliedLiveRevealBlockIDs
            || blocks.count != blocksByID.count
            || wasReaderMode != isReaderMode
            || wasLoadingEmpty != isLoadingEmpty

        if snapshotInputsChanged {
            let forceScroll = needsInitialBottom || shouldForceAnimatedBottom
            let animatedScroll = !needsInitialBottom && shouldForceAnimatedBottom
            // Never mutate UITableView diffable data source mid-scroll or mid-refresh collapse unless
            // the user explicitly triggered a jump-to-bottom or sent a message.
            // Likewise let an expand/collapse land before new stream content moves the rows under it.
            if (tableView.isDragging || tableView.isDecelerating || refreshControl.isRefreshing || !activeExpansions.isEmpty) && !scrollTokenChanged && !pendingBecameNonNil {
                hasDeferredSnapshotUpdate = true
                deferredForceScrollToBottom = deferredForceScrollToBottom || forceScroll
                deferredAnimatedScroll = deferredAnimatedScroll || animatedScroll
            } else {
                hasDeferredSnapshotUpdate = false
                deferredForceScrollToBottom = false
                deferredAnimatedScroll = false
                applyTableSnapshot(
                    blocks: blocks,
                    pendingOutgoingText: pendingOutgoingText,
                    forceScrollToBottom: forceScroll,
                    animatedScroll: animatedScroll
                )
            }
        } else if scrollTokenChanged && isReaderMode && !isLoadingEmpty {
            didInitialScrollToBottom = true
            pendingInitialScrollToBottom = false
            scrollToExactBottom(animated: true)
        }

        // When returning from TERM mode to READ mode while pinned, settle cleanly at bottom.
        if !wasReaderMode && isReaderMode && !isLoadingEmpty && isNearBottom && didInitialScrollToBottom {
            scrollToExactBottom(animated: false)
        }
    }

    // MARK: - View Hierarchy Setup

    private func configureChildHosts() {
        emptyStateHost.safeAreaRegions = []
        emptyStateHost.view.backgroundColor = TE.chassisUIColor
        emptyStateHost.view.translatesAutoresizingMaskIntoConstraints = false

        terminalHost.safeAreaRegions = []
        terminalHost.view.backgroundColor = TE.chassisUIColor
        terminalHost.view.translatesAutoresizingMaskIntoConstraints = false

        overlayHost.safeAreaRegions = []
        overlayPassthroughView.translatesAutoresizingMaskIntoConstraints = false

        dockHost.safeAreaRegions = []
        dockHost.sizingOptions = [.intrinsicContentSize]
        dockHost.view.backgroundColor = TE.chassisUIColor
        dockHost.view.translatesAutoresizingMaskIntoConstraints = false
        dockHost.view.setContentHuggingPriority(.required, for: .vertical)
        dockHost.view.setContentCompressionResistancePriority(.required, for: .vertical)

        // Z-order: tableView (full-height), emptyState, terminal, dockContainerView, overlay (topmost).
        view.addSubview(tableView)

        addChild(emptyStateHost)
        view.addSubview(emptyStateHost.view)
        emptyStateHost.didMove(toParent: self)

        addChild(terminalHost)
        view.addSubview(terminalHost.view)
        terminalHost.didMove(toParent: self)

        view.addSubview(dockContainerView)
        addChild(dockHost)
        dockContainerView.addSubview(dockHost.view)
        dockHost.didMove(toParent: self)

        addChild(overlayHost)
        view.addSubview(overlayPassthroughView)
        overlayHost.didMove(toParent: self)

        dockBottomConstraint = dockContainerView.bottomAnchor.constraint(
            equalTo: view.bottomAnchor,
            constant: 0
        )
        dockInnerBottomConstraint = dockHost.view.bottomAnchor.constraint(
            equalTo: dockContainerView.bottomAnchor,
            constant: -currentBottomSafeAreaInset()
        )

        NSLayoutConstraint.activate([
            // Full-height tableView — NEVER shrinks its frame when the keyboard opens or closes.
            tableView.topAnchor.constraint(equalTo: view.topAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            // Dock pinned directly inside self.view — instant on push/pop, never disappears on keyboard dismiss.
            dockContainerView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            dockContainerView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            dockBottomConstraint,

            dockHost.view.topAnchor.constraint(equalTo: dockContainerView.topAnchor),
            dockHost.view.leadingAnchor.constraint(equalTo: dockContainerView.leadingAnchor),
            dockHost.view.trailingAnchor.constraint(equalTo: dockContainerView.trailingAnchor),
            dockInnerBottomConstraint,

            // Empty state, live terminal, and overlay sit directly above the dock with 0pt gap automatically.
            emptyStateHost.view.topAnchor.constraint(equalTo: view.topAnchor),
            emptyStateHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            emptyStateHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            emptyStateHost.view.bottomAnchor.constraint(equalTo: dockContainerView.topAnchor),

            terminalHost.view.topAnchor.constraint(equalTo: view.topAnchor),
            terminalHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            terminalHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            terminalHost.view.bottomAnchor.constraint(equalTo: dockContainerView.topAnchor),

            overlayPassthroughView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayPassthroughView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayPassthroughView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlayPassthroughView.bottomAnchor.constraint(equalTo: dockContainerView.topAnchor),
        ])
    }

    private func configureTableView() {
        tableView.refreshControl = refreshControl

        let backgroundTap = UITapGestureRecognizer(target: self, action: #selector(handleReaderBackgroundTap))
        backgroundTap.cancelsTouchesInView = false
        backgroundTap.delegate = self
        tableView.addGestureRecognizer(backgroundTap)
        readerBackgroundTapRecognizer = backgroundTap

        for id in ChatRowReuseID.all {
            tableView.register(UITableViewCell.self, forCellReuseIdentifier: id)
        }

        dataSource = UITableViewDiffableDataSource<Int, ChatCellID>(
            tableView: tableView
        ) { [weak self] tableView, indexPath, itemID in
            guard let self else { return UITableViewCell() }
            let reuseID = self.reuseIdentifier(for: itemID)
            let cell = tableView.dequeueReusableCell(withIdentifier: reuseID, for: indexPath)
            cell.selectionStyle = .none
            cell.backgroundColor = .clear
            cell.backgroundConfiguration = .clear()
            cell.insetsLayoutMarginsFromSafeArea = false
            if let config = self.makeContentConfiguration(for: itemID, forSizingOnly: false) {
                cell.contentConfiguration = config
            }
            return cell
        }
        dataSource.defaultRowAnimation = .none
    }

    private func makeContentConfiguration(for itemID: ChatCellID, forSizingOnly: Bool) -> (any UIContentConfiguration)? {
        let rowMargins = EdgeInsets(top: 7.5, leading: 16, bottom: 7.5, trailing: 16)
        switch itemID {
        case .header:
            let headerView = currentReaderHeader
            return UIHostingConfiguration {
                headerView
            }
            .margins(.all, EdgeInsets(top: 10, leading: 16, bottom: 8, trailing: 16))
            .minSize(width: 0, height: 0)
            .background(TE.chassis)

        case .empty:
            let emptyView = currentEmptyState
            return UIHostingConfiguration {
                emptyView
            }
            .margins(.all, rowMargins)
            .minSize(width: 0, height: 0)
            .background(TE.chassis)

        case .pending:
            guard let pendingText = currentPendingOutgoingText else { return nil }
            let bubbleView = currentPendingBubble(pendingText)
            return UIHostingConfiguration {
                bubbleView
            }
            .margins(.all, rowMargins)
            .minSize(width: 0, height: 0)
            .background(TE.chassis)

        case .block(let blockID):
            guard let block = blocksByID[blockID] else { return nil }
            let flags = forSizingOnly
                ? BlockRevealFlags(isFreshInsert: false, isLiveReveal: false)
                : (revealFlagsByID[blockID] ?? BlockRevealFlags(isFreshInsert: false, isLiveReveal: false))
            let rowView = currentBlockRow(block, flags.isFreshInsert, flags.isLiveReveal)
            let expansion = rowExpansion(for: itemID)
            return UIHostingConfiguration {
                rowView
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .environment(\.teRowExpansion, expansion)
            }
            .margins(.all, rowMargins)
            .minSize(width: 0, height: 0)
            .background(TE.chassis)
        }
    }

    @discardableResult
    private func premeasureRowHeights(for items: [ChatCellID], width: CGFloat) -> Int {
        guard width > 1 else { return 0 }
        var measuredCount = 0
        let scale = max(1, traitCollection.displayScale)
        let targetSize = CGSize(width: width, height: UIView.layoutFittingCompressedSize.height)
        for itemID in items {
            if cachedRowHeights[itemID] != nil { continue }
            let isExpanded = isRowExpanded(itemID)
            if !isExpanded,
               case .block(let blockID) = itemID,
               let key = blocksByID[blockID]?.contentKey,
               measuredHeightByContentKey[key] != nil {
                continue
            }
            guard let config = makeContentConfiguration(for: itemID, forSizingOnly: true) else { continue }
            let reuseID = reuseIdentifier(for: itemID)
            let cell = sizingCellsByReuseID[reuseID] ?? {
                let c = UITableViewCell(style: .default, reuseIdentifier: nil)
                c.selectionStyle = .none
                c.backgroundColor = .clear
                c.backgroundConfiguration = .clear()
                c.insetsLayoutMarginsFromSafeArea = false
                sizingCellsByReuseID[reuseID] = c
                return c
            }()
            cell.bounds = CGRect(x: 0, y: 0, width: width, height: 1000)
            cell.contentConfiguration = config
            cell.setNeedsLayout()
            cell.layoutIfNeeded()
            let fitted = cell.systemLayoutSizeFitting(
                targetSize,
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            )
            let height = max(1, ceil(fitted.height * scale) / scale)
            // Content-keyed heights describe the collapsed card; expanded rows are cached per row.
            if !isExpanded, case .block(let blockID) = itemID, let key = blocksByID[blockID]?.contentKey {
                measuredHeightByContentKey[key] = height
            } else {
                cachedRowHeights[itemID] = height
            }
            measuredCount += 1
        }
        return measuredCount
    }

    private func premeasureVisibleSnapshotIfNeeded(width: CGFloat) {
        guard width > 1, dataSource != nil else { return }
        let items = dataSource.snapshot().itemIdentifiers
        guard !items.isEmpty else { return }
        if premeasureRowHeights(for: items, width: width) > 0 {
            UIView.performWithoutAnimation {
                tableView.beginUpdates()
                tableView.endUpdates()
            }
        }
    }

    // MARK: - Row Expansion

    private func rowExpansion(for itemID: ChatCellID) -> TERowExpansion {
        if let existing = rowExpansions[itemID] { return existing }
        let expansion = TERowExpansion()
        if case .block(let blockID) = itemID {
            for section in viewState.expandedSections[blockID] ?? [] { expansion.restoreExpanded(section) }
        }
        expansion.onToggle = { [weak self] section in
            self?.rememberExpansion(of: itemID)
            self?.animateExpansion(of: itemID, section: section)
        }
        rowExpansions[itemID] = expansion
        return expansion
    }

    private func rememberExpansion(of itemID: ChatCellID) {
        guard case .block(let blockID) = itemID, let expansion = rowExpansions[itemID] else { return }
        let open = Set(expansion.sections.filter(\.value.isExpanded).keys)
        viewState.expandedSections[blockID] = open.isEmpty ? nil : open
    }

    // MARK: - Reading Position

    private func rememberReadingPosition() {
        guard didInitialScrollToBottom, isReaderMode, tableView.bounds.height > 0 else { return }
        viewState.isNearBottom = isNearBottom
        viewState.anchor = nil
        guard !isNearBottom else { return }
        for path in (tableView.indexPathsForVisibleRows ?? []).sorted() {
            guard case .block(let blockID)? = dataSource.itemIdentifier(for: path) else { continue }
            viewState.anchor = .init(blockID: blockID, offset: tableView.rectForRow(at: path).minY - tableView.contentOffset.y)
            return
        }
    }

    /// First scroll of this controller: back to where the user left off, else the live end.
    private func performInitialScroll() {
        if !viewState.isNearBottom, let anchor = viewState.anchor,
           let path = dataSource.indexPath(for: .block(anchor.blockID)) {
            tableView.layoutIfNeeded()
            let y = min(exactMaxOffsetY(), max(0, tableView.rectForRow(at: path).minY - anchor.offset))
            setContentOffsetProgrammatically(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
            setIsNearBottom((exactMaxOffsetY() - y) <= Self.nearBottomThreshold, notify: true)
            return
        }
        setIsNearBottom(true, notify: true)
        scrollToExactBottom(animated: false)
    }

    private func isRowExpanded(_ itemID: ChatCellID) -> Bool {
        // Remembered expansions must be known before the row is first measured.
        if rowExpansions[itemID] == nil, case .block(let blockID) = itemID, viewState.expandedSections[blockID] != nil {
            return rowExpansion(for: itemID).isAnyMounted
        }
        return rowExpansions[itemID]?.isAnyMounted ?? false
    }

    private func animateExpansion(of itemID: ChatCellID, section: String) {
        guard let expansion = rowExpansions[itemID] else { return }
        let target: Double = expansion.isExpanded(section) ? 1 : 0
        let key = ExpansionKey(cellID: itemID, section: section)

        guard view.window != nil,
              !UIAccessibility.isReduceMotionEnabled,
              let indexPath = dataSource.indexPath(for: itemID),
              tableView.cellForRow(at: indexPath) != nil else {
            activeExpansions[key] = nil
            expansion.setProgress(target, for: section)
            settleRowHeights([itemID])
            return
        }

        if liveRowHeights[itemID] == nil {
            liveRowHeights[itemID] = tableView.rectForRow(at: indexPath).height
        }
        // A toggle mid-flight continues from wherever the reveal currently is.
        activeExpansions[key] = ActiveExpansion(from: expansion.progress(section), to: target)
        if expansionLink == nil {
            let proxy = DisplayLinkProxy { [weak self] link in self?.expansionTick(link) }
            let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.tick(_:)))
            link.add(to: .main, forMode: .common)
            expansionLink = link
        }
    }

    private func expansionTick(_ link: CADisplayLink) {
        let duration = TEMotion.expansion.settlingDuration(target: 1.0, initialVelocity: 0, epsilon: 0.002)
        var settled: Set<ChatCellID> = []

        for (key, active) in activeExpansions {
            guard let expansion = rowExpansions[key.cellID] else {
                activeExpansions[key] = nil
                continue
            }
            var active = active
            guard let natural = expansion.naturalHeight(key.section) else {
                // Mounted this frame; its height arrives with the next layout pass.
                active.waitedTicks += 1
                activeExpansions[key] = active.waitedTicks > 8 ? nil : active
                if active.waitedTicks > 8 {
                    expansion.setProgress(active.to, for: key.section)
                    settled.insert(key.cellID)
                }
                continue
            }
            let start = active.startTime ?? link.timestamp
            active.startTime = start
            let elapsed = link.targetTimestamp - start
            let isDone = elapsed >= duration
            let progress = isDone
                ? active.to
                : TEMotion.expansion.value(fromValue: active.from, toValue: active.to, initialVelocity: 0, time: elapsed)
            let clamped = min(1, max(0, progress))
            liveRowHeights[key.cellID, default: 0] += natural * (clamped - expansion.progress(key.section))
            expansion.setProgress(clamped, for: key.section)
            activeExpansions[key] = isDone ? nil : active
            if isDone { settled.insert(key.cellID) }
        }

        let stillMoving = Set(activeExpansions.keys.map(\.cellID))
        resizeRows()
        settleRowHeights(settled.subtracting(stillMoving))

        if activeExpansions.isEmpty {
            expansionLink?.invalidate()
            expansionLink = nil
            flushDeferredSnapshotIfNeeded()
        }
    }

    /// Jumps in-flight expansions to their end state (content is about to change underneath them).
    private func finishActiveExpansions() {
        guard !activeExpansions.isEmpty else { return }
        for (key, active) in activeExpansions {
            rowExpansions[key.cellID]?.setProgress(active.to, for: key.section)
            cachedRowHeights[key.cellID] = nil
            liveRowHeights[key.cellID] = nil
        }
        activeExpansions.removeAll()
        expansionLink?.invalidate()
        expansionLink = nil
    }

    /// Replaces animated heights with exactly measured ones.
    private func settleRowHeights(_ items: Set<ChatCellID>) {
        guard !items.isEmpty else { return }
        for item in items {
            liveRowHeights[item] = nil
            cachedRowHeights[item] = nil
        }
        premeasureRowHeights(for: Array(items), width: tableView.bounds.width)
        resizeRows()
        if didInitialScrollToBottom, !isAdjustingInsetsOrOffset {
            setIsNearBottom((exactMaxOffsetY() - tableView.contentOffset.y) <= Self.nearBottomThreshold, notify: true)
        }
    }

    private func resizeRows() {
        guard isViewLoaded, tableView.window != nil else { return }
        UIView.performWithoutAnimation {
            tableView.beginUpdates()
            tableView.endUpdates()
            tableView.layoutIfNeeded()
        }
        let maxY = exactMaxOffsetY()
        if tableView.contentOffset.y > maxY, !tableView.isDragging, !tableView.isDecelerating {
            setContentOffsetProgrammatically(CGPoint(x: tableView.contentOffset.x, y: maxY), animated: false)
        }
    }

    private func reuseIdentifier(for itemID: ChatCellID) -> String {
        switch itemID {
        case .header: return ChatRowReuseID.header
        case .empty: return ChatRowReuseID.empty
        case .pending: return ChatRowReuseID.pending
        case .block(let blockID):
            switch blocksByID[blockID] {
            case .statusGroup: return ChatRowReuseID.statusBlock
            case .codeBlock: return ChatRowReuseID.codeBlock
            case .fileChange: return ChatRowReuseID.changeBlock
            case .table: return ChatRowReuseID.tableBlock
            case .subagentGroup: return ChatRowReuseID.subagentBlock
            case .sessionBanner: return ChatRowReuseID.bannerBlock
            case .systemEvent: return ChatRowReuseID.eventBlock
            case .metricPanel: return ChatRowReuseID.metricBlock
            case .interactivePanel: return ChatRowReuseID.interactiveBlock
            default: return ChatRowReuseID.textBlock
            }
        }
    }

    private func defaultEstimatedHeight(for itemID: ChatCellID) -> CGFloat {
        switch itemID {
        case .header: return 52
        case .empty: return 220
        case .pending: return 92
        case .block(let blockID):
            switch blocksByID[blockID] {
            case .divider: return 24
            case .heading: return 46
            case .statusGroup: return 48
            case .codeBlock: return 220
            case .fileChange: return 250
            case .table: return 260
            case .subagentGroup: return 190
            case .sessionBanner: return 150
            case .systemEvent: return 44
            case .metricPanel: return 280
            case .interactivePanel: return 320
            default: return 88
            }
        }
    }

    private func updateModeVisibility(animated: Bool = false) {
        let showSkeleton = isReaderMode && isLoadingEmpty
        let showReaderList = isReaderMode && !isLoadingEmpty
        let showTerminal = !isReaderMode

        let shouldCrossfade = animated && view.window != nil && !UIAccessibility.isReduceMotionEnabled
        guard shouldCrossfade else {
            emptyStateHost.view.alpha = 1
            tableView.alpha = 1
            terminalHost.view.alpha = 1
            emptyStateHost.view.isHidden = !showSkeleton
            tableView.isHidden = !showReaderList
            terminalHost.view.isHidden = !showTerminal
            return
        }

        // Unhide incoming view at alpha 0, crossfade cleanly with allowUserInteraction, then hide outgoing.
        let targets: [(UIView, Bool)] = [
            (emptyStateHost.view, showSkeleton),
            (tableView, showReaderList),
            (terminalHost.view, showTerminal),
        ]
        for (v, visible) in targets where visible && v.isHidden {
            v.alpha = 0
            v.isHidden = false
        }
        UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction, .beginFromCurrentState]
        ) {
            for (v, visible) in targets {
                v.alpha = visible ? 1 : 0
            }
        } completion: { [weak self] _ in
            guard let self else { return }
            let finalSkeleton = self.isReaderMode && self.isLoadingEmpty
            let finalReader = self.isReaderMode && !self.isLoadingEmpty
            let finalTerminal = !self.isReaderMode
            self.emptyStateHost.view.isHidden = !finalSkeleton
            self.tableView.isHidden = !finalReader
            self.terminalHost.view.isHidden = !finalTerminal
            self.emptyStateHost.view.alpha = 1
            self.tableView.alpha = 1
            self.terminalHost.view.alpha = 1
        }
    }

    // MARK: - Diffable Snapshot & Selective Reconfiguration

    private func applyTableSnapshot(
        blocks: [ReaderBlock],
        pendingOutgoingText: String?,
        forceScrollToBottom: Bool,
        animatedScroll: Bool
    ) {
        finishActiveExpansions()
        let previousSnapshot = dataSource.snapshot()
        let previousItems = Set(previousSnapshot.itemIdentifiers)
        let previousBlocksByID = blocksByID
        let previousRevealFlagsByID = revealFlagsByID

        let now = CACurrentMediaTime()
        let revealWindowOpen = now < currentLiveRevealDeadline

        // Defensively deduplicate block IDs (preserving order) so DiffableDataSource never throws.
        var deduplicatedBlocks: [ReaderBlock] = []
        deduplicatedBlocks.reserveCapacity(blocks.count)
        var seenIDs = Set<Int>()
        var nextBlocksByID: [Int: ReaderBlock] = [:]
        nextBlocksByID.reserveCapacity(blocks.count)
        var nextRevealFlagsByID: [Int: BlockRevealFlags] = [:]
        nextRevealFlagsByID.reserveCapacity(blocks.count)

        for block in blocks {
            if seenIDs.insert(block.id).inserted {
                deduplicatedBlocks.append(block)
            }
            nextBlocksByID[block.id] = block
            nextRevealFlagsByID[block.id] = BlockRevealFlags(
                isFreshInsert: revealWindowOpen && currentInsertedBlockIDs.contains(block.id),
                isLiveReveal: revealWindowOpen && currentLiveRevealBlockIDs.contains(block.id)
            )
        }

        blocksByID = nextBlocksByID
        revealFlagsByID = nextRevealFlagsByID

        var items: [ChatCellID] = [.header]
        if deduplicatedBlocks.isEmpty && pendingOutgoingText == nil {
            items.append(.empty)
        } else {
            items.append(contentsOf: deduplicatedBlocks.map { .block($0.id) })
            if pendingOutgoingText != nil {
                // Claude prints a prompt above its live status, so waiting there means the echo lands in the same place.
                if case .statusGroup(_, let steps)? = deduplicatedBlocks.last, steps.contains(where: { $0.icon == "ellipsis.circle" }) {
                    items.insert(.pending, at: items.count - 1)
                } else {
                    items.append(.pending)
                }
            }
        }

        let liveItems = Set(items)
        rowExpansions = rowExpansions.filter { liveItems.contains($0.key) }
        // Streaming text gets a new content key on every poll; keep only what is on screen or in the list.
        if measuredHeightByContentKey.count > items.count + 200 {
            let liveKeys = Set(deduplicatedBlocks.map(\.contentKey))
            measuredHeightByContentKey = measuredHeightByContentKey.filter { liveKeys.contains($0.key) }
        }

        var snapshot = NSDiffableDataSourceSnapshot<Int, ChatCellID>()
        snapshot.appendSections([0])
        snapshot.appendItems(items, toSection: 0)

        // Only call reconfigureItems (NEVER reloadItems!) so surviving cells keep their UIHostingConfiguration
        // SwiftUI @State (StreamingRevealText) intact in place.
        var itemsToReconfigure: [ChatCellID] = []
        if previousItems.contains(.header) {
            itemsToReconfigure.append(.header)
        }
        if items.contains(.empty) && previousItems.contains(.empty) {
            itemsToReconfigure.append(.empty)
        }
        if items.contains(.pending) && previousItems.contains(.pending) {
            itemsToReconfigure.append(.pending)
        }
        for block in deduplicatedBlocks {
            let cellID = ChatCellID.block(block.id)
            guard previousItems.contains(cellID) else { continue }
            let blockChanged = previousBlocksByID[block.id] != block
            let revealChanged = previousRevealFlagsByID[block.id] != nextRevealFlagsByID[block.id]
            if blockChanged || revealChanged {
                itemsToReconfigure.append(cellID)
            }
        }

        if !itemsToReconfigure.isEmpty {
            for id in itemsToReconfigure {
                cachedRowHeights.removeValue(forKey: id)
            }
            snapshot.reconfigureItems(itemsToReconfigure)
        }

        lastAppliedStreamRevision = currentStreamRevision
        lastAppliedHistoryRevision = currentHistoryRevision
        lastAppliedPendingText = pendingOutgoingText
        lastAppliedInsertedBlockIDs = currentInsertedBlockIDs
        lastAppliedLiveRevealBlockIDs = currentLiveRevealBlockIDs

        // Capture the top visible content block before applying so prepending earlier history keeps
        // the user's current reading position pixel-locked instead of jumping.
        var prependedAnchor: (itemID: ChatCellID, oldIndex: Int, anchorScreenY: CGFloat)?
        if !forceScrollToBottom && didInitialScrollToBottom && tableView.bounds.height > 0,
           let visiblePaths = tableView.indexPathsForVisibleRows?.sorted(by: { $0.row < $1.row }) {
            let previousOrder = previousSnapshot.itemIdentifiers
            let effectiveOldOffsetY = max(0, tableView.contentOffset.y)
            for path in visiblePaths {
                guard previousOrder.indices.contains(path.row) else { continue }
                let itemID = previousOrder[path.row]
                guard case .block = itemID, let cell = tableView.cellForRow(at: path) else { continue }
                prependedAnchor = (
                    itemID: itemID,
                    oldIndex: path.row,
                    anchorScreenY: cell.frame.minY - effectiveOldOffsetY
                )
                break
            }
        }

        let measureWidth = tableView.bounds.width > 1 ? tableView.bounds.width : view.bounds.width
        if measureWidth > 1 {
            premeasureRowHeights(for: items, width: measureWidth)
        }

        dataSource.apply(snapshot, animatingDifferences: false)

        if !forceScrollToBottom,
           let anchor = prependedAnchor,
           let newIndex = snapshot.indexOfItem(anchor.itemID),
           newIndex > anchor.oldIndex {
            let newRect = tableView.rectForRow(at: IndexPath(row: newIndex, section: 0))
            let minY = -tableView.adjustedContentInset.top
            let maxY = exactMaxOffsetY()
            let compensatedY = min(maxY, max(minY, newRect.minY - anchor.anchorScreenY))
            setContentOffsetProgrammatically(CGPoint(x: tableView.contentOffset.x, y: compensatedY), animated: false)
            let nearBottom = (maxY - compensatedY) <= Self.nearBottomThreshold
            setIsNearBottom(nearBottom, notify: true)
            return
        }

        guard forceScrollToBottom else { return }

        if !animatedScroll {
            if tableView.bounds.height > 0 {
                pendingInitialScrollToBottom = false
                if didInitialScrollToBottom {
                    setIsNearBottom(true, notify: true)
                    scrollToExactBottom(animated: false)
                } else {
                    didInitialScrollToBottom = true
                    performInitialScroll()
                }
            } else {
                pendingInitialScrollToBottom = true
            }
        } else {
            didInitialScrollToBottom = true
            pendingInitialScrollToBottom = false
            scrollToExactBottom(animated: true)
        }
    }

    // MARK: - Stateless Keyboard & Dock Geometry Synchronization

    private func configureTrackerCallbacks() {
        keyboardTrackerView.onSuperviewChanged = { [weak self] superview in
            self?.attachTrackerSuperviewObservers(to: superview)
        }
    }

    private func attachKeyboardTrackerIfNeeded() {
        guard let textView = findFirstTextView(in: dockHost.view) else { return }
        if trackedComposerTextView === textView && textView.inputAccessoryView === keyboardTrackerView {
            return
        }
        trackedComposerTextView = textView
        textView.inputAccessoryView = keyboardTrackerView
    }

    private func findFirstTextView(in root: UIView) -> UITextView? {
        if let tv = root as? UITextView {
            return tv
        }
        for subview in root.subviews {
            if let found = findFirstTextView(in: subview) {
                return found
            }
        }
        return nil
    }

    private func attachTrackerSuperviewObservers(to superview: UIView?) {
        trackerSuperviewObservations.forEach { $0.invalidate() }
        trackerSuperviewObservations.removeAll()

        guard let superview else { return }

        let onFrameChange: @MainActor @Sendable () -> Void = { [weak self] in
            self?.handleInteractiveKeyboardTrackerFrameChange()
        }

        let centerObs = superview.observe(\.center, options: [.new]) { _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { onFrameChange() }
            } else {
                Task { @MainActor in onFrameChange() }
            }
        }

        let boundsObs = superview.observe(\.bounds, options: [.new]) { _, _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated { onFrameChange() }
            } else {
                Task { @MainActor in onFrameChange() }
            }
        }

        trackerSuperviewObservations = [centerObs, boundsObs]
    }

    private func handleInteractiveKeyboardTrackerFrameChange() {
        // Only apply live 120Hz tracker geometry during an active interactive finger drag.
        // Normal open/close/height transitions animate on UIKit's exact curve via keyboardWillChangeFrame.
        guard isViewLoaded, !isModalPresented, !isDisappearing,
              view.window != nil, keyboardTrackerView.window != nil else {
            return
        }
        let isInteractiveDrag = tableView.isDragging
            || tableView.panGestureRecognizer.state == .began
            || tableView.panGestureRecognizer.state == .changed
        guard isInteractiveDrag else { return }

        let trackerFrameInView = keyboardTrackerView.convert(keyboardTrackerView.bounds, to: view)
        // `trackerFrameInView.maxY` is the exact top edge of the keyboard (excluding the 1pt tracker).
        let liveKeyboardOverlap = max(0, view.bounds.maxY - trackerFrameInView.maxY)
        let maxReasonable = max(0, view.bounds.height - 120)
        let clampedKeyboard = min(maxReasonable, liveKeyboardOverlap)
        applyKeyboardOverlap(clampedKeyboard, duration: 0, curveOption: [])
    }

    private func registerNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(
            self,
            selector: #selector(handleKeyboardWillChangeFrame(_:)),
            name: UIResponder.keyboardWillChangeFrameNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleKeyboardWillHide(_:)),
            name: UIResponder.keyboardWillHideNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleKeyboardDidHide(_:)),
            name: UIResponder.keyboardDidHideNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleTextDidChange(_:)),
            name: UITextView.textDidChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    private func currentBottomSafeAreaInset() -> CGFloat {
        if view.safeAreaInsets.bottom > 0 {
            return view.safeAreaInsets.bottom
        }
        guard let window = view.window else { return 0 }
        let viewMaxYInWindow = view.convert(view.bounds, to: window).maxY
        let windowBottomInset = window.safeAreaInsets.bottom
        return max(0, windowBottomInset - max(0, window.bounds.height - viewMaxYInWindow))
    }

    private func updateSoftKeyboardVisibility(_ visible: Bool) {
        guard visible != isSoftKeyboardVisible else { return }
        isSoftKeyboardVisible = visible
        onKeyboardVisibilityChanged(visible)
    }

    @discardableResult
    func dismissKeyboardKeepingDock() -> Bool {
        guard isViewLoaded else { return false }
        view.endEditing(true)
        return true
    }

    /// Directly unmarks active IME composition (e.g. WeChat Keyboard / Apple Pinyin holding
    /// underlined `/command` letters) and syncs the dock `UITextView` so programmatic clears
    /// on submit or slash command picks are never ignored or reverted by UIKit's input session.
    func syncComposerTextView(_ newText: String) {
        guard isViewLoaded,
              let textView = trackedComposerTextView ?? findFirstTextView(in: dockHost.view) else {
            return
        }
        let previousText = textView.text ?? ""
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        if textView.text != newText {
            textView.text = newText
            textView.selectedRange = NSRange(location: (newText as NSString).length, length: 0)
            textView.delegate?.textViewDidChange?(textView)
        }
        if newText.isEmpty && !previousText.isEmpty {
            DispatchQueue.main.async { [weak textView] in
                guard let textView else { return }
                // Only clear a stale IME bounce-back matching what was just cleared, never fresh typing.
                if textView.markedTextRange != nil {
                    textView.unmarkText()
                }
                if textView.text == previousText {
                    textView.text = ""
                    textView.selectedRange = NSRange(location: 0, length: 0)
                    textView.delegate?.textViewDidChange?(textView)
                }
            }
        }
    }

    private func reconcileKeyboardStateIfIdle() {
        guard isViewLoaded, !isModalPresented else { return }
        if !hasActiveTextInputFirstResponder() && currentKeyboardOverlap > 0.5 {
            applyKeyboardOverlap(0, duration: 0, curveOption: [])
        }
    }

    private func applyKeyboardOverlap(
        _ keyboardOverlap: CGFloat,
        duration: TimeInterval,
        curveOption: UIView.AnimationOptions
    ) {
        let clampedKeyboard = max(0, keyboardOverlap)
        let keyboardChanged = abs(clampedKeyboard - currentKeyboardOverlap) > 0.5
        currentKeyboardOverlap = clampedKeyboard
        updateSoftKeyboardVisibility(clampedKeyboard > 40)

        if keyboardChanged || duration > 0 {
            syncDockAndListInsets(duration: duration, curveOption: curveOption)
        }
    }

    private func syncDockAndListInsets(
        duration: TimeInterval,
        curveOption: UIView.AnimationOptions
    ) {
        guard isViewLoaded, view.bounds.height > 0 else { return }

        let targetDockBottom = -currentKeyboardOverlap
        let targetInnerBottom = currentKeyboardOverlap > 1 ? 0 : -currentBottomSafeAreaInset()

        let dockBottomChanged = abs(dockBottomConstraint.constant - targetDockBottom) > 0.5
        let innerBottomChanged = abs(dockInnerBottomConstraint.constant - targetInnerBottom) > 0.5

        // Estimate dock content height so totalBottomInset updates synchronously in the same animation block.
        let availableWidth = max(1, view.bounds.width)
        let fittedDockHeight = max(
            dockHost.view.bounds.height,
            ceil(dockHost.sizeThatFits(in: CGSize(width: availableWidth, height: .greatestFiniteMagnitude)).height)
        )
        let measuredDockHeight = max(44, fittedDockHeight) + abs(targetInnerBottom)
        let targetTotalBottomInset = currentKeyboardOverlap + measuredDockHeight + 8
        let insetDelta = targetTotalBottomInset - tableView.contentInset.bottom

        guard dockBottomChanged || innerBottomChanged || abs(insetDelta) > 0.5 || abs(currentTotalBottomInset - targetTotalBottomInset) > 0.5 else {
            return
        }
        currentTotalBottomInset = targetTotalBottomInset

        let applyChanges = { [weak self] in
            guard let self else { return }
            self.isAdjustingInsetsOrOffset = true
            defer { self.isAdjustingInsetsOrOffset = false }

            self.dockBottomConstraint.constant = targetDockBottom
            self.dockInnerBottomConstraint.constant = targetInnerBottom
            if !self.isInLayoutSubviews {
                self.view.layoutIfNeeded()
            }

            // Re-read real laid-out dock height after layoutIfNeeded for exact 0pt alignment.
            let actualDockHeight = (!self.isInLayoutSubviews && self.dockContainerView.bounds.height > 1)
                ? self.dockContainerView.bounds.height
                : max(self.dockContainerView.bounds.height, measuredDockHeight)
            let exactTotalInset = self.currentKeyboardOverlap + actualDockHeight + 8
            let actualDelta = exactTotalInset - self.tableView.contentInset.bottom
            self.currentTotalBottomInset = exactTotalInset

            self.tableView.contentInset.bottom = exactTotalInset
            self.tableView.verticalScrollIndicatorInsets.bottom = exactTotalInset

            if abs(actualDelta) > 0.5 && !self.tableView.isDragging && self.tableView.bounds.height > 0 {
                let minY = -self.tableView.adjustedContentInset.top
                let maxY = max(
                    minY,
                    self.tableView.contentSize.height - self.tableView.bounds.height + exactTotalInset
                )
                let currentY = self.tableView.contentOffset.y

                if actualDelta > 0 {
                    // Keyboard / dock rising: move content in lockstep with the dock on the exact same curve.
                    if self.isNearBottom {
                        if abs(maxY - currentY) > 0.5 {
                            self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: maxY)
                        }
                    } else if self.tableView.contentSize.height + exactTotalInset > self.tableView.bounds.height {
                        let targetY = min(maxY, max(minY, currentY + actualDelta))
                        if abs(targetY - currentY) > 0.5 {
                            self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: targetY)
                        }
                    }
                } else {
                    // Keyboard / dock dropping: clamp cleanly to new bottom bound.
                    let targetY = min(currentY, maxY)
                    if abs(targetY - currentY) > 0.5 {
                        self.tableView.contentOffset = CGPoint(x: self.tableView.contentOffset.x, y: max(minY, targetY))
                    }
                }
            }
        }

        if duration > 0 {
            UIView.animate(
                withDuration: duration,
                delay: 0,
                options: [curveOption, .beginFromCurrentState, .allowUserInteraction],
                animations: applyChanges
            )
        } else {
            applyChanges()
        }
    }

    @objc private func handleKeyboardWillChangeFrame(_ note: Notification) {
        guard isViewLoaded, !isModalPresented, !isDisappearing, view.window != nil,
              let userInfo = note.userInfo,
              let endFrame = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
              !endFrame.isEmpty, endFrame.height > 0 else {
            return
        }

        let endInView = view.convert(endFrame, from: nil)
        let rawOverlap = max(0, view.bounds.maxY - endInView.minY)
        // Subtract the 1pt invisible tracker height when it is attached to the active composer TextView
        // so the dock sits flush (0pt gap) on top of the keyboard.
        let trackerAdjustment: CGFloat = (keyboardTrackerView.window != nil && rawOverlap > TEKeyboardTrackerView.trackerHeight)
            ? TEKeyboardTrackerView.trackerHeight
            : 0
        let adjustedOverlap = max(0, rawOverlap - trackerAdjustment)
        // Treat tiny residual accessory-only frames (e.g. hardware keyboard bar <= 4pt) as 0 soft keyboard.
        let keyboardOverlap = adjustedOverlap <= 4 ? 0 : min(max(0, view.bounds.height - 120), adjustedOverlap)

        let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
        let rawCurve = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let curveOption = UIView.AnimationOptions(rawValue: rawCurve << 16)

        applyKeyboardOverlap(keyboardOverlap, duration: duration, curveOption: curveOption)
    }

    @objc private func handleKeyboardWillHide(_ note: Notification) {
        guard isViewLoaded, !isModalPresented, !isDisappearing, view.window != nil else { return }
        let userInfo = note.userInfo
        let duration = (userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? TimeInterval) ?? 0.25
        let rawCurve = (userInfo?[UIResponder.keyboardAnimationCurveUserInfoKey] as? UInt) ?? 7
        let curveOption = UIView.AnimationOptions(rawValue: rawCurve << 16)
        applyKeyboardOverlap(0, duration: duration, curveOption: curveOption)
    }

    @objc private func handleKeyboardDidHide(_ note: Notification) {
        guard isViewLoaded, !isModalPresented, !isDisappearing, view.window != nil else { return }
        applyKeyboardOverlap(0, duration: 0, curveOption: [])
    }

    @objc private func handleTextDidChange(_ note: Notification) {
        guard let textView = note.object as? UIView, textView.isDescendant(of: dockContainerView) else { return }
        DispatchQueue.main.async { [weak self] in
            self?.syncDockAndListInsets(duration: 0, curveOption: [])
        }
    }

    @objc private func handleDidBecomeActive() {
        guard isViewLoaded, !isModalPresented, !isDisappearing, view.window != nil else { return }
        reconcileKeyboardStateIfIdle()
        syncDockAndListInsets(duration: 0, curveOption: [])
    }

    // MARK: - Scrolling Helpers

    private func exactMaxOffsetY() -> CGFloat {
        let minY = -tableView.adjustedContentInset.top
        return max(
            minY,
            tableView.contentSize.height - tableView.bounds.height + tableView.contentInset.bottom
        )
    }

    private func scrollToExactBottom(animated: Bool) {
        guard isViewLoaded, tableView.bounds.height > 0 else { return }

        let rowCount = tableView.numberOfRows(inSection: 0)
        if !animated {
            if rowCount > 0 {
                let lastIndex = IndexPath(row: rowCount - 1, section: 0)
                isAdjustingInsetsOrOffset = true
                tableView.scrollToRow(at: lastIndex, at: .bottom, animated: false)
                isAdjustingInsetsOrOffset = false
            }
            tableView.layoutIfNeeded()
            let exactY = exactMaxOffsetY()
            if abs(exactY - tableView.contentOffset.y) > 0.5 {
                setContentOffsetProgrammatically(CGPoint(x: 0, y: exactY), animated: false)
            }
            return
        }

        tableView.layoutIfNeeded()
        let targetY = exactMaxOffsetY()
        guard abs(targetY - tableView.contentOffset.y) > 0.5 else { return }
        pendingPostAnimationBottomSnap = true
        setContentOffsetProgrammatically(CGPoint(x: 0, y: targetY), animated: true)
    }

    private func setContentOffsetProgrammatically(_ offset: CGPoint, animated: Bool) {
        isAdjustingInsetsOrOffset = true
        defer { isAdjustingInsetsOrOffset = false }
        tableView.setContentOffset(offset, animated: animated)
    }

    private func setIsNearBottom(_ value: Bool, notify: Bool) {
        guard isNearBottom != value else { return }
        isNearBottom = value
        if notify {
            onNearBottomChanged(value)
        }
    }

    private func updateNearBottomFromUserScroll() {
        guard !isAdjustingInsetsOrOffset, tableView.bounds.height > 0 else { return }
        let maxY = exactMaxOffsetY()
        let nearBottom = (maxY - tableView.contentOffset.y) <= Self.nearBottomThreshold
        setIsNearBottom(nearBottom, notify: true)
    }

    // MARK: - UITableViewDelegate & UIScrollViewDelegate

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else {
            return UITableView.automaticDimension
        }
        if let live = liveRowHeights[itemID] {
            return live
        }
        if isRowExpanded(itemID) {
            return cachedRowHeights[itemID] ?? UITableView.automaticDimension
        }
        if case .block(let blockID) = itemID,
           let key = blocksByID[blockID]?.contentKey,
           let exact = measuredHeightByContentKey[key] {
            return exact
        }
        if let exact = cachedRowHeights[itemID] {
            return exact
        }
        return UITableView.automaticDimension
    }

    func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return 96 }
        return resolvedEstimatedHeight(for: itemID)
    }

    private func resolvedEstimatedHeight(for itemID: ChatCellID) -> CGFloat {
        if let live = liveRowHeights[itemID] {
            return live
        }
        if let exact = cachedRowHeights[itemID] {
            return exact
        }
        if case .block(let blockID) = itemID,
           let key = blocksByID[blockID]?.contentKey,
           let premeasured = measuredHeightByContentKey[key] {
            return premeasured
        }
        return defaultEstimatedHeight(for: itemID)
    }

    func tableView(_ tableView: UITableView, didEndDisplaying cell: UITableViewCell, forRowAt indexPath: IndexPath) {
        // Cache height in didEndDisplaying (never willDisplay) so SwiftUI hosting layout has fully settled.
        guard let itemID = dataSource.itemIdentifier(for: indexPath), cell.bounds.height > 10,
              liveRowHeights[itemID] == nil else { return }
        cachedRowHeights[itemID] = cell.bounds.height
    }

    func tableView(
        _ tableView: UITableView,
        contextMenuConfigurationForRowAt indexPath: IndexPath,
        point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let itemID = dataSource.itemIdentifier(for: indexPath) else { return nil }
        let blockText: String
        let turnText: String

        switch itemID {
        case .block(let blockID):
            guard let block = blocksByID[blockID] else { return nil }
            if case .divider = block { return nil }
            blockText = block.plainCopyText.trimmingCharacters(in: .whitespacesAndNewlines)
            turnText = ReaderBlock.turnCopyText(aroundBlockID: blockID, in: currentBlocks)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        case .pending:
            guard let pending = currentPendingOutgoingText?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !pending.isEmpty else { return nil }
            blockText = pending
            turnText = pending
        case .header, .empty:
            return nil
        }

        guard !blockText.isEmpty else { return nil }
        let effectiveTurnText = turnText.isEmpty ? blockText : turnText

        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            var actions: [UIMenuElement] = [
                UIAction(title: "复制本段", image: UIImage(systemName: "doc.on.doc")) { _ in
                    self?.onCopyBlockText(blockText, "COPIED BLOCK")
                },
                UIAction(title: "自由选择文本…", image: UIImage(systemName: "selection.pin.in.out")) { _ in
                    self?.onSelectBlockText(blockText, effectiveTurnText)
                },
            ]
            if effectiveTurnText != blockText {
                actions.append(
                    UIAction(title: "复制整轮回复", image: UIImage(systemName: "doc.on.doc.fill")) { _ in
                        self?.onCopyBlockText(effectiveTurnText, "COPIED TURN")
                    }
                )
            }
            return UIMenu(title: "", children: actions)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        pendingPostAnimationBottomSnap = false
        updateNearBottomFromUserScroll()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === tableView, !isAdjustingInsetsOrOffset else { return }
        guard scrollView.isDragging || scrollView.isDecelerating else { return }
        updateNearBottomFromUserScroll()
    }

    private func flushDeferredSnapshotIfNeeded() {
        guard hasDeferredSnapshotUpdate,
              !tableView.isDragging,
              !tableView.isDecelerating,
              !refreshControl.isRefreshing,
              activeExpansions.isEmpty else {
            return
        }
        let forceScroll = deferredForceScrollToBottom && isNearBottom
        let animatedScroll = deferredAnimatedScroll
        hasDeferredSnapshotUpdate = false
        deferredForceScrollToBottom = false
        deferredAnimatedScroll = false
        applyTableSnapshot(
            blocks: currentBlocks,
            pendingOutgoingText: currentPendingOutgoingText,
            forceScrollToBottom: forceScroll,
            animatedScroll: animatedScroll
        )
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === tableView else { return }
        if pendingEndRefreshing {
            pendingEndRefreshing = false
            if refreshControl.isRefreshing {
                refreshControl.endRefreshing()
            }
        }
        if !decelerate {
            updateNearBottomFromUserScroll()
            flushDeferredSnapshotIfNeeded()
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        if pendingEndRefreshing {
            pendingEndRefreshing = false
            if refreshControl.isRefreshing {
                refreshControl.endRefreshing()
            }
        }
        updateNearBottomFromUserScroll()
        flushDeferredSnapshotIfNeeded()
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        guard scrollView === tableView else { return }
        guard pendingPostAnimationBottomSnap else { return }
        pendingPostAnimationBottomSnap = false
        guard isNearBottom, !tableView.isDragging else { return }

        // If newly realized self-sizing rows near the bottom grew contentSize mid-flight, settle to exact 0pt gap.
        tableView.layoutIfNeeded()
        let settledMaxY = exactMaxOffsetY()
        if settledMaxY - tableView.contentOffset.y > 1.0 {
            setContentOffsetProgrammatically(CGPoint(x: 0, y: settledMaxY), animated: true)
        }
    }

    // MARK: - Actions & Gestures

    @objc private func handlePullToRefresh() {
        guard refreshTask == nil else { return }
        pendingEndRefreshing = false
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.refreshTask = nil }
            await self.onRefresh()
            // Never call endRefreshing() while the user's finger is still dragging the refresh control,
            // as UIKit can leave the scroll view's top bounce & touch tracking stuck after repeated pulls.
            if self.tableView.isDragging {
                self.pendingEndRefreshing = true
            } else if self.refreshControl.isRefreshing {
                if self.hasDeferredSnapshotUpdate {
                    UIView.performWithoutAnimation {
                        self.refreshControl.endRefreshing()
                    }
                } else {
                    self.refreshControl.endRefreshing()
                }
            }
            self.flushDeferredSnapshotIfNeeded()
        }
    }

    @objc private func handleReaderBackgroundTap() {
        guard hasActiveTextInputFirstResponder() else { return }
        dismissKeyboardKeepingDock()
        onTapReaderBackground()
    }

    private func findNestedHorizontalScrollView(from touchView: UIView?) -> UIScrollView? {
        var cursor = touchView
        while let current = cursor, current !== view {
            if let sv = current as? UIScrollView,
               sv !== tableView,
               sv.isScrollEnabled,
               sv.contentSize.width > sv.bounds.width + 2 {
                return sv
            }
            cursor = current.superview
        }
        return nil
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === channelSwipePanRecognizer, let pan = gestureRecognizer as? UIPanGestureRecognizer {
            guard canSwipeChannels, !isModalPresented else { return false }
            let translation = pan.translation(in: view)
            let velocity = pan.velocity(in: view)

            var canScrollRight = false
            var canScrollLeft = false
            if let sv = activeHorizontalScrollView {
                let minX = -sv.adjustedContentInset.left
                let maxX = max(minX, sv.contentSize.width - sv.bounds.width + sv.adjustedContentInset.right)
                canScrollRight = sv.contentOffset.x < maxX - 2
                canScrollLeft = sv.contentOffset.x > minX + 2
            }

            return TEChannelSwipeMath.shouldBegin(
                startX: channelSwipeStartPoint.x,
                translation: translation,
                velocity: velocity,
                canScrollHorizontalRight: canScrollRight,
                canScrollHorizontalLeft: canScrollLeft
            )
        }
        return hasActiveTextInputFirstResponder()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        if gestureRecognizer === channelSwipePanRecognizer || otherGestureRecognizer === channelSwipePanRecognizer {
            return false
        }
        return true
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === channelSwipePanRecognizer {
            guard canSwipeChannels, !isModalPresented else { return false }
            let pointInView = touch.location(in: view)
            // Never intercept touches inside the composer dock or active overlay menu/slash tray.
            if dockContainerView.frame.contains(pointInView) {
                return false
            }
            if overlayPassthroughView.hitState.hasFullScreenMenu {
                return false
            }
            channelSwipeStartPoint = pointInView
            activeHorizontalScrollView = findNestedHorizontalScrollView(from: touch.view)
            return true
        }
        if touch.view is UIControl {
            return false
        }
        return true
    }

    // MARK: - Responder Helpers

    private func hasActiveTextInputFirstResponder() -> Bool {
        containsFirstResponder(in: dockContainerView) || containsFirstResponder(in: terminalHost.view)
    }

    private func containsFirstResponder(in root: UIView) -> Bool {
        if root.isFirstResponder { return true }
        for subview in root.subviews {
            if containsFirstResponder(in: subview) {
                return true
            }
        }
        return false
    }
}
