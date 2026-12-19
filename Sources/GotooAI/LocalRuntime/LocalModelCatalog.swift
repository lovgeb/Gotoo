import Foundation

/// Supported local model inference runtimes (extensible seam for Phase 2 managed `llama.cpp`).
public enum LocalModelRuntimeKind: String, CaseIterable, Codable, Sendable {
    case ollama
    case lmStudio
    case mlx

    public var displayName: String {
        switch self {
        case .ollama: return "Ollama"
        case .lmStudio: return "LM Studio"
        case .mlx: return "MLX"
        }
    }

    public var defaultBaseURL: String {
        switch self {
        case .ollama: return AISettings.defaultOllamaBaseURL
        case .lmStudio: return AIProviderPreset.mlxLMStudio.baseURL
        case .mlx: return "http://127.0.0.1:8080/v1"
        }
    }

    public var defaultPort: Int {
        switch self {
        case .ollama: return 11434
        case .lmStudio: return 1234
        case .mlx: return 8080
        }
    }

    public var officialDownloadURL: URL {
        switch self {
        case .ollama:
            return URL(string: "https://ollama.com/download")!
        case .lmStudio:
            return URL(string: "https://lmstudio.ai/download")!
        case .mlx:
            return URL(string: "https://github.com/ml-explore/mlx-lm")!
        }
    }

    public var backendBadge: String {
        switch self {
        case .ollama, .lmStudio: return "Metal"
        case .mlx: return "Apple Silicon"
        }
    }

    public func installCommand(hasHomebrew: Bool) -> String {
        switch self {
        case .ollama:
            return hasHomebrew ? "brew install --cask ollama" : "curl -fsSL https://ollama.com/install.sh | sh"
        case .lmStudio:
            return hasHomebrew ? "brew install --cask lm-studio" : "open https://lmstudio.ai/download"
        case .mlx:
            return "python3 -m pip install -U mlx-lm"
        }
    }
}

/// Hardware fit classification for a curated local model on the current Mac.
public enum LocalModelFitTier: String, Sendable, Equatable {
    case fullGPU
    case tightGPU
    case tooLarge
}

/// Curated local model catalog entry with identifiers across supported runtimes.
public struct LocalModelCatalogEntry: Identifiable, Sendable, Equatable {
    public let id: String
    public let displayName: String
    public let summary: String
    public let ollamaTag: String
    public let lmStudioID: String
    public let mlxRepo: String
    public let downloadSizeGB: Double
    public let estimatedMemoryGB: Double
    public let contextWindowK: Int
    public let supportsVision: Bool
    public let qualityRank: Int

    public init(
        id: String,
        displayName: String,
        summary: String,
        ollamaTag: String,
        lmStudioID: String,
        mlxRepo: String,
        downloadSizeGB: Double,
        estimatedMemoryGB: Double,
        contextWindowK: Int,
        supportsVision: Bool,
        qualityRank: Int
    ) {
        self.id = id
        self.displayName = displayName
        self.summary = summary
        self.ollamaTag = ollamaTag
        self.lmStudioID = lmStudioID
        self.mlxRepo = mlxRepo
        self.downloadSizeGB = downloadSizeGB
        self.estimatedMemoryGB = estimatedMemoryGB
        self.contextWindowK = contextWindowK
        self.supportsVision = supportsVision
        self.qualityRank = qualityRank
    }

    public func modelIdentifier(for runtime: LocalModelRuntimeKind) -> String {
        switch runtime {
        case .ollama: return ollamaTag
        case .lmStudio: return lmStudioID
        case .mlx: return mlxRepo
        }
    }

    public func fitTier(for hardware: LocalHardwareProfile) -> LocalModelFitTier {
        let effectiveBudgetGB = hardware.gpuBudgetGB > 0 ? hardware.gpuBudgetGB : hardware.physicalMemoryGB * 0.70
        guard effectiveBudgetGB > 0 else { return .tightGPU }
        if estimatedMemoryGB <= effectiveBudgetGB * 0.85 {
            return .fullGPU
        }
        if estimatedMemoryGB <= effectiveBudgetGB * 1.05 {
            return .tightGPU
        }
        return .tooLarge
    }

    public func pullCommand(for runtime: LocalModelRuntimeKind) -> String {
        switch runtime {
        case .ollama:
            return "ollama pull \(ollamaTag)"
        case .lmStudio:
            return "lms get \(lmStudioID)"
        case .mlx:
            return "mlx_lm.server --model \(mlxRepo) --host 127.0.0.1 --port 8080"
        }
    }
}

/// Built-in curated local model recommendations matched to Mac hardware capabilities.
public enum LocalModelCatalog {
    public static var entries: [LocalModelCatalogEntry] {
        [
            LocalModelCatalogEntry(
                id: "qwen3-4b",
                displayName: "Qwen3 4B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen3_4b.summary",
                    defaultValue: "Fast, lightweight model ideal for 8 GB Macs and quick file organization"
                ),
                ollamaTag: "qwen3:4b",
                lmStudioID: "qwen/qwen3-4b",
                mlxRepo: "mlx-community/Qwen3-4B-4bit",
                downloadSizeGB: 2.6,
                estimatedMemoryGB: 3.6,
                contextWindowK: 32,
                supportsVision: false,
                qualityRank: 10
            ),
            LocalModelCatalogEntry(
                id: "qwen3-8b",
                displayName: "Qwen3 8B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen3_8b.summary",
                    defaultValue: "Balanced speed and reasoning quality for everyday renaming and folder planning"
                ),
                ollamaTag: "qwen3:8b",
                lmStudioID: "qwen/qwen3-8b",
                mlxRepo: "mlx-community/Qwen3-8B-4bit",
                downloadSizeGB: 5.2,
                estimatedMemoryGB: 7.0,
                contextWindowK: 32,
                supportsVision: false,
                qualityRank: 30
            ),
            LocalModelCatalogEntry(
                id: "qwen25vl-7b",
                displayName: "Qwen2.5-VL 7B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen25vl_7b.summary",
                    defaultValue: "Compact vision-language model for screenshots, invoices, and visual file sorting"
                ),
                ollamaTag: "qwen2.5vl:7b",
                lmStudioID: "qwen/qwen2.5-vl-7b",
                mlxRepo: "mlx-community/Qwen2.5-VL-7B-Instruct-4bit",
                downloadSizeGB: 6.0,
                estimatedMemoryGB: 8.0,
                contextWindowK: 32,
                supportsVision: true,
                qualityRank: 35
            ),
            LocalModelCatalogEntry(
                id: "gemma3-12b",
                displayName: "Gemma 3 12B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.gemma3_12b.summary",
                    defaultValue: "Multimodal 128K context model for long documents, PDFs, and image understanding"
                ),
                ollamaTag: "gemma3:12b",
                lmStudioID: "google/gemma-3-12b",
                mlxRepo: "mlx-community/gemma-3-12b-it-4bit",
                downloadSizeGB: 8.1,
                estimatedMemoryGB: 10.8,
                contextWindowK: 128,
                supportsVision: true,
                qualityRank: 45
            ),
            LocalModelCatalogEntry(
                id: "qwen3-14b",
                displayName: "Qwen3 14B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen3_14b.summary",
                    defaultValue: "Strong structured planning and Chinese/English instruction following for 16–24 GB Macs"
                ),
                ollamaTag: "qwen3:14b",
                lmStudioID: "qwen/qwen3-14b",
                mlxRepo: "mlx-community/Qwen3-14B-4bit",
                downloadSizeGB: 9.3,
                estimatedMemoryGB: 12.5,
                contextWindowK: 32,
                supportsVision: false,
                qualityRank: 55
            ),
            LocalModelCatalogEntry(
                id: "qwen3-30b-a3b",
                displayName: "Qwen3 30B-A3B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen3_30b_a3b.summary",
                    defaultValue: "Mixture-of-experts model with high quality and fast token generation on 32 GB+ Macs"
                ),
                ollamaTag: "qwen3:30b-a3b",
                lmStudioID: "qwen/qwen3-30b-a3b",
                mlxRepo: "mlx-community/Qwen3-30B-A3B-4bit",
                downloadSizeGB: 18.6,
                estimatedMemoryGB: 23.5,
                contextWindowK: 32,
                supportsVision: false,
                qualityRank: 75
            ),
            LocalModelCatalogEntry(
                id: "qwen3-32b",
                displayName: "Qwen3 32B",
                summary: GotooAIL10n.text(
                    "localModel.catalog.qwen3_32b.summary",
                    defaultValue: "High-accuracy dense model for complex multi-step file organization on 36 GB+ Macs"
                ),
                ollamaTag: "qwen3:32b",
                lmStudioID: "qwen/qwen3-32b",
                mlxRepo: "mlx-community/Qwen3-32B-4bit",
                downloadSizeGB: 20.2,
                estimatedMemoryGB: 26.0,
                contextWindowK: 32,
                supportsVision: false,
                qualityRank: 70
            ),
        ]
    }

    public static func recommendedEntryID(for hardware: LocalHardwareProfile) -> String? {
        let catalog = entries
        guard !catalog.isEmpty else { return nil }
        let fullGPUCandidates = catalog.filter { $0.fitTier(for: hardware) == .fullGPU }
        if let best = fullGPUCandidates.max(by: { $0.qualityRank < $1.qualityRank }) {
            return best.id
        }
        return catalog.min(by: { $0.estimatedMemoryGB < $1.estimatedMemoryGB })?.id
    }
}
