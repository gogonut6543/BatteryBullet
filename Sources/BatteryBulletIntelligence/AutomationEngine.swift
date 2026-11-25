import Foundation
import CoreWLAN
import EventKit
import BatteryBulletCore

public struct AutomationMatch: Codable, Sendable, Equatable {
    public var profile: AutomationProfile
    public var reason: String

    public init(profile: AutomationProfile, reason: String) {
        self.profile = profile
        self.reason = reason
    }
}

/// Lightweight calendar event summary for travel lookahead matching & deterministic testing.
public struct CalendarEventSummary: Sendable, Equatable {
    public var title: String
    public var location: String?
    public var startDate: Date

    public init(title: String, location: String? = nil, startDate: Date) {
        self.title = title
        self.location = location
        self.startDate = startDate
    }
}

/// Context-aware Smart Automation & Profiles engine.
/// Evaluates Travel Calendar lookahead, High-Load Thermal protection, Schedule windows,
/// Wi-Fi SSID matching, and USB-C PD Charger Wattage tiers in strict priority order.
public final class AutomationEngine: @unchecked Sendable {
    private let directory: URL
    private let profilesURL: URL
    private let lock = NSLock()

    /// Optional injectable Wi-Fi SSID hook (used for deterministic testing; defaults to CoreWLAN).
    public var wifiSSIDProvider: (@Sendable () -> String?)?

    /// Optional injectable Calendar event hook (used for deterministic testing; defaults to EventKit when authorized).
    public var calendarEventsProvider: (@Sendable (Date, Date) -> [CalendarEventSummary])?

    public init(directory: URL = BatteryBulletPaths.appSupportDirectory) {
        self.directory = directory
        self.profilesURL = directory.appendingPathComponent("profiles.json")
    }

    /// Five flagship built-in profiles that make BatteryBullet proactively smarter than static charge limiters.
    public static func defaultProfiles() -> [AutomationProfile] {
        [
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000001") ?? UUID(),
                name: "Precision Desk",
                subtitle: "75% limit, 5% sailing, 36°C heat guard on ≥65W desk chargers",
                icon: "desktopcomputer",
                isEnabled: true,
                priority: 50,
                trigger: AutomationTrigger(
                    kind: .chargerWattage,
                    minChargerWatts: 65,
                    maxChargerWatts: nil
                ),
                chargeLimit: 75,
                sailingDrop: 5,
                sailingEnabled: true,
                heatProtectionMaxC: 36.0,
                topUpOnMatch: false
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000002") ?? UUID(),
                name: "Travel Ready",
                subtitle: "Auto Top-Up to 100% 3h before flights, trains, or trips",
                icon: "airplane.departure",
                isEnabled: true,
                priority: 95,
                trigger: AutomationTrigger(
                    kind: .calendarEvent,
                    calendarKeywords: ["flight", "airport", "travel", "trip", "train", "offsite"],
                    calendarLeadHours: 3
                ),
                chargeLimit: 100,
                sailingDrop: 5,
                sailingEnabled: false,
                heatProtectionMaxC: 37.0,
                topUpOnMatch: true
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000003") ?? UUID(),
                name: "Studio Heavy Load",
                subtitle: "65% limit & strict 34°C heat guard under ≥35W sustained load",
                icon: "flame.fill",
                isEnabled: true,
                priority: 85,
                trigger: AutomationTrigger(
                    kind: .highLoadThermal,
                    minSystemWatts: 35.0
                ),
                chargeLimit: 65,
                sailingDrop: 5,
                sailingEnabled: true,
                heatProtectionMaxC: 34.0,
                topUpOnMatch: false
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000004") ?? UUID(),
                name: "Night Quiet",
                subtitle: "22:00–07:00 overnight 70% cap, 10% sailing, gentle thermal cap",
                icon: "moon.stars.fill",
                isEnabled: true,
                priority: 65,
                trigger: AutomationTrigger(
                    kind: .schedule,
                    startHour: 22,
                    startMinute: 0,
                    endHour: 7,
                    endMinute: 0,
                    weekdays: [1, 2, 3, 4, 5, 6, 7]
                ),
                chargeLimit: 70,
                sailingDrop: 10,
                sailingEnabled: true,
                heatProtectionMaxC: 34.0,
                topUpOnMatch: false
            ),
            AutomationProfile(
                id: UUID(uuidString: "11111111-1111-4111-8111-000000000005") ?? UUID(),
                name: "Portable USB-C",
                subtitle: "85% limit on compact 15W–45W portable chargers",
                icon: "cable.connector",
                isEnabled: true,
                priority: 45,
                trigger: AutomationTrigger(
                    kind: .chargerWattage,
                    minChargerWatts: 15,
                    maxChargerWatts: 45
                ),
                chargeLimit: 85,
                sailingDrop: 5,
                sailingEnabled: true,
                heatProtectionMaxC: 36.0,
                topUpOnMatch: false
            )
        ]
    }

    public func loadProfiles() -> [AutomationProfile] {
        lock.lock()
        defer { lock.unlock() }

        guard let data = try? Data(contentsOf: profilesURL) else {
            return Self.defaultProfiles()
        }
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode([AutomationProfile].self, from: data) {
            return decoded
        }
        return Self.defaultProfiles()
    }

    public func saveProfiles(_ profiles: [AutomationProfile]) {
        lock.lock()
        defer { lock.unlock() }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(profiles) {
            try? data.write(to: profilesURL, options: .atomic)
        }
    }

    public func currentWiFiSSID() -> String? {
        if let custom = wifiSSIDProvider {
            return custom()
        }
        return CWWiFiClient.shared().interface()?.ssid()
    }

    public func evaluate(
        profiles: [AutomationProfile],
        snapshot: BatteryTelemetrySnapshot,
        now: Date = Date()
    ) -> AutomationMatch? {
        evaluate(profiles: profiles, snapshot: snapshot, charger: nil, now: now)
    }

    /// Priority-ordered evaluation supporting named USB-C charger fingerprint binding (`boundProfileID`),
    /// which takes top priority whenever that specific charger is physically connected.
    public func evaluate(
        profiles: [AutomationProfile],
        snapshot: BatteryTelemetrySnapshot,
        charger: ChargerFingerprint?,
        now: Date = Date()
    ) -> AutomationMatch? {
        if snapshot.isExternalConnected,
           let charger,
           let boundID = charger.boundProfileID,
           let boundProfile = profiles.first(where: { $0.id == boundID && $0.isEnabled }) {
            let label = charger.customName.isEmpty ? "\(charger.ratedWatts)W USB-C" : charger.customName
            return AutomationMatch(
                profile: boundProfile,
                reason: "Bound to charger \"\(label)\" (\(charger.ratedWatts)W)"
            )
        }

        let enabled = profiles
            .filter(\.isEnabled)
            .sorted { lhs, rhs in
                if lhs.priority != rhs.priority {
                    return lhs.priority > rhs.priority
                }
                return lhs.name < rhs.name
            }

        var cachedSSID: String?? = nil

        for profile in enabled {
            if let reason = matchReason(
                for: profile,
                snapshot: snapshot,
                now: now,
                wifiLookup: {
                    if let existing = cachedSSID {
                        return existing
                    }
                    let fetched = self.currentWiFiSSID()
                    cachedSSID = fetched
                    return fetched
                }
            ) {
                return AutomationMatch(profile: profile, reason: reason)
            }
        }
        return nil
    }

    // MARK: - Trigger Evaluators

    private func matchReason(
        for profile: AutomationProfile,
        snapshot: BatteryTelemetrySnapshot,
        now: Date,
        wifiLookup: () -> String?
    ) -> String? {
        let t = profile.trigger
        switch t.kind {
        case .manual:
            return nil

        case .schedule:
            return evaluateSchedule(trigger: t, now: now)

        case .wifiSSID:
            guard let expected = t.wifiSSID?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !expected.isEmpty,
                  let actual = wifiLookup()?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !actual.isEmpty else {
                return nil
            }
            if actual.caseInsensitiveCompare(expected) == .orderedSame {
                return "Connected to Wi-Fi \"\(actual)\""
            }
            return nil

        case .chargerWattage:
            guard snapshot.isExternalConnected,
                  snapshot.adapter.isConnected,
                  snapshot.adapter.ratedWatts > 0 else {
                return nil
            }
            let watts = snapshot.adapter.ratedWatts
            if let minW = t.minChargerWatts, watts < minW {
                return nil
            }
            if let maxW = t.maxChargerWatts, watts > maxW {
                return nil
            }
            let desc = snapshot.adapter.description.isEmpty ? "USB-C PD" : snapshot.adapter.description
            return "Connected to \(watts)W adapter (\(desc))"

        case .calendarEvent:
            return evaluateCalendar(trigger: t, now: now)

        case .highLoadThermal:
            let minWatts = t.minSystemWatts ?? 35.0
            if snapshot.powerFlow.systemLoadWatts >= minWatts {
                return String(
                    format: "High system load (%.1fW ≥ %.0fW)",
                    snapshot.powerFlow.systemLoadWatts,
                    minWatts
                )
            }
            if snapshot.thermals.batteryTempC >= 38.0 {
                return String(
                    format: "Elevated battery temperature (%.1f°C ≥ 38°C)",
                    snapshot.thermals.batteryTempC
                )
            }
            return nil
        }
    }

    private func evaluateSchedule(trigger t: AutomationTrigger, now: Date) -> String? {
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute, .weekday], from: now)
        guard let curHour = comps.hour,
              let curMinute = comps.minute,
              let curWeekday = comps.weekday else {
            return nil
        }

        let startH = t.startHour ?? 0
        let startM = t.startMinute ?? 0
        let endH = t.endHour ?? 23
        let endM = t.endMinute ?? 59

        let startTotal = startH * 60 + startM
        let endTotal = endH * 60 + endM
        let curTotal = curHour * 60 + curMinute
        let allowedDays = (t.weekdays?.isEmpty == false) ? Set(t.weekdays!) : Set(1...7)

        let matches: Bool
        if startTotal <= endTotal {
            matches = allowedDays.contains(curWeekday) && curTotal >= startTotal && curTotal < endTotal
        } else {
            // Overnight window (e.g. 22:00 -> 07:00)
            if curTotal >= startTotal {
                matches = allowedDays.contains(curWeekday)
            } else if curTotal < endTotal {
                let yesterdayWeekday = curWeekday == 1 ? 7 : (curWeekday - 1)
                matches = allowedDays.contains(yesterdayWeekday)
            } else {
                matches = false
            }
        }

        guard matches else { return nil }
        return String(format: "Active schedule window (%02d:%02d–%02d:%02d)", startH, startM, endH, endM)
    }

    private func evaluateCalendar(trigger t: AutomationTrigger, now: Date) -> String? {
        let keywords = (t.calendarKeywords ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keywords.isEmpty else { return nil }

        let leadHours = max(1, t.calendarLeadHours ?? 3)
        let horizon = now.addingTimeInterval(Double(leadHours) * 3600.0)
        let events = fetchUpcomingCalendarEvents(from: now, to: horizon)
        guard !events.isEmpty else { return nil }

        for event in events.sorted(by: { $0.startDate < $1.startDate }) {
            let haystack = (event.title + " " + (event.location ?? "")).lowercased()
            if let matchedKeyword = keywords.first(where: { haystack.contains($0) }) {
                let minsUntil = max(0, Int(round(event.startDate.timeIntervalSince(now) / 60.0)))
                let timeDesc = minsUntil >= 60
                    ? "\(minsUntil / 60)h \(minsUntil % 60)m"
                    : "\(minsUntil)m"
                return "Upcoming \"\(event.title)\" (matched '\(matchedKeyword)') in \(timeDesc)"
            }
        }
        return nil
    }

    /// Queries macOS EventKit strictly when full calendar access is already granted.
    /// NEVER prompts or blocks during background profile evaluation.
    private func fetchUpcomingCalendarEvents(from start: Date, to end: Date) -> [CalendarEventSummary] {
        if let custom = calendarEventsProvider {
            return custom(start, end)
        }

        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            return []
        }

        let store = EKEventStore()
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        let ekEvents = store.events(matching: predicate)
        return ekEvents
            .filter { !$0.isAllDay && $0.startDate >= start && $0.startDate <= end }
            .map {
                CalendarEventSummary(
                    title: $0.title ?? "",
                    location: $0.location,
                    startDate: $0.startDate
                )
            }
    }
}

/// Decision emitted by `AutoSwitchCoordinator` on each evaluation tick.
public struct AutoSwitchDecision: Sendable, Equatable {
    public var shouldApply: Bool
    public var match: AutomationMatch?
    public var appliedPolicy: ChargePolicy?
    public var isManualOverridePinned: Bool
    public var cooldownRemainingSeconds: TimeInterval
    public var statusReason: String

    public init(
        shouldApply: Bool,
        match: AutomationMatch? = nil,
        appliedPolicy: ChargePolicy? = nil,
        isManualOverridePinned: Bool = false,
        cooldownRemainingSeconds: TimeInterval = 0,
        statusReason: String = ""
    ) {
        self.shouldApply = shouldApply
        self.match = match
        self.appliedPolicy = appliedPolicy
        self.isManualOverridePinned = isManualOverridePinned
        self.cooldownRemainingSeconds = cooldownRemainingSeconds
        self.statusReason = statusReason
    }
}

/// Coordinates true automatic Smart Profile switching with a 60-second anti-flap cooldown
/// and a `manualOverridePinned` latch that pauses auto-switching when the user manually
/// adjusts the charge slider until unpinned or the charger unplugs/replugs.
public final class AutoSwitchCoordinator: @unchecked Sendable {
    public let cooldownSeconds: TimeInterval
    private let lock = NSLock()

    private var _isEnabled: Bool
    private var _manualOverridePinned: Bool = false
    private var _lastAppliedProfileID: UUID? = nil
    private var _lastSwitchAt: Date? = nil
    private var lastExternalConnected: Bool? = nil
    private var lastChargerSignature: String? = nil

    public var isEnabled: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _isEnabled }
        set { lock.lock(); defer { lock.unlock() }; _isEnabled = newValue }
    }

    public var manualOverridePinned: Bool {
        lock.lock(); defer { lock.unlock() }
        return _manualOverridePinned
    }

    public var lastAppliedProfileID: UUID? {
        lock.lock(); defer { lock.unlock() }
        return _lastAppliedProfileID
    }

    public var lastSwitchAt: Date? {
        lock.lock(); defer { lock.unlock() }
        return _lastSwitchAt
    }

    public init(cooldownSeconds: TimeInterval = 60.0, isEnabled: Bool = true) {
        self.cooldownSeconds = max(0.0, cooldownSeconds)
        self._isEnabled = isEnabled
    }

    /// Pins manual control (call when user drags the limit slider or manually edits policy).
    public func pinManualOverride() {
        lock.lock()
        defer { lock.unlock() }
        _manualOverridePinned = true
    }

    /// Resumes automatic profile switching immediately.
    public func unpinManualOverride() {
        lock.lock()
        defer { lock.unlock() }
        _manualOverridePinned = false
    }

    /// Evaluates whether a profile transition should apply a new `ChargePolicy` right now.
    public func evaluateSwitch(
        engine: AutomationEngine,
        profiles: [AutomationProfile],
        snapshot: BatteryTelemetrySnapshot,
        currentPolicy: ChargePolicy,
        charger: ChargerFingerprint? = nil,
        now: Date = Date()
    ) -> AutoSwitchDecision {
        lock.lock()
        defer { lock.unlock() }

        // Detect physical charger unplug/replug or brick swap -> auto-release manual pin
        let powerStateChanged = (lastExternalConnected != nil && lastExternalConnected != snapshot.isExternalConnected)
        let currentSig = snapshot.isExternalConnected ? charger?.signature : nil
        let chargerSwapped = (lastChargerSignature != nil && currentSig != nil && lastChargerSignature != currentSig)
        if _manualOverridePinned && (powerStateChanged || chargerSwapped) {
            _manualOverridePinned = false
        }
        lastExternalConnected = snapshot.isExternalConnected
        lastChargerSignature = currentSig

        let match = engine.evaluate(profiles: profiles, snapshot: snapshot, charger: charger, now: now)

        guard _isEnabled else {
            return AutoSwitchDecision(
                shouldApply: false,
                match: match,
                isManualOverridePinned: _manualOverridePinned,
                statusReason: "Auto-switching disabled"
            )
        }

        if _manualOverridePinned {
            return AutoSwitchDecision(
                shouldApply: false,
                match: match,
                isManualOverridePinned: true,
                statusReason: "Manual override pinned — unplug/replug or tap Resume Auto"
            )
        }

        guard let match else {
            return AutoSwitchDecision(
                shouldApply: false,
                match: nil,
                isManualOverridePinned: false,
                statusReason: "No automation profile matched"
            )
        }

        let target = match.profile
        let alreadyMatchesPolicy =
            _lastAppliedProfileID == target.id &&
            currentPolicy.chargeLimit == target.chargeLimit &&
            currentPolicy.sailing.enabled == target.sailingEnabled &&
            currentPolicy.sailing.dropPercent == target.sailingDrop &&
            currentPolicy.topUpActive == target.topUpOnMatch &&
            abs(currentPolicy.heatProtection.maxTempC - target.heatProtectionMaxC) < 0.1

        if alreadyMatchesPolicy {
            return AutoSwitchDecision(
                shouldApply: false,
                match: match,
                isManualOverridePinned: false,
                statusReason: "Active profile \(target.name) already enforced"
            )
        }

        // Enforce 60s anti-flap cooldown between distinct profile switches
        if let prevID = _lastAppliedProfileID,
           prevID != target.id,
           let lastAt = _lastSwitchAt {
            let elapsed = now.timeIntervalSince(lastAt)
            if elapsed < cooldownSeconds {
                let remaining = max(0.0, cooldownSeconds - elapsed)
                return AutoSwitchDecision(
                    shouldApply: false,
                    match: match,
                    isManualOverridePinned: false,
                    cooldownRemainingSeconds: remaining,
                    statusReason: String(format: "Anti-flap cooldown (%.0fs remaining before switching to %@)", remaining, target.name)
                )
            }
        }

        var nextPolicy = currentPolicy
        nextPolicy.chargeLimit = min(100, max(20, target.chargeLimit))
        nextPolicy.sailing = SailingConfig(
            enabled: target.sailingEnabled,
            dropPercent: min(30, max(1, target.sailingDrop))
        )
        nextPolicy.heatProtection.maxTempC = target.heatProtectionMaxC
        nextPolicy.heatProtection.resumeTempC = min(
            nextPolicy.heatProtection.resumeTempC,
            max(20.0, target.heatProtectionMaxC - 4.0)
        )
        nextPolicy.topUpActive = target.topUpOnMatch
        nextPolicy.activeProfileName = target.name

        _lastAppliedProfileID = target.id
        _lastSwitchAt = now

        return AutoSwitchDecision(
            shouldApply: true,
            match: match,
            appliedPolicy: nextPolicy,
            isManualOverridePinned: false,
            cooldownRemainingSeconds: 0,
            statusReason: "Switched to \(target.name) (\(match.reason))"
        )
    }
}
