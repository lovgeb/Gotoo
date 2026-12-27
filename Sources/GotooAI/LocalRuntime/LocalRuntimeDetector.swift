import Foundation

/// Installation and running status for a local model runtime.
public enum LocalRuntimeInstallState: String, Sendable, Equatable {
    case notInstalled
    case installedStopped
    case running
}

/// Detected state snapshot for one local inference runtime.
public struct LocalRuntimeStatus: Sendable, Equatable {
    public let runtime: LocalModelRuntimeKind
    public let installState: LocalRuntimeInstallState
    public let endpointURL: String
    public let appBundlePath: String?
    public let cliExecutablePath: String?
    public let versionString: String?
    public let homebrewPath: String?
    public let discoveredModels: [String]
    public let detailMessage: String?

    public init(
        runtime: LocalModelRuntimeKind,
        installState: LocalRuntimeInstallState,
        endpointURL: String,
        appBundlePath: String? = nil,
        cliExecutablePath: String? = nil,
        versionString: String? = nil,
        homebrewPath: String? = nil,
        discoveredModels: [String] = [],
        detailMessage: String? = nil
    ) {
        self.runtime = runtime
        self.installState = installState
        self.endpointURL = endpointURL
        self.appBundlePath = appBundlePath
        self.cliExecutablePath = cliExecutablePath
        self.versionString = versionString
        self.homebrewPath = homebrewPath
        self.discoveredModels = discoveredModels
        self.detailMessage = detailMessage
    }

    public var hasHomebrew: Bool {
        homebrewPath != nil
    }
}

/// Injectable environment seam for deterministic runtime detection unit tests.
public struct LocalRuntimeEnvironment: Sendable {
    public let homeDirectoryPath: String
    public let pathEntries: [String]
    public let fileExists: @Sendable (String) -> Bool
    public let isExecutable: @Sendable (String) -> Bool
    public let probeEndpoint: @Sendable (String) async -> OpenAICompatibleProvider.ModelDiscoveryResult
    public let probeVersion: @Sendable (String) async -> String?

    public init(
        homeDirectoryPath: String,
        pathEntries: [String],
        fileExists: @escaping @Sendable (String) -> Bool,
        isExecutable: @escaping @Sendable (String) -> Bool,
        probeEndpoint: @escaping @Sendable (String) async -> OpenAICompatibleProvider.ModelDiscoveryResult,
        probeVersion: @escaping @Sendable (String) async -> String?
    ) {
        self.homeDirectoryPath = homeDirectoryPath
        self.pathEntries = pathEntries
        self.fileExists = fileExists
        self.isExecutable = isExecutable
        self.probeEndpoint = probeEndpoint
        self.probeVersion = probeVersion
    }

    public static let live = LocalRuntimeEnvironment(
        homeDirectoryPath: FileManager.default.homeDirectoryForCurrentUser.path,
        pathEntries: (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty },
        fileExists: { FileManager.default.fileExists(atPath: $0) },
        isExecutable: { FileManager.default.isExecutableFile(atPath: $0) },
        probeEndpoint: { endpoint in
            guard PrivacyGuard.isLoopbackEndpoint(endpoint) else {
                return OpenAICompatibleProvider.ModelDiscoveryResult(
                    models: [],
                    errorMessage: GotooAIL10n.text(
                        "localRuntime.error.loopbackOnly",
                        defaultValue: "Local runtime probing allows loopback addresses only"
                    )
                )
            }
            let provider = OpenAICompatibleProvider(
                providerID: "local-runtime-probe",
                displayName: "Local Runtime",
                isCloud: false,
                baseURL: endpoint,
                modelName: "",
                apiKey: nil
            )
            return await provider.discoverModels()
        },
        probeVersion: { executablePath in
            await LocalRuntimeDetector.readCLIVersion(executablePath: executablePath, timeout: 1.5)
        }
    )
}

/// Detects local AI runtimes (Ollama, LM Studio, MLX), Homebrew availability, and live loopback endpoints.
public enum LocalRuntimeDetector {

    public static func inferRuntime(fromBaseURL baseURL: String) -> LocalModelRuntimeKind {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let components = URLComponents(string: trimmed), let port = components.port {
            switch port {
            case 11434: return .ollama
            case 1234: return .lmStudio
            case 8080: return .mlx
            default: break
            }
        }
        let lower = trimmed.lowercased()
        if lower.contains(":1234") {
            return .lmStudio
        }
        if lower.contains(":8080") {
            return .mlx
        }
        return .ollama
    }

    public static func detect(
        runtime: LocalModelRuntimeKind,
        endpointOverride: String? = nil,
        environment: LocalRuntimeEnvironment = .live
    ) async -> LocalRuntimeStatus {
        let trimmedOverride = endpointOverride?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let endpoint = trimmedOverride.isEmpty ? runtime.defaultBaseURL : trimmedOverride

        let homebrewPath = firstExecutable(
            in: ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"],
            environment: environment
        )
        let appBundlePath = appBundleCandidates(for: runtime, home: environment.homeDirectoryPath)
            .first(where: environment.fileExists)
        let cliExecutablePath = firstExecutable(
            in: cliCandidates(for: runtime, home: environment.homeDirectoryPath, pathEntries: environment.pathEntries),
            environment: environment
        )

        let discovery = await environment.probeEndpoint(endpoint)
        let isRunning = discovery.errorMessage == nil

        let installState: LocalRuntimeInstallState
        if isRunning {
            installState = .running
        } else if appBundlePath != nil || cliExecutablePath != nil {
            installState = .installedStopped
        } else {
            installState = .notInstalled
        }

        let versionString: String?
        if installState != .notInstalled,
            let cliExecutablePath,
            runtime == .ollama || runtime == .lmStudio
        {
            versionString = await environment.probeVersion(cliExecutablePath)
        } else {
            versionString = nil
        }

        return LocalRuntimeStatus(
            runtime: runtime,
            installState: installState,
            endpointURL: endpoint,
            appBundlePath: appBundlePath,
            cliExecutablePath: cliExecutablePath,
            versionString: versionString,
            homebrewPath: homebrewPath,
            discoveredModels: isRunning ? discovery.models : [],
            detailMessage: isRunning ? nil : discovery.errorMessage
        )
    }

    public static func detectAll(
        activeEndpointURL: String? = nil,
        environment: LocalRuntimeEnvironment = .live
    ) async -> [LocalModelRuntimeKind: LocalRuntimeStatus] {
        let inferred: LocalModelRuntimeKind? = activeEndpointURL.map { inferRuntime(fromBaseURL: $0) }
        return await withTaskGroup(of: LocalRuntimeStatus.self) { group in
            for kind in LocalModelRuntimeKind.allCases {
                let override: String? = (inferred == kind) ? activeEndpointURL : nil
                group.addTask {
                    await detect(runtime: kind, endpointOverride: override, environment: environment)
                }
            }
            var map: [LocalModelRuntimeKind: LocalRuntimeStatus] = [:]
            for await status in group {
                map[status.runtime] = status
            }
            return map
        }
    }

    private static func appBundleCandidates(for runtime: LocalModelRuntimeKind, home: String) -> [String] {
        switch runtime {
        case .ollama:
            return ["/Applications/Ollama.app", "\(home)/Applications/Ollama.app"]
        case .lmStudio:
            return ["/Applications/LM Studio.app", "\(home)/Applications/LM Studio.app"]
        case .mlx:
            return []
        }
    }

    private static func cliCandidates(for runtime: LocalModelRuntimeKind, home: String, pathEntries: [String]) -> [String] {
        let binaryName: String
        var fixed: [String]
        switch runtime {
        case .ollama:
            binaryName = "ollama"
            fixed = [
                "/opt/homebrew/bin/ollama",
                "/usr/local/bin/ollama",
                "/Applications/Ollama.app/Contents/Resources/ollama",
                "\(home)/Applications/Ollama.app/Contents/Resources/ollama",
            ]
        case .lmStudio:
            binaryName = "lms"
            fixed = [
                "\(home)/.lmstudio/bin/lms",
                "/opt/homebrew/bin/lms",
                "/usr/local/bin/lms",
            ]
        case .mlx:
            binaryName = "mlx_lm.server"
            fixed = [
                "\(home)/.local/bin/mlx_lm.server",
                "/opt/homebrew/bin/mlx_lm.server",
                "/usr/local/bin/mlx_lm.server",
            ]
        }
        for dir in pathEntries {
            let trimmed = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
            let candidate = "\(trimmed)/\(binaryName)"
            if !fixed.contains(candidate) {
                fixed.append(candidate)
            }
        }
        return fixed
    }

    private static func firstExecutable(in candidates: [String], environment: LocalRuntimeEnvironment) -> String? {
        candidates.first(where: environment.isExecutable)
    }

    /// Reads `--version` from a local CLI executable directly (no shell) with a bounded timeout.
    internal static func readCLIVersion(executablePath: String, timeout: TimeInterval) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executablePath)
                proc.arguments = ["--version"]
                let stdout = Pipe()
                let stderr = Pipe()
                proc.standardOutput = stdout
                proc.standardError = stderr
                proc.standardInput = FileHandle.nullDevice

                final class TimeoutBox: @unchecked Sendable {
                    var didFinish = false
                    let lock = NSLock()
                }
                let box = TimeoutBox()
                let sem = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in
                    box.lock.lock()
                    box.didFinish = true
                    box.lock.unlock()
                    sem.signal()
                }

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }

                let waitResult = sem.wait(timeout: .now() + max(0.2, timeout))
                if waitResult == .timedOut {
                    box.lock.lock()
                    let finished = box.didFinish
                    box.lock.unlock()
                    if !finished && proc.isRunning {
                        proc.terminate()
                        _ = sem.wait(timeout: .now() + 0.3)
                        if proc.isRunning {
                            kill(proc.processIdentifier, SIGKILL)
                        }
                    }
                    continuation.resume(returning: nil)
                    return
                }

                let outData = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                let errData = (try? stderr.fileHandleForReading.readToEnd()) ?? Data()
                let combined =
                    (String(data: outData, encoding: .utf8) ?? "")
                    + "\n"
                    + (String(data: errData, encoding: .utf8) ?? "")
                continuation.resume(returning: extractShortVersion(from: combined))
            }
        }
    }

    public static func extractShortVersion(from output: String) -> String? {
        let pattern = #"v?\d+\.\d+(?:\.\d+)?(?:[-+][A-Za-z0-9.]+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
            let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)),
            let range = Range(match.range, in: output)
        else {
            return nil
        }
        return String(output[range])
    }
}
