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
/// What a kept pane costs is memory, and most of that is the bitmaps its layers have drawn (about
/// 20 MB for one Studio pane). A pane gives those back when it is hidden and draws them again when
/// it is shown, which takes a few milliseconds. See `Slot.releaseDrawnContents`.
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
    /// How long after a pane is shown its redrawn layers are checked.
    private let redrawCheckDelay: TimeInterval = 0.2

    func show(_ pane: Pane) {
        guard pane != shown else { return }
        let incoming = slot(for: pane)
        if let shown, let outgoing = slots[shown] {
            if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: outgoing.host) {
                window?.makeFirstResponder(nil)
            }
            outgoing.park()
            outgoing.visibility.setOnScreen(false)
        }
        incoming.fill()
        let redrawn = incoming.redrawReleasedContents()
        incoming.host.alphaValue = 1
        incoming.host.isHidden = false
        incoming.visibility.setOnScreen(true)
        layOutPanes()
        shown = pane
        confirmRedraw(of: redrawn, in: pane, slot: incoming)
        scheduleWarmUp(after: warmUpDelay)
    }

    /// Checks that the layers of a pane that was just shown have all drawn themselves again.
    ///
    /// Releasing a hidden pane's drawn contents relies on a layer drawing itself again when asked,
    /// which the layers SwiftUI and AppKit use do. This is the safety net for a system where one
    /// does not: the pane is built again from scratch, so it cannot stay on screen with a blank
    /// patch, and that kind of layer is left alone from then on.
    private func confirmRedraw(of layers: [CALayer], in pane: Pane, slot: Slot) {
        guard !layers.isEmpty else { return }
        let parkCount = slot.parkCount
        // Layers draw when the run-loop turn ends, so look after that, not straight away.
        DispatchQueue.main.asyncAfter(deadline: .now() + redrawCheckDelay) { [weak self] in
            // A pane hidden again in the meantime has released its contents once more.
            // macOS does not redraw layers of an occluded or minimized window, so skip checking.
            guard let self,
                  let window = self.window,
                  window.isVisible,
                  !window.isMiniaturized,
                  window.occlusionState.contains(.visible),
                  self.shown == pane,
                  self.slots[pane] === slot,
                  slot.parkCount == parkCount else { return }
            let blank = layers.filter { DrawnLayerContents.isMissing(from: $0, in: slot.host.layer) }
            guard !blank.isEmpty else { return }
            DrawnLayerContents.keep(blank)
            self.rebuild(pane)
        }
    }

    /// Throws a pane's hosting view away and, if the pane is the one on screen, builds it again.
    private func rebuild(_ pane: Pane) {
        guard let slot = slots.removeValue(forKey: pane) else { return }
        slot.host.removeFromSuperview()
        if shown == pane {
            shown = nil
            show(pane)
        }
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
        /// How many times the pane has been hidden.
        private(set) var parkCount = 0
        private let followDeck: [NSLayoutConstraint]
        private let keepSize: [NSLayoutConstraint]
        /// The layers whose drawn contents were released when the pane was last hidden.
        private var released: [WeakLayer] = []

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
            parkCount += 1
            keepSize[0].constant = host.frame.width
            keepSize[1].constant = host.frame.height
            NSLayoutConstraint.deactivate(followDeck)
            NSLayoutConstraint.activate(keepSize)
            releaseDrawnContents()
        }

        /// Frees the bitmaps the hidden pane's layers have drawn into.
        ///
        /// Only contents a layer drew itself are released, because the layer can draw those again.
        /// Contents that were handed to a layer ready-made (an image, say) are left in place.
        @MainActor
        private func releaseDrawnContents() {
            guard let root = host.layer else { return }
            var pending = [root]
            while let layer = pending.popLast() {
                if let contents = layer.contents, DrawnLayerContents.canRelease(contents, of: layer) {
                    layer.contents = nil
                    released.append(WeakLayer(layer: layer))
                }
                pending.append(contentsOf: layer.sublayers ?? [])
            }
        }

        /// Asks the layers emptied by `releaseDrawnContents` to draw again, and returns them.
        @MainActor
        func redrawReleasedContents() -> [CALayer] {
            let layers = released.compactMap(\.layer)
            released.removeAll()
            for layer in layers {
                layer.setNeedsDisplay()
                if let view = layer.delegate as? NSView {
                    view.needsDisplay = true
                }
            }
            return layers
        }
    }

    private struct WeakLayer {
        weak var layer: CALayer?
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
            if self.slots[pane] === slot {
                if self.shown != pane && !slot.host.isHidden {
                    slot.park()
                }
                slot.host.alphaValue = 1
            }
            self.scheduleWarmUp(after: self.warmUpGap)
        }
    }
}

/// Which layer contents a hidden pane may give back.
@MainActor
private enum DrawnLayerContents {
    /// The kind of object a layer holds after drawing itself: Core Animation's backing store.
    private static var backingStoreType: CFTypeID?
    /// Layer classes that were once found not to draw again when asked. Never released again.
    private static var keptClasses: Set<ObjectIdentifier> = []

    static func canRelease(_ contents: Any, of layer: CALayer) -> Bool {
        guard !keptClasses.contains(ObjectIdentifier(type(of: layer))) else { return false }
        let type = CFGetTypeID(contents as CFTypeRef)
        if let backingStoreType {
            return type == backingStoreType
        }
        guard (CFCopyTypeIDDescription(type) as String?) == "CABackingStore" else { return false }
        backingStoreType = type
        return true
    }

    /// Whether a layer that was asked to draw again is visible inside the pane, has an area,
    /// and is still empty.
    static func isMissing(from layer: CALayer, in root: CALayer?) -> Bool {
        guard let root, layer.contents == nil, !layer.bounds.isEmpty else { return false }
        var visibleRect = layer.bounds
        var current: CALayer? = layer
        while let ancestor = current {
            if ancestor.isHidden || ancestor.opacity <= 0.001 { return false }
            if ancestor.masksToBounds {
                let clipped = visibleRect.intersection(ancestor.bounds)
                if clipped.isNull || clipped.isEmpty { return false }
                visibleRect = clipped
            }
            if ancestor === root {
                let inRoot = visibleRect.intersection(root.bounds)
                return !inRoot.isNull && !inRoot.isEmpty
            }
            guard let parent = ancestor.superlayer else { return false }
            visibleRect = parent.convert(visibleRect, from: ancestor)
            current = parent
        }
        return false
    }

    static func keep(_ layers: [CALayer]) {
        for layer in layers {
            keptClasses.insert(ObjectIdentifier(type(of: layer)))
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
/// following the model through that closure. The same goes for a container view that keeps its
/// content as a closure and calls it in its own body: have it build the content when it is
/// created instead, as `InstrumentCard` does.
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
