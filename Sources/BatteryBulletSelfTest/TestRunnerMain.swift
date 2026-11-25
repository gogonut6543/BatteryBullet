import Foundation

public struct BBTestSuiteResult {
    public var passed = 0
    public var failed = 0
    public var failures: [String] = []

    public mutating func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #fileID, line: Int = #line) {
        if condition() {
            passed += 1
        } else {
            failed += 1
            failures.append("FAIL [\(file):\(line)] \(message)")
        }
    }

    public mutating func merge(_ other: BBTestSuiteResult) {
        passed += other.passed
        failed += other.failed
        failures.append(contentsOf: other.failures)
    }
}

@main
struct BatteryBulletSelfTestMain {
    static func main() {
        let args = Set(CommandLine.arguments.dropFirst())
        let runAll = args.isEmpty || args.contains("--all")
        var total = BBTestSuiteResult()

        if runAll || args.contains("--hardware") {
            let r = runHardwareTests()
            print("HardwareTests: \(r.passed) passed, \(r.failed) failed")
            total.merge(r)
        }
        if runAll || args.contains("--daemon") {
            let r = runDaemonTests()
            print("DaemonTests: \(r.passed) passed, \(r.failed) failed")
            total.merge(r)
        }
        if runAll || args.contains("--native") {
            let r = runNativeLimitTests()
            print("NativeLimitTests: \(r.passed) passed, \(r.failed) failed")
            total.merge(r)
        }
        if runAll || args.contains("--intelligence") {
            let r = runIntelligenceTests()
            print("IntelligenceTests: \(r.passed) passed, \(r.failed) failed")
            total.merge(r)
        }

        for f in total.failures {
            fputs("\(f)\n", stderr)
        }
        print("TOTAL: \(total.passed) passed, \(total.failed) failed")
        exit(total.failed == 0 ? 0 : 1)
    }
}
