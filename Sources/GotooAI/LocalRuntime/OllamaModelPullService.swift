import Foundation

/// Streaming download progress reported by Ollama's `/api/pull` NDJSON endpoint.
public struct OllamaPullProgress: Sendable, Equatable {
    public let status: String
    public let completedBytes: Int64?
    public let totalBytes: Int64?
    public let isComplete: Bool

    public init(
        status: String,
        completedBytes: Int64? = nil,
        totalBytes: Int64? = nil,
        isComplete: Bool = false
    ) {
        self.status = status
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.isComplete = isComplete
    }

    public var fraction: Double? {
        guard let completedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return max(0.0, min(1.0, Double(completedBytes) / Double(totalBytes)))
    }
}

/// Typed errors produced when pulling a model from a local Ollama server.
public enum OllamaPullError: Error, LocalizedError, Equatable, Sendable {
    case invalidEndpoint
    case invalidModelTag
    case httpError(Int)
    case serverError(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return GotooAIL10n.text(
                "localRuntime.pull.error.invalidEndpoint",
                defaultValue: "Model downloads are allowed only from a local loopback Ollama endpoint"
            )
        case .invalidModelTag:
            return GotooAIL10n.text(
                "localRuntime.pull.error.invalidModelTag",
                defaultValue: "Invalid Ollama model tag"
            )
        case .httpError(let status):
            return String(
                format: GotooAIL10n.text(
                    "localRuntime.pull.error.httpStatus",
                    defaultValue: "Ollama returned HTTP %lld"
                ),
                Int64(status)
            )
        case .serverError(let message):
            return message
        case .cancelled:
            return GotooAIL10n.text(
                "localRuntime.pull.error.cancelled",
                defaultValue: "Model download cancelled"
            )
        }
    }
}

/// Loopback-only streaming client for Ollama `/api/pull`.
public enum OllamaModelPullService {

    private static let allowedTagCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/-"
    )

    private static let loopbackSession = URLSession(
        configuration: .ephemeral,
        delegate: HTTPRedirectPolicyDelegate { sourceURL, _, request in
            OpenAICompatibleProvider.isAllowedRedirect(from: sourceURL, to: request.url, isCloud: false) ? request : nil
        },
        delegateQueue: nil
    )

    public static func isValidModelTag(_ tag: String) -> Bool {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            trimmed.count <= 160,
            !trimmed.hasPrefix("-"),
            trimmed == tag
        else {
            return false
        }
        return trimmed.unicodeScalars.allSatisfy { allowedTagCharacters.contains($0) }
    }

    public static func pullEndpointURL(fromBaseURL baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard PrivacyGuard.isLoopbackEndpoint(trimmed),
            let parsed = URL(string: trimmed),
            let scheme = parsed.scheme?.lowercased(),
            scheme == "http" || scheme == "https",
            let host = parsed.host,
            !host.isEmpty
        else {
            return nil
        }

        let baseRoot: String
        if trimmed.lowercased().hasSuffix("/v1") {
            baseRoot = String(trimmed.dropLast(3))
        } else if trimmed.lowercased().hasSuffix("/api/pull") {
            return parsed
        } else {
            baseRoot = trimmed
        }
        guard let rootURL = URL(string: baseRoot) else { return nil }
        return rootURL.appendingPathComponent("api").appendingPathComponent("pull")
    }

    public static func parseProgressLine(_ line: String) -> Result<OllamaPullProgress, OllamaPullError>? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            let data = trimmed.data(using: .utf8),
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else {
            return nil
        }
        if let err = obj["error"] as? String, !err.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .failure(.serverError(err))
        }
        let status = (obj["status"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let completed = (obj["completed"] as? NSNumber)?.int64Value
        let total = (obj["total"] as? NSNumber)?.int64Value
        let isComplete = status.lowercased() == "success"
        return .success(
            OllamaPullProgress(
                status: status,
                completedBytes: completed,
                totalBytes: total,
                isComplete: isComplete
            )
        )
    }

    public static func pullModel(
        tag: String,
        baseURL: String,
        sessionOverride: URLSession? = nil,
        onProgress: @escaping @Sendable (OllamaPullProgress) -> Void
    ) async throws {
        guard isValidModelTag(tag) else {
            throw OllamaPullError.invalidModelTag
        }
        guard let pullURL = pullEndpointURL(fromBaseURL: baseURL) else {
            throw OllamaPullError.invalidEndpoint
        }

        var request = URLRequest(url: pullURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 3600
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["name": tag, "stream": true])

        let session = sessionOverride ?? loopbackSession
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw OllamaPullError.httpError(0)
            }
            guard (200..<300).contains(http.statusCode) else {
                throw OllamaPullError.httpError(http.statusCode)
            }
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard let parsed = parseProgressLine(line) else { continue }
                switch parsed {
                case .success(let progress):
                    onProgress(progress)
                case .failure(let pullError):
                    throw pullError
                }
            }
        } catch is CancellationError {
            throw OllamaPullError.cancelled
        } catch let urlError as URLError where urlError.code == .cancelled {
            throw OllamaPullError.cancelled
        }
    }
}
