import Foundation
import SwiftUI
import AppKit
import Carbon.HIToolbox
import BatteryBulletCore

// MARK: - Custom Non-Activating Floating HUD Panel

private final class FloatingHUDPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

// MARK: - Floating Telemetry HUD Controller

/// Manages the always-on-top translucent Teenage-Engineering telemetry strip (`⌘⇧B`).
public final class FloatingHUDController: NSObject, @unchecked Sendable, NSWindowDelegate {
    @MainActor public static let shared = FloatingHUDController()

    @MainActor public private(set) var isVisible: Bool = false {
        didSet {
            if oldValue != isVisible {
                onVisibilityChanged?(isVisible)
            }
        }
    }

    @MainActor public var onVisibilityChanged: ((Bool) -> Void)?

    private static let originXKey = "BatteryBullet.floatingHUD.originX"
    private static let originYKey = "BatteryBullet.floatingHUD.originY"
    private static let expandedKey = "BatteryBullet.floatingHUD.expanded"
    private static let hotkeySignature: OSType = 0x4242_4844 // 'BBHD'
    private static let hotkeyIDValue: UInt32 = 1

    private static let compactSize = NSSize(width: 356, height: 56)
    private static let expandedSize = NSSize(width: 356, height: 122)

    @MainActor private var panel: FloatingHUDPanel?
    @MainActor private var hudState = FloatingHUDState()
    @MainActor private weak var boundViewModel: BatteryBulletViewModel?

    // Global hotkey state (Carbon primary, NSEvent monitors fallback)
    @MainActor private var onHotkeyToggle: (@MainActor () -> Void)?
    @MainActor private var carbonHotKeyRef: EventHotKeyRef?
    @MainActor private var carbonEventHandlerRef: EventHandlerRef?
    @MainActor private var globalKeyMonitor: Any?
    @MainActor private var localKeyMonitor: Any?

    private override init() {
        super.init()
        let savedExpanded = UserDefaults.standard.bool(forKey: Self.expandedKey)
        MainActor.assumeIsolated {
            self.hudState.isExpanded = savedExpanded
        }
    }

    // MARK: - Public Visibility API

    @MainActor
    @discardableResult
    public func toggle(viewModel: BatteryBulletViewModel) -> Bool {
        if isVisible {
            hide()
        } else {
            show(viewModel: viewModel)
        }
        return isVisible
    }

    @MainActor
    public func show(viewModel: BatteryBulletViewModel) {
        boundViewModel = viewModel
        viewModel.setHUDVisible(true)

        if let existing = panel {
            updatePanelContent(for: viewModel, on: existing)
            let clamped = clampOrigin(existing.frame.origin, size: existing.frame.size)
            if clamped != existing.frame.origin {
                existing.setFrameOrigin(clamped)
            }
            existing.orderFrontRegardless()
            isVisible = true
            return
        }

        let targetSize = hudState.isExpanded ? Self.expandedSize : Self.compactSize
        let origin = restoredOrigin(for: targetSize)
        let frame = NSRect(origin: origin, size: targetSize)

        let hudPanel = FloatingHUDPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudPanel.level = .floating
        hudPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hudPanel.isOpaque = false
        hudPanel.backgroundColor = .clear
        hudPanel.hasShadow = true
        hudPanel.isMovableByWindowBackground = true
        hudPanel.hidesOnDeactivate = false
        hudPanel.isReleasedWhenClosed = false
        hudPanel.becomesKeyOnlyIfNeeded = true
        hudPanel.titleVisibility = .hidden
        hudPanel.titlebarAppearsTransparent = true
        hudPanel.identifier = NSUserInterfaceItemIdentifier("floating-telemetry-hud")
        hudPanel.delegate = self

        updatePanelContent(for: viewModel, on: hudPanel)
        hudPanel.orderFrontRegardless()

        panel = hudPanel
        isVisible = true
    }

    @MainActor
    public func hide() {
        let vm = boundViewModel
        boundViewModel = nil

        if let activePanel = panel {
            persistOrigin(activePanel.frame.origin)
            activePanel.delegate = nil
            activePanel.orderOut(nil)
            activePanel.contentView = nil
            self.panel = nil
        }

        isVisible = false
        vm?.setHUDVisible(false)
    }

    // MARK: - Global Hotkey Registration (⌘⇧B)

    @MainActor
    public func registerGlobalHotkey(onToggle: @escaping @MainActor () -> Void) {
        unregisterGlobalHotkey()
        onHotkeyToggle = onToggle

        // 1. Try Carbon RegisterEventHotKey (works globally without Accessibility prompts)
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, _ -> OSStatus in
                guard let eventRef else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr,
                      hotKeyID.signature == FloatingHUDController.hotkeySignature,
                      hotKeyID.id == FloatingHUDController.hotkeyIDValue else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        FloatingHUDController.shared.handleHotkeyTriggered()
                    }
                }
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &handlerRef
        )

        if installStatus == noErr, let handlerRef {
            carbonEventHandlerRef = handlerRef
            let hotKeyID = EventHotKeyID(
                signature: Self.hotkeySignature,
                id: Self.hotkeyIDValue
            )
            var keyRef: EventHotKeyRef?
            let modifiers = UInt32(cmdKey | shiftKey)
            let registerStatus = RegisterEventHotKey(
                UInt32(kVK_ANSI_B),
                modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &keyRef
            )
            if registerStatus == noErr, let keyRef {
                carbonHotKeyRef = keyRef
                return
            }
            // Registration failed — clean up handler and fall through to NSEvent monitors
            RemoveEventHandler(handlerRef)
            carbonEventHandlerRef = nil
        }

        // 2. Fallback: AppKit global + local keyDown monitors for ⌘⇧B
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            guard Self.matchesHUDShortcut(event) else { return }
            Task { @MainActor in
                FloatingHUDController.shared.handleHotkeyTriggered()
            }
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard Self.matchesHUDShortcut(event) else { return event }
            Task { @MainActor in
                FloatingHUDController.shared.handleHotkeyTriggered()
            }
            return nil
        }
    }

    @MainActor
    public func unregisterGlobalHotkey() {
        if let keyRef = carbonHotKeyRef {
            UnregisterEventHotKey(keyRef)
            carbonHotKeyRef = nil
        }
        if let handlerRef = carbonEventHandlerRef {
            RemoveEventHandler(handlerRef)
            carbonEventHandlerRef = nil
        }
        if let monitor = globalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            globalKeyMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
        onHotkeyToggle = nil
    }

    @MainActor
    fileprivate func handleHotkeyTriggered() {
        onHotkeyToggle?()
    }

    private static func matchesHUDShortcut(_ event: NSEvent) -> Bool {
        let relevantFlags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard relevantFlags == [.command, .shift] else { return false }
        if event.keyCode == UInt16(kVK_ANSI_B) {
            return true
        }
        return event.charactersIgnoringModifiers?.lowercased() == "b"
    }

    // MARK: - Panel Layout, Resize & Position Persistence

    @MainActor
    private func updatePanelContent(for viewModel: BatteryBulletViewModel, on targetPanel: FloatingHUDPanel) {
        let rootView = FloatingHUDView(
            vm: viewModel,
            hudState: hudState,
            onToggleExpand: { [weak self] in
                self?.toggleExpanded()
            },
            onClose: { [weak self] in
                self?.hide()
            }
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = true
        hosting.frame = NSRect(origin: .zero, size: targetPanel.frame.size)
        hosting.autoresizingMask = [.width, .height]
        targetPanel.contentView = hosting
    }

    @MainActor
    private func toggleExpanded() {
        let nextExpanded = !hudState.isExpanded
        hudState.isExpanded = nextExpanded
        UserDefaults.standard.set(nextExpanded, forKey: Self.expandedKey)

        guard let panel else { return }
        let newSize = nextExpanded ? Self.expandedSize : Self.compactSize
        // Anchor top edge so the compact strip stays pinned in place while expanding downward
        let currentFrame = panel.frame
        let newOriginY = currentFrame.maxY - newSize.height
        let proposed = NSRect(
            x: currentFrame.origin.x,
            y: newOriginY,
            width: newSize.width,
            height: newSize.height
        )
        let clampedOrigin = clampOrigin(proposed.origin, size: newSize)
        let finalFrame = NSRect(origin: clampedOrigin, size: newSize)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(finalFrame, display: true)
        }
        persistOrigin(finalFrame.origin)
    }

    @MainActor
    private func restoredOrigin(for size: NSSize) -> NSPoint {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.originXKey) != nil,
           defaults.object(forKey: Self.originYKey) != nil {
            let saved = NSPoint(
                x: defaults.double(forKey: Self.originXKey),
                y: defaults.double(forKey: Self.originYKey)
            )
            return clampOrigin(saved, size: size)
        }

        // Default position: top-right just under the menu bar
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(
            x: screenFrame.maxX - size.width - 18,
            y: screenFrame.maxY - size.height - 14
        )
    }

    @MainActor
    private func clampOrigin(_ origin: NSPoint, size: NSSize) -> NSPoint {
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return origin }

        let targetRect = NSRect(origin: origin, size: size)
        let bestScreen = screens.first(where: { $0.visibleFrame.intersects(targetRect) })
            ?? NSScreen.main
            ?? screens[0]
        let visible = bestScreen.visibleFrame

        let minX = visible.minX + 6
        let maxX = max(minX, visible.maxX - size.width - 6)
        let minY = visible.minY + 6
        let maxY = max(minY, visible.maxY - size.height - 6)

        return NSPoint(
            x: min(maxX, max(minX, origin.x)),
            y: min(maxY, max(minY, origin.y))
        )
    }

    private func persistOrigin(_ origin: NSPoint) {
        UserDefaults.standard.set(Double(origin.x), forKey: Self.originXKey)
        UserDefaults.standard.set(Double(origin.y), forKey: Self.originYKey)
    }

    // MARK: - NSWindowDelegate

    public func windowDidMove(_ notification: Notification) {
        guard let moved = notification.object as? NSWindow else { return }
        persistOrigin(moved.frame.origin)
    }

    public func windowWillClose(_ notification: Notification) {
        Task { @MainActor in
            let vm = self.boundViewModel
            self.boundViewModel = nil
            if let activePanel = self.panel {
                self.persistOrigin(activePanel.frame.origin)
                activePanel.delegate = nil
                activePanel.contentView = nil
                self.panel = nil
            }
            self.isVisible = false
            vm?.setHUDVisible(false)
        }
    }
}

// MARK: - Observable HUD State

@MainActor
private final class FloatingHUDState: ObservableObject {
    @Published var isExpanded: Bool = false
}

// MARK: - Teenage-Engineering Miniature Telemetry Strip View

public struct FloatingHUDView: View {
    @ObservedObject public var vm: BatteryBulletViewModel
    @ObservedObject private var hudState: FloatingHUDState
    private let onToggleExpand: () -> Void
    private let onClose: () -> Void

    @State private var isHoveringControls: Bool = false

    fileprivate init(
        vm: BatteryBulletViewModel,
        hudState: FloatingHUDState,
        onToggleExpand: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.vm = vm
        self.hudState = hudState
        self.onToggleExpand = onToggleExpand
        self.onClose = onClose
    }

    /// Public initializer for offscreen snapshot previews or SwiftUI embedding.
    public init(
        vm: BatteryBulletViewModel,
        expanded: Bool = false,
        onToggleExpand: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {}
    ) {
        self.vm = vm
        let state = FloatingHUDState()
        state.isExpanded = expanded
        self.hudState = state
        self.onToggleExpand = onToggleExpand
        self.onClose = onClose
    }

    private var cornerRadius: CGFloat {
        hudState.isExpanded ? 14 : 15
    }

    public var body: some View {
        VStack(spacing: 0) {
            compactStripRow
                .frame(height: 56)

            if hudState.isExpanded {
                Rectangle()
                    .fill(BBColors.hairline)
                    .frame(height: 0.75)
                    .padding(.horizontal, 10)

                expandedRailsSection
                    .frame(height: 65)
            }
        }
        .background(
            ZStack {
                VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                BBColors.cardSurface.opacity(0.76)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [BBColors.topBevel, BBColors.hairline],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 0.9
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .onHover { hovering in
            isHoveringControls = hovering
        }
    }

    // MARK: - Compact Telemetry Pill (~356×56pt)

    private var compactStripRow: some View {
        let snap = vm.snapshot
        let flow = snap.powerFlow
        let rails = vm.powerRails
        let thermalColor = BBColors.color(for: snap.thermals.thermalState)
        let wallColor: Color = flow.wallInputWatts > 0.3
            ? (flow.flowMode == .directWallBypass ? BBColors.bypassEmerald : BBColors.signalOrange)
            : BBColors.textTertiary
        let batColor: Color = flow.batteryPowerWatts > 0.5
            ? BBColors.signalOrange
            : (flow.batteryPowerWatts < -0.5 ? BBColors.alertCrimson : BBColors.bypassEmerald)

        return HStack(spacing: 7) {
            // 1. Live Status LED + Battery % & Net W
            HStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(vm.statusBadgeColor.opacity(0.22))
                        .frame(width: 10.5, height: 10.5)
                    Circle()
                        .fill(vm.statusBadgeColor)
                        .frame(width: 6.5, height: 6.5)
                }

                VStack(alignment: .leading, spacing: 1) {
                    HStack(alignment: .firstTextBaseline, spacing: 1) {
                        Text("\(snap.stateOfCharge)")
                            .font(.system(size: 13.5, weight: .bold, design: .monospaced))
                            .monospacedDigit()
                            .foregroundStyle(BBColors.textPrimary)
                        Text("%")
                            .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(BBColors.textSecondary)
                    }
                    Text(BBFormat.watts(flow.batteryPowerWatts, signed: true))
                        .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(batColor)
                        .lineLimit(1)
                }
            }
            .frame(minWidth: 50, alignment: .leading)

            hudDivider

            // 2. Wall Input W
            compactCell(
                label: "WALL",
                value: formatCompactWatts(flow.wallInputWatts),
                accent: wallColor
            )

            hudDivider

            // 3. System Total W
            compactCell(
                label: "SYS",
                value: formatCompactWatts(flow.systemLoadWatts),
                accent: BBColors.voltageCyan
            )

            hudDivider

            // 4. Apple Silicon CPU / GPU Split W
            VStack(alignment: .leading, spacing: 2) {
                Text("CPU·GPU")
                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                    .tracking(0.6)
                    .foregroundStyle(BBColors.textTertiary)
                    .lineLimit(1)
                HStack(spacing: 2) {
                    Text(formatShortNumber(rails.cpuWatts))
                        .foregroundStyle(BBColors.signalOrange)
                    Text("/")
                        .foregroundStyle(BBColors.textTertiary)
                    Text(formatShortNumber(rails.gpuWatts))
                        .foregroundStyle(BBColors.voltageCyan)
                    Text("W")
                        .font(.system(size: 8, weight: .medium, design: .monospaced))
                        .foregroundStyle(BBColors.textSecondary)
                }
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .lineLimit(1)
            }

            hudDivider

            // 5. Battery °C & Fan RPM
            VStack(alignment: .leading, spacing: 1.5) {
                Text(String(format: "%.1f°C", snap.thermals.batteryTempC))
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(thermalColor)
                    .lineLimit(1)
                Text(formatCompactRPM(snap.fan.rpmActual))
                    .font(.system(size: 8.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(snap.fan.rpmActual > 100 ? BBColors.textPrimary : BBColors.textTertiary)
                    .lineLimit(1)
            }
            .frame(minWidth: 42, alignment: .leading)

            Spacer(minLength: 2)

            // 6. Expand & Close Micro-Controls
            VStack(spacing: 4) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(isHoveringControls ? BBColors.textPrimary : BBColors.textTertiary)
                        .frame(width: 17, height: 17)
                        .background(
                            Circle()
                                .fill(isHoveringControls ? BBColors.recessedWell : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("Hide Floating HUD (⌘⇧B)")

                Button(action: onToggleExpand) {
                    Image(systemName: hudState.isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(isHoveringControls ? BBColors.signalOrange : BBColors.textSecondary)
                        .frame(width: 17, height: 17)
                        .background(
                            Circle()
                                .fill(isHoveringControls ? BBColors.recessedWell : Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help(hudState.isExpanded ? "Collapse strip" : "Expand silicon rail telemetry")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Expanded Silicon Rail Breakdown & Control Strip

    private var expandedRailsSection: some View {
        let rails = vm.powerRails
        let railSum = rails.cpuWatts + rails.gpuWatts + rails.aneWatts + rails.dramWatts + rails.otherWatts
        let rawTotal = rails.totalWatts > 0.1 ? rails.totalWatts : railSum
        let total = max(0.1, rawTotal)

        return VStack(spacing: 7) {
            // Segmented Apple Silicon Rail Bar
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let cpuW = w * CGFloat(max(0, rails.cpuWatts) / total)
                let gpuW = w * CGFloat(max(0, rails.gpuWatts) / total)
                let aneW = w * CGFloat(max(0, rails.aneWatts) / total)
                let dramW = w * CGFloat(max(0, rails.dramWatts) / total)
                let otherW = max(0, w - cpuW - gpuW - aneW - dramW)

                HStack(spacing: 1) {
                    if cpuW > 0.5 {
                        Rectangle().fill(BBColors.signalOrange).frame(width: cpuW)
                    }
                    if gpuW > 0.5 {
                        Rectangle().fill(BBColors.voltageCyan).frame(width: gpuW)
                    }
                    if aneW > 0.5 {
                        Rectangle().fill(BBColors.thermalAmber).frame(width: aneW)
                    }
                    if dramW > 0.5 {
                        Rectangle().fill(BBColors.bypassEmerald).frame(width: dramW)
                    }
                    if otherW > 0.5 {
                        Rectangle().fill(BBColors.textTertiary.opacity(0.45)).frame(width: otherW)
                    }
                }
                .clipShape(Capsule())
                .background(Capsule().fill(BBColors.recessedWell))
            }
            .frame(height: 5)

            // Per-Rail Monospaced Chips + Active Status
            HStack(spacing: 8) {
                railMicroChip("CPU", watts: rails.cpuWatts, color: BBColors.signalOrange)
                railMicroChip("GPU", watts: rails.gpuWatts, color: BBColors.voltageCyan)
                railMicroChip("ANE", watts: rails.aneWatts, color: BBColors.thermalAmber)
                railMicroChip("DRAM", watts: rails.dramWatts, color: BBColors.bypassEmerald)

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Text(vm.statusBadgeText)
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(vm.statusBadgeColor)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(BBColors.textTertiary)
                    Text("CAP \(vm.policy.chargeLimit)%")
                        .font(.system(size: 8, weight: .bold, design: .monospaced))
                        .foregroundStyle(BBColors.textSecondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(BBColors.recessedWell))
                .overlay(Capsule().strokeBorder(BBColors.hairline, lineWidth: 0.6))
            }

            // Bottom micro footer (Adapter + Hotkey hint)
            HStack(spacing: 6) {
                Text(vm.snapshot.adapter.isConnected
                     ? "\(vm.snapshot.adapter.ratedWatts)W PD · \(BBFormat.volts(vm.snapshot.powerFlow.inputVoltageVolts))"
                     : "BATTERY · \(BBFormat.volts(vm.snapshot.powerFlow.batteryVoltageVolts))")
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(BBColors.textSecondary)
                    .lineLimit(1)

                Spacer()

                Text("FAN \(Int(vm.snapshot.fan.rpmActual.rounded())) RPM")
                    .font(.system(size: 8.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(BBColors.textTertiary)
                    .lineLimit(1)

                Text("⌘⇧B")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .foregroundStyle(BBColors.textTertiary)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 3.5).fill(BBColors.recessedWell))
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
    }

    // MARK: - Subviews & Formatting

    private var hudDivider: some View {
        Rectangle()
            .fill(BBColors.hairline)
            .frame(width: 0.75, height: 26)
    }

    private func compactCell(label: String, value: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .tracking(0.6)
                .foregroundStyle(BBColors.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
        }
    }

    private func railMicroChip(_ label: String, watts: Double, color: Color) -> some View {
        HStack(spacing: 3) {
            Circle()
                .fill(color)
                .frame(width: 4.5, height: 4.5)
            Text(label)
                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                .foregroundStyle(BBColors.textTertiary)
            Text(formatShortNumber(watts))
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(BBColors.textPrimary)
        }
        .lineLimit(1)
    }

    private func formatCompactWatts(_ watts: Double) -> String {
        let absVal = abs(watts)
        if absVal >= 100.0 {
            return String(format: "%.0fW", absVal)
        }
        return String(format: "%.1fW", absVal)
    }

    private func formatShortNumber(_ value: Double) -> String {
        let clamped = max(0, value)
        if clamped >= 10.0 {
            return String(format: "%.0f", clamped)
        }
        return String(format: "%.1f", clamped)
    }

    private func formatCompactRPM(_ rpm: Double) -> String {
        let rounded = Int(max(0, rpm).rounded())
        if rounded == 0 {
            return "0 RPM"
        }
        if rounded >= 1000 {
            return String(format: "%.1fk", Double(rounded) / 1000.0)
        }
        return "\(rounded)"
    }
}
