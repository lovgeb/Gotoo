import AppKit
import Foundation

private struct DropletManifest: Decodable, Sendable {
    let serverID: UUID
    let remotePathOverride: String?
    let conflictPolicy: String
}

private struct DropletHandoffPayload: Encodable, Sendable {
    let requestID: UUID
    let serverID: UUID
    let remotePathOverride: String?
    let conflictPolicy: String
    let filePaths: [String]
    let createdAt: Date
}

@MainActor
private final class DropletLauncherDelegate: NSObject, NSApplicationDelegate {
    private var didReceiveOpenURLs = false
    private var pendingDroppedURLs: [URL] = []
    private var isProcessing = false

    func application(_ sender: NSApplication, open urls: [URL]) {
        didReceiveOpenURLs = true
        let fileURLs =
            urls
            .filter(\.isFileURL)
            .map { (($0 as NSURL).filePathURL ?? $0).standardizedFileURL }
        guard !fileURLs.isEmpty else {
            NSApp.terminate(nil)
            return
        }
        pendingDroppedURLs.append(contentsOf: fileURLs)
        guard !isProcessing else { return }
        isProcessing = true
        Task { @MainActor [weak self] in
            // Allow macOS a brief tick to coalesce multi-item open events if delivered back-to-back.
            try? await Task.sleep(for: .milliseconds(50))
            guard let self else { return }
            let batch = self.pendingDroppedURLs
            self.pendingDroppedURLs.removeAll()
            self.dispatchUpload(for: batch)
            NSApp.terminate(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !self.didReceiveOpenURLs else { return }
            self.showUsageAlert()
            NSApp.terminate(nil)
        }
    }

    private func dispatchUpload(for fileURLs: [URL]) {
        do {
            let manifest = try loadManifest()
            let requestID = UUID()
            let payload = DropletHandoffPayload(
                requestID: requestID,
                serverID: manifest.serverID,
                remotePathOverride: manifest.remotePathOverride,
                conflictPolicy: manifest.conflictPolicy,
                filePaths: fileURLs.map(\.path),
                createdAt: Date()
            )
            try writeHandoffPayload(payload)
            guard let dispatchURL = buildDispatchURL(requestID: requestID) else {
                showErrorAlert(message: "Failed to construct the Gotoo upload dispatch URL.")
                return
            }
            let opened = NSWorkspace.shared.open(dispatchURL)
            if !opened {
                showErrorAlert(
                    message: "Could not open Gotoo to start the upload. Ensure Gotoo.app is installed and has been launched at least once."
                )
            }
        } catch {
            showErrorAlert(message: error.localizedDescription)
        }
    }

    private func loadManifest() throws -> DropletManifest {
        guard let manifestURL = Bundle.main.url(forResource: "droplet", withExtension: "json") else {
            throw NSError(
                domain: "com.gotoo.droplet",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "This droplet is missing its configuration file (droplet.json). Re-export the droplet from Gotoo."]
            )
        }
        let data = try Data(contentsOf: manifestURL)
        return try JSONDecoder().decode(DropletManifest.self, from: data)
    }

    private func writeHandoffPayload(_ payload: DropletHandoffPayload) throws {
        let fm = FileManager.default
        let appSupport =
            fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        let handoffDir =
            appSupport
            .appendingPathComponent("Gotoo", isDirectory: true)
            .appendingPathComponent("DropletHandoffs", isDirectory: true)
        try fm.createDirectory(at: handoffDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: handoffDir.path)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(payload)

        let targetURL = handoffDir.appendingPathComponent("\(payload.requestID.uuidString).json")
        try data.write(to: targetURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
    }

    private func buildDispatchURL(requestID: UUID) -> URL? {
        var components = URLComponents()
        components.scheme = "gotoo"
        components.host = "droplet-upload"
        components.queryItems = [
            URLQueryItem(name: "request", value: requestID.uuidString)
        ]
        return components.url
    }

    private func showUsageAlert() {
        let dropletName =
            Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Gotoo Droplet"
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = dropletName
        alert.informativeText = "Drag and drop files or folders onto this droplet icon to upload them directly through Gotoo."
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    private func showErrorAlert(message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Droplet Upload Failed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

private let app = NSApplication.shared
private let delegate = DropletLauncherDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
