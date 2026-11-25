import Foundation
import IOKit
import IOKit.pwr_mgt

/// Manages macOS IOKit sleep/wake notifications (`IORegisterForSystemPower`) and
/// prevents idle sleep (`IOPMAssertionCreateWithName`) during Active Discharge or Calibration.
final class SleepWatcher: @unchecked Sendable {
    // Verified from IOKit/IOMessage.h: iokit_common_msg(x) = 0xE0000000 | x
    private static let kMessageCanSystemSleep: UInt32 = 0xE0000270
    private static let kMessageSystemWillSleep: UInt32 = 0xE0000280
    private static let kMessageSystemHasPoweredOn: UInt32 = 0xE0000300

    private let onWillSleep: @Sendable () -> Void
    private let onDidWake: @Sendable () -> Void
    private let queue = DispatchQueue(label: "com.batterybullet.daemon.sleepwatcher")
    private let lock = NSLock()

    private var rootPort: io_connect_t = 0
    private var notifyPort: IONotificationPortRef?
    private var notifierObject: io_object_t = 0
    private var isStarted = false

    private var assertionID: IOPMAssertionID = 0
    private var hasAssertion = false

    init(
        onWillSleep: @escaping @Sendable () -> Void,
        onDidWake: @escaping @Sendable () -> Void
    ) {
        self.onWillSleep = onWillSleep
        self.onDidWake = onDidWake
    }

    deinit {
        stop()
    }

    func start() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStarted else { return }

        var portRef: IONotificationPortRef?
        var notifier: io_object_t = 0
        let refCon = Unmanaged.passUnretained(self).toOpaque()

        let port = IORegisterForSystemPower(
            refCon,
            &portRef,
            SleepWatcher.powerCallback,
            &notifier
        )

        guard port != 0, let validPortRef = portRef else {
            DaemonLog.warn("IORegisterForSystemPower unavailable; sleep/wake hooks disabled")
            return
        }

        IONotificationPortSetDispatchQueue(validPortRef, queue)
        self.rootPort = port
        self.notifyPort = validPortRef
        self.notifierObject = notifier
        self.isStarted = true
        DaemonLog.info("SleepWatcher registered with IORegisterForSystemPower")
    }

    func stop() {
        setPreventSleep(false)

        lock.lock()
        guard isStarted else {
            lock.unlock()
            return
        }
        var notifier = notifierObject
        let portRef = notifyPort
        let root = rootPort
        notifierObject = 0
        notifyPort = nil
        rootPort = 0
        isStarted = false
        lock.unlock()

        if notifier != 0 {
            IODeregisterForSystemPower(&notifier)
        }
        if let portRef {
            IONotificationPortDestroy(portRef)
        }
        if root != 0 {
            IOServiceClose(root)
        }
    }

    /// Acquires or releases `kIOPMAssertionTypePreventUserIdleSystemSleep`.
    func setPreventSleep(_ enabled: Bool, reason: String = "BatteryBullet Active Discharge / Calibration") {
        lock.lock()
        defer { lock.unlock() }

        if enabled {
            guard !hasAssertion else { return }
            var id: IOPMAssertionID = 0
            let assertionType = "PreventUserIdleSystemSleep" as CFString
            let rc = IOPMAssertionCreateWithName(
                assertionType,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString,
                &id
            )
            if rc == kIOReturnSuccess {
                assertionID = id
                hasAssertion = true
                DaemonLog.info("Acquired sleep prevention assertion (\(id)): \(reason)")
            } else {
                DaemonLog.warn("Failed to create IOPMAssertion (IOReturn \(rc))")
            }
        } else {
            guard hasAssertion else { return }
            let id = assertionID
            let rc = IOPMAssertionRelease(id)
            assertionID = 0
            hasAssertion = false
            if rc == kIOReturnSuccess {
                DaemonLog.info("Released sleep prevention assertion (\(id))")
            }
        }
    }

    private func handlePowerMessage(messageType: UInt32, messageArgument: UnsafeMutableRawPointer?) {
        let notificationID = Int(bitPattern: messageArgument)
        switch messageType {
        case Self.kMessageCanSystemSleep:
            lock.lock()
            let port = rootPort
            lock.unlock()
            if port != 0 {
                IOAllowPowerChange(port, notificationID)
            }

        case Self.kMessageSystemWillSleep:
            DaemonLog.info("System will sleep: invoking sleep policy hook")
            onWillSleep()
            lock.lock()
            let port = rootPort
            lock.unlock()
            if port != 0 {
                IOAllowPowerChange(port, notificationID)
            }

        case Self.kMessageSystemHasPoweredOn:
            DaemonLog.info("System woke from sleep: refreshing SMC control state")
            onDidWake()

        default:
            break
        }
    }

    private static let powerCallback: IOServiceInterestCallback = { refCon, _, messageType, messageArgument in
        guard let refCon else { return }
        let watcher = Unmanaged<SleepWatcher>.fromOpaque(refCon).takeUnretainedValue()
        watcher.handlePowerMessage(messageType: messageType, messageArgument: messageArgument)
    }
}
