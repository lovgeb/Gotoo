import AppKit
import Foundation
import GotooAI

/// Manages launching and stopping local AI inference runtimes directly without shell invocation.
@MainActor
public final class LocalRuntimeActionService {

    public static let shared = LocalRuntimeActionService()

    public enum LaunchError: Error, LocalizedError, Sendable {
        case runtimeNotInstalled(String)
        case invalidModelIdentifier
        case invalidPort
        case launchFailed(String)

        public var errorDescription: String? {
            switch self {
            case .runtimeNotInstalled(let name):
                return String(
                    format: GotooL10n.text(
                        "prefs.ai.runtime.error.notInstalled",
                        defaultValue: "%@ is not installed on this Mac"
                    ),
                    name
                )
            case .invalidModelIdentifier:
                return GotooL10n.text(
                    "prefs.ai.runtime.error.invalidModel",
                    defaultValue: "Invalid model identifier; cannot start local runtime"
                )
            case .invalidPort:
                return GotooL10n.text(
                    "prefs.ai.runtime.error.invalidPort",
                    defaultValue: "Local runtime port must be between 1024 and 65535"
                )
            case .launchFailed(let message):
                return message
            }
        }
    }

    private var managedProcesses: [LocalModelRuntimeKind: Process] = [:]

    private init() {}

    public static func validateSafeModelArgument(_ model: String) -> Bool {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.count <= 200,
            !trimmed.hasPrefix("-"),
            trimmed == model
        else {
            return false
        }
        for scalar in trimmed.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F || CharacterSet.whitespacesAndNewlines.contains(scalar) {
                return false
            }
        }
        return true
    }

    public static func buildMLXServerArguments(model: String, port: Int = 8080) -> [String]? {
        guard validateSafeModelArgument(model), (1024...65535).contains(port) else {
            return nil
        }
        return ["--model", model, "--host", "127.0.0.1", "--port", "\(port)"]
    }

    public func isManagedProcessRunning(_ kind: LocalModelRuntimeKind) -> Bool {
        guard let proc = managedProcesses[kind] else { return false }
        if proc.isRunning {
            return true
        }
        managedProcesses.removeValue(forKey: kind)
        return false
    }

    public func launchRuntime(_ status: LocalRuntimeStatus, preferredModel: String?) async -> Result<String, Error> {
        switch status.runtime {
        case .ollama:
            if let appPath = status.appBundlePath {
                do {
                    try await openApplication(at: appPath)
                    return .success(
                        GotooL10n.text(
                            "prefs.ai.runtime.startedOllamaApp",
                            defaultValue: "Launching Ollama app…"
                        )
                    )
                } catch {
                    return .failure(LaunchError.launchFailed(error.localizedDescription))
                }
            }
            if let cliPath = status.cliExecutablePath {
                return spawnManagedProcess(
                    kind: .ollama,
                    executablePath: cliPath,
                    arguments: ["serve"],
                    successMessage: GotooL10n.text(
                        "prefs.ai.runtime.startedOllamaCLI",
                        defaultValue: "Started local Ollama server process"
                    )
                )
            }
            return .failure(LaunchError.runtimeNotInstalled(status.runtime.displayName))

        case .lmStudio:
            if let cliPath = status.cliExecutablePath {
                let cliResult = await runShortCommand(executablePath: cliPath, arguments: ["server", "start"], timeout: 6.0)
                if cliResult.succeeded {
                    return .success(
                        GotooL10n.text(
                            "prefs.ai.runtime.startedLMStudioCLI",
                            defaultValue: "Requested LM Studio local server start"
                        )
                    )
                }
                if status.appBundlePath == nil {
                    let detail = cliResult.output.isEmpty ? "lms server start failed" : cliResult.output
                    return .failure(LaunchError.launchFailed(detail))
                }
            }
            if let appPath = status.appBundlePath {
                do {
                    try await openApplication(at: appPath)
                    return .success(
                        GotooL10n.text(
                            "prefs.ai.runtime.startedLMStudioApp",
                            defaultValue: "Launching LM Studio… enable Local Server on port 1234"
                        )
                    )
                } catch {
                    return .failure(LaunchError.launchFailed(error.localizedDescription))
                }
            }
            return .failure(LaunchError.runtimeNotInstalled(status.runtime.displayName))

        case .mlx:
            guard let cliPath = status.cliExecutablePath else {
                return .failure(LaunchError.runtimeNotInstalled(status.runtime.displayName))
            }
            let fallbackModel =
                LocalModelCatalog.recommendedEntryID(for: .current())
                .flatMap { recID in LocalModelCatalog.entries.first(where: { $0.id == recID })?.mlxRepo }
                ?? LocalModelCatalog.entries.first?.mlxRepo
                ?? ""
            let candidate = (preferredModel?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? fallbackModel
            let port = URLComponents(string: status.endpointURL)?.port ?? status.runtime.defaultPort
            guard (1024...65535).contains(port) else {
                return .failure(LaunchError.invalidPort)
            }
            guard let args = Self.buildMLXServerArguments(model: candidate, port: port) else {
                return .failure(LaunchError.invalidModelIdentifier)
            }
            return spawnManagedProcess(
                kind: .mlx,
                executablePath: cliPath,
                arguments: args,
                successMessage: String(
                    format: GotooL10n.text(
                        "prefs.ai.runtime.startedMLX",
                        defaultValue: "Started MLX local server with %@"
                    ),
                    candidate
                )
            )
        }
    }

    public func stopManagedRuntime(_ kind: LocalModelRuntimeKind) {
        guard let proc = managedProcesses.removeValue(forKey: kind) else { return }
        if proc.isRunning {
            proc.terminate()
            let pid = proc.processIdentifier
            DispatchQueue.global(qos: .utility).async {
                Thread.sleep(forTimeInterval: 0.4)
                if proc.isRunning {
                    kill(pid, SIGKILL)
                }
            }
        }
    }

    public func stopAllManagedRuntimes() {
        let running = managedProcesses
        managedProcesses.removeAll()
        for (_, proc) in running where proc.isRunning {
            proc.terminate()
        }
        let deadline = Date().addingTimeInterval(0.35)
        while Date() < deadline && running.values.contains(where: \.isRunning) {
            Thread.sleep(forTimeInterval: 0.05)
        }
        for (_, proc) in running where proc.isRunning {
            kill(proc.processIdentifier, SIGKILL)
        }
    }

    private func spawnManagedProcess(
        kind: LocalModelRuntimeKind,
        executablePath: String,
        arguments: [String],
        successMessage: String
    ) -> Result<String, Error> {
        stopManagedRuntime(kind)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executablePath)
        proc.arguments = arguments
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in
                if self?.managedProcesses[kind] === finished {
                    self?.managedProcesses.removeValue(forKey: kind)
                }
            }
        }
        do {
            try proc.run()
            managedProcesses[kind] = proc
            return .success(successMessage)
        } catch {
            return .failure(LaunchError.launchFailed(error.localizedDescription))
        }
    }

    private func openApplication(at path: String) async throws {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
    }

    private func runShortCommand(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval
    ) async -> (succeeded: Bool, output: String) {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: executablePath)
                proc.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = FileHandle.nullDevice
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                let sem = DispatchSemaphore(value: 0)
                proc.terminationHandler = { _ in sem.signal() }
                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: (false, error.localizedDescription))
                    return
                }
                if sem.wait(timeout: .now() + max(0.5, timeout)) == .timedOut {
                    if proc.isRunning {
                        proc.terminate()
                        _ = sem.wait(timeout: .now() + 0.3)
                        if proc.isRunning {
                            kill(proc.processIdentifier, SIGKILL)
                        }
                    }
                    continuation.resume(returning: (false, "Timed out"))
                    return
                }
                let outText = String(data: (try? outPipe.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
                let errText = String(data: (try? errPipe.fileHandleForReading.readToEnd()) ?? Data(), encoding: .utf8) ?? ""
                let combined = (outText + "\n" + errText).trimmingCharacters(in: .whitespacesAndNewlines)
                continuation.resume(returning: (proc.terminationStatus == 0, combined))
            }
        }
    }
}
