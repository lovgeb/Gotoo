import Foundation
import Testing
@testable import GotooAI

private final class MockOllamaPullURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite("LocalRuntimeCatalogAndPullTests")
struct LocalRuntimeCatalogAndPullTests {

    @Test("Hardware fit tiers and recommended model adapt across 8GB, 16GB, 32GB, and 48GB profiles")
    func hardwareFitAndRecommendation() {
        let gib: UInt64 = 1_073_741_824

        let mac8GB = LocalHardwareProfile(physicalMemoryBytes: 8 * gib, gpuBudgetBytes: 6 * gib, hasUnifiedMemory: true, gpuName: "Apple M2")
        #expect(LocalModelCatalog.recommendedEntryID(for: mac8GB) == "qwen3-4b")
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-4b" })?.fitTier(for: mac8GB) == .fullGPU)
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-32b" })?.fitTier(for: mac8GB) == .tooLarge)

        let mac16GB = LocalHardwareProfile(physicalMemoryBytes: 16 * gib, gpuBudgetBytes: 12 * gib, hasUnifiedMemory: true, gpuName: "Apple M3")
        #expect(LocalModelCatalog.recommendedEntryID(for: mac16GB) == "qwen25vl-7b")
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-8b" })?.fitTier(for: mac16GB) == .fullGPU)
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-14b" })?.fitTier(for: mac16GB) == .tightGPU)
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-30b-a3b" })?.fitTier(for: mac16GB) == .tooLarge)

        let mac32GB = LocalHardwareProfile(physicalMemoryBytes: 32 * gib, gpuBudgetBytes: 24 * gib, hasUnifiedMemory: true, gpuName: "Apple M1 Max")
        #expect(LocalModelCatalog.recommendedEntryID(for: mac32GB) == "qwen3-14b")
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-30b-a3b" })?.fitTier(for: mac32GB) == .tightGPU)

        let mac48GB = LocalHardwareProfile(physicalMemoryBytes: 48 * gib, gpuBudgetBytes: 37 * gib, hasUnifiedMemory: true, gpuName: "Apple M5 Pro")
        #expect(LocalModelCatalog.recommendedEntryID(for: mac48GB) == "qwen3-30b-a3b")
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-32b" })?.fitTier(for: mac48GB) == .fullGPU)

        // Fallback when gpuBudgetBytes == 0 uses 70% of physical RAM
        let discreteZeroGPU = LocalHardwareProfile(physicalMemoryBytes: 16 * gib, gpuBudgetBytes: 0, hasUnifiedMemory: false, gpuName: nil)
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-8b" })?.fitTier(for: discreteZeroGPU) == .fullGPU)
        #expect(LocalModelCatalog.entries.first(where: { $0.id == "qwen3-32b" })?.fitTier(for: discreteZeroGPU) == .tooLarge)
    }

    @Test("LocalRuntimeDetector distinguishes notInstalled, installedStopped, and running states with Homebrew detection")
    func runtimeDetectionStates() async {
        #expect(LocalRuntimeDetector.inferRuntime(fromBaseURL: "http://127.0.0.1:11434/v1") == .ollama)
        #expect(LocalRuntimeDetector.inferRuntime(fromBaseURL: "http://127.0.0.1:1234/v1") == .lmStudio)
        #expect(LocalRuntimeDetector.inferRuntime(fromBaseURL: "http://localhost:8080/v1") == .mlx)
        #expect(LocalRuntimeDetector.extractShortVersion(from: "ollama version is 0.6.5-rc1") == "0.6.5-rc1")

        let env = LocalRuntimeEnvironment(
            homeDirectoryPath: "/Users/test",
            pathEntries: ["/opt/homebrew/bin"],
            fileExists: { path in
                path == "/Applications/LM Studio.app"
            },
            isExecutable: { path in
                path == "/opt/homebrew/bin/brew" || path == "/opt/homebrew/bin/ollama"
            },
            probeEndpoint: { endpoint in
                if endpoint.contains(":11434") {
                    return OpenAICompatibleProvider.ModelDiscoveryResult(models: ["qwen3:8b", "gemma3:12b"])
                }
                return OpenAICompatibleProvider.ModelDiscoveryResult(models: [], errorMessage: "Connection refused")
            },
            probeVersion: { executable in
                executable.hasSuffix("/ollama") ? "0.6.5" : nil
            }
        )

        let statuses = await LocalRuntimeDetector.detectAll(environment: env)
        let ollama = statuses[.ollama]
        #expect(ollama?.installState == .running)
        #expect(ollama?.hasHomebrew == true)
        #expect(ollama?.versionString == "0.6.5")
        #expect(ollama?.discoveredModels == ["qwen3:8b", "gemma3:12b"])

        let lmStudio = statuses[.lmStudio]
        #expect(lmStudio?.installState == .installedStopped)
        #expect(lmStudio?.appBundlePath == "/Applications/LM Studio.app")
        #expect(lmStudio?.hasHomebrew == true)

        let mlx = statuses[.mlx]
        #expect(mlx?.installState == .notInstalled)
        #expect(mlx?.appBundlePath == nil)
        #expect(mlx?.cliExecutablePath == nil)

        #expect(LocalModelRuntimeKind.ollama.installCommand(hasHomebrew: true) == "brew install --cask ollama")
        #expect(LocalModelRuntimeKind.ollama.installCommand(hasHomebrew: false).contains("ollama.com/install.sh"))
        #expect(LocalModelRuntimeKind.lmStudio.installCommand(hasHomebrew: true) == "brew install --cask lm-studio")
        #expect(LocalModelRuntimeKind.mlx.installCommand(hasHomebrew: false) == "python3 -m pip install -U mlx-lm")
    }

    @Test("OllamaModelPullService enforces loopback endpoint and safe model tag validation")
    func pullValidationAndNDJSONParsing() async {
        #expect(OllamaModelPullService.isValidModelTag("qwen3:8b"))
        #expect(OllamaModelPullService.isValidModelTag("hf.co/org/model-name:Q4_K_M"))
        #expect(!OllamaModelPullService.isValidModelTag(""))
        #expect(!OllamaModelPullService.isValidModelTag("--help"))
        #expect(!OllamaModelPullService.isValidModelTag("qwen3:8b; rm -rf /"))
        #expect(!OllamaModelPullService.isValidModelTag("qwen3 8b"))

        #expect(
            OllamaModelPullService.pullEndpointURL(fromBaseURL: "http://127.0.0.1:11434/v1")?.absoluteString
                == "http://127.0.0.1:11434/api/pull"
        )
        #expect(OllamaModelPullService.pullEndpointURL(fromBaseURL: "https://example.com/v1") == nil)
        #expect(OllamaModelPullService.pullEndpointURL(fromBaseURL: "http://192.168.1.50:11434/v1") == nil)

        if case .success(let progress) = OllamaModelPullService.parseProgressLine(
            #"{"status":"pulling manifest","completed":50,"total":100}"#
        ) {
            #expect(progress.status == "pulling manifest")
            #expect(progress.fraction == 0.5)
            #expect(!progress.isComplete)
        } else {
            Issue.record("Expected valid progress line parse")
        }

        if case .success(let done) = OllamaModelPullService.parseProgressLine(#"{"status":"success"}"#) {
            #expect(done.isComplete)
        } else {
            Issue.record("Expected success completion parse")
        }

        if case .failure(let err) = OllamaModelPullService.parseProgressLine(#"{"error":"pull model manifest: file does not exist"}"#) {
            #expect(err == .serverError("pull model manifest: file does not exist"))
        } else {
            Issue.record("Expected serverError parse")
        }

        await #expect(throws: OllamaPullError.invalidModelTag) {
            try await OllamaModelPullService.pullModel(tag: "--bad", baseURL: "http://127.0.0.1:11434/v1") { _ in }
        }
        await #expect(throws: OllamaPullError.invalidEndpoint) {
            try await OllamaModelPullService.pullModel(tag: "qwen3:8b", baseURL: "https://evil.example.com/v1") { _ in }
        }
    }

    @Test("OllamaModelPullService streams NDJSON progress and surfaces server errors")
    func pullStreamingWithMockSession() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockOllamaPullURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { MockOllamaPullURLProtocol.handler = nil }

        let ndjson = [
            #"{"status":"pulling layer","completed":25,"total":100}"#,
            #"{"status":"pulling layer","completed":100,"total":100}"#,
            #"{"status":"success"}"#,
        ].joined(separator: "\n")

        MockOllamaPullURLProtocol.handler = { req in
            #expect(req.url?.absoluteString == "http://127.0.0.1:11434/api/pull")
            #expect(req.httpMethod == "POST")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(ndjson.utf8))
        }

        final class Collector: @unchecked Sendable {
            private let lock = NSLock()
            var items: [OllamaPullProgress] = []
            func append(_ item: OllamaPullProgress) {
                lock.lock()
                items.append(item)
                lock.unlock()
            }
        }
        let collector = Collector()

        try await OllamaModelPullService.pullModel(
            tag: "qwen3:8b",
            baseURL: "http://127.0.0.1:11434/v1",
            sessionOverride: session
        ) { progress in
            collector.append(progress)
        }
        #expect(collector.items.count == 3)
        #expect(collector.items.first?.fraction == 0.25)
        #expect(collector.items.last?.isComplete == true)

        MockOllamaPullURLProtocol.handler = { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":"disk full"}"#.utf8))
        }
        await #expect(throws: OllamaPullError.serverError("disk full")) {
            try await OllamaModelPullService.pullModel(
                tag: "qwen3:8b",
                baseURL: "http://127.0.0.1:11434/v1",
                sessionOverride: session
            ) { _ in }
        }
    }
}
