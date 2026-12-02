import Foundation
import SwiftUI
import AppKit
import BatteryBulletCore

/// Offscreen 2x Retina PNG snapshot renderer for sanitized GitHub README screenshots & visual QA.
/// Supports both **System Settings** (native macOS Control Center + grouped Settings) and **Studio Instrument** themes.
@MainActor
public enum SnapshotRenderer {
    public static func renderAll(
        to outputDirPath: String,
        forceDemoMode: Bool,
        themeFilter: AppTheme? = nil
    ) throws {
        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        var renderedCount = 0

        if themeFilter == nil || themeFilter == .systemSettings {
            renderedCount += try renderSystemSettingsSnapshots(to: outputDir, forceDemoMode: forceDemoMode)
        }
        if themeFilter == nil || themeFilter == .studioInstrument {
            renderedCount += try renderStudioInstrumentSnapshots(to: outputDir, forceDemoMode: forceDemoMode)
        }

        print("Rendered \(renderedCount) high-DPI snapshots to \(outputDir.path)")
    }

    // MARK: - System Settings Theme Snapshots (Authentic macOS Light & Dark)

    private static func renderSystemSettingsSnapshots(to outputDir: URL, forceDemoMode: Bool) throws -> Int {
        let vm = BatteryBulletViewModel(
            demoMode: forceDemoMode,
            initialTab: .charge,
            startPolling: false,
            initialTheme: .systemSettings
        )
        if vm.liveSeries.count < 8 {
            seedOscilloscopeAroundLiveSnapshot(vm: vm)
        }

        // 1. Control Center Popover (Light)
        try renderNativeView(
            SystemSettingsPopoverView(vm: vm, onOpenDashboard: {}, isSnapshot: true)
                .environment(\.colorScheme, .light),
            fixedWidth: 300,
            fixedHeight: nil,
            appearance: .aqua,
            isPopover: true,
            to: outputDir.appendingPathComponent("system-popover-light.png")
        )

        // 2. Control Center Popover (Dark)
        try renderNativeView(
            SystemSettingsPopoverView(vm: vm, onOpenDashboard: {}, isSnapshot: true)
                .environment(\.colorScheme, .dark),
            fixedWidth: 300,
            fixedHeight: nil,
            appearance: .darkAqua,
            isPopover: true,
            to: outputDir.appendingPathComponent("system-popover-dark.png")
        )

        // 3. System Settings — Battery Pane (Light)
        vm.selectedTab = .charge
        try renderNativeView(
            SystemSettingsWindowView(vm: vm, isSnapshot: true)
                .environment(\.colorScheme, .light),
            fixedWidth: 780,
            fixedHeight: 652,
            appearance: .aqua,
            isPopover: false,
            to: outputDir.appendingPathComponent("system-settings-battery-light.png")
        )

        // 4. System Settings — Battery Pane (Dark)
        vm.selectedTab = .charge
        try renderNativeView(
            SystemSettingsWindowView(vm: vm, isSnapshot: true)
                .environment(\.colorScheme, .dark),
            fixedWidth: 780,
            fixedHeight: 652,
            appearance: .darkAqua,
            isPopover: false,
            to: outputDir.appendingPathComponent("system-settings-battery-dark.png")
        )

        // 5. System Settings — Power & Usage Pane (Dark)
        vm.selectedTab = .power
        try renderNativeView(
            SystemSettingsWindowView(vm: vm, isSnapshot: true)
                .environment(\.colorScheme, .dark),
            fixedWidth: 780,
            fixedHeight: 1055,
            appearance: .darkAqua,
            isPopover: false,
            to: outputDir.appendingPathComponent("system-settings-power-dark.png")
        )

        // 6. System Settings — Battery Health Pane (Dark)
        vm.selectedTab = .longevity
        try renderNativeView(
            SystemSettingsWindowView(vm: vm, isSnapshot: true)
                .environment(\.colorScheme, .dark),
            fixedWidth: 780,
            fixedHeight: 860,
            appearance: .darkAqua,
            isPopover: false,
            to: outputDir.appendingPathComponent("system-settings-health-dark.png")
        )

        return 6
    }

    // MARK: - Studio Instrument Theme Snapshots

    private static func renderStudioInstrumentSnapshots(to outputDir: URL, forceDemoMode: Bool) throws -> Int {
        let vm = BatteryBulletViewModel(
            demoMode: forceDemoMode,
            initialTab: .power,
            startPolling: false,
            initialTheme: .studioInstrument
        )
        if vm.liveSeries.count < 8 {
            seedOscilloscopeAroundLiveSnapshot(vm: vm)
        }

        // 1. Popover (Dark)
        try renderStudioView(
            MenuBarPopoverView(vm: vm, onOpenDashboard: {}, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 390,
            fixedHeight: nil,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("popover-dark.png")
        )

        // 2. Popover (Light)
        try renderStudioView(
            MenuBarPopoverView(vm: vm, onOpenDashboard: {}, staticPhase: 0.42)
                .environment(\.colorScheme, .light),
            fixedWidth: 390,
            fixedHeight: nil,
            appearance: .aqua,
            to: outputDir.appendingPathComponent("popover-light.png")
        )

        // 3. Dashboard — Power Flow (Dark)
        vm.selectedTab = .power
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 1140,
            fixedHeight: 1140,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-power-dark.png")
        )

        // 4. Dashboard — Power Flow (Light)
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .light),
            fixedWidth: 1140,
            fixedHeight: 1140,
            appearance: .aqua,
            to: outputDir.appendingPathComponent("dashboard-power-light.png")
        )

        // 5. Dashboard — Charge & Hardware (Dark)
        vm.selectedTab = .charge
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 1140,
            fixedHeight: 1080,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-charge-dark.png")
        )

        // 6. Dashboard — Smart Profiles (Dark)
        vm.selectedTab = .profiles
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 1140,
            fixedHeight: 1030,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-profiles-dark.png")
        )

        // 7. Dashboard — Longevity & Health (Dark)
        vm.selectedTab = .longevity
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 1140,
            fixedHeight: 1040,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-longevity-dark.png")
        )

        // 8. Dashboard — System & Daemon (Dark)
        vm.selectedTab = .system
        try renderStudioView(
            DashboardWindowView(vm: vm, staticPhase: 0.42)
                .environment(\.colorScheme, .dark),
            fixedWidth: 1140,
            fixedHeight: 1220,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-system-dark.png")
        )

        return 8
    }

    private static func seedOscilloscopeAroundLiveSnapshot(vm: BatteryBulletViewModel) {
        let now = Date()
        let baseSys = max(6.5, vm.snapshot.powerFlow.systemLoadWatts)
        let baseBatt = vm.snapshot.powerFlow.batteryPowerWatts
        let baseTemp = max(22.0, vm.snapshot.thermals.batteryTempC)
        vm.liveSeries = (0..<42).map { i in
            let t = Double(i) / 41.0
            let sys = max(4.0, baseSys + sin(t * 7.2) * 2.1 + cos(t * 3.3) * 1.1)
            let batt = i == 41 ? baseBatt : (abs(baseBatt) < 0.2 ? 0.0 : baseBatt + sin(t * 5.0) * 1.2)
            let wall = vm.snapshot.isExternalConnected ? max(0, sys + max(0, batt) + 1.0) : 0.0
            let temp = baseTemp + sin(t * 3.8) * 0.35
            return LiveTelemetryPoint(
                index: i,
                timestamp: now.addingTimeInterval(Double(i - 41) * 2.0),
                wallWatts: wall,
                systemWatts: sys,
                batteryWatts: batt,
                tempC: temp
            )
        }
    }

    // MARK: - Low-Level Offscreen 2x Window Capture

    private static func renderNativeView<V: View>(
        _ view: V,
        fixedWidth: CGFloat,
        fixedHeight: CGFloat?,
        appearance appearanceName: NSAppearance.Name,
        isPopover: Bool,
        to url: URL
    ) throws {
        let bgColor: NSColor
        if isPopover {
            bgColor = appearanceName == .darkAqua
                ? NSColor(calibratedRed: 0.155, green: 0.158, blue: 0.165, alpha: 1.0)
                : NSColor(calibratedRed: 0.965, green: 0.967, blue: 0.972, alpha: 1.0)
        } else {
            bgColor = appearanceName == .darkAqua
                ? NSColor(calibratedRed: 0.135, green: 0.138, blue: 0.145, alpha: 1.0)
                : NSColor(calibratedRed: 0.953, green: 0.955, blue: 0.960, alpha: 1.0)
        }

        try renderToPNG(
            view,
            fixedWidth: fixedWidth,
            fixedHeight: fixedHeight,
            appearance: appearanceName,
            backgroundColor: bgColor,
            styleMask: [.borderless],
            to: url
        )
    }

    private static func renderStudioView<V: View>(
        _ view: V,
        fixedWidth: CGFloat,
        fixedHeight: CGFloat?,
        appearance appearanceName: NSAppearance.Name,
        to url: URL
    ) throws {
        let bgColor: NSColor = appearanceName == .darkAqua
            ? NSColor(calibratedRed: 0.072, green: 0.076, blue: 0.084, alpha: 1.0)
            : NSColor(calibratedRed: 0.935, green: 0.941, blue: 0.949, alpha: 1.0)

        try renderToPNG(
            view,
            fixedWidth: fixedWidth,
            fixedHeight: fixedHeight,
            appearance: appearanceName,
            backgroundColor: bgColor,
            styleMask: [.borderless],
            to: url
        )
    }

    private static func renderToPNG<V: View>(
        _ view: V,
        fixedWidth: CGFloat,
        fixedHeight: CGFloat?,
        appearance appearanceName: NSAppearance.Name,
        backgroundColor bgColor: NSColor,
        styleMask: NSWindow.StyleMask,
        to url: URL
    ) throws {
        let appearance = NSAppearance(named: appearanceName)

        let rootView = view
            .frame(width: fixedWidth, height: fixedHeight, alignment: .top)
            .background(Color(nsColor: bgColor))

        let hosting = NSHostingView(rootView: rootView)
        hosting.appearance = appearance

        let targetHeight: CGFloat
        if let fixedHeight {
            targetHeight = fixedHeight
        } else {
            hosting.frame = NSRect(x: 0, y: 0, width: fixedWidth, height: 1000)
            hosting.layoutSubtreeIfNeeded()
            targetHeight = max(1, ceil(hosting.fittingSize.height))
        }

        let bounds = NSRect(x: 0, y: 0, width: fixedWidth, height: targetHeight)
        hosting.frame = bounds

        let window = NSWindow(
            contentRect: bounds,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.backgroundColor = bgColor
        window.isOpaque = true
        window.hasShadow = false
        window.title = "BatteryBullet"
        window.toolbarStyle = .unified
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
        window.orderBack(nil)

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.22))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.10))

        // Capture full window frame (including native toolbar/titlebar on titled System Settings windows)
        let captureView = styleMask.contains(.titled) ? (window.contentView?.superview ?? hosting) : hosting
        let captureBounds = captureView.bounds

        let scale = 2
        let pixelsW = Int(captureBounds.width) * scale
        let pixelsH = Int(captureBounds.height) * scale

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsW,
            pixelsHigh: pixelsH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            window.orderOut(nil)
            throw NSError(domain: "BatteryBulletSnapshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
        }
        rep.size = captureBounds.size

        captureView.cacheDisplay(in: captureBounds, to: rep)
        window.orderOut(nil)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "BatteryBulletSnapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: url, options: .atomic)
    }
}
