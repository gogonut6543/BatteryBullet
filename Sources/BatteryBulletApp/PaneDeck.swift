import AppKit
import SwiftUI

/// Shows one of several dashboard panes and keeps a pane alive once it has been built.
///
/// Building a pane is what made the sidebar feel slow: SwiftUI creates every row and measures the
/// whole pane, which holds the main thread for 50 to 190 ms. Here each pane lives in a hosting
/// view of its own. A pane that is not selected is hidden but kept, so going back to it only
/// unhides its view.
///
/// Hiding a pane stops it being drawn, but SwiftUI still re-evaluates any view in it whose model
/// values change. The parts of a pane that show telemetry are therefore written as `PaneScope`s
/// that stop following the model while their pane is off screen and catch up when it is shown
/// again, so a hidden pane is not re-evaluated every time a reading arrives.
///
/// The panes that have not been visited are built one at a time while the app is idle, shortly
/// after the deck appears, so the first visit to a pane is fast as well.
///
/// `content` is called once per pane, the first time that pane is needed. It must depend only on
/// the pane and on reference types such as the view model: later changes to the closure do not
/// reach a pane that already exists. SwiftUI environment values, transactions and animations set
/// outside the deck do not reach the panes either.
struct PaneDeck<Pane: Hashable, Content: View>: NSViewRepresentable {
    /// Every pane, in the order the unvisited ones are built ahead of time.
    let panes: [Pane]
    let selection: Pane
    @ViewBuilder let content: (Pane) -> Content

    func makeNSView(context: Context) -> PaneDeckView<Pane> {
        let deck = PaneDeckView<Pane>()
        configure(deck)
        return deck
    }

    func updateNSView(_ deck: PaneDeckView<Pane>, context: Context) {
        configure(deck)
    }

    private func configure(_ deck: PaneDeckView<Pane>) {
        let content = self.content
        deck.makeContent = { AnyView(content($0)) }
        deck.warmUpOrder = panes
        deck.show(selection)
    }
}

/// The AppKit side of `PaneDeck`: owns one hosting view for each pane that has been built.
final class PaneDeckView<Pane: Hashable>: NSView {
    var makeContent: ((Pane) -> AnyView)?
    var warmUpOrder: [Pane] = []

    private var slots: [Pane: Slot] = [:]
    private var shown: Pane?
    private var isWarmUpScheduled = false

    /// How long after a pane is shown the first unvisited pane is built.
    private let warmUpDelay: TimeInterval = 0.4
    /// The pause between two panes, so the window stays responsive while they are built.
    private let warmUpGap: TimeInterval = 0.15
    /// How long a pane being built ahead of time stays unhidden, invisible, to be drawn.
    private let warmUpDrawTime: TimeInterval = 0.05

    func show(_ pane: Pane) {
        guard pane != shown else { return }
        let incoming = slot(for: pane)
        if let shown, let outgoing = slots[shown] {
            outgoing.park()
            outgoing.visibility.setOnScreen(false)
        }
        incoming.fill()
        incoming.host.alphaValue = 1
        incoming.host.isHidden = false
        layOutPanes()
        incoming.visibility.setOnScreen(true)
        shown = pane
        scheduleWarmUp(after: warmUpDelay)
    }

    /// Lays the panes out now instead of at the end of the run-loop turn.
    ///
    /// A pane added to a deck that is already in a window has to go through an AppKit layout pass
    /// before SwiftUI first lays out its content. If SwiftUI gets there first, a control that is
    /// wider than its space keeps its natural width instead of narrowing to fit (the trend picker
    /// in Battery Health is one), and the pane would not look the way it does when drawn directly.
    private func layOutPanes() {
        if window != nil {
            layoutSubtreeIfNeeded()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            scheduleWarmUp(after: warmUpDelay)
        }
    }

    /// Returns the pane's slot, creating its hosting view hidden inside the deck the first time.
    ///
    /// A pane stays a subview for as long as the deck lives and is hidden while it is not
    /// selected. Taking it out of the window instead would cost more than it saves: SwiftUI
    /// treats a view that re-enters a window as having a new environment and resolves all of
    /// its text again.
    private func slot(for pane: Pane) -> Slot {
        if let existing = slots[pane] {
            return existing
        }
        let visibility = PaneVisibility()
        let root = (makeContent?(pane) ?? AnyView(EmptyView())).environment(visibility)
        let host = NSHostingView(rootView: AnyView(root))
        // The deck sets the size, so the hosting view need not also report the pane's smallest
        // and ideal sizes, which it would otherwise measure every time the pane changes. One
        // sizing option has to stay on, or a control that is wider than its space is not narrowed
        // to fit (see `layOutPanes`). The largest size is the harmless one: a scrolling pane has
        // no upper limit, so it can never disagree with the deck.
        host.sizingOptions = [.maxSize]
        host.isHidden = true
        addSubview(host, positioned: .below, relativeTo: nil)
        let slot = Slot(host: host, visibility: visibility, in: self)
        slots[pane] = slot
        return slot
    }

    /// One pane: its hosting view, and the constraints that place it in the deck.
    ///
    /// The view is placed with constraints, not by setting its frame: a hosting view placed by
    /// frame does not narrow a control that is wider than its space (see `layOutPanes`).
    final class Slot {
        let host: NSHostingView<AnyView>
        let visibility: PaneVisibility
        private let followDeck: [NSLayoutConstraint]
        private let keepSize: [NSLayoutConstraint]

        @MainActor
        init(host: NSHostingView<AnyView>, visibility: PaneVisibility, in deck: NSView) {
            self.host = host
            self.visibility = visibility
            host.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                host.leadingAnchor.constraint(equalTo: deck.leadingAnchor),
                host.topAnchor.constraint(equalTo: deck.topAnchor)
            ])
            followDeck = [
                host.trailingAnchor.constraint(equalTo: deck.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: deck.bottomAnchor)
            ]
            keepSize = [
                host.widthAnchor.constraint(equalToConstant: deck.bounds.width),
                host.heightAnchor.constraint(equalToConstant: deck.bounds.height)
            ]
            NSLayoutConstraint.activate(keepSize)
        }

        /// Makes the pane fill the deck and follow its size.
        @MainActor
        func fill() {
            NSLayoutConstraint.deactivate(keepSize)
            NSLayoutConstraint.activate(followDeck)
        }

        /// Hides the pane and holds it at its present size. A hidden pane is brought to the
        /// deck's size when it is next shown, so resizing the window lays out one pane and not
        /// all of them.
        @MainActor
        func park() {
            host.isHidden = true
            keepSize[0].constant = host.frame.width
            keepSize[1].constant = host.frame.height
            NSLayoutConstraint.deactivate(followDeck)
            NSLayoutConstraint.activate(keepSize)
        }
    }

    // MARK: Building unvisited panes ahead of time

    private var nextPaneToWarmUp: Pane? {
        warmUpOrder.first { slots[$0] == nil }
    }

    private func scheduleWarmUp(after delay: TimeInterval) {
        guard !isWarmUpScheduled, nextPaneToWarmUp != nil else { return }
        isWarmUpScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.isWarmUpScheduled = false
            self.warmUpNextPane()
        }
    }

    private func warmUpNextPane() {
        // Stops when the window has gone; `viewDidMoveToWindow` starts it again.
        guard let window, window.isVisible, let pane = nextPaneToWarmUp else { return }

        // Building a pane holds the main thread for tens of milliseconds. Wait out a drag or a
        // press rather than stall it.
        guard NSEvent.pressedMouseButtons == 0 else {
            scheduleWarmUp(after: warmUpGap)
            return
        }

        // Let the pane be laid out and drawn once, invisible and behind the one on screen, then
        // hide it again unless it has been selected in the meantime.
        let slot = slot(for: pane)
        slot.fill()
        slot.host.alphaValue = 0
        slot.host.isHidden = false
        layOutPanes()

        DispatchQueue.main.asyncAfter(deadline: .now() + warmUpDrawTime) { [weak self] in
            guard let self else { return }
            if self.shown != pane {
                slot.park()
            }
            slot.host.alphaValue = 1
            self.scheduleWarmUp(after: self.warmUpGap)
        }
    }
}

/// Whether one pane of a `PaneDeck` is on screen. The deck owns one per pane.
@MainActor
@Observable
final class PaneVisibility {
    /// Not observed on purpose: a pane leaving the screen must not make its parts re-evaluate.
    @ObservationIgnored fileprivate(set) var isOnScreen = false

    /// Goes up each time the pane comes back on screen. A part that fell behind while the pane
    /// was away reads this, which is what gets it re-evaluated on return.
    fileprivate(set) var returnCount = 0

    fileprivate func setOnScreen(_ onScreen: Bool) {
        guard onScreen != isOnScreen else { return }
        isOnScreen = onScreen
        if onScreen {
            returnCount += 1
        }
    }
}

/// A part of a pane that reads the model.
///
/// `content` runs in this view's own body, so the model properties it reads are tracked for this
/// part alone: when one of them changes, this part is re-evaluated and the rest of the pane is not.
///
/// A part that shows telemetry, which changes every few seconds, is created with
/// `updates: .whileOnScreen`. While a `PaneDeck` keeps its pane off screen, such a part stops
/// following the model: the first change it would have reacted to makes it wait instead. It goes
/// on showing what it last built and reads nothing, so later changes do not reach it. When the
/// pane is shown again the parts that waited catch up, and the ones nothing happened to are left
/// alone.
///
/// Other parts keep following the model off screen. What they show changes rarely (a setting, or
/// data that arrives once after the pane was visited), and applying that in the background is
/// better than leaving it for the moment the user switches back.
///
/// Read the model directly inside `content`. A closure that SwiftUI calls later (the content of a
/// `GeometryReader`, `ForEach` or `DisclosureGroup`) should use values read beforehand. If it
/// reads the model itself it still shows the right thing, but a paused part would then go on
/// following the model through that closure.
struct PaneScope<Content: View>: View {
    enum Updates {
        /// Follow the model whether or not the pane is on screen.
        case always
        /// Follow the model only while the pane is on screen, and catch up when it returns.
        case whileOnScreen
    }

    @Environment(PaneVisibility.self) private var visibility: PaneVisibility?
    @State private var lastBuilt = LastBuilt()
    private let updates: Updates
    private let content: () -> Content

    init(updates: Updates = .always, @ViewBuilder content: @escaping () -> Content) {
        self.updates = updates
        self.content = content
    }

    var body: Content {
        if updates == .whileOnScreen, let visibility, !visibility.isOnScreen, let kept = lastBuilt.content {
            _ = visibility.returnCount
            return kept
        }
        let built = content()
        lastBuilt.content = built
        return built
    }

    /// Holds what the part showed last. A class, so that storing into it from `body` is not a
    /// state change.
    private final class LastBuilt {
        var content: Content?
    }
}
