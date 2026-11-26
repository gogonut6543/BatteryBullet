import Foundation
import SwiftUI
import AppKit
import BatteryBulletCore

// MARK: - Launch Arguments Configuration

struct AppLaunchOptions {
    var openDashboardOnLaunch: Bool = false
    var closeDashboardAfterSeconds: Double? = nil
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
                if i + 1 < args.count {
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
                    opts.renderSnapshotsDir = String(arg.dropFirst(19))
                } else if arg.hasPrefix("--close-dashboard-after="),
                          let secs = Double(String(arg.dropFirst(24))), secs > 0 {
                    opts.closeDashboardAfterSeconds = secs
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

// MARK: - Forwarding NSWindowDelegate Proxy (Preserves SwiftUI Window Delegate + Tracks Close & Occlusion)

@MainActor
private final class DashboardWindowDelegateProxy: NSObject, NSWindowDelegate {
    weak var originalDelegate: NSWindowDelegate?
    var onVisibilityChange: ((Bool) -> Void)?
    var onWillClose: (() -> Void)?

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }

    func windowWillClose(_ notification: Notification) {
        originalDelegate?.windowWillClose?(notification)
        onWillClose?()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        originalDelegate?.windowDidMiniaturize?(notification)
        onVisibilityChange?(false)
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        originalDelegate?.windowDidDeminiaturize?(notification)
        onVisibilityChange?(true)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        originalDelegate?.windowDidBecomeKey?(notification)
        onVisibilityChange?(true)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        originalDelegate?.windowDidChangeOcclusionState?(notification)
        guard let win = notification.object as? NSWindow else { return }
        let isVisible = win.isVisible && !win.isMiniaturized && win.occlusionState.contains(.visible)
        onVisibilityChange?(isVisible)
    }
}

/// Invisible zero-footprint NSViewRepresentable that attaches `DashboardWindowDelegateProxy` to the hosting `NSWindow`.
private struct DashboardWindowLifecycleBridge: NSViewRepresentable {
    let appDelegate: BatteryBulletAppDelegate
    let onVisibilityChange: (Bool) -> Void
    let onWillClose: () -> Void

    func makeNSView(context: Context) -> LifecycleAnchorNSView {
        let view = LifecycleAnchorNSView()
        view.attachHandler = { [weak appDelegate] window in
            appDelegate?.attachDashboardDelegate(
                to: window,
                onVisibilityChange: onVisibilityChange,
                onWillClose: onWillClose
            )
        }
        return view
    }

    func updateNSView(_ nsView: LifecycleAnchorNSView, context: Context) {
        if let window = nsView.window {
            appDelegate.attachDashboardDelegate(
                to: window,
                onVisibilityChange: onVisibilityChange,
                onWillClose: onWillClose
            )
        }
    }

    final class LifecycleAnchorNSView: NSView {
        var attachHandler: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                attachHandler?(window)
            }
        }
    }
}

// MARK: - AppKit Delegate (Activation Policy + URL Scheme + Global HUD Hotkey + Window Lifecycle)

@MainActor
final class BatteryBulletAppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    weak var viewModel: BatteryBulletViewModel?
    var openDashboardAction: (() -> Void)?
    var dismissDashboardAction: (() -> Void)?

    /// Controls mounting of the main window content inside SwiftUI's `Window` scene so closing
    /// the window tears down all Swift Charts / Metal backing layers immediately!
    @Published var isDashboardContentMounted: Bool = AppLaunchOptions.current.openDashboardOnLaunch

    private var didFinishLaunching: Bool = false
    private var didRegisterStartupServices: Bool = false
    private var didOpenLaunchDashboard: Bool = false
    private var didScheduleAutoClose: Bool = false
    private var isClosingDashboard: Bool = false
    private var dashboardProxy: DashboardWindowDelegateProxy?
    private weak var observedDashboardWindow: NSWindow?

    func bindStartup(
        viewModel: BatteryBulletViewModel,
        openDashboard: @escaping @MainActor () -> Void,
        dismissDashboard: @escaping @MainActor () -> Void
    ) {
        self.viewModel = viewModel
        self.openDashboardAction = openDashboard
        self.dismissDashboardAction = dismissDashboard
        viewModel.onOpenDashboardRequested = { [weak self] in
            self?.openAndFocusDashboard()
        }
        if didFinishLaunching {
            performStartupWorkIfReady()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        didFinishLaunching = true
        let opts = AppLaunchOptions.current
        if opts.openDashboardOnLaunch {
            isDashboardContentMounted = true
            NSApp.setActivationPolicy(.regular)
        } else {
            isDashboardContentMounted = false
            NSApp.setActivationPolicy(.accessory)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )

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
        if opts.openDashboardOnLaunch && !didOpenLaunchDashboard, openDashboardAction != nil {
            didOpenLaunchDashboard = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.openAndFocusDashboard()
                self?.scheduleAutoCloseIfRequested()
            }
        }
    }

    func openAndFocusDashboard() {
        isClosingDashboard = false
        isDashboardContentMounted = true
        NSApp.setActivationPolicy(.regular)
        openDashboardAction?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.bringDashboardToFront()
        }
    }

    private func scheduleAutoCloseIfRequested() {
        guard !didScheduleAutoClose, let delay = AppLaunchOptions.current.closeDashboardAfterSeconds else { return }
        didScheduleAutoClose = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.closeDashboardWindow()
        }
    }

    func closeDashboardWindow() {
        isClosingDashboard = true
        dismissDashboardAction?()
        for win in NSApp.windows where isDashboardWindow(win) {
            win.close()
        }
        if let win = observedDashboardWindow, win.isVisible {
            win.close()
        }
        handleDashboardClosed()
    }

    func applicationWillTerminate(_ notification: Notification) {
        FloatingHUDController.shared.unregisterGlobalHotkey()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            viewModel?.handleIncomingURL(url)
        }
    }

    func attachDashboardDelegate(
        to window: NSWindow,
        onVisibilityChange: @escaping (Bool) -> Void,
        onWillClose: @escaping () -> Void
    ) {
        if observedDashboardWindow === window, let proxy = dashboardProxy {
            proxy.onVisibilityChange = onVisibilityChange
            proxy.onWillClose = onWillClose
            return
        }

        let proxy = DashboardWindowDelegateProxy()
        if let existing = window.delegate, existing !== proxy {
            proxy.originalDelegate = existing
        }
        proxy.onVisibilityChange = onVisibilityChange
        proxy.onWillClose = onWillClose
        window.delegate = proxy
        self.dashboardProxy = proxy
        self.observedDashboardWindow = window

        if let theme = viewModel?.appTheme {
            applyWindowChrome(to: window, for: theme, resizeIfNeeded: false)
        }
    }

    func applyWindowChrome(for theme: AppTheme, resizeIfNeeded: Bool = true) {
        for window in NSApp.windows where isDashboardWindow(window) {
            applyWindowChrome(to: window, for: theme, resizeIfNeeded: resizeIfNeeded)
        }
    }

    private func applyWindowChrome(to window: NSWindow, for theme: AppTheme, resizeIfNeeded: Bool) {
        switch theme {
        case .systemSettings:
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.isMovableByWindowBackground = false
            window.toolbarStyle = .unified
            if resizeIfNeeded {
                let target = NSSize(width: 780, height: 620)
                if window.frame.width > 920 {
                    resizeWindow(window, to: target)
                }
            }
        case .studioInstrument:
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            if resizeIfNeeded {
                let target = NSSize(width: 1120, height: 780)
                if window.frame.width < 940 {
                    resizeWindow(window, to: target)
                }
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

    func bringDashboardToFront() {
        isDashboardContentMounted = true
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        let theme = viewModel?.appTheme ?? .systemSettings
        for window in NSApp.windows where isDashboardWindow(window) {
            applyWindowChrome(to: window, for: theme, resizeIfNeeded: false)
            window.makeKeyAndOrderFront(nil)
        }
        viewModel?.setDashboardVisible(true)
    }

    func handleDashboardVisibilityChange(_ visible: Bool) {
        if visible && isClosingDashboard {
            return
        }
        if visible && !isDashboardContentMounted {
            isDashboardContentMounted = true
        }
        viewModel?.setDashboardVisible(visible)
    }

    func handleDashboardClosed(closingWindow: NSWindow? = nil) {
        isClosingDashboard = true
        isDashboardContentMounted = false
        viewModel?.setDashboardVisible(false)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            let hasVisibleMainWindow = NSApp.windows.contains { win in
                win != closingWindow && win.isVisible && self.isDashboardWindow(win)
            }
            if !hasVisibleMainWindow {
                self.isClosingDashboard = false
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, isDashboardWindow(closing) else { return }
        handleDashboardClosed(closingWindow: closing)
    }

    private func isDashboardWindow(_ window: NSWindow) -> Bool {
        if window.title == "BatteryBullet" { return true }
        if let raw = window.identifier?.rawValue, raw.localizedCaseInsensitiveContains("dashboard") {
            return true
        }
        return false
    }
}

// MARK: - Main SwiftUI App Scene

struct BatteryBulletSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(BatteryBulletAppDelegate.self) private var appDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @StateObject private var vm: BatteryBulletViewModel

    init() {
        let opts = AppLaunchOptions.current
        let resolvedTheme: AppTheme = opts.initialTheme
            ?? UserDefaults.standard.string(forKey: "BatteryBullet.appTheme").flatMap(AppTheme.init(rawValue:))
            ?? .systemSettings
        let defaultTab: DashboardTab = opts.initialTab ?? (resolvedTheme == .systemSettings ? .charge : .power)

        _vm = StateObject(wrappedValue: BatteryBulletViewModel(
            demoMode: opts.demoMode,
            initialTab: defaultTab,
            startPolling: true,
            initialTheme: opts.initialTheme
        ))
    }

    var body: some Scene {
        let openDashboard: @MainActor () -> Void = { [openWindow] in
            openWindow(id: "dashboard")
        }
        let dismissDashboard: @MainActor () -> Void = { [dismissWindow] in
            dismissWindow(id: "dashboard")
        }
        let _ = DispatchQueue.main.async { [appDelegate, vm] in
            appDelegate.bindStartup(
                viewModel: vm,
                openDashboard: openDashboard,
                dismissDashboard: dismissDashboard
            )
        }

        // 1. Dynamic Native Menu Bar Extra (.window style)
        MenuBarExtra {
            MenuBarPopoverContainer(vm: vm, appDelegate: appDelegate)
        } label: {
            MenuBarLabelView(
                style: vm.menuBarStyle,
                snapshot: vm.snapshot,
                controlState: vm.effectiveControlState,
                isPreview: false
            )
            .onAppear {
                appDelegate.bindStartup(
                    viewModel: vm,
                    openDashboard: openDashboard,
                    dismissDashboard: dismissDashboard
                )
            }
        }
        .menuBarExtraStyle(.window)

        // 2. Resizable Native macOS Window (Live switches between System Settings & Studio Instrument)
        Window("BatteryBullet", id: "dashboard") {
            DashboardWindowContainer(vm: vm, appDelegate: appDelegate)
        }
        .defaultSize(
            width: vm.appTheme == .systemSettings ? 780 : 1120,
            height: vm.appTheme == .systemSettings ? 620 : 780
        )
        .windowResizability(.contentMinSize)
    }
}

/// Mounts the active theme's main window strictly while open, releasing all Swift Charts & Metal
/// backing layers immediately on close while keeping the AppKit `NSWindowDelegate` lifecycle proxy active.
private struct DashboardWindowContainer: View {
    @ObservedObject var vm: BatteryBulletViewModel
    @ObservedObject var appDelegate: BatteryBulletAppDelegate

    var body: some View {
        ZStack {
            if appDelegate.isDashboardContentMounted {
                if vm.appTheme == .systemSettings {
                    SystemSettingsWindowView(vm: vm)
                } else {
                    DashboardWindowView(vm: vm)
                }
            } else {
                Color.clear
                    .frame(minWidth: 740, minHeight: 560)
            }
        }
        .background(
            DashboardWindowLifecycleBridge(
                appDelegate: appDelegate,
                onVisibilityChange: { visible in
                    appDelegate.handleDashboardVisibilityChange(visible)
                },
                onWillClose: {
                    appDelegate.handleDashboardClosed()
                }
            )
        )
        .onOpenURL { url in
            vm.handleIncomingURL(url)
        }
        .onAppear {
            appDelegate.viewModel = vm
            appDelegate.isDashboardContentMounted = true
            appDelegate.bringDashboardToFront()
        }
        .onDisappear {
            appDelegate.handleDashboardClosed()
        }
        .onChange(of: vm.appTheme) { _, newTheme in
            appDelegate.applyWindowChrome(for: newTheme, resizeIfNeeded: true)
        }
    }
}

/// Helper container inside MenuBarExtra switching live between Control Center & Studio Instrument popovers.
private struct MenuBarPopoverContainer: View {
    @ObservedObject var vm: BatteryBulletViewModel
    let appDelegate: BatteryBulletAppDelegate
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        Group {
            if vm.appTheme == .systemSettings {
                SystemSettingsPopoverView(vm: vm, onOpenDashboard: openDashboard)
            } else {
                MenuBarPopoverView(vm: vm, onOpenDashboard: openDashboard)
            }
        }
        .onAppear {
            appDelegate.bindStartup(
                viewModel: vm,
                openDashboard: { [openWindow] in openWindow(id: "dashboard") },
                dismissDashboard: { [dismissWindow] in dismissWindow(id: "dashboard") }
            )
        }
        .onOpenURL { url in
            vm.handleIncomingURL(url)
        }
    }

    private func openDashboard() {
        appDelegate.openAndFocusDashboard()
    }
}
