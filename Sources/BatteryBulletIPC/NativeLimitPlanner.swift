import Foundation
import BatteryBulletCore

/// Turns the control engine's decision into a single target percentage for macOS's own limiter.
///
/// The SMC backends work by switching charging on and off every tick. The macOS limiter works
/// differently: it is given one target and holds it by itself (draining down to it if needed),
/// including while the Mac sleeps. So each engine state maps to "what should macOS hold right now".
public enum NativeLimitPlanner {
    /// Returns the percentage macOS should hold; 100 means "no limit".
    public static func target(decision: ControlDecision, stateOfCharge: Int) -> Int {
        let policy = decision.updatedPolicy
        guard policy.isEnabled else { return 100 }

        let floor = ControlEngine.hardDischargeFloorPercent
        let limit = min(100, max(floor, policy.chargeLimit))
        let holdHere = min(100, max(floor, stateOfCharge))

        switch decision.controlState {
        case .toppingUp:
            return 100

        case .discharging:
            return min(100, max(floor, policy.dischargeTargetPercent ?? limit))

        case .heatPaused, .manualPaused:
            // Stop where we are: a target equal to the current level neither charges nor drains.
            return holdHere

        case .calibrating:
            if decision.disableAdapter {
                if decision.updatedCalibration.phase == .returningToLimit {
                    return limit
                }
                let low = decision.updatedCalibration.lowTargetPercent
                return min(100, max(floor, low))
            }
            return decision.inhibitCharging ? holdHere : 100

        case .sailingDrifting:
            // Honor custom sailing bands by holding at the current SoC (never above limit)
            // so macOS does not micro-charge back up before hitting sailingFloorPercent.
            return min(limit, holdHere)

        case .holdingAtLimit, .chargingToLimit, .onBattery, .monitoringOnly:
            // Keep the limit registered even on battery, so it is already in force when plugged in.
            return limit
        }
    }
}
