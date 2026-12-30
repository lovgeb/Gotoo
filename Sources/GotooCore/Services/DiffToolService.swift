import AppKit
import Foundation

public enum DiffToolPreset: String, CaseIterable, Codable, Sendable {
    case auto
    case builtIn
    case kaleidoscope
    case beyondCompare
    case fileMerge
    case araxisMerge
    case vsCode
    case cursor
    case custom

    public var localizedTitle: String {
        switch self {
        case .auto:
            return GotooL10n.text("enum.diffToolPreset.auto", defaultValue: "Auto-Detect")
        case .builtIn:
            return GotooL10n.text("enum.diffToolPreset.builtIn", defaultValue: "Built-in Diff Viewer")
        case .kaleidoscope:
            return GotooL10n.text("enum.diffToolPreset.kaleidoscope", defaultValue: "Kaleidoscope (ksdiff)")
        case .beyondCompare:
            return GotooL10n.text("enum.diffToolPreset.beyondCompare", defaultValue: "Beyond Compare (bcomp)")
        case .fileMerge:
            return GotooL10n.text("enum.diffToolPreset.fileMerge", defaultValue: "FileMerge (opendiff)")
        case .araxisMerge:
            return GotooL10n.text("enum.diffToolPreset.araxisMerge", defaultValue: "Araxis Merge")
        case .vsCode:
            return GotooL10n.text("enum.diffToolPreset.vsCode", defaultValue: "Visual Studio Code")
        case .cursor:
            return GotooL10n.text("enum.diffToolPreset.cursor", defaultValue: "Cursor")
        case .custom:
            return GotooL10n.text("enum.diffToolPreset.custom", defaultValue: "Custom Command")
        }
    }
}

public struct DetectedDiffTool: Equatable, Hashable, Sendable {
    public let preset: DiffToolPreset
    public let displayName: String
    public let executablePath: String
    public let fixedArguments: [String]

    public init(
        preset: DiffToolPreset,
        displayName: String,
        executablePath: String,
        fixedArguments: [String] = []
    ) {
        self.preset = preset
        self.displayName = displayName
        self.executablePath = executablePath
        self.fixedArguments = fixedArguments
    }
}

public struct DiffToolInvocation: Equatable, Sendable {
    public let executableURL: URL
    public let arguments: [String]
    public let toolName: String

    public init(executableURL: URL, arguments: [String], toolName: String) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.toolName = toolName
    }
}

public enum DiffToolResolution: Equatable, Sendable {
    case external(DiffToolInvocation)
    case builtIn(left: URL, right: URL)
}

public enum DiffToolError: Error, LocalizedError, Equatable, Sendable {
    case notConfiguredOrInstalled
    case invalidCustomCommand(String)
    case executableNotFound(String)
    case launchFailed(String)
    case unsupportedNonLocalFile(String)

    public var errorDescription: String? {
        switch self {
        case .notConfiguredOrInstalled:
            return GotooL10n.text(
                "diffTool.error.notConfiguredOrInstalled",
                defaultValue: "No external diff tool is installed or configured."
            )
        case .invalidCustomCommand(let detail):
            return String(
                format: GotooL10n.text(
                    "diffTool.error.invalidCustomCommand",
                    defaultValue: "Invalid custom diff command: %@"
                ),
                detail
            )
        case .executableNotFound(let path):
            return String(
                format: GotooL10n.text(
                    "diffTool.error.executableNotFound",
                    defaultValue: "Diff tool executable not found: %@"
                ),
                path
            )
        case .launchFailed(let reason):
            return String(
                format: GotooL10n.text(
                    "diffTool.error.launchFailed",
                    defaultValue: "Failed to launch external diff tool: %@"
                ),
                reason
            )
        case .unsupportedNonLocalFile(let name):
            return String(
                format: GotooL10n.text(
                    "diffTool.error.unsupportedNonLocalFile",
                    defaultValue: "Cannot compare non-local item directly: %@"
                ),
                name
            )
        }
    }
}

public enum DiffToolService {

    private struct ToolSpec: Sendable {
        let preset: DiffToolPreset
        let displayName: String
        let candidatePaths: [String]
        let fixedArguments: [String]
    }

    private static let builtInSpecs: [ToolSpec] = [
        ToolSpec(
            preset: .kaleidoscope,
            displayName: "Kaleidoscope",
            candidatePaths: [
                "/usr/local/bin/ksdiff",
                "/opt/homebrew/bin/ksdiff",
                "/Applications/Kaleidoscope.app/Contents/Resources/bin/ksdiff",
            ],
            fixedArguments: []
        ),
        ToolSpec(
            preset: .beyondCompare,
            displayName: "Beyond Compare",
            candidatePaths: [
                "/usr/local/bin/bcomp",
                "/opt/homebrew/bin/bcomp",
                "/Applications/Beyond Compare.app/Contents/MacOS/bcomp",
            ],
            fixedArguments: []
        ),
        ToolSpec(
            preset: .fileMerge,
            displayName: "FileMerge",
            candidatePaths: [
                "/usr/bin/opendiff",
                "/Applications/Xcode.app/Contents/Developer/usr/bin/opendiff",
            ],
            fixedArguments: []
        ),
        ToolSpec(
            preset: .araxisMerge,
            displayName: "Araxis Merge",
            candidatePaths: [
                "/usr/local/bin/compare",
                "/opt/homebrew/bin/compare",
                "/Applications/Araxis Merge.app/Contents/Utilities/compare",
            ],
            fixedArguments: []
        ),
        ToolSpec(
            preset: .vsCode,
            displayName: "Visual Studio Code",
            candidatePaths: [
                "/usr/local/bin/code",
                "/opt/homebrew/bin/code",
                "/Applications/Visual Studio Code.app/Contents/Resources/app/bin/code",
            ],
            fixedArguments: ["--diff"]
        ),
        ToolSpec(
            preset: .cursor,
            displayName: "Cursor",
            candidatePaths: [
                "/usr/local/bin/cursor",
                "/opt/homebrew/bin/cursor",
                "/Applications/Cursor.app/Contents/Resources/app/bin/cursor",
            ],
            fixedArguments: ["--diff"]
        ),
    ]

    public static func detectInstalledTools(
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> [DetectedDiffTool] {
        var found: [DetectedDiffTool] = []
        for spec in builtInSpecs {
            if let matchedPath = spec.candidatePaths.first(where: { isExecutable($0) }) {
                found.append(
                    DetectedDiffTool(
                        preset: spec.preset,
                        displayName: spec.displayName,
                        executablePath: matchedPath,
                        fixedArguments: spec.fixedArguments
                    )
                )
            }
        }
        return found
    }

    public static func tokenizeCommandTemplate(_ template: String) -> Result<[String], DiffToolError> {
        var tokens: [String] = []
        var current = ""
        var hasCurrent = false
        var inSingleQuote = false
        var inDoubleQuote = false
        var escaped = false

        for ch in template {
            if escaped {
                current.append(ch)
                hasCurrent = true
                escaped = false
                continue
            }

            if inSingleQuote {
                if ch == "'" {
                    inSingleQuote = false
                } else {
                    current.append(ch)
                    hasCurrent = true
                }
                continue
            }

            if inDoubleQuote {
                if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inDoubleQuote = false
                } else {
                    current.append(ch)
                    hasCurrent = true
                }
                continue
            }

            if ch == "\\" {
                escaped = true
                hasCurrent = true
            } else if ch == "'" {
                inSingleQuote = true
                hasCurrent = true
            } else if ch == "\"" {
                inDoubleQuote = true
                hasCurrent = true
            } else if ch.isWhitespace {
                if hasCurrent {
                    tokens.append(current)
                    current = ""
                    hasCurrent = false
                }
            } else {
                current.append(ch)
                hasCurrent = true
            }
        }

        if escaped || inSingleQuote || inDoubleQuote {
            return .failure(
                .invalidCustomCommand(
                    GotooL10n.text(
                        "diffTool.error.unterminatedQuote",
                        defaultValue: "Unterminated quote or escape sequence"
                    )
                )
            )
        }

        if hasCurrent {
            tokens.append(current)
        }

        return .success(tokens)
    }

    public static func resolveInvocation(
        left: URL,
        right: URL,
        configuredTool: String,
        customCommand: String,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Result<DiffToolInvocation, DiffToolError> {
        guard left.isFileURL else {
            return .failure(.unsupportedNonLocalFile(left.lastPathComponent))
        }
        guard right.isFileURL else {
            return .failure(.unsupportedNonLocalFile(right.lastPathComponent))
        }

        let trimmedTool = configuredTool.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCustom = customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        let detected = detectInstalledTools(isExecutable: isExecutable)

        if trimmedTool == DiffToolPreset.custom.rawValue {
            return resolveCustomInvocation(
                left: left,
                right: right,
                template: trimmedCustom,
                isExecutable: isExecutable
            )
        }

        if let preset = DiffToolPreset(rawValue: trimmedTool), preset != .auto {
            if let matched = detected.first(where: { $0.preset == preset }) {
                return .success(
                    DiffToolInvocation(
                        executableURL: URL(fileURLWithPath: matched.executablePath),
                        arguments: matched.fixedArguments + [left.path, right.path],
                        toolName: matched.displayName
                    )
                )
            }
            return .failure(.notConfiguredOrInstalled)
        }

        if !trimmedTool.isEmpty && trimmedTool != DiffToolPreset.auto.rawValue {
            let expandedPath = (trimmedTool as NSString).expandingTildeInPath
            guard isExecutable(expandedPath) else {
                return .failure(.executableNotFound(expandedPath))
            }
            let execURL = URL(fileURLWithPath: expandedPath)
            return .success(
                DiffToolInvocation(
                    executableURL: execURL,
                    arguments: [left.path, right.path],
                    toolName: execURL.lastPathComponent
                )
            )
        }

        if let fallback = detected.first {
            return .success(
                DiffToolInvocation(
                    executableURL: URL(fileURLWithPath: fallback.executablePath),
                    arguments: fallback.fixedArguments + [left.path, right.path],
                    toolName: fallback.displayName
                )
            )
        }

        if !trimmedCustom.isEmpty {
            return resolveCustomInvocation(
                left: left,
                right: right,
                template: trimmedCustom,
                isExecutable: isExecutable
            )
        }

        return .failure(.notConfiguredOrInstalled)
    }

    private static func resolveCustomInvocation(
        left: URL,
        right: URL,
        template: String,
        isExecutable: (String) -> Bool
    ) -> Result<DiffToolInvocation, DiffToolError> {
        guard !template.isEmpty else {
            return .failure(.notConfiguredOrInstalled)
        }
        let tokens: [String]
        switch tokenizeCommandTemplate(template) {
        case .success(let parsed):
            tokens = parsed
        case .failure(let error):
            return .failure(error)
        }

        guard let rawExecutable = tokens.first, !rawExecutable.isEmpty else {
            return .failure(.notConfiguredOrInstalled)
        }

        let expandedExecutable = (rawExecutable as NSString).expandingTildeInPath
        guard isExecutable(expandedExecutable) else {
            return .failure(.executableNotFound(expandedExecutable))
        }

        var args: [String] = []
        var usedLeft = false
        var usedRight = false

        for token in tokens.dropFirst() {
            var expanded = token
            if expanded.contains("$left") {
                expanded = expanded.replacingOccurrences(of: "$left", with: left.path)
                usedLeft = true
            }
            if expanded.contains("$right") {
                expanded = expanded.replacingOccurrences(of: "$right", with: right.path)
                usedRight = true
            }
            args.append(expanded)
        }

        if !usedLeft && !usedRight {
            args.append(left.path)
            args.append(right.path)
        } else if usedLeft != usedRight {
            return .failure(
                .invalidCustomCommand(
                    GotooL10n.text(
                        "diffTool.error.missingPlaceholder",
                        defaultValue: "Custom command must include both $left and $right placeholders, or neither."
                    )
                )
            )
        }

        let execURL = URL(fileURLWithPath: expandedExecutable)
        return .success(
            DiffToolInvocation(
                executableURL: execURL,
                arguments: args,
                toolName: execURL.lastPathComponent
            )
        )
    }

    public static func resolveComparison(
        left: URL,
        right: URL,
        configuredTool: String,
        customCommand: String,
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> Result<DiffToolResolution, DiffToolError> {
        guard left.isFileURL else {
            return .failure(.unsupportedNonLocalFile(left.lastPathComponent))
        }
        guard right.isFileURL else {
            return .failure(.unsupportedNonLocalFile(right.lastPathComponent))
        }

        let trimmedTool = configuredTool.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTool == DiffToolPreset.builtIn.rawValue {
            return .success(.builtIn(left: left, right: right))
        }

        switch resolveInvocation(
            left: left,
            right: right,
            configuredTool: configuredTool,
            customCommand: customCommand,
            isExecutable: isExecutable
        ) {
        case .success(let invocation):
            return .success(.external(invocation))
        case .failure(.notConfiguredOrInstalled):
            if trimmedTool.isEmpty || trimmedTool == DiffToolPreset.auto.rawValue {
                return .success(.builtIn(left: left, right: right))
            }
            return .failure(.notConfiguredOrInstalled)
        case .failure(let error):
            return .failure(error)
        }
    }

    public static func firstAvailableExternalInvocation(
        left: URL,
        right: URL,
        customCommand: String = "",
        isExecutable: (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) -> DiffToolInvocation? {
        switch resolveInvocation(
            left: left,
            right: right,
            configuredTool: DiffToolPreset.auto.rawValue,
            customCommand: customCommand,
            isExecutable: isExecutable
        ) {
        case .success(let invocation):
            return invocation
        case .failure:
            return nil
        }
    }

    public static func launchExternal(_ invocation: DiffToolInvocation) -> Result<String, DiffToolError> {
        let process = Process()
        process.executableURL = invocation.executableURL
        process.arguments = invocation.arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            return .success(invocation.toolName)
        } catch {
            return .failure(.launchFailed(error.localizedDescription))
        }
    }

    public static func launch(
        left: URL,
        right: URL,
        configuredTool: String,
        customCommand: String
    ) -> Result<String, DiffToolError> {
        switch resolveInvocation(
            left: left,
            right: right,
            configuredTool: configuredTool,
            customCommand: customCommand
        ) {
        case .success(let invocation):
            return launchExternal(invocation)
        case .failure(let error):
            return .failure(error)
        }
    }

    @MainActor
    public static func presentMissingToolAlert(
        window: NSWindow?,
        onOpenSettings: @escaping @MainActor () -> Void
    ) {
        let title = GotooL10n.text(
            "diffTool.alert.missingTitle",
            defaultValue: "No External Diff Tool Configured"
        )
        let message = GotooL10n.text(
            "diffTool.alert.missingMessage",
            defaultValue: """
                Install a supported diff tool (such as Kaleidoscope, Beyond Compare, FileMerge, Araxis Merge, VS Code, or Cursor) \
                or configure a custom diff command in General Settings.
                """
        )
        let openSettingsTitle = GotooL10n.text(
            "diffTool.alert.openSettings",
            defaultValue: "Open General Settings…"
        )
        let cancelTitle = GotooL10n.text("common.cancel", defaultValue: "Cancel")

        let setFallbackStatus: @MainActor () -> Void = {
            AppState.shared.setStatus(
                title,
                severity: .info,
                action: StatusAction(title: openSettingsTitle) {
                    onOpenSettings()
                }
            )
        }

        if WindowSheetCoordinator.alertHandlerForTesting == nil,
            !WindowSheetCoordinator.hasVisibleHostWindow(preferred: window)
        {
            setFallbackStatus()
            return
        }

        Task { @MainActor in
            let response = await WindowSheetCoordinator.presentAlert(
                in: window,
                title: title,
                message: message,
                buttons: [openSettingsTitle, cancelTitle],
                style: .informational
            )
            guard let response else {
                setFallbackStatus()
                return
            }
            if response == .alertFirstButtonReturn {
                onOpenSettings()
            }
        }
    }
}
