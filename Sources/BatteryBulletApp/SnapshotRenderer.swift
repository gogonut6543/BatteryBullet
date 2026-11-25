import Foundation
import SwiftUI
import AppKit
import BatteryBulletCore

/// Offscreen 2x Retina PNG snapshot renderer for sanitized GitHub README screenshots & visual QA.
@MainActor
public enum SnapshotRenderer {
    public static func renderAll(to outputDirPath: String, forceDemoMode: Bool) throws {
        let outputDir = URL(fileURLWithPath: outputDirPath, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let vm = BatteryBulletViewModel(demoMode: forceDemoMode, initialTab: .power, startPolling: false)
        if vm.liveSeries.count < 8 {
            seedOscilloscopeAroundLiveSnapshot(vm: vm)
        }

        // 1. Popover (Dark)
        let popoverDark = MenuBarPopoverView(vm: vm, onOpenDashboard: {}, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            popoverDark,
            fixedWidth: 390,
            fixedHeight: nil,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("popover-dark.png")
        )

        // 2. Popover (Light)
        let popoverLight = MenuBarPopoverView(vm: vm, onOpenDashboard: {}, staticPhase: 0.42)
            .environment(\.colorScheme, .light)
        try renderView(
            popoverLight,
            fixedWidth: 390,
            fixedHeight: nil,
            appearance: .aqua,
            to: outputDir.appendingPathComponent("popover-light.png")
        )

        // 3. Dashboard — Power Flow (Dark: Power Topology, Apple Silicon Rails, Oscilloscope, Hogs/Thermals & Sleep Forensics)
        vm.selectedTab = .power
        let dashPowerDark = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            dashPowerDark,
            fixedWidth: 1140,
            fixedHeight: 1140,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-power-dark.png")
        )

        // 4. Dashboard — Power Flow (Light)
        let dashPowerLight = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .light)
        try renderView(
            dashPowerLight,
            fixedWidth: 1140,
            fixedHeight: 1140,
            appearance: .aqua,
            to: outputDir.appendingPathComponent("dashboard-power-light.png")
        )

        // 5. Dashboard — Charge & Hardware (Dark: Limit, Heat/Discharge, Cool-Charge Fan, MagSafe, Charger Fingerprint, Cell Balance, 5-PDO Matrix)
        vm.selectedTab = .charge
        let dashChargeDark = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            dashChargeDark,
            fixedWidth: 1140,
            fixedHeight: 1080,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-charge-dark.png")
        )

        // 6. Dashboard — Smart Profiles (Dark: Auto-Switch, Routine Trainer, Auto Low Power Mode & Profiles Grid)
        vm.selectedTab = .profiles
        let dashProfilesDark = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            dashProfilesDark,
            fixedWidth: 1140,
            fixedHeight: 1030,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-profiles-dark.png")
        )

        // 7. Dashboard — Longevity & Health (Dark: Score, Capacity, 14-Day Trends, Pack Resistance mΩ, Projection & Stress Audit)
        vm.selectedTab = .longevity
        let dashLongevityDark = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            dashLongevityDark,
            fixedWidth: 1140,
            fixedHeight: 1040,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-longevity-dark.png")
        )

        // 8. Dashboard — System & Daemon (Dark: Daemon + SMC Keys, Launch at Login & HUD, Smart Notifications, Conflict Detector, Menu Bar Picker)
        vm.selectedTab = .system
        let dashSystemDark = DashboardWindowView(vm: vm, staticPhase: 0.42)
            .environment(\.colorScheme, .dark)
        try renderView(
            dashSystemDark,
            fixedWidth: 1140,
            fixedHeight: 1080,
            appearance: .darkAqua,
            to: outputDir.appendingPathComponent("dashboard-system-dark.png")
        )

        print("Rendered 8 high-DPI v2.0 snapshots to \(outputDir.path)")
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

    private static func renderView<V: View>(
        _ view: V,
        fixedWidth: CGFloat,
        fixedHeight: CGFloat?,
        appearance appearanceName: NSAppearance.Name,
        to url: URL
    ) throws {
        let appearance = NSAppearance(named: appearanceName)
        let bgColor: NSColor = appearanceName == .darkAqua
            ? NSColor(calibratedRed: 0.072, green: 0.076, blue: 0.084, alpha: 1.0)
            : NSColor(calibratedRed: 0.935, green: 0.941, blue: 0.949, alpha: 1.0)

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
            targetHeight = ceil(hosting.fittingSize.height)
        }

        let bounds = NSRect(x: 0, y: 0, width: fixedWidth, height: targetHeight)
        hosting.frame = bounds

        let window = NSWindow(
            contentRect: bounds,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.appearance = appearance
        window.backgroundColor = bgColor
        window.isOpaque = true
        window.hasShadow = false
        window.contentView = hosting
        window.setFrameOrigin(NSPoint(x: -15000, y: -15000))
        window.orderBack(nil)

        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.18))
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))

        let scale = 2
        let pixelsW = Int(fixedWidth) * scale
        let pixelsH = Int(targetHeight) * scale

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
        rep.size = NSSize(width: fixedWidth, height: targetHeight)

        hosting.cacheDisplay(in: bounds, to: rep)
        window.orderOut(nil)

        guard let pngData = rep.representation(using: .png, properties: [:]) else {
            throw NSError(domain: "BatteryBulletSnapshot", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
        }
        try pngData.write(to: url, options: .atomic)
    }
}
