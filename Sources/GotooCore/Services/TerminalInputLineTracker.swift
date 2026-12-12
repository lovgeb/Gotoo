import Foundation

public enum TerminalInputControlEvent: Equatable, Sendable {
    case backspace
    case deleteForward
    case deleteWordBackward
    case clearLine
    case killToEnd
    case moveLeft
    case moveRight
    case moveWordLeft
    case moveWordRight
    case moveStart
    case moveEnd
    case arrowUpOrDown
    case tab
    case interruptOrEOF
    case newline
}

/// 跟踪当前终端提示行用户的输入状态，用于驱动实时幽灵补全与安全防泄漏判断。
public struct TerminalInputLineTracker: Sendable {

    public private(set) var lineBuffer: String = ""
    public private(set) var cursorOffset: Int = 0
    public private(set) var isSuppressedForCurrentLine: Bool = false
    public var isDismissedByEscape: Bool = false

    public init() {}

    public var isCursorAtEnd: Bool {
        cursorOffset >= lineBuffer.count
    }

    public var canShowSuggestions: Bool {
        !isSuppressedForCurrentLine &&
        !isDismissedByEscape &&
        isCursorAtEnd &&
        !lineBuffer.isEmpty &&
        !lineBuffer.hasPrefix(" ")
    }

    private static let sensitivePromptTokens: [String] = [
        "password:",
        "password for",
        "sudo] password",
        "enter your password",
        "passphrase",
        "passcode",
        "enter pin",
        "pin:",
        "verification code",
        "auth code",
        "otp",
        "2fa",
        "token:",
        "secret:",
        "api key:",
        "apikey:",
        "access key",
        "secret key",
        "private key",
        "unlock",
        "gpg",
    ]

    public static func isSensitivePromptLine(_ lineText: String) -> Bool {
        let lower = lineText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        return sensitivePromptTokens.contains { lower.contains($0) }
    }

    /// 提取幽灵补全文本的下一个词/路径段（供 `⌥→` 逐词接受）。
    public static func nextWordChunk(from ghostSuffix: String) -> String {
        guard !ghostSuffix.isEmpty else { return "" }
        var idx = ghostSuffix.startIndex
        // 先吸收开头的空白（如命令后的空格）
        while idx < ghostSuffix.endIndex && ghostSuffix[idx].isWhitespace {
            idx = ghostSuffix.index(after: idx)
        }
        // 再吸收连续的非空白字符（直到下一个空白或斜杠后停止）
        var consumedNonSpace = false
        while idx < ghostSuffix.endIndex {
            let ch = ghostSuffix[idx]
            if ch.isWhitespace {
                break
            }
            idx = ghostSuffix.index(after: idx)
            consumedNonSpace = true
            if ch == "/" && consumedNonSpace {
                break
            }
        }
        return String(ghostSuffix[..<idx])
    }

    public mutating func reset() {
        lineBuffer = ""
        cursorOffset = 0
        isSuppressedForCurrentLine = false
        isDismissedByEscape = false
    }

    public mutating func insertText(_ text: String, currentPromptLine: String = "") {
        if Self.isSensitivePromptLine(currentPromptLine) {
            isSuppressedForCurrentLine = true
        }
        for scalar in text {
            if scalar == "\r" || scalar == "\n" {
                continue
            }
            let strIdx = lineBuffer.index(lineBuffer.startIndex, offsetBy: min(cursorOffset, lineBuffer.count))
            lineBuffer.insert(scalar, at: strIdx)
            cursorOffset += 1
        }
        isDismissedByEscape = false
    }

    public mutating func acceptSuffix(_ suffix: String) {
        guard !suffix.isEmpty else { return }
        lineBuffer.append(suffix)
        cursorOffset = lineBuffer.count
        isDismissedByEscape = false
    }

    public mutating func replaceLine(with command: String) {
        lineBuffer = command
        cursorOffset = command.count
        isSuppressedForCurrentLine = false
        isDismissedByEscape = false
    }

    public mutating func handleControl(_ event: TerminalInputControlEvent) {
        switch event {
        case .backspace:
            guard cursorOffset > 0, !lineBuffer.isEmpty else { return }
            let removeIdx = lineBuffer.index(lineBuffer.startIndex, offsetBy: min(cursorOffset, lineBuffer.count) - 1)
            lineBuffer.remove(at: removeIdx)
            cursorOffset -= 1
            isDismissedByEscape = false
        case .deleteForward:
            guard cursorOffset < lineBuffer.count else { return }
            let removeIdx = lineBuffer.index(lineBuffer.startIndex, offsetBy: cursorOffset)
            lineBuffer.remove(at: removeIdx)
        case .deleteWordBackward:
            guard cursorOffset > 0, !lineBuffer.isEmpty else { return }
            var newOffset = cursorOffset
            while newOffset > 0 {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset - 1)
                if !lineBuffer[idx].isWhitespace { break }
                newOffset -= 1
            }
            while newOffset > 0 {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset - 1)
                if lineBuffer[idx].isWhitespace { break }
                newOffset -= 1
            }
            let start = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset)
            let end = lineBuffer.index(lineBuffer.startIndex, offsetBy: cursorOffset)
            lineBuffer.removeSubrange(start..<end)
            cursorOffset = newOffset
            isDismissedByEscape = false
        case .clearLine, .interruptOrEOF:
            reset()
        case .killToEnd:
            let start = lineBuffer.index(lineBuffer.startIndex, offsetBy: min(cursorOffset, lineBuffer.count))
            lineBuffer.removeSubrange(start..<lineBuffer.endIndex)
        case .moveLeft:
            cursorOffset = max(0, min(lineBuffer.count, cursorOffset) - 1)
        case .moveRight:
            cursorOffset = min(lineBuffer.count, max(0, cursorOffset) + 1)
        case .moveWordLeft:
            var newOffset = max(0, min(lineBuffer.count, cursorOffset))
            while newOffset > 0 {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset - 1)
                if !lineBuffer[idx].isWhitespace { break }
                newOffset -= 1
            }
            while newOffset > 0 {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset - 1)
                if lineBuffer[idx].isWhitespace { break }
                newOffset -= 1
            }
            cursorOffset = newOffset
        case .moveWordRight:
            let total = lineBuffer.count
            var newOffset = max(0, min(total, cursorOffset))
            while newOffset < total {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset)
                if !lineBuffer[idx].isWhitespace { break }
                newOffset += 1
            }
            while newOffset < total {
                let idx = lineBuffer.index(lineBuffer.startIndex, offsetBy: newOffset)
                if lineBuffer[idx].isWhitespace { break }
                newOffset += 1
            }
            cursorOffset = newOffset
        case .moveStart:
            cursorOffset = 0
        case .moveEnd:
            cursorOffset = lineBuffer.count
        case .arrowUpOrDown, .tab:
            // Shell 原生历史翻找或 Tab 补全修改了真实命令行内容，暂停本行记忆以避免脏前缀
            isSuppressedForCurrentLine = true
            isDismissedByEscape = true
        case .newline:
            break
        }
    }

    @discardableResult
    public mutating func commitLine(currentPromptLine: String = "") -> String? {
        let shouldSuppress = isSuppressedForCurrentLine || Self.isSensitivePromptLine(currentPromptLine)
        let candidate = lineBuffer
        reset()
        guard !shouldSuppress else { return nil }
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !candidate.hasPrefix(" ") else { return nil }
        return trimmed
    }
}
