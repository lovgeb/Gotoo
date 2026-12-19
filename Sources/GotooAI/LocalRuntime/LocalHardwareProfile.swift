import Foundation

#if canImport(Metal)
    import Metal
#endif

/// Snapshot of local system memory and GPU memory budget for local LLM fit estimation.
public struct LocalHardwareProfile: Sendable, Equatable {
    public let physicalMemoryBytes: UInt64
    public let gpuBudgetBytes: UInt64
    public let hasUnifiedMemory: Bool
    public let gpuName: String?

    public init(
        physicalMemoryBytes: UInt64,
        gpuBudgetBytes: UInt64,
        hasUnifiedMemory: Bool,
        gpuName: String?
    ) {
        self.physicalMemoryBytes = physicalMemoryBytes
        self.gpuBudgetBytes = gpuBudgetBytes
        self.hasUnifiedMemory = hasUnifiedMemory
        self.gpuName = gpuName
    }

    public var physicalMemoryGB: Double {
        Double(physicalMemoryBytes) / 1_073_741_824.0
    }

    public var gpuBudgetGB: Double {
        Double(gpuBudgetBytes) / 1_073_741_824.0
    }

    public static func formattedGB(_ gb: Double) -> String {
        String(format: "%.1f GB", gb)
    }

    public static func current() -> LocalHardwareProfile {
        let physicalBytes = ProcessInfo.processInfo.physicalMemory
        #if canImport(Metal)
            if let device = MTLCreateSystemDefaultDevice() {
                let workingSet = device.recommendedMaxWorkingSetSize
                let effectiveGPUBudget =
                    workingSet > 0
                    ? workingSet
                    : (device.hasUnifiedMemory ? physicalBytes : 0)
                let trimmedName = device.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return LocalHardwareProfile(
                    physicalMemoryBytes: physicalBytes,
                    gpuBudgetBytes: effectiveGPUBudget,
                    hasUnifiedMemory: device.hasUnifiedMemory,
                    gpuName: trimmedName.isEmpty ? nil : trimmedName
                )
            }
        #endif
        return LocalHardwareProfile(
            physicalMemoryBytes: physicalBytes,
            gpuBudgetBytes: 0,
            hasUnifiedMemory: false,
            gpuName: nil
        )
    }
}
