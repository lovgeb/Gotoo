import Foundation

/// Supported developer CLI package managers for read-only inspection.
public enum PackageManagerKind: String, CaseIterable, Codable, Hashable, Sendable {
    case homebrew
    case npm
    case pip
    case pipx
    case cargo
    case rubygems
    case go

    public var displayName: String {
        switch self {
        case .homebrew:
            return "Homebrew"
        case .npm:
            return "npm"
        case .pip:
            return "pip"
        case .pipx:
            return "pipx"
        case .cargo:
            return "Cargo"
        case .rubygems:
            return "RubyGems"
        case .go:
            return "Go"
        }
    }

    public var cacheCleanupCommand: String {
        switch self {
        case .homebrew:
            return "brew cleanup --prune=all"
        case .npm:
            return "npm cache clean --force"
        case .pip:
            return "pip3 cache purge"
        case .pipx:
            return "pipx list"
        case .cargo:
            return "cargo cache --autoclean"
        case .rubygems:
            return "gem cleanup"
        case .go:
            return "go clean -modcache"
        }
    }
}

/// Read-only metadata for a single installed developer CLI package.
public struct DeveloperPackageItem: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let manager: PackageManagerKind
    public let version: String
    public let sizeBytes: Int64?
    public let installPath: String?
    public let installReason: String
    public let uninstallCommand: String
    public let description: String?

    public init(
        id: String,
        name: String,
        manager: PackageManagerKind,
        version: String,
        sizeBytes: Int64? = nil,
        installPath: String? = nil,
        installReason: String = "explicit",
        uninstallCommand: String,
        description: String? = nil
    ) {
        self.id = id
        self.name = name
        self.manager = manager
        self.version = version
        self.sizeBytes = sizeBytes
        self.installPath = installPath
        self.installReason = installReason
        self.uninstallCommand = uninstallCommand
        self.description = description
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "id": id,
            "name": name,
            "manager": manager.rawValue,
            "managerDisplayName": manager.displayName,
            "version": version,
            "sizeBytes": sizeBytes ?? NSNull(),
            "installPath": installPath ?? NSNull(),
            "installReason": installReason,
            "uninstallCommand": uninstallCommand,
            "description": description ?? NSNull(),
        ]
    }
}

/// Outcome status for scanning a single developer package manager.
public enum PackageManagerScanStatus: String, Codable, Hashable, Sendable {
    case ok
    case unavailable
    case timedOut = "timed_out"
    case failed
}

/// Per-manager summary including availability, scan status, counts, disk usage, and cache metadata.
public struct PackageManagerSummary: Codable, Equatable, Hashable, Sendable {
    public let manager: PackageManagerKind
    public let available: Bool
    public let status: PackageManagerScanStatus
    public let errorMessage: String?
    public let packageCount: Int
    public let totalSizeBytes: Int64
    public let cachePath: String?
    public let cacheSizeBytes: Int64?
    public let cacheCleanupCommand: String

    public init(
        manager: PackageManagerKind,
        available: Bool,
        packageCount: Int,
        totalSizeBytes: Int64,
        cachePath: String? = nil,
        cacheSizeBytes: Int64? = nil,
        cacheCleanupCommand: String? = nil,
        status: PackageManagerScanStatus? = nil,
        errorMessage: String? = nil
    ) {
        self.manager = manager
        self.available = available
        self.status = status ?? (available ? .ok : .unavailable)
        self.errorMessage = errorMessage
        self.packageCount = packageCount
        self.totalSizeBytes = totalSizeBytes
        self.cachePath = cachePath
        self.cacheSizeBytes = cacheSizeBytes
        self.cacheCleanupCommand = cacheCleanupCommand ?? manager.cacheCleanupCommand
    }

    public func toBridgeDictionary() -> [String: Any] {
        [
            "id": manager.rawValue,
            "displayName": manager.displayName,
            "available": available,
            "status": status.rawValue,
            "errorMessage": errorMessage ?? NSNull(),
            "packageCount": packageCount,
            "totalSizeBytes": totalSizeBytes,
            "cachePath": cachePath ?? NSNull(),
            "cacheSizeBytes": cacheSizeBytes ?? NSNull(),
            "cacheCleanupCommand": cacheCleanupCommand,
        ]
    }
}

/// Aggregated read-only inspection report across developer CLI package managers.
public struct PackageInspectionReport: Codable, Equatable, Sendable {
    public let scannedAt: String
    public let managers: [PackageManagerSummary]
    public let packages: [DeveloperPackageItem]
    public let totalPackageCount: Int
    public let totalSizeBytes: Int64
    public let totalCacheBytes: Int64

    public init(
        scannedAt: String,
        managers: [PackageManagerSummary],
        packages: [DeveloperPackageItem]
    ) {
        self.scannedAt = scannedAt
        self.managers = managers
        self.packages = packages
        self.totalPackageCount = packages.count
        self.totalSizeBytes = packages.reduce(into: Int64(0)) { partial, item in
            partial += item.sizeBytes ?? 0
        }
        self.totalCacheBytes = managers.reduce(into: Int64(0)) { partial, summary in
            partial += summary.cacheSizeBytes ?? 0
        }
    }

    public func toBridgePayload() -> [String: Any] {
        [
            "scannedAt": scannedAt,
            "managers": managers.map { $0.toBridgeDictionary() },
            "packages": packages.map { $0.toBridgeDictionary() },
            "totalPackageCount": totalPackageCount,
            "totalSizeBytes": totalSizeBytes,
            "totalCacheBytes": totalCacheBytes,
        ]
    }
}

/// Strictly read-only inspector for installed CLI packages and manager caches.
///
/// Runs timeout-bounded CLI queries through `AsyncProcessRunner` and never deletes
/// package directories or cache files directly.
public enum DeveloperPackageInspectorService {
    public nonisolated static let defaultCommandTimeoutSeconds: TimeInterval = 8.0
    public nonisolated static let maxStdoutBytes = 8 * 1024 * 1024
    internal nonisolated static let maxConcurrentGoProbes = 8

    internal struct GoBinaryEntry: Sendable {
        let url: URL
        let sizeBytes: Int64?
    }

    private struct ManagerScanOutput: Sendable {
        let summary: PackageManagerSummary
        let packages: [DeveloperPackageItem]
    }

    /// Inspects the requested package managers concurrently and skips unavailable tools gracefully.
    public nonisolated static func inspect(
        managers requestedManagers: [PackageManagerKind] = PackageManagerKind.allCases,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        timeoutSeconds: TimeInterval = defaultCommandTimeoutSeconds
    ) async -> PackageInspectionReport {
        let targets = requestedManagers.isEmpty ? PackageManagerKind.allCases : requestedManagers
        let env = enrichedEnvironment(homeDirectory: homeDirectory)
        let clampedTimeout = max(1.0, min(timeoutSeconds, 30.0))

        var outputsByManager: [PackageManagerKind: ManagerScanOutput] = [:]
        await withTaskGroup(of: ManagerScanOutput.self) { group in
            for manager in targets {
                group.addTask {
                    await inspectSingleManager(
                        manager,
                        homeDirectory: homeDirectory,
                        environment: env,
                        timeoutSeconds: clampedTimeout
                    )
                }
            }
            for await output in group {
                outputsByManager[output.summary.manager] = output
            }
        }

        var summaries: [PackageManagerSummary] = []
        var packages: [DeveloperPackageItem] = []
        for manager in targets {
            if let output = outputsByManager[manager] {
                summaries.append(output.summary)
                packages.append(contentsOf: output.packages)
            }
        }

        packages.sort { lhs, rhs in
            let lSize = lhs.sizeBytes ?? -1
            let rSize = rhs.sizeBytes ?? -1
            if lSize != rSize {
                return lSize > rSize
            }
            let nameOrder = lhs.name.localizedStandardCompare(rhs.name)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.manager.rawValue < rhs.manager.rawValue
        }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return PackageInspectionReport(
            scannedAt: formatter.string(from: Date()),
            managers: summaries,
            packages: packages
        )
    }

    // MARK: - Per-Manager Inspection

    private nonisolated static func inspectSingleManager(
        _ manager: PackageManagerKind,
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        switch manager {
        case .homebrew:
            return await inspectHomebrew(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .npm:
            return await inspectNPM(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .pip:
            return await inspectPip(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .pipx:
            return await inspectPipx(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .cargo:
            return await inspectCargo(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .rubygems:
            return await inspectRubyGems(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        case .go:
            return await inspectGo(homeDirectory: homeDirectory, environment: environment, timeoutSeconds: timeoutSeconds)
        }
    }

    private nonisolated static func inspectHomebrew(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent("Library/Caches/Homebrew", isDirectory: true)
        guard let brewURL = await resolveExecutable(named: "brew", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .homebrew, cacheURL: cacheURL)
        }
        let result = await AsyncProcessRunner.run(
            executableURL: brewURL,
            arguments: ["info", "--json=v2", "--installed"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled, result.terminationStatus == 0 else {
            return await failedOutput(for: .homebrew, cacheURL: cacheURL, result: result)
        }
        let cellarPath = brewURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Cellar").path
        var items = parseHomebrewJSON(result.stdout, cellarBasePath: cellarPath)
        items = await enrichInstallSizes(items)
        return await buildOutput(for: .homebrew, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectNPM(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent(".npm", isDirectory: true)
        guard let npmURL = await resolveExecutable(named: "npm", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .npm, cacheURL: cacheURL)
        }
        let rootResult = await AsyncProcessRunner.run(
            executableURL: npmURL,
            arguments: ["root", "-g"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: 65_536,
            timeoutSeconds: min(timeoutSeconds, 4.0)
        )
        let globalRoot =
            String(data: rootResult.stdout, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let result = await AsyncProcessRunner.run(
            executableURL: npmURL,
            arguments: ["list", "-g", "--depth=0", "--json"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled else {
            return await failedOutput(for: .npm, cacheURL: cacheURL, result: result)
        }
        guard hasValidNPMListJSON(result.stdout) else {
            return await failedOutput(for: .npm, cacheURL: cacheURL, result: result)
        }
        var items = parseNPMJSON(result.stdout, globalRootPath: globalRoot?.isEmpty == true ? nil : globalRoot)
        items = await enrichInstallSizes(items)
        return await buildOutput(for: .npm, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectPip(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent("Library/Caches/pip", isDirectory: true)
        let pipURL: URL?
        if let pip3URL = await resolveExecutable(named: "pip3", homeDirectory: homeDirectory, environment: environment) {
            pipURL = pip3URL
        } else {
            pipURL = await resolveExecutable(named: "pip", homeDirectory: homeDirectory, environment: environment)
        }
        guard let executableURL = pipURL else {
            return unavailableOutput(for: .pip, cacheURL: cacheURL)
        }
        let result = await AsyncProcessRunner.run(
            executableURL: executableURL,
            arguments: ["list", "--format=json"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled, result.terminationStatus == 0 else {
            return await failedOutput(for: .pip, cacheURL: cacheURL, result: result)
        }
        let items = parsePipJSON(result.stdout)
        return await buildOutput(for: .pip, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectPipx(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent(".local/pipx", isDirectory: true)
        guard let pipxURL = await resolveExecutable(named: "pipx", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .pipx, cacheURL: cacheURL)
        }
        let result = await AsyncProcessRunner.run(
            executableURL: pipxURL,
            arguments: ["list", "--json"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled, result.terminationStatus == 0 else {
            return await failedOutput(for: .pipx, cacheURL: cacheURL, result: result)
        }
        var items = parsePipxJSON(result.stdout)
        items = await enrichInstallSizes(items)
        return await buildOutput(for: .pipx, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectCargo(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent(".cargo/registry/cache", isDirectory: true)
        guard let cargoURL = await resolveExecutable(named: "cargo", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .cargo, cacheURL: cacheURL)
        }
        let result = await AsyncProcessRunner.run(
            executableURL: cargoURL,
            arguments: ["install", "--list"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled, result.terminationStatus == 0 else {
            return await failedOutput(for: .cargo, cacheURL: cacheURL, result: result)
        }
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        let cargoBinPath = homeDirectory.appendingPathComponent(".cargo/bin", isDirectory: true).path
        var items = parseCargoInstallList(text, cargoBinDirectory: cargoBinPath)
        items = await enrichInstallSizes(items)
        return await buildOutput(for: .cargo, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectRubyGems(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let cacheURL = homeDirectory.appendingPathComponent(".gem", isDirectory: true)
        guard let gemURL = await resolveExecutable(named: "gem", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .rubygems, cacheURL: cacheURL)
        }
        let result = await AsyncProcessRunner.run(
            executableURL: gemURL,
            arguments: ["list", "--local"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: maxStdoutBytes,
            timeoutSeconds: timeoutSeconds
        )
        guard result.launchError == nil, !result.timedOut, !result.cancelled, result.terminationStatus == 0 else {
            return await failedOutput(for: .rubygems, cacheURL: cacheURL, result: result)
        }
        let text = String(data: result.stdout, encoding: .utf8) ?? ""
        let items = parseRubyGemsList(text)
        return await buildOutput(for: .rubygems, items: items, cacheURL: cacheURL)
    }

    private nonisolated static func inspectGo(
        homeDirectory: URL,
        environment: [String: String],
        timeoutSeconds: TimeInterval
    ) async -> ManagerScanOutput {
        let defaultCacheURL = homeDirectory.appendingPathComponent("go/pkg/mod/cache", isDirectory: true)
        guard let goURL = await resolveExecutable(named: "go", homeDirectory: homeDirectory, environment: environment) else {
            return unavailableOutput(for: .go, cacheURL: defaultCacheURL)
        }

        let envResult = await AsyncProcessRunner.run(
            executableURL: goURL,
            arguments: ["env", "GOPATH", "GOMODCACHE"],
            environment: environment,
            useNullStdin: true,
            maxStdoutBytes: 65_536,
            timeoutSeconds: min(timeoutSeconds, 4.0)
        )
        guard envResult.launchError == nil, !envResult.timedOut, !envResult.cancelled, envResult.terminationStatus == 0 else {
            return await failedOutput(for: .go, cacheURL: defaultCacheURL, result: envResult)
        }
        let envLines = (String(data: envResult.stdout, encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline)
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
        let goPath =
            envLines.first.flatMap { $0.isEmpty ? nil : $0 }
            ?? homeDirectory.appendingPathComponent("go", isDirectory: true).path
        let modCachePath =
            (envLines.count > 1 && !envLines[1].isEmpty)
            ? envLines[1]
            : defaultCacheURL.path
        let cacheURL = URL(fileURLWithPath: modCachePath, isDirectory: true)

        let goBinURL = URL(fileURLWithPath: goPath, isDirectory: true).appendingPathComponent("bin", isDirectory: true)
        enum GoBinDiscovery: Sendable {
            case missing
            case failed(String)
            case entries([GoBinaryEntry])
        }
        let discovery: GoBinDiscovery = await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: goBinURL.path, isDirectory: &isDir) else {
                return .missing
            }
            guard isDir.boolValue else {
                return .failed("Go bin path is not a directory")
            }
            let binEntries: [URL]
            do {
                binEntries = try fm.contentsOfDirectory(
                    at: goBinURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                    options: [.skipsHiddenFiles]
                )
            } catch {
                return .failed(conciseErrorMessage(error.localizedDescription) ?? "Unable to read Go bin directory")
            }
            let sortedBins = binEntries.sorted { $0.lastPathComponent < $1.lastPathComponent }.prefix(64)
            var entries: [GoBinaryEntry] = []
            entries.reserveCapacity(sortedBins.count)
            for binURL in sortedBins {
                let values = try? binURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard values?.isRegularFile == true else { continue }
                entries.append(
                    GoBinaryEntry(
                        url: binURL,
                        sizeBytes: values?.fileSize.map { Int64($0) }
                    )
                )
            }
            return .entries(entries)
        }
        let binaryEntries: [GoBinaryEntry]
        switch discovery {
        case .missing:
            return await availableEmptyOutput(for: .go, cacheURL: cacheURL)
        case .failed(let message):
            return await failedOutput(
                for: .go,
                cacheURL: cacheURL,
                status: .failed,
                errorMessage: message
            )
        case .entries(let entries):
            binaryEntries = entries
        }

        let probeTimeout = min(timeoutSeconds, 2.0)
        let items = await probeGoBinaries(
            binaryEntries,
            maxConcurrency: maxConcurrentGoProbes
        ) { binURL in
            let versionResult = await AsyncProcessRunner.run(
                executableURL: goURL,
                arguments: ["version", "-m", binURL.path],
                environment: environment,
                useNullStdin: true,
                maxStdoutBytes: 131_072,
                timeoutSeconds: probeTimeout
            )
            return String(data: versionResult.stdout, encoding: .utf8) ?? ""
        }
        return await buildOutput(for: .go, items: items, cacheURL: cacheURL)
    }

    internal nonisolated static func probeGoBinaries(
        _ binaries: [GoBinaryEntry],
        maxConcurrency: Int = maxConcurrentGoProbes,
        runVersionMetadata: @escaping @Sendable (URL) async -> String
    ) async -> [DeveloperPackageItem] {
        guard !binaries.isEmpty else { return [] }
        let concurrencyLimit = max(1, min(maxConcurrency, binaries.count))
        var resultsByIndex = [DeveloperPackageItem?](repeating: nil, count: binaries.count)

        await withTaskGroup(of: (Int, DeveloperPackageItem).self) { group in
            var nextIndex = 0
            for _ in 0..<concurrencyLimit {
                let index = nextIndex
                let entry = binaries[index]
                nextIndex += 1
                group.addTask {
                    let versionText = await runVersionMetadata(entry.url)
                    let parsed = parseGoVersionMetadata(
                        versionText,
                        binaryName: entry.url.lastPathComponent,
                        binaryPath: entry.url.path,
                        sizeBytes: entry.sizeBytes
                    )
                    return (index, parsed)
                }
            }

            for await (index, item) in group {
                resultsByIndex[index] = item
                if nextIndex < binaries.count {
                    let indexToRun = nextIndex
                    let entry = binaries[indexToRun]
                    nextIndex += 1
                    group.addTask {
                        let versionText = await runVersionMetadata(entry.url)
                        let parsed = parseGoVersionMetadata(
                            versionText,
                            binaryName: entry.url.lastPathComponent,
                            binaryPath: entry.url.path,
                            sizeBytes: entry.sizeBytes
                        )
                        return (indexToRun, parsed)
                    }
                }
            }
        }

        return resultsByIndex.compactMap { $0 }
    }

    // MARK: - Deterministic Parsers (Public for Unit Tests)

    /// Parses `brew info --json=v2 --installed` JSON output (formulae and casks).
    public nonisolated static func parseHomebrewJSON(_ data: Data, cellarBasePath: String? = nil) -> [DeveloperPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var items: [DeveloperPackageItem] = []

        if let formulae = root["formulae"] as? [[String: Any]] {
            for entry in formulae {
                guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !name.isEmpty
                else {
                    continue
                }
                let desc = entry["desc"] as? String
                let installedArr = entry["installed"] as? [[String: Any]] ?? []
                let primaryInstall = installedArr.first
                let version =
                    (primaryInstall?["version"] as? String)
                    ?? ((entry["versions"] as? [String: Any])?["stable"] as? String)
                    ?? "unknown"
                let installedOnRequest = (primaryInstall?["installed_on_request"] as? Bool) ?? true
                let reason = installedOnRequest ? "explicit" : "dependency"
                var installPath: String?
                if let cellarBasePath, !cellarBasePath.isEmpty {
                    installPath =
                        URL(fileURLWithPath: cellarBasePath, isDirectory: true)
                        .appendingPathComponent(name, isDirectory: true)
                        .appendingPathComponent(version, isDirectory: true)
                        .path
                }
                let quoted = shellQuote(name)
                items.append(
                    DeveloperPackageItem(
                        id: "homebrew:\(name)",
                        name: name,
                        manager: .homebrew,
                        version: version,
                        sizeBytes: nil,
                        installPath: installPath,
                        installReason: reason,
                        uninstallCommand: "brew uninstall \(quoted)",
                        description: desc
                    )
                )
            }
        }

        if let casks = root["casks"] as? [[String: Any]] {
            for entry in casks {
                guard let token = (entry["token"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !token.isEmpty
                else {
                    continue
                }
                let version =
                    (entry["installed"] as? String)
                    ?? (entry["version"] as? String)
                    ?? "unknown"
                let desc = entry["desc"] as? String
                let quoted = shellQuote(token)
                items.append(
                    DeveloperPackageItem(
                        id: "homebrew-cask:\(token)",
                        name: token,
                        manager: .homebrew,
                        version: version,
                        sizeBytes: nil,
                        installPath: nil,
                        installReason: "cask",
                        uninstallCommand: "brew uninstall --cask \(quoted)",
                        description: desc
                    )
                )
            }
        }

        return items
    }

    /// Parses `npm list -g --depth=0 --json` JSON output.
    public nonisolated static func parseNPMJSON(_ data: Data, globalRootPath: String? = nil) -> [DeveloperPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let dependencies = root["dependencies"] as? [String: Any]
        else {
            return []
        }
        var items: [DeveloperPackageItem] = []
        for name in dependencies.keys.sorted() {
            guard let info = dependencies[name] as? [String: Any] else { continue }
            let version = (info["version"] as? String) ?? "unknown"
            let installPath: String?
            if let globalRootPath, !globalRootPath.isEmpty {
                installPath =
                    URL(fileURLWithPath: globalRootPath, isDirectory: true)
                    .appendingPathComponent(name, isDirectory: true)
                    .path
            } else {
                installPath = nil
            }
            items.append(
                DeveloperPackageItem(
                    id: "npm:\(name)",
                    name: name,
                    manager: .npm,
                    version: version,
                    sizeBytes: nil,
                    installPath: installPath,
                    installReason: "global",
                    uninstallCommand: "npm uninstall -g \(shellQuote(name))",
                    description: nil
                )
            )
        }
        return items
    }

    /// Parses `pip3 list --format=json` JSON output.
    public nonisolated static func parsePipJSON(_ data: Data) -> [DeveloperPackageItem] {
        guard let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        var items: [DeveloperPackageItem] = []
        for entry in list {
            guard let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                !name.isEmpty
            else {
                continue
            }
            let version = (entry["version"] as? String) ?? "unknown"
            items.append(
                DeveloperPackageItem(
                    id: "pip:\(name)",
                    name: name,
                    manager: .pip,
                    version: version,
                    sizeBytes: nil,
                    installPath: nil,
                    installReason: "installed",
                    uninstallCommand: "pip3 uninstall -y \(shellQuote(name))",
                    description: nil
                )
            )
        }
        return items
    }

    /// Parses `pipx list --json` JSON output.
    public nonisolated static func parsePipxJSON(_ data: Data) -> [DeveloperPackageItem] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let venvs = root["venvs"] as? [String: Any]
        else {
            return []
        }
        var items: [DeveloperPackageItem] = []
        for name in venvs.keys.sorted() {
            guard let entry = venvs[name] as? [String: Any] else { continue }
            let metadata = entry["metadata"] as? [String: Any]
            let mainPkg = metadata?["main_package"] as? [String: Any]
            let version = (mainPkg?["package_version"] as? String) ?? "unknown"
            let venvDir =
                (metadata?["venv_dir"] as? String)
                ?? (entry["venv_dir"] as? String)
            items.append(
                DeveloperPackageItem(
                    id: "pipx:\(name)",
                    name: name,
                    manager: .pipx,
                    version: version,
                    sizeBytes: nil,
                    installPath: venvDir,
                    installReason: "isolated-cli",
                    uninstallCommand: "pipx uninstall \(shellQuote(name))",
                    description: nil
                )
            )
        }
        return items
    }

    /// Parses `cargo install --list` plain-text output.
    public nonisolated static func parseCargoInstallList(_ text: String, cargoBinDirectory: String? = nil) -> [DeveloperPackageItem] {
        var items: [DeveloperPackageItem] = []
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        var currentName: String?
        var currentVersion: String?
        var currentBinary: String?

        func flushCurrent() {
            guard let name = currentName, let version = currentVersion else { return }
            let installPath: String?
            if let cargoBinDirectory, !cargoBinDirectory.isEmpty, let bin = currentBinary {
                installPath =
                    URL(fileURLWithPath: cargoBinDirectory, isDirectory: true)
                    .appendingPathComponent(bin, isDirectory: false)
                    .path
            } else {
                installPath = cargoBinDirectory
            }
            items.append(
                DeveloperPackageItem(
                    id: "cargo:\(name)",
                    name: name,
                    manager: .cargo,
                    version: version,
                    sizeBytes: nil,
                    installPath: installPath,
                    installReason: "binary-crate",
                    uninstallCommand: "cargo uninstall \(shellQuote(name))",
                    description: nil
                )
            )
            currentName = nil
            currentVersion = nil
            currentBinary = nil
        }

        for line in lines {
            if line.hasPrefix(" ") || line.hasPrefix("\t") {
                if currentBinary == nil {
                    let bin = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !bin.isEmpty {
                        currentBinary = bin
                    }
                }
                continue
            }
            flushCurrent()
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasSuffix(":") else { continue }
            let withoutColon = String(trimmed.dropLast())
            let parts = withoutColon.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            currentName = String(parts[0])
            let rawVersion = String(parts[1])
            currentVersion = rawVersion.hasPrefix("v") ? String(rawVersion.dropFirst()) : rawVersion
        }
        flushCurrent()
        return items
    }

    /// Parses `gem list --local` plain-text output.
    public nonisolated static func parseRubyGemsList(_ text: String) -> [DeveloperPackageItem] {
        var items: [DeveloperPackageItem] = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                let openParen = line.firstIndex(of: "("),
                let closeParen = line.lastIndex(of: ")"),
                openParen < closeParen
            else {
                continue
            }
            let name = line[..<openParen].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let rawVersions = String(line[line.index(after: openParen)..<closeParen])
            let firstVersion =
                rawVersions
                .split(separator: ",")
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "default: ", with: "")
                ?? "unknown"
            let isDefault = rawVersions.contains("default:")
            items.append(
                DeveloperPackageItem(
                    id: "rubygems:\(name)",
                    name: name,
                    manager: .rubygems,
                    version: firstVersion,
                    sizeBytes: nil,
                    installPath: nil,
                    installReason: isDefault ? "default" : "installed",
                    uninstallCommand: "gem uninstall \(shellQuote(name))",
                    description: nil
                )
            )
        }
        return items
    }

    /// Parses `go version -m <binary>` output for a Go-installed binary.
    public nonisolated static func parseGoVersionMetadata(
        _ text: String,
        binaryName: String,
        binaryPath: String,
        sizeBytes: Int64? = nil
    ) -> DeveloperPackageItem {
        var modulePath: String?
        var version = "unknown"
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            let cols = trimmed.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            if cols.count >= 3, cols[0] == "mod" {
                modulePath = cols[1]
                version = cols[2]
                break
            }
            if cols.count >= 2, cols[0] == "path", modulePath == nil {
                modulePath = cols[1]
            }
        }
        let quotedPath = shellQuote(binaryPath)
        return DeveloperPackageItem(
            id: "go:\(binaryName)",
            name: binaryName,
            manager: .go,
            version: version,
            sizeBytes: sizeBytes,
            installPath: binaryPath,
            installReason: "go-install",
            uninstallCommand: "rm -i \(quotedPath)",
            description: modulePath
        )
    }

    // MARK: - Helpers

    /// Checks whether `npm list -g --depth=0 --json` produced usable JSON output
    /// (allowing non-zero exits caused by peer-dependency warnings when valid JSON is present).
    internal nonisolated static func hasValidNPMListJSON(_ data: Data) -> Bool {
        guard !data.isEmpty,
            let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return false
        }
        if root["error"] != nil {
            return false
        }
        return root["dependencies"] != nil || root["name"] != nil || root.isEmpty
    }

    /// Maps a failed `AsyncProcessResult` to a `PackageManagerScanStatus` and concise error message.
    internal nonisolated static func classifyProcessFailure(
        _ result: AsyncProcessResult
    ) -> (status: PackageManagerScanStatus, errorMessage: String) {
        if result.timedOut {
            return (.timedOut, "Command timed out")
        }
        if result.cancelled {
            return (.failed, "Command cancelled")
        }
        if let launchError = result.launchError {
            return (.failed, conciseErrorMessage(launchError.localizedDescription) ?? "Failed to launch command")
        }
        let stderrText = String(data: result.stderr, encoding: .utf8)
        if let stderrLine = conciseErrorMessage(stderrText) {
            return (.failed, stderrLine)
        }
        if result.terminationStatus != 0 {
            return (.failed, "Command exited with status \(result.terminationStatus)")
        }
        return (.failed, "Command returned invalid output")
    }

    private nonisolated static func conciseErrorMessage(_ raw: String?) -> String? {
        guard let raw else { return nil }
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = String(line).trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.count > 160 {
                    return String(trimmed.prefix(157)) + "..."
                }
                return trimmed
            }
        }
        return nil
    }

    private nonisolated static func unavailableOutput(for manager: PackageManagerKind, cacheURL: URL) -> ManagerScanOutput {
        ManagerScanOutput(
            summary: PackageManagerSummary(
                manager: manager,
                available: false,
                packageCount: 0,
                totalSizeBytes: 0,
                cachePath: nil,
                cacheSizeBytes: nil,
                status: .unavailable,
                errorMessage: nil
            ),
            packages: []
        )
    }

    private nonisolated static func availableEmptyOutput(for manager: PackageManagerKind, cacheURL: URL) async -> ManagerScanOutput {
        let cacheSize = await BlockingIOExecutor.run(qos: .userInitiated) {
            Self.estimateSizeBytes(at: cacheURL, maxEntries: 5000)
        }
        return ManagerScanOutput(
            summary: PackageManagerSummary(
                manager: manager,
                available: true,
                packageCount: 0,
                totalSizeBytes: 0,
                cachePath: cacheSize != nil ? cacheURL.path : nil,
                cacheSizeBytes: cacheSize,
                status: .ok,
                errorMessage: nil
            ),
            packages: []
        )
    }

    private nonisolated static func failedOutput(
        for manager: PackageManagerKind,
        cacheURL: URL,
        result: AsyncProcessResult
    ) async -> ManagerScanOutput {
        let classification = classifyProcessFailure(result)
        return await failedOutput(
            for: manager,
            cacheURL: cacheURL,
            status: classification.status,
            errorMessage: classification.errorMessage
        )
    }

    private nonisolated static func failedOutput(
        for manager: PackageManagerKind,
        cacheURL: URL,
        status: PackageManagerScanStatus,
        errorMessage: String
    ) async -> ManagerScanOutput {
        let cacheSize = await BlockingIOExecutor.run(qos: .userInitiated) {
            Self.estimateSizeBytes(at: cacheURL, maxEntries: 5000)
        }
        return ManagerScanOutput(
            summary: PackageManagerSummary(
                manager: manager,
                available: true,
                packageCount: 0,
                totalSizeBytes: 0,
                cachePath: cacheSize != nil ? cacheURL.path : nil,
                cacheSizeBytes: cacheSize,
                status: status,
                errorMessage: errorMessage
            ),
            packages: []
        )
    }

    private nonisolated static func buildOutput(
        for manager: PackageManagerKind,
        items: [DeveloperPackageItem],
        cacheURL: URL
    ) async -> ManagerScanOutput {
        let totalSize = items.reduce(into: Int64(0)) { partial, item in
            partial += item.sizeBytes ?? 0
        }
        let cacheSize = await BlockingIOExecutor.run(qos: .userInitiated) {
            Self.estimateSizeBytes(at: cacheURL, maxEntries: 5000)
        }
        return ManagerScanOutput(
            summary: PackageManagerSummary(
                manager: manager,
                available: true,
                packageCount: items.count,
                totalSizeBytes: totalSize,
                cachePath: cacheSize != nil ? cacheURL.path : nil,
                cacheSizeBytes: cacheSize
            ),
            packages: items
        )
    }

    internal nonisolated static func enrichInstallSizes(_ items: [DeveloperPackageItem]) async -> [DeveloperPackageItem] {
        guard !items.isEmpty else { return items }
        return await BlockingIOExecutor.run(qos: .userInitiated) {
            items.map { item in
                guard item.sizeBytes == nil, let path = item.installPath, !path.isEmpty else {
                    return item
                }
                let size = Self.estimateSizeBytes(at: URL(fileURLWithPath: path), maxEntries: 1500)
                return DeveloperPackageItem(
                    id: item.id,
                    name: item.name,
                    manager: item.manager,
                    version: item.version,
                    sizeBytes: size,
                    installPath: item.installPath,
                    installReason: item.installReason,
                    uninstallCommand: item.uninstallCommand,
                    description: item.description
                )
            }
        }
    }

    private nonisolated static func estimateSizeBytes(at url: URL, maxEntries: Int) -> Int64? {
        let fm = FileManager()
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
            return nil
        }
        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            if let allocated = values?.totalFileAllocatedSize {
                return Int64(allocated)
            }
            if let size = values?.fileSize {
                return Int64(size)
            }
            return nil
        }
        guard
            let enumerator = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                options: [.skipsPackageDescendants]
            )
        else {
            return nil
        }
        var total: Int64 = 0
        var visited = 0
        while let element = enumerator.nextObject() as? URL {
            visited += 1
            if visited > maxEntries {
                break
            }
            guard let values = try? element.resourceValues(forKeys: [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]),
                values.isRegularFile == true
            else {
                continue
            }
            total += Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
        }
        return total
    }

    private nonisolated static func enrichedEnvironment(homeDirectory: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extraPaths = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            homeDirectory.appendingPathComponent(".cargo/bin").path,
            homeDirectory.appendingPathComponent("go/bin").path,
            homeDirectory.appendingPathComponent(".local/bin").path,
            "/usr/bin",
            "/bin",
        ]
        let existing = (env["PATH"] ?? "").split(separator: ":").map(String.init)
        var merged: [String] = []
        var seen: Set<String> = []
        for path in extraPaths + existing where !path.isEmpty && seen.insert(path).inserted {
            merged.append(path)
        }
        env["PATH"] = merged.joined(separator: ":")
        return env
    }

    private nonisolated static func resolveExecutable(
        named name: String,
        homeDirectory: URL,
        environment: [String: String]
    ) async -> URL? {
        await BlockingIOExecutor.run(qos: .userInitiated) {
            let fm = FileManager()
            let pathDirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            for dir in pathDirs {
                let candidate = URL(fileURLWithPath: dir, isDirectory: true).appendingPathComponent(name, isDirectory: false)
                if fm.isExecutableFile(atPath: candidate.path) {
                    return candidate
                }
            }
            let fallback = homeDirectory.appendingPathComponent(".local/bin/\(name)")
            if fm.isExecutableFile(atPath: fallback.path) {
                return fallback
            }
            return nil
        }
    }

    public nonisolated static func shellQuote(_ value: String) -> String {
        let safePattern = #"^[A-Za-z0-9._/@:+-]+$"#
        if value.range(of: safePattern, options: .regularExpression) != nil {
            return value
        }
        let escaped = value.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }
}
