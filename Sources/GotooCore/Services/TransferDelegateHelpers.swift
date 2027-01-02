import Foundation

/// 共享的会话传输内部助手：负责进度比率收敛、下载状态码校验与原子落盘隔离。
internal enum TransferDelegateHelpers: Sendable {
    static func reportInFlightProgress(
        completedBytes: Int64,
        expectedBytes: Int64,
        to onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) {
        guard let onProgress else { return }
        let ratio = expectedBytes > 0 ? min(0.99, Double(completedBytes) / Double(expectedBytes)) : 0
        onProgress(ratio, completedBytes, max(0, expectedBytes))
    }

    static func validateDownloadHTTPStatus(response: URLResponse?, errorBodyLocation: URL? = nil) -> FileOpError? {
        guard let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) else { return nil }
        let errSnippet = errorBodyLocation.flatMap { try? Data(contentsOf: $0) }.flatMap { data -> String? in
            let trimmed = String(data: data.prefix(512), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }
        return FileOpError(message: errSnippet.map { "下载失败：HTTP \(http.statusCode) · \($0)" } ?? "下载失败：HTTP \(http.statusCode)")
    }

    /// Parses HTTP-date strings per RFC 7231 §7.1.1.1 (IMF-fixdate, obsolete RFC 850, and ANSI C asctime).
    static func parseHTTPDate(_ rawValue: String) -> Date? {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let posixLocale = Locale(identifier: "en_US_POSIX")
        let gmtTimeZone = TimeZone(secondsFromGMT: 0)
        let formats = [
            "EEE, dd MMM yyyy HH:mm:ss zzz",
            "EEEE, dd-MMM-yy HH:mm:ss zzz",
            "EEE MMM d HH:mm:ss yyyy",
            "EEE MMM  d HH:mm:ss yyyy",
        ]
        let formatter = DateFormatter()
        formatter.locale = posixLocale
        formatter.timeZone = gmtTimeZone
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.isLenient = false
        for format in formats {
            formatter.dateFormat = format
            if let parsed = formatter.date(from: trimmed) {
                return parsed
            }
        }
        return nil
    }

    static func lastModifiedDate(from response: URLResponse?) -> Date? {
        guard let http = response as? HTTPURLResponse,
            let header = http.value(forHTTPHeaderField: "Last-Modified")
        else {
            return nil
        }
        return parseHTTPDate(header)
    }

    static func finalizeDownload(
        from location: URL,
        to destinationURL: URL,
        response: URLResponse?,
        currentRequest: URLRequest? = nil,
        originalRequest: URLRequest? = nil,
        includeErrorBodySnippet: Bool = false,
        preserveModificationDate: Bool = false,
        applyQuarantine: (URL, URL?) -> OpResult = { FileQuarantine.apply(to: $0, sourceURL: $1) }
    ) -> Result<Int64, FileOpError> {
        if let statusError = validateDownloadHTTPStatus(response: response, errorBodyLocation: includeErrorBodySnippet ? location : nil) {
            return .failure(statusError)
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                _ = try fm.replaceItemAt(destinationURL, withItemAt: location, backupItemName: nil, options: [])
            } else {
                try fm.moveItem(at: location, to: destinationURL)
            }
            let sourceURL = response?.url ?? currentRequest?.url ?? originalRequest?.url
            if case .failure(let quarantineError) = applyQuarantine(destinationURL, sourceURL) {
                return .failure(quarantineError)
            }
            if preserveModificationDate, let remoteModifiedDate = lastModifiedDate(from: response) {
                try? fm.setAttributes([.modificationDate: remoteModifiedDate], ofItemAtPath: destinationURL.path)
            }
            return .success((try? fm.attributesOfItem(atPath: destinationURL.path)[.size] as? Int64) ?? 0)
        } catch {
            return .failure(FileOpError.from(error, action: "传输文件"))
        }
    }
}
