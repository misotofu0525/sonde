# Sonde Design System & Interaction Spec

Sonde uses a bespoke **Teenage Engineering (OP-1 / OP-XY) industrial hardware design system** implemented in `Sonde/Sources/Design/TEDesign.swift` and `Sonde/Sources/Design/ReaderStyler.swift`.

> Note: Sonde originally started with a prototype using iOS 26 Liquid Glass, then pivoted (`10dd353` onward) to the Teenage Engineering industrial aesthetic for higher information density, zero toolbar truncation, tactile clarity, and consistent cross-surface styling. Do **not** mix Liquid Glass toolbar chrome or translucent system menus back into TE screens.

## 1. Visual Language & Color Tokens (`TE`)

### Adaptive Surfaces
Light mode models **OP-1 anodized aluminum**; Dark mode models **OP-XY matte charcoal**:

| Token | Light | Dark | Role |
| --- | --- | --- | --- |
| `TE.chassis` / `TE.chassisUIColor` | `#ECECE8` | `#111110` | App & sheet background chassis |
| `TE.panel` | `#F7F7F4` | `#1B1B19` | Module cards, composer body, floating menus |
| `TE.well` | `#E2E2DD` | `#252522` | Recessed switch tracks, secondary badges, skeleton bars |
| `TE.keycap` | `#FBFBF9` | `#2A2A27` | Tactile buttons, active tab/segment keycaps |
| `TE.ink` | `#151513` | `#F2F2EE` | Primary text |
| `TE.inkSecondary` | `#6B6B65` | `#8F8F86` | Secondary metadata & descriptions |
| `TE.inkMuted` | `#9E9E96` | `#5C5C55` | Indexes (`01`), timestamps, inactive LEDs |
| `TE.hairline` | `black 11%` | `white 11%` | `0.75pt` structural dividers & card borders |
| `TE.hairlineStrong` | `black 22%` | `white 22%` | Keycap borders, active frames, menu borders |

### OP-1 Four-Encoder Semantic Signal Colors
| Token | Hex (Light / Dark) | Semantic meaning |
| --- | --- | --- |
| `TE.orange` | `#FF4D00` | International Safety Orange — primary CTA, `blocked` attention, active indicator, `/slash` commands, URLs, Swift badge |
| `TE.blue` | `#1D63D6` / `#60A5FA` | OP-1 Cobalt — inline code, POSIX paths, filenames, CamelCase symbols, `--flags`, `READ` step badge, ordinal pills |
| `TE.amber` | `#C28200` / `#F1B933` | Signal Ochre — `working` / `connecting` / streaming pulse, `EDIT` step badge |
| `TE.green` | `#139454` / `#3DD185` | Phosphor Mint — node online, SSH tunnel active, `RUN` step badge, `VALID`/`PASSED` tokens, diff `+` lines |
| `TE.red` | `#D12B29` / `#F55C57` | Signal Red — errors, destructive actions, `ERR` badge, diff `-` lines |

Subtle washes (`blueWash`, `orangeWash`, `greenWash`, `amberWash` at `12%–14%` opacity) are used for compact badges and inline code chips.

### Geometry, Typography & Haptics
- Corners: `TE.cornerPanel = 10` (cards, composer, sheets), `TE.cornerKeycap = 6` (keycaps, pills, tracks). All rounded shapes use `.continuous` corner style with `0.75pt` stroke borders.
- Typography:
  - `TE.silkscreen(size, weight)` / `TESilkscreenLabel`: uppercase monospace with `1.0–2.2pt` tracking for hardware panel labels, channel codes (`01 FEED`), and status tags (`TX // SENDING`, `PROC // 03`).
  - `TE.mono(size, weight)`: monospace for hostnames, paths, ports, code, and `.monospacedDigit()` telemetry counters.
  - System proportional `.body` / `.headline` / `.footnote` for readable Chinese/English prose and user input.
- Haptics (`TEHaptics`): `.click()` (`.rigid`, `0.7`) for primary actions, mode toggles, channel switching, and key presses; `.soft()` (`.light`, `0.6`) for secondary toggles, cancel/close, and quick keys.

## 2. Reusable Primitives (`TEDesign.swift`)

Always reuse existing TE primitives instead of inventing ad-hoc styles:
- **Layout & chrome**: `TETopBar(isLoading:isSheet:leading:center:trailing:)`, `TEModuleCard`, `TEHairline`, `TESilkscreenLabel`.
- **Controls**: `TEKeycapButtonStyle(accent:compact:)`.
- **Telemetry & latency smoothing**: `TELEDDot`, `TEBreathingLED`, `TESequencerBar` (2pt bottom sweep inside `TETopBar`), `TELoaderModule` (8-step LED chaser for SSH tunnel / SFTP / PTY connect), `TEReaderSkeletonView` (initial Reader buffer sync).
- **Menus & modal drawers**:
  - `TEFloatingMenuCard` — top-right anchored dropdown for top-bar `···` buttons (`TerminalSessionView`, `InAppBrowserSheet`), opening right below the trigger with dimmed backdrop tap-to-dismiss.
  - `TEActionDrawerSheet` — bottom sheet action drawer replacing native `Menu` / confirmation dialogs (`MachinesView`, `SettingsView`).
  - `TEPortForwardSheet` — industrial number-pad + preset ports (`3000`, `5173`, `8000`, `8080`, `8188`) replacing `UIAlertController`.
- **UIKit bridges**:
  - `TEInteractivePopEnabler` — placed in `.background(...)` whenever `.toolbar(.hidden, for: .navigationBar)` is used inside a pushed `NavigationStack` view so native edge-swipe-back stays enabled.
  - `TEKeyboardLayoutContainer` — pins session content directly to UIKit `view.keyboardLayoutGuide.topAnchor`.

## 3. Navigation & Native Component Boundaries

- **Root navigation (`ContentView`)**: custom floating 2-channel hardware bar (`01 FEED` / `02 NODES`, both kept alive in a `ZStack` so switching tabs preserves scroll state) with live blocked-agent badge on `01 FEED`, plus a right-pinned quick-return keycap (`↩ <last session>`) once a session has been visited. Low-frequency `SETUP` lives behind the top-right gear button (`SettingsView(isPresentedAsSheet: true)`). Bottom bar hides automatically when pushed into `TerminalSessionView`.
- **In-session fast channel switching (Plan A)**: one-handed right-bezel swipe (`UIScreenEdgePanGestureRecognizer(edges: .right)` in `TEChatContainerViewController`), a left-pinned `CH 01/05` keycap in `hardwareKeyStrip`, and top-bar horizontal swipe (prev/next agent) or `square.stack` button open a right-side TE slide-over channel drawer (`TEChannelDrawerOverlay`) showing task titles, CLI badges, live activity summaries, and status LEDs.
- **Navigation bar**: always hidden (`.toolbar(.hidden, for: .navigationBar)`) and replaced by `TETopBar` (with `isSheet: true` on presented sheets for proper top clearance below grabber indicators).
- **Native system components intentionally kept**:
  - `NavigationStack` + `.navigationDestination(item:)` for push navigation and edge-swipe back.
  - iOS 26 SwiftUI `WebView` + `WebPage` inside `InAppBrowserSheet`.
  - `PhotosPicker` and `ShareLink` for system photo access and sharing.
  - `UIScrollView` inside `TEFilePreviewBody` (`ZoomableImageView`), and `QLPreviewController` (`TEQuickLookView`) for native aspect-fit, 1x–6x pinch zoom, inertia pan, and double-tap zoom.
  - `SwiftTerm` (`SondeTerminalView`) for live PTY rendering.

## 4. Session View, Composer & Keyboard Invariants (`TEChatContainerView.swift`, `TerminalSessionView.swift`)

These invariants follow the Apple Messages / Signal / MessageKit architecture to eliminate keyboard speed mismatch, rotation clipping, and third-party keyboard drift:

1. **Pinned Subview Dock + full-screen `UITableView` (`TEChatSessionContainer`)**:
   - The bottom composer dock (`TerminalSessionComposerDock`) is hosted in a pinned subview (`dockContainerView`) directly inside `TEChatContainerViewController.view` (never entering `UITextEffectsWindow`), so it appears on Frame 0 during push, slides 1:1 on edge-swipe-back, and never disappears/re-floats on keyboard dismiss.
   - Stateless `keyboardWillChangeFrameNotification` animates `dockBottomConstraint`, `dockInnerBottomConstraint`, and `tableView.contentInset.bottom` + `contentOffset.y` together in one UIKit animation block using the system keyboard's exact curve and duration, while a `1pt` invisible `TEKeyboardTrackerView` on the composer `UITextView.inputAccessoryView` drives 120Hz KVO tracking strictly during active `.interactive` scroll drags. Never uses `UIKeyboardLayoutGuide`.
   - The Reader list runs in a full-screen `UITableView` (`UIHostingConfiguration` cells, `UITableViewDiffableDataSource`, `.reconfigureItems` to preserve SwiftUI `@State`, 12 per-kind reuse pools, `didEndDisplaying` row-height caching, `keyboardDismissMode = .interactive`, `contentInset.top = 0`) instead of `UICollectionViewCompositionalLayout` (which hits a 100-depth self-sizing recursion crash on iOS 26/27).
   - **Critical iOS 26/27 scroll-responsiveness & zero-jitter invariants**:
     - `tableView.selfSizingInvalidation` MUST remain `.disabled` — enabling automatic self-sizing invalidation on `UIHostingConfiguration` cells triggers non-interactive invalidation passes during deceleration and after pull-to-refresh that make UIKit `EventDispatch` drop touches (`shouldSend: 0`). Expandable cards (`TECollapsibleStatusGroupView`, `TEFileChangeCard`, `TESubagentGroupView`) go through `TERowExpansion` (below), and streaming updates use `reconfigureItems`.
     - `TEChatTableView` overrides `safeAreaInsets` to `.zero` (with `insetsContentViewsToSafeArea = false` and `UIHostingConfiguration.minSize(width: 0, height: 0)`) so cells never pick up transient `34pt` bottom Home-bar safe-area padding while scrolling, and `applyTableSnapshot` pre-measures exact row heights per `contentKey` via per-reuse-ID offscreen sizing cells so upward scrolling has zero reverse-jitter.
     - Pulling down at the top (or tapping the `26pt` fixed-height history bar in `SessionTelemetryStripView`) expands the Reader line window (`320 → 700 → 1200 → 2000`) with top-anchor scroll preservation so the visible block stays pixel-locked while older history prepends above, transitioning cleanly to `BUFFER // START` once `herdr`'s scrollback start is reached.
     - Reader copy & free selection uses native `UITableViewDelegate.tableView(_:contextMenuConfigurationForRowAt:point:)` (`复制本段`, `自由选择文本…`, `复制整轮回复`) + TE-styled `TESelectTextSheet` wrapping a read-only selectable `UITextView` (with `本段`/`整轮` toggle and TE orange selection tint), removing dead SwiftUI `.textSelection(.enabled)` modifiers from cells so touch/scroll physics stay untouched.
   - `TEOverlayPassthroughView` uses O(1) geometric hit zones driven by `TEOverlayHitState` (never `CALayer.render(in:)` and never unguarded `hostedView.hitTest`) so overlays like the floating jump-to-bottom button never swallow mid-scroll touches.
   - All modal presentations (`PhotosPicker`, sheets) pass `isModalPresented: true` so the VC ends editing cleanly and reconciles keyboard geometry on dismiss.
2. **Isolate composer state**: `SessionComposerState` shares lightweight observable state between `TerminalSessionTopBar`, `TerminalSessionOverlayView`, and `TerminalSessionComposerDock` so keystrokes never rebuild Reader cells.
3. **Constant resting geometry**:
   - `hardwareKeyStrip` is **always mounted** above the composer (zero conditional mount/unmount when keyboard opens/closes). Contains `/` CLI button (in Reader mode for known agent profiles), `ESC`, `^C`, `TAB`, `↑`, `↓`, terminal-only `←`/`→`/`PGUP`/`PGDN`, `↵`, and a right-pinned keyboard show/hide keycap.
   - The `TextField(..., axis: .vertical)` enforces `.lineLimit(2...5)`, `minHeight: 42`, and `.transaction { $0.animation = nil }` so Chinese IME composition on lines 1–2 never triggers container height jitter.
4. **Inline `+` tools without keyboard dismiss**: tapping `+` rotates it 45° and swaps the status strip for a horizontal scroll of inline tool pills (`相册`, `文件`, `剪贴板`, `端口`, `/ <CLI>`) in-place, keeping the keyboard open.
5. **Slash command tray**: overlays above the bottom dock when `composerText` is a single-line `/` prefix before any space (`SlashCommandCatalog.suggestions`). Selecting an item fills the command (plus trailing space when `insertsTrailingSpace == true`) and keeps focus.
6. **Top bar & artifacts**: detected links and files are consolidated into the top-bar paperclip counter (`ArtifactsSheet`, grouped LINKS / IMAGES / DOCS / MEDIA / ARCHIVES / TEXT; text files do not count toward the badge). List thumbnails come only from files already on disk.
7. **Attachment chips (`AttachmentChip`)**: `TEFileGlyph` (thumbnail or color-coded type tile), name, size / `TX nn%` with a 2pt orange progress edge / `FAILED` with retry; tap previews. Sending is disabled during uploads and refused while any upload has failed.
8. **Stale content**: the telemetry strip LED turns amber and shows `CACHED · 3M` until live content arrives.

## 5. Reader Mode Typography & Motion (`ReaderStyler.swift`, `TerminalSessionView.swift`)

- **Block types (`ReaderBlock`)**:
  - `.heading`: square accent marker (`TE.orange` for H1 + hairline, `TE.blue` for H2/H3).
  - `.userPrompt`: right-aligned `TE.panel` card with `3.5pt` left orange bar and `YOU // PROMPT` silkscreen header.
  - `.statusGroup`: collapsible `TECollapsibleStatusGroupView` compact pill (`[● NN]` + single-line latest step + chevron) expanding into an aligned card with fixed `40pt` category badges (`READ`/`WEB`/`CALL` blue, `EDIT`/`GIT`/`WARN` amber, `RUN` green, `ERR` red, `MORE`/`THINK`/`STEP` muted). Tool output rows render under a `└` gutter and never headline the collapsed pill; any error row turns the pill LED red.
  - `.bulletItem`: orange square dot or blue zero-padded ordinal badge (`01`, `02`) + bold lead-in title before `：`.
  - `.codeBlock`: dark OLED card (`#151513` body, `#1E1E1C` header, `<LANG> // OLED`, `COPY` button) with `ReaderCodeHighlighter` syntax/diff colors and `.fixedSize(horizontal: false, vertical: true)` on horizontal scroll.
  - `.fileChange`: `TEFileChangeCard` (`TEReaderModules.swift`) — Claude Code Edit/Write result card: 40pt `EDIT`/`WRITE`/`DIFF` badge, file name + head-truncated directory, `+N −N` counts, OLED body (`ReaderDiffStyler`: line-number gutter, green/red rows, shared indentation removed), 10-row preview anchored on the first edit, `SHOW ALL // NNL` expansion that reveals the rows around the preview (`TEReveal` slots `before`/`after`) without moving or re-rendering it.
  - `.table`: `TEReaderTableView` (`TABLE // CC×RR` header, `SWIPE ↔` hint for wide tables, `COPY` Markdown button, smart CJK-weighted column widths `84–230pt` with horizontal scroll, `0.75pt` hairlines, zebra rows, full `ReaderInlineStyler` inside cells).
  - `.subagentGroup`: `TESubagentGroupView` (`SUBAGENTS // NN UNITS` rack card with breathing status LED, telemetry counts `RUN`/`WAIT`/`ERR`/`DONE`, numbered channel strips with role tags & expandable step rails with fixed `40pt` category badges).
  - `.sessionBanner`: `TESessionBannerCard` (`TETUIModules.swift`) — OP-1 dark OLED emblem (block-art logo for `agy` & `claude`, `>_` emblem for `codex`) paired with version pill, metadata rows, and optional orange-rail announcement strip.
  - `.systemEvent`: `TESystemEventView` (`TETUIModules.swift`) — centered context-compaction divider pill (`.compacted`), compact command exit receipt chip (`.commandReceipt`), turn duration stamp (`.turnSummary`), and update/announcement callout card (`.callout`).
  - `.metricPanel`: `TEMetricPanelCard` (`TETUIModules.swift`) — structured telemetry cards (`agy` `/usage` `/context`, `codex` `/status` `/mcp`, `claude` `/usage` `/cost` `/status` `/stats` `/context`) with optional shared `TETUITabsBar` (tappable multi-tab navigation), machined `6pt` color-coded progress meters, aligned key-value specs with connection status LEDs, and hardware action deck (`← TAB`/`→ TAB`/`PGUP`/`PGDN`/`CLOSE`).
  - `.interactivePanel`: `TEInteractivePanelCard` (`TETUIModules.swift`) — live operable TUI modal cards (`agy` `/mcp` `/model` `/permissions` `/config` `/help` `/skills`, `codex` `/model` / Command Approval / `/diff`, `claude` `/mcp` list & detail / `/model` + `EFFORT` slider / `/config` / `/permissions` / `/memory` / `/help` / Bash Approval) with orange active selection rail, direct tap-to-navigate/select/confirm via `sendKeySequence`, and hardware keycap action deck.
    - `ASK` panels (`.question`) and approvals share the orange border and breathing LED, and never truncate option text. The question itself is the largest line; its tabs only show progress (`✔` = answered) and are not tappable. Edits and plans awaiting approval render as a normal diff card / document above the panel.
  - `.paragraph`: `.body` with `5pt` line spacing; long-press row context menu handles block copy, full-turn copy, and `TESelectTextSheet` free drag-selection.
- **Row expansion (`TERowExpansion.swift`) — the only way a card may change its own height**:
  - Expansion state lives in the container, keyed by row ID, and reaches the card through `@Environment(\.teRowExpansion)`. Never use `@State isExpanded` in a row: it leaks across cell reuse and the table cannot see it.
  - Wrap the collapsible part in `TEReveal(section:)` (content is laid out once at full size; only the clip edge moves) and use `TEDisclosureChevron`. Call `expansion?.toggle(section)`; do not add `withAnimation`, `.transition` or `.animation` for it.
  - One `CADisplayLink` in `TEChatContainerViewController` advances reveal progress, chevron angle and row height in the same tick along `TEMotion.expansion`. Reversible mid-flight; snapshot updates wait for it to land; Reduce Motion jumps straight to the end state. Guarded by `cardExpansionIsFrameCoherent` (row vs. content height within 1.5pt on every frame).
- **Inline text size (`TETextRole`)**: styled inline text is rendered with `TEInlineText(text, role:)`. The role sets the base font and every token font (code, path, symbol, link, bold) is derived from it. `ReaderInlineStyler.style` requires a `role`; never hardcode point sizes there.
- **Inline semantic styling (`ReaderInlineStyler`)**:
  - Escapes single `~` before Markdown parsing so `~/Documents/...` never becomes GFM strikethrough.
  - Highlights Markdown inline code/bold/links plus un-fenced URLs, `/slash-commands`, POSIX paths, source filenames, CamelCase symbols, `--flags`, and `VALID`/`PASSED`/`N/M` tokens.
  - Both `ReaderInlineStyler` and `ReaderCodeHighlighter` memoize results via `NSCache` to keep scrolling and typing at 120fps.
- **Streaming & Motion Language (`TEMotion` in `TEDesign.swift`)**:
  - One unified motion vocabulary across all views: `TEMotion.press` (tactile keycap/row press-down & release), `TEMotion.micro` (icon morphs via `.contentTransition(.symbolEffect(.replace))`, chevron rotations, LED color/glow, local copy checkmarks), `TEMotion.switchPill` (sliding `matchedGeometryEffect` selector pills across channel bar, `READ`/`TERM`, `本段`/`整轮`, OS/Auth switches), `TEMotion.surface` (anchored floating menus, banners/toasts, slash tray, `+` inline tools, address bar), `TEMotion.content` (loading→loaded crossfades, `.contentTransition(.numericText())` counters), and `TEMotion.ambient` (breathing LED / skeleton pulse).
  - Every animated view and ambient loader respects `@Environment(\.accessibilityReduceMotion)` via `TEMotion.resolve` / `TEMotion.transition` (collapsing springs/slides to gentle cross-dissolves and pausing continuous ambient loops).
  - Shared tactile styles (`TEKeycapButtonStyle`, `TETactileButtonStyle`, `TERowButtonStyle`) provide consistent physical press feedback across hardware keys and list rows without touching `UITableView` scroll-cancel physics.
- **Latency smoothing & streaming**:
  - Sending in Reader mode immediately shows an optimistic `TX // TRANSMITTING…` bubble until the echoed prompt appears in refreshed blocks (entrance fade on that echoed `.userPrompt` is suppressed for a seamless handoff).
  - `ReaderStreamReconciler` preserves SwiftUI block identities across in-place growth (paragraphs, bullets, code blocks, ticking status timers) so views update smoothly in-place instead of destroying/recreating on every poll.
  - `StreamingRevealText` uses a zero-reflow 60fps in-place smoothstep ink-wave across newly arrived characters (and inline chip backgrounds), initialized cleanly on frame 1 (zero flash/snap-back, zero mid-word line re-wrap); historical/idle blocks render plain `Text(styled)` with zero `TimelineView` overhead.
  - Scroll follows live replies smoothly only when the user is near the bottom (`.defaultScrollAnchor(.bottom, for: .initialOffset)` + `.onScrollGeometryChange`), showing a compact TE `↓ LIVE` keycap when scrolled up.
  - `ReaderBlockRow` conforms to `Equatable` (`.equatable()`) and `SessionTelemetryStripView` is isolated so unchanged blocks and idle polls skip unnecessary SwiftUI body rebuilds.
