import Foundation
import SwiftUI
import AppKit
import BatteryBulletCore

// MARK: - Launch Arguments Configuration

struct AppLaunchOptions {
    var openDashboardOnLaunch: Bool = false
    var initialTab: DashboardTab = .power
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
            case "--tab":
                if i + 1 < args.count, let tab = DashboardTab.fromCLIArg(args[i + 1]) {
                    opts.initialTab = tab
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
                } else if arg.hasPrefix("--render-snapshots=") {
                    opts.renderSnapshotsDir = String(arg.dropFirst(19))
                }
            }
            i += 1
        }
        return opts
    }()
}

// MARK: - Program Entry Point (Supports headless --render-snapshots & full SwiftUI App)

@main
enum BatteryBulletEntry {
    @MainActor
    static func main() {
        let options = AppLaunchOptions.current
        if let snapshotDir = options.renderSnapshotsDir {
            do {
                try SnapshotRenderer.renderAll(to: snapshotDir, forceDemoMode: options.demoMode)
                exit(0)
            } catch {
                fputs("Snapshot render failed: \(error.localizedDescription)\n", stderr)
                exit(1)
            }
        }
        BatteryBulletSwiftUIApp.main()
    }
}

// MARK: - AppKit Delegate (Activation Policy + URL Scheme + Global HUD Hotkey + Window Lifecycle)

@MainActor
final class BatteryBulletAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    weak var viewModel: BatteryBulletViewModel?
    var openDashboardAction: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let opts = AppLaunchOptions.current
        if opts.openDashboardOnLaunch {
            NSApp.setActivationPolicy(.regular)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.openDashboardAction?()
                self?.bringDashboardToFront()
            }
        } else {
            NSApp.setActivationPolicy(.accessory)
        }

        // Register global Floating Telemetry HUD hotkey (⌘⇧B) & Smart Notification authorization
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, let vm = self.viewModel else { return }
            vm.onOpenDashboardRequested = { [weak self] in
                self?.openDashboardAction?()
                self?.bringDashboardToFront()
            }
            if vm.hudHotkeyEnabled {
                FloatingHUDController.shared.registerGlobalHotkey { [weak vm] in
                    vm?.toggleFloatingHUD()
                }
            }
            if vm.notificationPrefs.enabled {
                SmartNotificationManager.shared.requestAuthorizationIfNeeded()
            }
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowWillClose(_:)),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        FloatingHUDController.shared.unregisterGlobalHotkey()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            viewModel?.handleIncomingURL(url)
        }
    }

    func bringDashboardToFront() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.title == "BatteryBullet" || window.identifier?.rawValue == "dashboard" {
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.makeKeyAndOrderFront(nil)
        }
    }

    @objc private func handleWindowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing.title == "BatteryBullet" || closing.identifier?.rawValue == "dashboard" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                let hasVisibleMainWindow = NSApp.windows.contains {
                    $0 != closing && $0.isVisible && ($0.title == "BatteryBullet" || $0.identifier?.rawValue == "dashboard")
                }
                if !hasVisibleMainWindow {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }
}

// MARK: - Main SwiftUI App Scene

struct BatteryBulletSwiftUIApp: App {
    @NSApplicationDelegateAdaptor(BatteryBulletAppDelegate.self) private var appDelegate
    @StateObject private var vm: BatteryBulletViewModel

    init() {
        let opts = AppLaunchOptions.current
        _vm = StateObject(wrappedValue: BatteryBulletViewModel(
            demoMode: opts.demoMode,
            initialTab: opts.initialTab,
            startPolling: true
        ))
    }

    var body: some Scene {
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
        }
        .menuBarExtraStyle(.window)

        // 2. Resizable Native macOS Instrument Dashboard Window
        Window("BatteryBullet", id: "dashboard") {
            DashboardWindowView(vm: vm)
                .onOpenURL { url in
                    vm.handleIncomingURL(url)
                }
                .onAppear {
                    appDelegate.viewModel = vm
                    appDelegate.bringDashboardToFront()
                }
        }
        .defaultSize(width: 1120, height: 780)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
    }
}

/// Helper container inside MenuBarExtra so `@Environment(\.openWindow)` can open the Dashboard window cleanly.
private struct MenuBarPopoverContainer: View {
    @ObservedObject var vm: BatteryBulletViewModel
    let appDelegate: BatteryBulletAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        MenuBarPopoverView(vm: vm, onOpenDashboard: openDashboard)
            .onAppear {
                appDelegate.viewModel = vm
                appDelegate.openDashboardAction = openDashboard
                vm.onOpenDashboardRequested = openDashboard
            }
            .onOpenURL { url in
                vm.handleIncomingURL(url)
            }
    }

    private func openDashboard() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "dashboard")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            appDelegate.bringDashboardToFront()
        }
    }
}
