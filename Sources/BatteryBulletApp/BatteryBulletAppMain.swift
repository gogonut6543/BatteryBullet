import Foundation
import Darwin
import SwiftUI
import AppKit
import QuartzCore
import BatteryBulletCore

// MARK: - Launch Arguments Configuration

struct AppLaunchOptions {
    var openDashboardOnLaunch: Bool = false
    var closeDashboardAfterSeconds: Double? = nil
    /// Diagnostics: with `--close-dashboard-after`, reopen and close the Dashboard this many times
    /// in one process, so memory can be compared after the 1st and the Nth cycle (leak check).
    var dashboardCycles: Int = 1
    /// Diagnostics: with `--open-dashboard`, step through every pane this many times, one pane per
    /// second, so the cost of switching panes can be sampled without a person clicking.
    var paneTourRounds: Int = 0
    var initialTab: DashboardTab? = nil
    var initialTheme: AppTheme? = nil
    var demoMode: Bool = false
    var renderSnapshotsDir: String? = nil

    static let current: AppLaunchOptions = {
        var opts = AppLaunchOptions()
        let args = CommandLine.arguments
        var i = 1
        while i < args.count {
            let arg = args[i]
            switch arg {
            case "--open-dashboard":
                opts.openDashboardOnLaunch = true
            case "--demo-mode":
                opts.demoMode = true
            case "--close-dashboard-after":
                if i + 1 < args.count, let secs = Double(args[i + 1]), secs > 0 {
                    opts.closeDashboardAfterSeconds = secs
                    i += 1
                }
            case "--dashboard-cycles":
                if i + 1 < args.count, let count = Int(args[i + 1]), count > 0 {
                    opts.dashboardCycles = min(count, 200)
                    i += 1
                }
            case "--pane-tour":
                if i + 1 < args.count, let rounds = Int(args[i + 1]), rounds > 0 {
                    opts.paneTourRounds = min(rounds, 50)
                    i += 1
                }
            case "--tab":
                if i + 1 < args.count, let tab = DashboardTab.fromCLIArg(args[i + 1]) {
                    opts.initialTab = tab
                    i += 1
                }
            case "--theme":
                if i + 1 < args.count, let theme = parseTheme(args[i + 1]) {
                    opts.initialTheme = theme
                    i += 1
                }
            case "--render-snapshots":
                if i + 1 < args.count, !args[i + 1].isEmpty {
                    opts.renderSnapshotsDir = args[i + 1]
                    i += 1
                }
            default:
                if arg.hasPrefix("--tab="),
                   let tab = DashboardTab.fromCLIArg(String(arg.dropFirst(6))) {
                    opts.initialTab = tab
                } else if arg.hasPrefix("--theme="),
                          let theme = parseTheme(String(arg.dropFirst(8))) {
                    opts.initialTheme = theme
                } else if arg.hasPrefix("--render-snapshots=") {
                    let dir = String(arg.dropFirst(19))
                    if !dir.isEmpty {
                        opts.renderSnapshotsDir = dir
                    }
                } else if arg.hasPrefix("--close-dashboard-after="),
                          let secs = Double(String(arg.dropFirst(24))), secs > 0 {
                    opts.closeDashboardAfterSeconds = secs
                } else if arg.hasPrefix("--dashboard-cycles="),
                          let count = Int(String(arg.dropFirst(19))), count > 0 {
                    opts.dashboardCycles = min(count, 200)
                } else if arg.hasPrefix("--pane-tour="),
                          let rounds = Int(String(arg.dropFirst(12))), rounds > 0 {
                    opts.paneTourRounds = min(rounds, 50)
                }
            }
            i += 1
        }
        return opts
    }()

    private static func parseTheme(_ raw: String) -> AppTheme? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "system", "systemsettings", "native", "apple":
            return .systemSettings
        case "studio", "studioinstrument", "instrument", "console":
            return .studioInstrument
        default:
            return nil
        }
    }
}

// MARK: - Program Entry Point (Supports headless --render-snapshots & full SwiftUI App)

@main
enum BatteryBulletEntry {
    @MainActor
    static func main() {
        let options = AppLaunchOptions.current
        if let snapshotDir = options.renderSnapshotsDir {
            do {
                try SnapshotRenderer.renderAll(
                    to: snapshotDir,
                    forceDemoMode: options.demoMode,
                    themeFilter: options.initialTheme
                )
                exit(0)
            } catch {
                fputs("Snapshot render failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        BatteryBulletSwiftUIApp.main()
    }
}

// MARK: - AppKit Delegate (Owns the Dashboard NSWindow Directly for 100% Real Deallocation on Close)

@MainActor
final class BatteryBulletAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var viewModel: BatteryBulletViewModel?

    /// Managed directly in AppKit instead of a SwiftUI `Window` scene.
    /// SwiftUI `Window` scenes retain a hidden `NSWindow` + `NSHostingView` + Metal/CA layers
    /// forever after closing (~55 MB); nil-ing `dashboardWindow` and its hosting controller
    /// genuinely destroys the window and reclaims GPU + heap memory back to baseline.
    private var dashboardWindow: NSWindow?
    private var lastDashboardOrigin: NSPoint?

    private var didFinishLaunching: Bool = false
    private var didRegisterStartupServices: Bool = false
    private var didOpenLaunchDashboard: Bool = false
    private var remainingDashboardCycles: Int = max(0, AppLaunchOptions.current.dashboardCycles - 1)
    private var isClosingDashboard: Bool = false
    private var closeGeneration: Int = 0

    func bindStartup(viewModel: BatteryBulletViewModel) {
        self.viewModel = viewModel
        viewModel.onOpenDashboardRequested = { [weak self] in
            self?.openAndFocusDashboard()
        }
        if didFinishLaunching {
            performStartupWorkIfReady()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        if AppLaunchOptions.current.openDashboardOnLaunch {
            NSApp.setActivationPolicy(.regular)
        } else {
            NSApp.setActivationPolicy(.accessory)
        }
        performStartupWorkIfReady()
    }

    private func performStartupWorkIfReady() {
        guard didFinishLaunching, let vm = viewModel else { return }

        if !didRegisterStartupServices {
            didRegisterStartupServices = true
            if vm.hudHotkeyEnabled {
                FloatingHUDController.shared.registerGlobalHotkey { [weak vm] in
                    vm?.toggleFloatingHUD()
                }
            }
            if vm.notificationPrefs.enabled {
                SmartNotificationManager.shared.requestAuthorizationIfNeeded()
            }
        }

        let opts = AppLaunchOptions.current
        if opts.openDashboardOnLaunch && !didOpenLaunchDashboard {
            didOpenLaunchDashboard = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.openAndFocusDashboard()
                self?.scheduleAutoCloseIfRequested()
                self?.startPaneTourIfRequested()
            }
        }
    }

    /// Steps through the dashboard panes once a second (diagnostics, see `--pane-tour`).
    private func startPaneTourIfRequested() {
        let rounds = AppLaunchOptions.current.paneTourRounds
        guard rounds > 0 else { return }
        // A tour started from a shell opens behind the app that launched it, and macOS neither
        // draws nor refreshes a covered window. Keep it above other windows while it is timed.
        dashboardWindow?.level = .floating
        dashboardWindow?.orderFrontRegardless()
        let baseOrder: [DashboardTab] = [.charge, .power, .profiles, .longevity, .system]
        let order: [DashboardTab]
        if let current = viewModel?.selectedTab, let idx = baseOrder.firstIndex(of: current) {
            let next = (idx + 1) % baseOrder.count
            order = Array(baseOrder[next...] + baseOrder[..<next])
        } else {
            order = baseOrder
        }
        paneTourStep(order: order, index: 0, remaining: rounds * order.count, delay: 3.0)
    }

    private func paneTourStep(order: [DashboardTab], index: Int, remaining: Int, delay: TimeInterval) {
        guard remaining > 0 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.dashboardWindow?.level = .normal
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.dashboardWindow != nil else { return }
            let tab = order[index % order.count]
            let started = CACurrentMediaTime()
            self.viewModel?.setActiveDashboardTab(tab)
            self.logPaneSwitchTime(since: started, label: tab.title)
            self.paneTourStep(order: order, index: index + 1, remaining: remaining - 1, delay: 1.0)
        }
    }

    func openAndFocusDashboard() {
        guard let vm = viewModel else { return }
        isClosingDashboard = false
        closeGeneration += 1
        NSApp.setActivationPolicy(.regular)

        if let existing = dashboardWindow {
            applyWindowChrome(to: existing, for: vm.appTheme, resizeIfNeeded: false)
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            vm.setDashboardVisible(true)
            return
        }

        let theme = vm.appTheme
        let initialSize = defaultSize(for: theme)
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: initialSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.title = "BatteryBullet"
        window.identifier = NSUserInterfaceItemIdentifier("com.batterybullet.dashboard")
        window.isReleasedWhenClosed = false // Managed deterministically by `self.dashboardWindow = nil`
        window.minSize = minSize(for: theme)
        window.collectionBehavior = [.managed, .participatesInCycle]
        window.delegate = self

        let hosting = NSHostingController(rootView: DashboardRootContentView(vm: vm, appDelegate: self))
        window.contentViewController = hosting
        applyWindowChrome(to: window, for: theme, resizeIfNeeded: false)

        if let savedOrigin = lastDashboardOrigin, isOriginOnAnyScreen(savedOrigin, size: initialSize) {
            window.setFrameOrigin(savedOrigin)
        } else {
            window.center()
        }

        self.dashboardWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        vm.setDashboardVisible(true)
    }

    private func scheduleAutoCloseIfRequested() {
        guard let delay = AppLaunchOptions.current.closeDashboardAfterSeconds else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.closeDashboardWindow()
            guard self.remainingDashboardCycles > 0 else { return }
            self.remainingDashboardCycles -= 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
                self?.openAndFocusDashboard()
                self?.scheduleAutoCloseIfRequested()
            }
        }
    }

    /// Prints how long the main thread stayed busy drawing a pane switch that began at `started`.
    /// SwiftUI updates, lays out and commits a frame at the end of a run-loop turn, so the end of
    /// the first turn is when the new pane is on screen.
    private func logPaneSwitchTime(since started: CFTimeInterval, label: String) {
        var observer: CFRunLoopObserver?
        observer = CFRunLoopObserverCreateWithHandler(
            kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max
        ) { [weak self] _, _ in
            let elapsed = (CACurrentMediaTime() - started) * 1000
            // macOS does not draw a window that other windows cover, so say when that happened:
            // such a time leaves out the drawing and is not comparable with a visible one.
            let isOnScreen = self?.dashboardWindow?.occlusionState.contains(.visible) ?? false
            let note = isOnScreen ? "" : " (window covered, drawing not included)"
            fputs(String(format: "pane-tour: %@ drawn in %.0f ms%@\n", label, elapsed, note), stderr)
            observer = nil
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    func closeDashboardWindow() {
        guard let win = dashboardWindow else { return }
        win.level = .normal
        isClosingDashboard = true
        win.close()
        isClosingDashboard = false
    }

    func applyWindowChrome(for theme: AppTheme, resizeIfNeeded: Bool = true) {
        guard let window = dashboardWindow else { return }
        applyWindowChrome(to: window, for: theme, resizeIfNeeded: resizeIfNeeded)
    }

    private func defaultSize(for theme: AppTheme) -> NSSize {
        switch theme {
        case .systemSettings:
            return NSSize(width: 780, height: 620)
        case .studioInstrument:
            return NSSize(width: 1120, height: 780)
        }
    }

    private func minSize(for theme: AppTheme) -> NSSize {
        switch theme {
        case .systemSettings:
            return NSSize(width: 740, height: 560)
        case .studioInstrument:
            return NSSize(width: 960, height: 640)
        }
    }

    private func applyWindowChrome(to window: NSWindow, for theme: AppTheme, resizeIfNeeded: Bool) {
        window.minSize = minSize(for: theme)
        switch theme {
        case .systemSettings:
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.isMovableByWindowBackground = false
            window.toolbarStyle = .unified
            if resizeIfNeeded && window.frame.width > 920 {
                resizeWindow(window, to: defaultSize(for: .systemSettings))
            }
        case .studioInstrument:
            window.toolbar = nil
            window.toolbarStyle = .automatic
            window.title = "BatteryBullet"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            if resizeIfNeeded && window.frame.width < 940 {
                resizeWindow(window, to: defaultSize(for: .studioInstrument))
            }
        }
    }

    private func resizeWindow(_ window: NSWindow, to size: NSSize) {
        var frame = window.frame
        let dy = size.height - frame.size.height
        frame.origin.y -= dy
        frame.size = size
        window.setFrame(frame, display: true, animate: true)
    }

    private func isOriginOnAnyScreen(_ origin: NSPoint, size: NSSize) -> Bool {
        let rect = NSRect(origin: origin, size: size)
        return NSScreen.screens.contains { $0.visibleFrame.intersects(rect) }
    }

    // MARK: - NSWindowDelegate (True Window Destruction + Graphics & Heap Reclamation)

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === dashboardWindow else { return }
        isClosingDashboard = true
        closeGeneration += 1
        let generation = closeGeneration
        lastDashboardOrigin = closing.frame.origin

        // 1. Detach delegate and destroy NSHostingController + SwiftUI view graph + Metal layers immediately
        closing.delegate = nil
        closing.contentViewController = nil
        closing.contentView = nil
        closing.orderOut(nil)
        self.dashboardWindow = nil

        // 2. Slow polling & drop dashboard-only VM buffers
        viewModel?.setDashboardVisible(false)
        isClosingDashboard = false

        // 3. Return to menu-bar-only activation policy & return freed heap pages to macOS
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.closeGeneration == generation, self.dashboardWindow == nil else { return }
            NSApp.setActivationPolicy(.accessory)
            autoreleasepool {
                URLCache.shared.removeAllCachedResponses()
                malloc_zone_pressure_relief(nil, 0)
            }
        }
        // Second purge pass after AppKit/CoreAnimation finishes asynchronous deferred frees
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.closeGeneration == generation, self.dashboardWindow == nil else { return }
            autoreleasepool {
                _ = malloc_zone_pressure_relief(nil, 0)
            }
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        viewModel?.setDashboardVisible(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        viewModel?.setDashboardVisible(true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard !isClosingDashboard, let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        viewModel?.setDashboardVisible(true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard !isClosingDashboard, let win = notification.object as? NSWindow, win === dashboardWindow else { return }
        let isVisible = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
        viewModel?.setDashboardVisible(isVisible)
    }

    // MARK: - App Lifecycle & Deep Links

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openAndFocusDashboard()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        FloatingHUDController.shared.unregisterGlobalHotkey()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            viewModel?.handleIncomingURL(url)
        }
    }
}

// MARK: - Main SwiftUI App Scene (MenuBarExtra Only — Dashboard Window Managed by AppKit for Zero Retained Window)

struct BatteryBulletSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(BatteryBulletAppDelegate.self) private var appDelegate
    @State private var vm: BatteryBulletViewModel

    init() {
        let opts = AppLaunchOptions.current
        let resolvedTheme: AppTheme = opts.initialTheme
            ?? UserDefaults.standard.string(forKey: "BatteryBullet.appTheme").flatMap(AppTheme.init(rawValue:))
            ?? .systemSettings
        let defaultTab: DashboardTab = opts.initialTab ?? (resolvedTheme == .systemSettings ? .charge : .power)

        _vm = State(initialValue: BatteryBulletViewModel(
            demoMode: opts.demoMode,
            initialTab: defaultTab,
            startPolling: true,
            initialTheme: opts.initialTheme
        ))
    }

    var body: some Scene {
        let _ = bindStartupIfNeeded()

        // Dynamic Native Menu Bar Extra (.window style). No persistent SwiftUI Window scene!
        MenuBarExtra {
            MenuBarPopoverContainer(vm: vm, appDelegate: appDelegate)
        } label: {
            MenuBarStatusLabel(
                vm: vm,
                style: vm.menuBarStyle,
                snapshot: vm.snapshot,
                controlState: vm.effectiveControlState
            )
            .onAppear {
                if appDelegate.viewModel !== vm {
                    appDelegate.bindStartup(viewModel: vm)
                }
            }
        }
        .menuBarExtraStyle(.window)
    }

    @MainActor
    private func bindStartupIfNeeded() {
        guard appDelegate.viewModel !== vm else { return }
        DispatchQueue.main.async { [appDelegate, vm] in
            appDelegate.bindStartup(viewModel: vm)
        }
    }
}

/// The menu bar item.
///
/// It depends on the three values it shows in two ways: they are passed in from the scene body,
/// as they always were, and its own body reads them from the model. A menu bar label is redrawn
/// either when the scene body that builds it is re-evaluated or when the label's own body is, and
/// the item has to stay current in both cases.
private struct MenuBarStatusLabel: View {
    let vm: BatteryBulletViewModel
    let style: MenuBarStyle
    let snapshot: BatteryTelemetrySnapshot
    let controlState: DaemonControlState

    var body: some View {
        MenuBarLabelView(
            style: vm.menuBarStyle,
            snapshot: vm.snapshot,
            controlState: vm.effectiveControlState,
            isPreview: false
        )
    }
}

/// Root view hosted inside our AppKit-owned Dashboard `NSWindow`.
/// Destroyed completely (along with its `NSHostingController`) on close.
private struct DashboardRootContentView: View {
    let vm: BatteryBulletViewModel
    let appDelegate: BatteryBulletAppDelegate

    var body: some View {
        Group {
            if vm.appTheme == .systemSettings {
                SystemSettingsWindowView(vm: vm)
            } else {
                DashboardWindowView(vm: vm)
            }
        }
        .onOpenURL { url in
            vm.handleIncomingURL(url)
        }
        .onChange(of: vm.appTheme) { _, newTheme in
            appDelegate.applyWindowChrome(for: newTheme, resizeIfNeeded: true)
        }
    }
}

/// Helper container inside MenuBarExtra switching live between Control Center & Studio Instrument popovers.
private struct MenuBarPopoverContainer: View {
    let vm: BatteryBulletViewModel
    let appDelegate: BatteryBulletAppDelegate

    var body: some View {
        Group {
            if vm.appTheme == .systemSettings {
                SystemSettingsPopoverView(vm: vm, onOpenDashboard: openDashboard)
            } else {
                MenuBarPopoverView(vm: vm, onOpenDashboard: openDashboard)
            }
        }
        .onAppear {
            appDelegate.bindStartup(viewModel: vm)
        }
        .onOpenURL { url in
            vm.handleIncomingURL(url)
        }
    }

    private func openDashboard() {
        appDelegate.openAndFocusDashboard()
    }
}
