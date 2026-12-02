import Foundation
import Darwin
import BatteryBulletCore
import BatteryBulletHardware
import BatteryBulletIPC

enum DaemonLog {
    private static let formatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func info(_ message: String) {
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [INFO] \(message)\n"
        fputs(line, stdout)
        fflush(stdout)
    }

    static func warn(_ message: String) {
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [WARN] \(message)\n"
        fputs(line, stderr)
        fflush(stderr)
    }

    static func error(_ message: String) {
        let ts = formatter.string(from: Date())
        let line = "[\(ts)] [ERROR] \(message)\n"
        fputs(line, stderr)
        fflush(stderr)
    }
}

private struct DaemonCLIOptions {
    var userMode: Bool = false
    var socketPath: String?
    var intervalSeconds: TimeInterval = 2.0
    var restoreOnExit: Bool = false
    var restoreHardwareOnly: Bool = false
    var showHelp: Bool = false
    var showVersion: Bool = false

    static func parse(_ arguments: [String]) -> DaemonCLIOptions {
        var opts = DaemonCLIOptions()
        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            switch arg {
            case "--user-mode":
                opts.userMode = true
            case "--socket":
                if idx + 1 < arguments.count {
                    idx += 1
                    opts.socketPath = arguments[idx]
                }
            case "--interval":
                if idx + 1 < arguments.count {
                    idx += 1
                    if let val = Double(arguments[idx]) {
                        opts.intervalSeconds = min(60.0, max(0.25, val))
                    }
                }
            case "--restore-on-exit":
                opts.restoreOnExit = true
            case "--restore-hardware":
                opts.restoreHardwareOnly = true
            case "--version", "-v":
                opts.showVersion = true
            case "--help", "-h":
                opts.showHelp = true
            default:
                break
            }
            idx += 1
        }
        return opts
    }

    var resolvedSocketPath: String {
        if let socketPath {
            return socketPath
        }
        if userMode || geteuid() != 0 {
            return BatteryBulletPaths.userSocketPath
        }
        return BatteryBulletPaths.privilegedSocketPath
    }
}

/// Encapsulates the adaptive `.utility` QoS GCD control-loop timer so schedule transitions
/// (`2s` active <-> `8s` steady with 1s E-Core coalescing leeway) stay strictly serialized on `loopQueue`.
private final class AdaptiveDaemonLoop: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.batterybullet.daemon.loop", qos: .utility)
    private let timer: DispatchSourceTimer
    private let baseInterval: TimeInterval
    private let controller: DaemonController
    private var currentSchedule: DaemonTickSchedule

    init(controller: DaemonController, baseInterval: TimeInterval) {
        self.controller = controller
        self.baseInterval = baseInterval
        self.timer = DispatchSource.makeTimerSource(queue: queue)
        self.currentSchedule = controller.recommendedTickSchedule(baseInterval: baseInterval)

        self.timer.schedule(
            deadline: .now() + currentSchedule.intervalSeconds,
            repeating: currentSchedule.intervalSeconds,
            leeway: .milliseconds(currentSchedule.leewayMilliseconds)
        )
        self.timer.setEventHandler { [weak self] in
            guard let self else { return }
            autoreleasepool {
                self.controller.tick()
                self.applyScheduleIfNeededOnQueue()
            }
        }
    }

    func start() {
        timer.resume()
    }

    func refreshScheduleAsync() {
        queue.async { [weak self] in
            self?.applyScheduleIfNeededOnQueue()
        }
    }

    func stop() {
        timer.cancel()
    }

    private func applyScheduleIfNeededOnQueue() {
        let next = controller.recommendedTickSchedule(baseInterval: baseInterval)
        guard next != currentSchedule else { return }
        currentSchedule = next
        timer.schedule(
            deadline: .now() + next.intervalSeconds,
            repeating: next.intervalSeconds,
            leeway: .milliseconds(next.leewayMilliseconds)
        )
    }
}

@main
struct BatteryBulletDaemonMain {
    static func main() {
        // Belt-and-suspenders SIGPIPE ignore alongside SO_NOSIGPIPE on every socket.
        signal(SIGPIPE, SIG_IGN)

        let options = DaemonCLIOptions.parse(CommandLine.arguments)

        if options.showVersion {
            print("batterybulletd \(DaemonController.daemonVersion)")
            exit(0)
        }

        if options.showHelp {
            print("""
            batterybulletd \(DaemonController.daemonVersion) — BatteryBullet Privileged Power Control Daemon

            USAGE:
              batterybulletd [OPTIONS]

            OPTIONS:
              --user-mode           Run with user-mode socket & policy paths (no root required)
              --socket <path>       Override Unix domain socket path
              --interval <sec>      Control loop interval in seconds (default: 2.0, range: 0.25–60.0)
              --restore-on-exit     Restore normal macOS charging on clean SIGTERM/SIGINT shutdown
              --restore-hardware    One-shot: restore normal SMC charging & MagSafe LED auto, then exit
              --version, -v         Print version and exit
              --help, -h            Show this help message
            """)
            exit(0)
        }

        if options.restoreHardwareOnly {
            let hw = SMCHardwareController()
            let fan = SMCFanController()
            _ = fan.restoreAutoFan()
            _ = hw.setAdapterDisabled(false)
            if hw.capabilities().chargeInhibitBackend == .nativeLimit {
                _ = hw.nativeLimit.apply(target: 100)
            } else {
                _ = hw.setChargingInhibited(false)
            }
            _ = hw.setMagSafeLED(.auto, isCharging: false, isHolding: false, isDischarging: false)
            DaemonLog.info("Hardware restored to automatic fan control, normal macOS charging, and MagSafe LED auto")
            exit(0)
        }

        let effectiveUserMode = options.userMode || (geteuid() != 0)
        let socketPath = options.resolvedSocketPath

        DaemonLog.info(
            "Starting batterybulletd v\(DaemonController.daemonVersion) "
            + "(uid=\(geteuid()), mode=\(effectiveUserMode ? "user" : "privileged"), "
            + "socket=\(socketPath), interval=\(options.intervalSeconds)s)"
        )

        let controller = DaemonController(userMode: effectiveUserMode)

        let sleepWatcher = SleepWatcher(
            onWillSleep: { autoreleasepool { controller.handleWillSleep() } },
            onDidWake: { autoreleasepool { controller.handleDidWake() } }
        )
        controller.attachSleepWatcher(sleepWatcher)
        sleepWatcher.start()

        // Run initial hardware & policy evaluation before accepting IPC commands.
        autoreleasepool {
            controller.tick(forceHardwareRefresh: true)
        }

        let daemonLoop = AdaptiveDaemonLoop(controller: controller, baseInterval: options.intervalSeconds)

        let ipcServer = BatteryBulletIPCServer(socketPath: socketPath) { command in
            autoreleasepool {
                let response = controller.handleCommand(command)
                daemonLoop.refreshScheduleAsync()
                return response
            }
        }

        do {
            try ipcServer.start()
            DaemonLog.info("IPC server listening on \(socketPath)")
        } catch {
            DaemonLog.error("Failed to start IPC server at \(socketPath): \(error.localizedDescription)")
            sleepWatcher.stop()
            exit(1)
        }

        daemonLoop.start()

        // Graceful shutdown on SIGTERM / SIGINT.
        let shutdownQueue = DispatchQueue(label: "com.batterybullet.daemon.signals")
        var didShutdown = false
        let shutdownHandler: (String) -> Void = { sigName in
            guard !didShutdown else { return }
            didShutdown = true
            DaemonLog.info("Received \(sigName); shutting down cleanly...")
            daemonLoop.stop()
            ipcServer.stop()
            controller.shutdown(restoreNormalCharging: options.restoreOnExit)
            sleepWatcher.stop()
            DaemonLog.info("batterybulletd exited cleanly")
            exit(0)
        }

        signal(SIGTERM, SIG_IGN)
        let termSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: shutdownQueue)
        termSource.setEventHandler { shutdownHandler("SIGTERM") }
        termSource.resume()

        signal(SIGINT, SIG_IGN)
        let intSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: shutdownQueue)
        intSource.setEventHandler { shutdownHandler("SIGINT") }
        intSource.resume()

        // Keep references alive and run forever until signal exits.
        withExtendedLifetime((controller, sleepWatcher, ipcServer, daemonLoop, termSource, intSource)) {
            dispatchMain()
        }
    }
}
