import AppKit
import Darwin
import Foundation
import IOKit.ps

// MARK: - Snapshot Models

public struct DiskUsageSnapshot: Equatable, Sendable {
    public nonisolated static let warningThreshold: Double = 0.90

    public let volumeName: String
    public let totalBytes: Int64
    public let availableBytes: Int64
    public let usedBytes: Int64
    public let usageFraction: Double

    public var isWarningThreshold: Bool {
        usageFraction >= Self.warningThreshold
    }

    public init(
        volumeName: String,
        totalBytes: Int64,
        availableBytes: Int64
    ) {
        let safeTotal = max(Int64(0), totalBytes)
        let safeAvailable = min(safeTotal, max(Int64(0), availableBytes))
        let safeUsed = max(Int64(0), safeTotal - safeAvailable)
        let fraction = safeTotal > 0 ? min(1.0, max(0.0, Double(safeUsed) / Double(safeTotal))) : 0.0

        self.volumeName = volumeName
        self.totalBytes = safeTotal
        self.availableBytes = safeAvailable
        self.usedBytes = safeUsed
        self.usageFraction = fraction
    }
}

public struct BatterySnapshot: Equatable, Sendable {
    public let hasBattery: Bool
    public let chargePercent: Int?
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let conditionDescription: String?
    public let timeRemainingMinutes: Int?

    public init(
        hasBattery: Bool,
        chargePercent: Int? = nil,
        isCharging: Bool = false,
        isPluggedIn: Bool = false,
        conditionDescription: String? = nil,
        timeRemainingMinutes: Int? = nil
    ) {
        self.hasBattery = hasBattery
        self.chargePercent = chargePercent.map { min(100, max(0, $0)) }
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        self.conditionDescription = conditionDescription
        self.timeRemainingMinutes = timeRemainingMinutes
    }

    public nonisolated static let desktop = BatterySnapshot(hasBattery: false)
}

public enum MemoryPressureLevel: String, Equatable, Sendable {
    case normal
    case warning
    case critical

    public var localizedTitle: String {
        switch self {
        case .normal:
            return GotooL10n.text("aboutMac.memory.pressure.normal", defaultValue: "Normal")
        case .warning:
            return GotooL10n.text("aboutMac.memory.pressure.warning", defaultValue: "Elevated")
        case .critical:
            return GotooL10n.text("aboutMac.memory.pressure.critical", defaultValue: "Critical")
        }
    }
}

public struct MemorySnapshot: Equatable, Sendable {
    public let physicalBytes: Int64
    public let usedBytes: Int64
    public let activeBytes: Int64
    public let wiredBytes: Int64
    public let compressedBytes: Int64
    public let freeBytes: Int64
    public let swapUsedBytes: Int64
    public let swapTotalBytes: Int64
    public let pressureLevel: MemoryPressureLevel

    public var usageFraction: Double {
        guard physicalBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(physicalBytes)))
    }

    public init(
        physicalBytes: Int64,
        usedBytes: Int64,
        activeBytes: Int64,
        wiredBytes: Int64,
        compressedBytes: Int64,
        freeBytes: Int64,
        swapUsedBytes: Int64,
        swapTotalBytes: Int64,
        pressureLevel: MemoryPressureLevel
    ) {
        self.physicalBytes = max(0, physicalBytes)
        self.usedBytes = max(0, usedBytes)
        self.activeBytes = max(0, activeBytes)
        self.wiredBytes = max(0, wiredBytes)
        self.compressedBytes = max(0, compressedBytes)
        self.freeBytes = max(0, freeBytes)
        self.swapUsedBytes = max(0, swapUsedBytes)
        self.swapTotalBytes = max(0, swapTotalBytes)
        self.pressureLevel = pressureLevel
    }
}

public enum SystemThermalLevel: String, Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical

    public init(processInfoState: ProcessInfo.ThermalState) {
        switch processInfoState {
        case .nominal:
            self = .nominal
        case .fair:
            self = .fair
        case .serious:
            self = .serious
        case .critical:
            self = .critical
        @unknown default:
            self = .nominal
        }
    }

    public var localizedTitle: String {
        switch self {
        case .nominal:
            return GotooL10n.text("aboutMac.thermal.nominal", defaultValue: "Nominal")
        case .fair:
            return GotooL10n.text("aboutMac.thermal.fair", defaultValue: "Fair")
        case .serious:
            return GotooL10n.text("aboutMac.thermal.serious", defaultValue: "Warm")
        case .critical:
            return GotooL10n.text("aboutMac.thermal.critical", defaultValue: "Hot")
        }
    }
}

public struct ChipThermalSnapshot: Equatable, Sendable {
    public let chipName: String
    public let modelIdentifier: String
    public let totalCores: Int
    public let performanceCores: Int?
    public let efficiencyCores: Int?
    public let thermalState: SystemThermalLevel

    public init(
        chipName: String,
        modelIdentifier: String,
        totalCores: Int,
        performanceCores: Int? = nil,
        efficiencyCores: Int? = nil,
        thermalState: SystemThermalLevel
    ) {
        self.chipName = chipName
        self.modelIdentifier = modelIdentifier
        self.totalCores = max(1, totalCores)
        self.performanceCores = performanceCores
        self.efficiencyCores = efficiencyCores
        self.thermalState = thermalState
    }
}

public struct DisplaySnapshot: Equatable, Sendable {
    public let name: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let backingScaleFactor: Double
    public let refreshRateHz: Int?
    public let isMain: Bool

    public init(
        name: String,
        pixelWidth: Int,
        pixelHeight: Int,
        backingScaleFactor: Double,
        refreshRateHz: Int? = nil,
        isMain: Bool = false
    ) {
        self.name = name
        self.pixelWidth = max(0, pixelWidth)
        self.pixelHeight = max(0, pixelHeight)
        self.backingScaleFactor = max(1.0, backingScaleFactor)
        self.refreshRateHz = refreshRateHz
        self.isMain = isMain
    }
}

public enum SecurityCheckState: String, Equatable, Sendable {
    case enabled
    case disabled
    case unavailable

    public var localizedTitle: String {
        switch self {
        case .enabled:
            return GotooL10n.text("aboutMac.security.enabled", defaultValue: "Enabled")
        case .disabled:
            return GotooL10n.text("aboutMac.security.disabled", defaultValue: "Disabled")
        case .unavailable:
            return GotooL10n.text("aboutMac.security.unavailable", defaultValue: "Unavailable")
        }
    }
}

public struct SecuritySnapshot: Equatable, Sendable {
    public let fileVault: SecurityCheckState
    public let firewall: SecurityCheckState
    public let sip: SecurityCheckState
    public let gatekeeper: SecurityCheckState

    public init(
        fileVault: SecurityCheckState = .unavailable,
        firewall: SecurityCheckState = .unavailable,
        sip: SecurityCheckState = .unavailable,
        gatekeeper: SecurityCheckState = .unavailable
    ) {
        self.fileVault = fileVault
        self.firewall = firewall
        self.sip = sip
        self.gatekeeper = gatekeeper
    }
}

public struct SoftwareSnapshot: Equatable, Sendable {
    public let osVersionString: String
    public let kernelVersion: String
    public let packageReport: PackageInspectionReport?
    public let isLoadingPackages: Bool

    public init(
        osVersionString: String,
        kernelVersion: String,
        packageReport: PackageInspectionReport? = nil,
        isLoadingPackages: Bool = false
    ) {
        self.osVersionString = osVersionString
        self.kernelVersion = kernelVersion
        self.packageReport = packageReport
        self.isLoadingPackages = isLoadingPackages
    }
}

public struct SidebarMacSummary: Equatable, Sendable {
    public let hostName: String
    public let hasBattery: Bool
    public let disk: DiskUsageSnapshot
    public let memoryPressure: MemoryPressureLevel
    public let battery: BatterySnapshot
    public let thermalState: SystemThermalLevel

    public init(
        hostName: String,
        hasBattery: Bool,
        disk: DiskUsageSnapshot,
        memoryPressure: MemoryPressureLevel,
        battery: BatterySnapshot,
        thermalState: SystemThermalLevel
    ) {
        self.hostName = hostName
        self.hasBattery = hasBattery
        self.disk = disk
        self.memoryPressure = memoryPressure
        self.battery = battery
        self.thermalState = thermalState
    }
}

public struct SystemDiagnosticsSnapshot: Equatable, Sendable {
    public nonisolated static let redactedUserName = "you"
    public nonisolated static let redactedHostName = "this-mac"
    public nonisolated static let redactedIdentity = "you@this-mac"

    public let hostName: String
    public let userName: String
    public let disk: DiskUsageSnapshot
    public let battery: BatterySnapshot
    public let memory: MemorySnapshot
    public let chipThermal: ChipThermalSnapshot
    public let displays: [DisplaySnapshot]
    public let security: SecuritySnapshot
    public let software: SoftwareSnapshot

    public init(
        hostName: String,
        userName: String,
        disk: DiskUsageSnapshot,
        battery: BatterySnapshot,
        memory: MemorySnapshot,
        chipThermal: ChipThermalSnapshot,
        displays: [DisplaySnapshot],
        security: SecuritySnapshot,
        software: SoftwareSnapshot
    ) {
        self.hostName = hostName
        self.userName = userName
        self.disk = disk
        self.battery = battery
        self.memory = memory
        self.chipThermal = chipThermal
        self.displays = displays
        self.security = security
        self.software = software
    }

    public func withSoftware(_ updatedSoftware: SoftwareSnapshot) -> SystemDiagnosticsSnapshot {
        SystemDiagnosticsSnapshot(
            hostName: hostName,
            userName: userName,
            disk: disk,
            battery: battery,
            memory: memory,
            chipThermal: chipThermal,
            displays: displays,
            security: security,
            software: updatedSoftware
        )
    }

    public func displayHostName(hideNames: Bool) -> String {
        hideNames ? Self.redactedHostName : hostName
    }

    public func displayIdentity(hideNames: Bool) -> String {
        if hideNames {
            return Self.redactedIdentity
        }
        return "\(userName)@\(hostName)"
    }

    /// Formats a structured plain-text diagnostic summary suitable for clipboard sharing.
    /// Strictly honors `hideNames` (`you@this-mac`) and never includes hardware serial numbers.
    public func formattedPlainText(hideNames: Bool) -> String {
        let identity = displayIdentity(hideNames: hideNames)
        let host = displayHostName(hideNames: hideNames)

        let diskUsedText = ByteCountFormatter.string(fromByteCount: disk.usedBytes, countStyle: .file)
        let diskTotalText = ByteCountFormatter.string(fromByteCount: disk.totalBytes, countStyle: .file)
        let diskAvailText = ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)
        let diskPercent = Int((disk.usageFraction * 100).rounded())

        let ramTotalText = ByteCountFormatter.string(fromByteCount: memory.physicalBytes, countStyle: .memory)
        let ramUsedText = ByteCountFormatter.string(fromByteCount: memory.usedBytes, countStyle: .memory)
        let swapUsedText = ByteCountFormatter.string(fromByteCount: memory.swapUsedBytes, countStyle: .memory)
        let swapTotalText = ByteCountFormatter.string(fromByteCount: memory.swapTotalBytes, countStyle: .memory)

        var lines: [String] = []
        lines.append("About This Mac (\(identity))")
        lines.append("Host: \(host)")
        lines.append("")

        lines.append("[Chip & Thermal]")
        lines.append("Chip: \(chipThermal.chipName)")
        lines.append("Model: \(chipThermal.modelIdentifier)")
        if let perf = chipThermal.performanceCores, let eff = chipThermal.efficiencyCores {
            lines.append("Cores: \(chipThermal.totalCores) (\(perf) performance, \(eff) efficiency)")
        } else {
            lines.append("Cores: \(chipThermal.totalCores)")
        }
        lines.append("Thermal State: \(chipThermal.thermalState.localizedTitle)")
        lines.append("")

        lines.append("[Memory & Swap]")
        lines.append("Memory: \(ramUsedText) / \(ramTotalText) (Pressure: \(memory.pressureLevel.localizedTitle))")
        lines.append("Swap: \(swapUsedText) / \(swapTotalText)")
        lines.append("")

        lines.append("[Startup Disk]")
        lines.append("Volume: \(disk.volumeName)")
        lines.append("Usage: \(diskUsedText) / \(diskTotalText) (\(diskPercent)%, \(diskAvailText) free)")
        lines.append("")

        lines.append("[Battery]")
        if battery.hasBattery {
            let pct = battery.chargePercent.map { "\($0)%" } ?? "Unavailable"
            let powerState = battery.isCharging ? "Charging" : (battery.isPluggedIn ? "Plugged In" : "On Battery")
            var batteryLine = "Charge: \(pct) (\(powerState))"
            if let condition = battery.conditionDescription, !condition.isEmpty {
                batteryLine += " · Condition: \(condition)"
            }
            lines.append(batteryLine)
        } else {
            lines.append("Power: AC Power (No internal battery)")
        }
        lines.append("")

        lines.append("[Displays]")
        if displays.isEmpty {
            lines.append("None detected")
        } else {
            for display in displays {
                let scale = display.backingScaleFactor > 1.0 ? " @\(Int(display.backingScaleFactor.rounded()))x" : ""
                let refresh = display.refreshRateHz.map { " \($0)Hz" } ?? ""
                let mainSuffix = display.isMain ? " (Main)" : ""
                lines.append("- \(display.name): \(display.pixelWidth)x\(display.pixelHeight)\(scale)\(refresh)\(mainSuffix)")
            }
        }
        lines.append("")

        lines.append("[Security]")
        lines.append("FileVault: \(security.fileVault.localizedTitle)")
        lines.append("Firewall: \(security.firewall.localizedTitle)")
        lines.append("SIP: \(security.sip.localizedTitle)")
        lines.append("Gatekeeper: \(security.gatekeeper.localizedTitle)")
        lines.append("")

        lines.append("[Software]")
        lines.append("macOS: \(software.osVersionString)")
        lines.append("Kernel: \(software.kernelVersion)")
        if let report = software.packageReport {
            let availableManagers = report.managers.filter(\.available)
            if availableManagers.isEmpty {
                lines.append("CLI Packages: None detected")
            } else {
                let managerSummary = availableManagers.map { "\($0.manager.displayName): \($0.packageCount)" }.joined(separator: ", ")
                lines.append("CLI Packages (\(report.totalPackageCount) total): \(managerSummary)")
            }
        } else if software.isLoadingPackages {
            lines.append("CLI Packages: Scanning...")
        } else {
            lines.append("CLI Packages: Unavailable")
        }

        return lines.joined(separator: "\n")
    }

    /// Evaluates the diagnostic snapshot and returns prioritized health checkup items
    /// with critical and warning findings ordered ahead of healthy items.
    public func checkupItems() -> [SystemCheckupItem] {
        var rawItems: [SystemCheckupItem] = []

        // 1. Startup Disk
        let diskPercent = Int((disk.usageFraction * 100).rounded())
        let diskAvailText = ByteCountFormatter.string(fromByteCount: disk.availableBytes, countStyle: .file)
        let diskSeverity: SystemCheckupSeverity
        let diskAction: SystemCheckupAction?
        if disk.usageFraction >= 0.95 {
            diskSeverity = .critical
            diskAction = .freeUpSpace
        } else if disk.isWarningThreshold {
            diskSeverity = .warning
            diskAction = .freeUpSpace
        } else {
            diskSeverity = .healthy
            diskAction = nil
        }
        let diskDetail = String(
            format: GotooL10n.text("aboutMac.checkup.disk.detail", defaultValue: "%d%% used · %@ free"),
            diskPercent,
            diskAvailText
        )
        rawItems.append(
            SystemCheckupItem(
                id: "checkup.startupDisk",
                category: .startupDisk,
                severity: diskSeverity,
                title: GotooL10n.text("aboutMac.section.startupDisk", defaultValue: "Startup Disk"),
                detail: diskDetail,
                symbolName: "internaldrive",
                action: diskAction
            ))

        // 2. Memory Pressure
        let memUsedText = ByteCountFormatter.string(fromByteCount: memory.usedBytes, countStyle: .memory)
        let memPhysText = ByteCountFormatter.string(fromByteCount: memory.physicalBytes, countStyle: .memory)
        let memSeverity: SystemCheckupSeverity =
            switch memory.pressureLevel {
            case .critical: .critical
            case .warning: .warning
            case .normal: .healthy
            }
        rawItems.append(
            SystemCheckupItem(
                id: "checkup.memory",
                category: .memory,
                severity: memSeverity,
                title: GotooL10n.text("aboutMac.memory.pressure", defaultValue: "Memory Pressure"),
                detail: "\(memory.pressureLevel.localizedTitle) · \(memUsedText) / \(memPhysText)",
                symbolName: "memorychip",
                action: nil
            ))

        // 3. Thermal State
        let thermalSeverity: SystemCheckupSeverity =
            switch chipThermal.thermalState {
            case .critical: .critical
            case .serious: .warning
            case .nominal, .fair: .healthy
            }
        rawItems.append(
            SystemCheckupItem(
                id: "checkup.thermal",
                category: .thermal,
                severity: thermalSeverity,
                title: GotooL10n.text("aboutMac.chip.thermal", defaultValue: "Thermal State"),
                detail: chipThermal.thermalState.localizedTitle,
                symbolName: "thermometer.medium",
                action: nil
            ))

        // 4. Security
        var disabledChecks: [String] = []
        if security.fileVault == .disabled {
            disabledChecks.append(GotooL10n.text("aboutMac.security.fileVault", defaultValue: "FileVault"))
        }
        if security.firewall == .disabled {
            disabledChecks.append(GotooL10n.text("aboutMac.security.firewall", defaultValue: "Firewall"))
        }
        if security.sip == .disabled {
            disabledChecks.append(GotooL10n.text("aboutMac.security.sipShort", defaultValue: "SIP"))
        }
        if security.gatekeeper == .disabled {
            disabledChecks.append(GotooL10n.text("aboutMac.security.gatekeeper", defaultValue: "Gatekeeper"))
        }

        let securitySeverity: SystemCheckupSeverity
        let securityDetail: String
        if !disabledChecks.isEmpty {
            securitySeverity = security.sip == .disabled ? .critical : .warning
            securityDetail = String(
                format: GotooL10n.text("aboutMac.checkup.security.disabledList", defaultValue: "Disabled: %@"),
                disabledChecks.joined(separator: ", ")
            )
        } else {
            securitySeverity = .healthy
            let allEnabled =
                security.fileVault == .enabled
                && security.firewall == .enabled
                && security.sip == .enabled
                && security.gatekeeper == .enabled
            securityDetail =
                allEnabled
                ? GotooL10n.text("aboutMac.checkup.security.allEnabled", defaultValue: "All protections enabled")
                : GotooL10n.text("aboutMac.checkup.security.noneDisabled", defaultValue: "No disabled protections")
        }
        rawItems.append(
            SystemCheckupItem(
                id: "checkup.security",
                category: .security,
                severity: securitySeverity,
                title: GotooL10n.text("aboutMac.section.security", defaultValue: "Security"),
                detail: securityDetail,
                symbolName: "lock.shield",
                action: nil
            ))

        // 5. Battery (only on portable Macs with internal battery)
        if battery.hasBattery {
            let chargeText = battery.chargePercent.map { "\($0)%" } ?? GotooL10n.text("aboutMac.security.unavailable", defaultValue: "Unavailable")
            let isLowUnplugged = (battery.chargePercent ?? 100) <= 15 && !battery.isPluggedIn
            let conditionLower = (battery.conditionDescription ?? "").lowercased()
            let hasDegradedCondition =
                !conditionLower.isEmpty
                && conditionLower != "good"
                && conditionLower != "normal"
            let batterySeverity: SystemCheckupSeverity = (isLowUnplugged || hasDegradedCondition) ? .warning : .healthy
            let batteryDetail: String
            if let condition = battery.conditionDescription, !condition.isEmpty {
                batteryDetail = "\(chargeText) · \(condition)"
            } else {
                batteryDetail = chargeText
            }
            rawItems.append(
                SystemCheckupItem(
                    id: "checkup.battery",
                    category: .battery,
                    severity: batterySeverity,
                    title: GotooL10n.text("aboutMac.section.battery", defaultValue: "Battery"),
                    detail: batteryDetail,
                    symbolName: "battery.100",
                    action: nil
                ))
        }

        return rawItems.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.severity != rhs.element.severity {
                    return lhs.element.severity < rhs.element.severity
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

// MARK: - Prioritized Health Checkup Models

public enum SystemCheckupSeverity: Int, Comparable, Equatable, Sendable {
    case critical = 0
    case warning = 1
    case healthy = 2

    public static func < (lhs: SystemCheckupSeverity, rhs: SystemCheckupSeverity) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var localizedTitle: String {
        switch self {
        case .critical:
            return GotooL10n.text("aboutMac.checkup.severity.critical", defaultValue: "Critical")
        case .warning:
            return GotooL10n.text("aboutMac.checkup.severity.warning", defaultValue: "Attention")
        case .healthy:
            return GotooL10n.text("aboutMac.checkup.severity.healthy", defaultValue: "Healthy")
        }
    }

    public var symbolName: String {
        switch self {
        case .critical:
            return "exclamationmark.octagon.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .healthy:
            return "checkmark.circle.fill"
        }
    }
}

public enum SystemCheckupCategory: String, Equatable, Sendable {
    case startupDisk
    case memory
    case thermal
    case security
    case battery
}

public enum SystemCheckupAction: Equatable, Sendable {
    case freeUpSpace
}

public struct SystemCheckupItem: Equatable, Identifiable, Sendable {
    public let id: String
    public let category: SystemCheckupCategory
    public let severity: SystemCheckupSeverity
    public let title: String
    public let detail: String
    public let symbolName: String
    public let action: SystemCheckupAction?

    public init(
        id: String,
        category: SystemCheckupCategory,
        severity: SystemCheckupSeverity,
        title: String,
        detail: String,
        symbolName: String,
        action: SystemCheckupAction? = nil
    ) {
        self.id = id
        self.category = category
        self.severity = severity
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.action = action
    }
}

// MARK: - Read-Only System Diagnostics Service

/// Strictly read-only macOS system diagnostics collector.
///
/// Privacy & safety guarantees:
/// - Never reads hardware serial numbers.
/// - Never persists diagnostic snapshots to disk.
/// - Never transmits telemetry over the network.
/// - Uses bounded timeouts for read-only CLI security checks and reuses `DeveloperPackageInspectorService`.
public enum SystemDiagnosticsService {
    public nonisolated static let securityCommandTimeoutSeconds: TimeInterval = 2.5
    public nonisolated static let packageCommandTimeoutSeconds: TimeInterval = 6.0

    // MARK: - Fast In-Process Collectors

    public nonisolated static func readHostName() -> String {
        let raw = ProcessInfo.processInfo.hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.lowercased().hasSuffix(".local") {
            let stripped = String(raw.dropLast(6))
            if !stripped.isEmpty {
                return stripped
            }
        }
        return raw.isEmpty ? "Mac" : raw
    }

    public nonisolated static func readUserName() -> String {
        let raw = NSUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? SystemDiagnosticsSnapshot.redactedUserName : raw
    }

    public nonisolated static func readStartupDisk(at url: URL = URL(fileURLWithPath: "/")) -> DiskUsageSnapshot {
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return DiskUsageSnapshot(volumeName: "Macintosh HD", totalBytes: 0, availableBytes: 0)
        }
        let name = values.volumeName ?? "Macintosh HD"
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let available: Int64
        if let important = values.volumeAvailableCapacityForImportantUsage, important > 0 {
            available = important
        } else {
            available = Int64(values.volumeAvailableCapacity ?? 0)
        }
        return DiskUsageSnapshot(volumeName: name, totalBytes: total, availableBytes: available)
    }

    public nonisolated static func readBattery() -> BatterySnapshot {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
            let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return .desktop
        }

        for source in sources {
            guard let desc = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }
            let type = desc[kIOPSTypeKey] as? String
            guard type == kIOPSInternalBatteryType else { continue }

            let current = desc[kIOPSCurrentCapacityKey] as? Int
            let maxCap = desc[kIOPSMaxCapacityKey] as? Int
            let percent: Int?
            if let current, let maxCap, maxCap > 0 {
                percent = Int((Double(current) / Double(maxCap) * 100.0).rounded())
            } else {
                percent = current
            }

            let isCharging = (desc[kIOPSIsChargingKey] as? Bool) ?? false
            let powerSourceState = desc[kIOPSPowerSourceStateKey] as? String
            let isPluggedIn = isCharging || (powerSourceState == kIOPSACPowerValue)
            let health = desc[kIOPSBatteryHealthKey] as? String

            let rawTime: Int?
            if isCharging {
                rawTime = desc[kIOPSTimeToFullChargeKey] as? Int
            } else {
                rawTime = desc[kIOPSTimeToEmptyKey] as? Int
            }
            let timeRemaining = rawTime.flatMap { $0 > 0 ? $0 : nil }

            return BatterySnapshot(
                hasBattery: true,
                chargePercent: percent,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                conditionDescription: health,
                timeRemainingMinutes: timeRemaining
            )
        }

        return .desktop
    }

    public nonisolated static func readMemory() -> MemorySnapshot {
        let physicalBytes = Int64(ProcessInfo.processInfo.physicalMemory)
        let pageSize = Int64(max(4096, sysconf(_SC_PAGESIZE)))

        var activeBytes: Int64 = 0
        var wiredBytes: Int64 = 0
        var compressedBytes: Int64 = 0
        var freeBytes: Int64 = 0
        var usedBytes: Int64 = 0

        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let hostPort = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, hostPort) }

        let status = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        if status == KERN_SUCCESS {
            activeBytes = Int64(vmStats.active_count) * pageSize
            wiredBytes = Int64(vmStats.wire_count) * pageSize
            compressedBytes = Int64(vmStats.compressor_page_count) * pageSize
            let internalPages = Int64(vmStats.internal_page_count) * pageSize
            let purgeablePages = Int64(vmStats.purgeable_count) * pageSize
            let appMemory = max(0, internalPages - purgeablePages)
            usedBytes = min(physicalBytes, appMemory + wiredBytes + compressedBytes)
            freeBytes = max(0, physicalBytes - usedBytes)
        }

        var swapUsedBytes: Int64 = 0
        var swapTotalBytes: Int64 = 0
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            swapUsedBytes = Int64(swap.xsu_used)
            swapTotalBytes = Int64(swap.xsu_total)
        }

        let pressureLevel = readMemoryPressureLevel(usedBytes: usedBytes, physicalBytes: physicalBytes)

        return MemorySnapshot(
            physicalBytes: physicalBytes,
            usedBytes: usedBytes,
            activeBytes: activeBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            freeBytes: freeBytes,
            swapUsedBytes: swapUsedBytes,
            swapTotalBytes: swapTotalBytes,
            pressureLevel: pressureLevel
        )
    }

    public nonisolated static func readChipAndThermal() -> ChipThermalSnapshot {
        let brand = readSysctlString("machdep.cpu.brand_string") ?? "Apple Silicon"
        let model = readSysctlString("hw.model") ?? "Mac"
        let totalCores = readSysctlInt("hw.physicalcpu") ?? ProcessInfo.processInfo.processorCount
        let perfCores = readSysctlInt("hw.perflevel0.physicalcpu")
        let effCores = readSysctlInt("hw.perflevel1.physicalcpu")
        let thermalState = SystemThermalLevel(processInfoState: ProcessInfo.processInfo.thermalState)

        return ChipThermalSnapshot(
            chipName: brand,
            modelIdentifier: model,
            totalCores: totalCores,
            performanceCores: perfCores,
            efficiencyCores: effCores,
            thermalState: thermalState
        )
    }

    @MainActor
    public static func captureDisplays() -> [DisplaySnapshot] {
        let mainScreen = NSScreen.main
        return NSScreen.screens.map { screen in
            let scale = Double(screen.backingScaleFactor)
            let pixelW = Int((Double(screen.frame.width) * scale).rounded())
            let pixelH = Int((Double(screen.frame.height) * scale).rounded())
            let fps = screen.maximumFramesPerSecond
            return DisplaySnapshot(
                name: screen.localizedName,
                pixelWidth: pixelW,
                pixelHeight: pixelH,
                backingScaleFactor: scale,
                refreshRateHz: fps > 0 ? fps : nil,
                isMain: screen === mainScreen
            )
        }
    }

    public nonisolated static func readSidebarSummary() -> SidebarMacSummary {
        let hostName = readHostName()
        let disk = readStartupDisk()
        let battery = readBattery()
        let memory = readMemory()
        let thermal = SystemThermalLevel(processInfoState: ProcessInfo.processInfo.thermalState)

        return SidebarMacSummary(
            hostName: hostName,
            hasBattery: battery.hasBattery,
            disk: disk,
            memoryPressure: memory.pressureLevel,
            battery: battery,
            thermalState: thermal
        )
    }

    // MARK: - Full Async Diagnostics

    /// Loads system diagnostics and bounded read-only security checks off the main thread.
    /// Call `loadPackageReport()` separately or concurrently so the UI renders immediately without waiting for CLI managers.
    public nonisolated static func loadFastDiagnostics(
        displays: [DisplaySnapshot],
        includeLoadingPackagesFlag: Bool = true
    ) async -> SystemDiagnosticsSnapshot {
        let hostName = readHostName()
        let userName = readUserName()
        let disk = readStartupDisk()
        let battery = readBattery()
        let memory = readMemory()
        let chipThermal = readChipAndThermal()
        let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        let kernelVersion = readSysctlString("kern.osrelease") ?? ""

        let security = await readSecuritySnapshot(timeoutSeconds: securityCommandTimeoutSeconds)

        let software = SoftwareSnapshot(
            osVersionString: osVersion,
            kernelVersion: kernelVersion,
            packageReport: nil,
            isLoadingPackages: includeLoadingPackagesFlag
        )

        return SystemDiagnosticsSnapshot(
            hostName: hostName,
            userName: userName,
            disk: disk,
            battery: battery,
            memory: memory,
            chipThermal: chipThermal,
            displays: displays,
            security: security,
            software: software
        )
    }

    /// Reuses `DeveloperPackageInspectorService` to inspect installed CLI packages without duplicating scans.
    public nonisolated static func loadPackageReport(
        timeoutSeconds: TimeInterval = packageCommandTimeoutSeconds
    ) async -> PackageInspectionReport {
        await DeveloperPackageInspectorService.inspect(timeoutSeconds: timeoutSeconds)
    }

    // MARK: - Read-Only Security Checks

    private nonisolated static func readSecuritySnapshot(timeoutSeconds: TimeInterval) async -> SecuritySnapshot {
        async let fv = runSecurityCheck(
            executablePath: "/usr/bin/fdesetup",
            arguments: ["status"],
            timeoutSeconds: timeoutSeconds,
            parser: parseFileVaultStatus
        )
        async let fw = runSecurityCheck(
            executablePath: "/usr/libexec/ApplicationFirewall/socketfilterfw",
            arguments: ["--getglobalstate"],
            timeoutSeconds: timeoutSeconds,
            parser: parseFirewallStatus
        )
        async let sip = runSecurityCheck(
            executablePath: "/usr/bin/csrutil",
            arguments: ["status"],
            timeoutSeconds: timeoutSeconds,
            parser: parseSIPStatus
        )
        async let gk = runSecurityCheck(
            executablePath: "/usr/sbin/spctl",
            arguments: ["--status"],
            timeoutSeconds: timeoutSeconds,
            parser: parseGatekeeperStatus
        )
        return await SecuritySnapshot(fileVault: fv, firewall: fw, sip: sip, gatekeeper: gk)
    }

    private nonisolated static func runSecurityCheck(
        executablePath: String,
        arguments: [String],
        timeoutSeconds: TimeInterval,
        parser: @Sendable (String) -> SecurityCheckState
    ) async -> SecurityCheckState {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return .unavailable
        }
        let result = await AsyncProcessRunner.run(
            executableURL: URL(fileURLWithPath: executablePath),
            arguments: arguments,
            useNullStdin: true,
            maxStdoutBytes: 16 * 1024,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled else {
            return .unavailable
        }
        let combined =
            (String(data: result.stdout, encoding: .utf8) ?? "") + "\n"
            + (String(data: result.stderr, encoding: .utf8) ?? "")
        return parser(combined)
    }

    public nonisolated static func parseFileVaultStatus(_ output: String) -> SecurityCheckState {
        let lower = output.lowercased()
        if lower.contains("filevault is on") {
            return .enabled
        }
        if lower.contains("filevault is off") {
            return .disabled
        }
        return .unavailable
    }

    public nonisolated static func parseFirewallStatus(_ output: String) -> SecurityCheckState {
        let lower = output.lowercased()
        if lower.contains("firewall is enabled") || lower.contains("state = 1") || lower.contains("state = 2") {
            return .enabled
        }
        if lower.contains("firewall is disabled") || lower.contains("state = 0") {
            return .disabled
        }
        return .unavailable
    }

    public nonisolated static func parseSIPStatus(_ output: String) -> SecurityCheckState {
        let lower = output.lowercased()
        if lower.contains("status: enabled") {
            return .enabled
        }
        if lower.contains("status: disabled") {
            return .disabled
        }
        return .unavailable
    }

    public nonisolated static func parseGatekeeperStatus(_ output: String) -> SecurityCheckState {
        let lower = output.lowercased()
        if lower.contains("assessments enabled") {
            return .enabled
        }
        if lower.contains("assessments disabled") {
            return .disabled
        }
        return .unavailable
    }

    // MARK: - Sysctl Helpers

    private nonisolated static func readMemoryPressureLevel(usedBytes: Int64, physicalBytes: Int64) -> MemoryPressureLevel {
        if let raw = readSysctlInt("kern.memorystatus_vm_pressure_level") {
            switch raw {
            case 4...:
                return .critical
            case 2, 3:
                return .warning
            default:
                return .normal
            }
        }
        guard physicalBytes > 0 else { return .normal }
        let ratio = Double(usedBytes) / Double(physicalBytes)
        if ratio >= 0.90 {
            return .critical
        }
        if ratio >= 0.78 {
            return .warning
        }
        return .normal
    }

    private nonisolated static func readSysctlString(_ name: String) -> String? {
        var size: Int = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let utf8Bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let value = String(decoding: utf8Bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private nonisolated static func readSysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return Int(value)
    }
}
