import Darwin
import Foundation
import MLXLMCommon
import ModelCraftKit
import class ModelCraftKit.Thread

enum ANSI {
    static let isColorEnabled: Bool = {
        if ProcessInfo.processInfo.environment["NO_COLOR"] != nil { return false }
        if ProcessInfo.processInfo.environment["CLICOLOR_FORCE"] == "1" { return true }
        return isatty(STDOUT_FILENO) != 0 || isatty(STDERR_FILENO) != 0
    }()

    static func style(_ text: String, _ codes: String) -> String {
        guard isColorEnabled else { return text }
        return "\u{001B}[\(codes)m\(text)\u{001B}[0m"
    }

    static func bold(_ text: String) -> String { style(text, "1") }
    static func dim(_ text: String) -> String { style(text, "2") }
    static func italic(_ text: String) -> String { style(text, "3") }
    static func red(_ text: String) -> String { style(text, "31") }
    static func green(_ text: String) -> String { style(text, "32") }
    static func yellow(_ text: String) -> String { style(text, "33") }
    static func blue(_ text: String) -> String { style(text, "34") }
    static func magenta(_ text: String) -> String { style(text, "35") }
    static func cyan(_ text: String) -> String { style(text, "36") }
    static func boldCyan(_ text: String) -> String { style(text, "1;36") }
    static func boldGreen(_ text: String) -> String { style(text, "1;32") }
    static func boldYellow(_ text: String) -> String { style(text, "1;33") }
    static func boldRed(_ text: String) -> String { style(text, "1;31") }
}

final class TerminalRenderer {
    let showThinking: Bool
    let isPrintMode: Bool

    private var thinkBuffer = ""
    private var inThinkBlock = false
    private var showedThinkingIndicator = false
    private var hasPrintedAssistantText = false
    private var lastToolProgressLineLength = 0

    init(showThinking: Bool, isPrintMode: Bool) {
        self.showThinking = showThinking
        self.isPrintMode = isPrintMode
    }

    private func writeStdout(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardOutput.write(data)
        }
    }

    private func writeStderr(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    /// Writes UI chrome to stdout in interactive mode and to stderr in print mode so stdout
    /// remains clean for piping.
    private func writeChrome(_ text: String) {
        if isPrintMode {
            if isatty(STDERR_FILENO) != 0 {
                writeStderr(text)
            }
        } else {
            writeStdout(text)
        }
    }

    func resetTurnState() {
        thinkBuffer = ""
        inThinkBlock = false
        showedThinkingIndicator = false
        hasPrintedAssistantText = false
        lastToolProgressLineLength = 0
    }

    func handleAssistantChunk(_ chunk: String) {
        thinkBuffer.append(chunk)
        drainThinkBuffer(flushRemainder: false)
    }

    func handleAssistantFinished() {
        drainThinkBuffer(flushRemainder: true)
        clearThinkingIndicatorIfNeeded()
        if hasPrintedAssistantText {
            writeStdout("\n")
            hasPrintedAssistantText = false
        }
    }

    private func drainThinkBuffer(flushRemainder: Bool) {
        let openTag = "<think>"
        let closeTag = "</think>"

        while !thinkBuffer.isEmpty {
            if inThinkBlock {
                if let range = thinkBuffer.range(of: closeTag) {
                    let thought = String(thinkBuffer[..<range.lowerBound])
                    emitThought(thought)
                    thinkBuffer.removeSubrange(..<range.upperBound)
                    inThinkBlock = false
                    if showThinking {
                        writeChrome("\n" + ANSI.dim("───") + "\n")
                    } else {
                        clearThinkingIndicatorIfNeeded()
                    }
                    // Trim leading newlines directly following </think>.
                    while thinkBuffer.first == "\n" {
                        thinkBuffer.removeFirst()
                    }
                } else if flushRemainder {
                    emitThought(thinkBuffer)
                    thinkBuffer = ""
                } else {
                    let keep = trailingTagPrefixLength(in: thinkBuffer, tag: closeTag)
                    let safeCount = thinkBuffer.count - keep
                    if safeCount > 0 {
                        let splitIndex = thinkBuffer.index(thinkBuffer.startIndex, offsetBy: safeCount)
                        emitThought(String(thinkBuffer[..<splitIndex]))
                        thinkBuffer.removeSubrange(..<splitIndex)
                    }
                    break
                }
            } else {
                if let range = thinkBuffer.range(of: openTag) {
                    let before = String(thinkBuffer[..<range.lowerBound])
                    emitAnswer(before)
                    thinkBuffer.removeSubrange(..<range.upperBound)
                    inThinkBlock = true
                    if showThinking {
                        writeChrome(ANSI.dim("─── thinking ───") + "\n")
                    } else if !showedThinkingIndicator && !isPrintMode {
                        writeChrome(ANSI.dim("Thinking…"))
                        showedThinkingIndicator = true
                    }
                } else if flushRemainder {
                    emitAnswer(thinkBuffer)
                    thinkBuffer = ""
                } else {
                    let keep = trailingTagPrefixLength(in: thinkBuffer, tag: openTag)
                    let safeCount = thinkBuffer.count - keep
                    if safeCount > 0 {
                        let splitIndex = thinkBuffer.index(thinkBuffer.startIndex, offsetBy: safeCount)
                        emitAnswer(String(thinkBuffer[..<splitIndex]))
                        thinkBuffer.removeSubrange(..<splitIndex)
                    }
                    break
                }
            }
        }
    }

    private func trailingTagPrefixLength(in text: String, tag: String) -> Int {
        let maxLen = min(text.count, tag.count - 1)
        guard maxLen > 0 else { return 0 }
        for len in stride(from: maxLen, through: 1, by: -1) {
            if text.hasSuffix(tag.prefix(len)) {
                return len
            }
        }
        return 0
    }

    private func emitThought(_ text: String) {
        guard !text.isEmpty, showThinking else { return }
        writeChrome(ANSI.dim(ANSI.italic(text)))
    }

    private func emitAnswer(_ text: String) {
        guard !text.isEmpty else { return }
        if !hasPrintedAssistantText {
            let trimmed = text.drop(while: { $0 == "\n" })
            guard !trimmed.isEmpty else { return }
            clearThinkingIndicatorIfNeeded()
            if !isPrintMode {
                writeStdout("\n")
            }
            writeStdout(String(trimmed))
            hasPrintedAssistantText = true
            return
        }
        writeStdout(text)
    }

    private func clearThinkingIndicatorIfNeeded() {
        guard showedThinkingIndicator else { return }
        showedThinkingIndicator = false
        if ANSI.isColorEnabled {
            writeChrome("\r\u{001B}[2K")
        } else {
            writeChrome("\n")
        }
    }

    func handleToolStarted(_ toolCall: ToolCall) {
        clearThinkingIndicatorIfNeeded()
        if hasPrintedAssistantText {
            writeStdout("\n")
            hasPrintedAssistantText = false
        }
        let summary = Self.toolHeadline(for: toolCall)
        writeChrome("\n\(ANSI.cyan("●")) \(ANSI.bold(toolCall.function.name)) \(ANSI.dim(summary))\n")
    }

    func handleToolProgress(toolName: String, description: String) {
        guard !isPrintMode || isatty(STDERR_FILENO) != 0 else { return }
        let line = "  \(ANSI.dim(description))"
        if ANSI.isColorEnabled {
            writeChrome("\r\u{001B}[2K\(line)")
            lastToolProgressLineLength = line.count
        } else {
            writeChrome("\(line)\n")
        }
    }

    func handleToolFinished(_ toolCall: ToolCall, result: CallToolResult) {
        if lastToolProgressLineLength > 0, ANSI.isColorEnabled {
            writeChrome("\r\u{001B}[2K")
            lastToolProgressLineLength = 0
        }
        let icon = result.isError ? ANSI.boldRed("✗") : ANSI.green("✓")
        let title = toolCall.localizedDescription(result.isError ? .failed : .completed)
        let preview = Self.resultPreview(for: result)
        if preview.isEmpty {
            writeChrome("  \(icon) \(ANSI.dim(title))\n")
        } else {
            writeChrome("  \(icon) \(ANSI.dim(title))\n")
            for line in preview.split(separator: "\n", omittingEmptySubsequences: false) {
                writeChrome("    \(ANSI.dim(String(line)))\n")
            }
        }
    }

    func handleCompacting(_ isCompacting: Bool) {
        if isCompacting {
            writeChrome("\n\(ANSI.yellow("↻")) \(ANSI.dim("Compacting conversation context…"))\n")
        } else {
            writeChrome("\(ANSI.green("✓")) \(ANSI.dim("Context compacted."))\n")
        }
    }

    static func toolHeadline(for call: ToolCall) -> String {
        let args = call.function.arguments
        switch call.function.name {
        case ToolNames.executeCommand:
            let cmd = args["command"]?.stringValue ?? ""
            return truncateInline(cmd, maxLength: 90)
        case ToolNames.readFile, ToolNames.listDirectory:
            return args["path"]?.stringValue ?? ""
        case ToolNames.applyPatch:
            let files = call.patchFileChanges.map(\.path)
            return files.isEmpty ? "patch" : files.joined(separator: ", ")
        case ToolNames.searchProject, ToolNames.searchProjects, ToolNames.searchRelevantDocuments,
             ToolNames.searchProjectHistory, ToolNames.searchTools, ToolNames.webFetch:
            return args["query"]?.stringValue ?? args["url"]?.stringValue ?? ""
        case ToolNames.activateSkill:
            return args["name"]?.stringValue ?? ""
        default:
            if let first = args.sorted(by: { $0.key < $1.key }).first {
                return "\(first.key)=\(truncateInline("\(first.value)", maxLength: 60))"
            }
            return ""
        }
    }

    static func resultPreview(for result: CallToolResult) -> String {
        let textBlocks = result.content.compactMap { block -> String? in
            switch block {
            case .text(let content):
                return content.text
            case .resourceLink(let link):
                return "[file: \(link.url.path)]"
            case .image:
                return "[image]"
            case .audio:
                return "[audio]"
            case .embeddedResource(let resource):
                switch resource.resource {
                case .text(let text): return text.text
                case .blob(let blob): return "[blob: \(blob.url.lastPathComponent)]"
                }
            }
        }
        let joined = textBlocks.joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else { return "" }

        let lines = joined.components(separatedBy: .newlines)
        let maxLines = result.isError ? 8 : 4
        let shown = lines.prefix(maxLines).map { truncateInline($0, maxLength: 120) }
        var output = shown.joined(separator: "\n")
        if lines.count > maxLines {
            output += "\n… (\(lines.count - maxLines) more lines)"
        }
        return output
    }

    static func formatPatchDiff(_ patch: String, maxLines: Int = 60) -> String {
        let lines = patch.components(separatedBy: .newlines)
        var rendered: [String] = []
        for line in lines.prefix(maxLines) {
            if line.hasPrefix("*** ") {
                rendered.append(ANSI.boldYellow(line))
            } else if line.hasPrefix("@@") {
                rendered.append(ANSI.cyan(line))
            } else if line.hasPrefix("+") {
                rendered.append(ANSI.green(line))
            } else if line.hasPrefix("-") {
                rendered.append(ANSI.red(line))
            } else {
                rendered.append(ANSI.dim(line))
            }
        }
        if lines.count > maxLines {
            rendered.append(ANSI.dim("… (\(lines.count - maxLines) more lines)"))
        }
        return rendered.joined(separator: "\n")
    }

    static func tokenUsageBar(used: Int, total: Int, width: Int = 20) -> String {
        guard total > 0 else { return "\(used) tokens" }
        let ratio = min(max(Double(used) / Double(total), 0), 1)
        let filled = Int((ratio * Double(width)).rounded())
        let bar = String(repeating: "█", count: filled) + String(repeating: "░", count: max(0, width - filled))
        let percent = Int((ratio * 100).rounded())
        let coloredBar: String
        if ratio >= 0.8 {
            coloredBar = ANSI.red(bar)
        } else if ratio >= 0.6 {
            coloredBar = ANSI.yellow(bar)
        } else {
            coloredBar = ANSI.green(bar)
        }
        return "\(coloredBar) \(percent)% (\(used.formatted()) / \(total.formatted()))"
    }

    static func printBanner(
        model: LocalModel,
        directory: URL,
        branch: String?,
        mode: ToolPermissionMode,
        thread: Thread
    ) {
        let shortID = String(thread.id.uuidString.prefix(8)).lowercased()
        let branchSuffix = branch.map { " " + ANSI.magenta("(\($0))") } ?? ""
        let modeBadge: String = switch mode {
        case .readOnly: ANSI.blue("read-only")
        case .ask: ANSI.yellow("ask")
        case .auto: ANSI.green("auto")
        case .fullAccess: ANSI.boldRed("full-access")
        }
        print("")
        print("\(ANSI.boldCyan("ModelCraft")) \(ANSI.dim("CLI"))  \(ANSI.dim("•"))  \(ANSI.bold(model.id)) \(ANSI.dim("(\(model.contextWindow.formatted()) ctx)"))")
        print("\(ANSI.dim("cwd:")) \(directory.path)\(branchSuffix)  \(ANSI.dim("•"))  \(ANSI.dim("mode:")) \(modeBadge)  \(ANSI.dim("•"))  \(ANSI.dim("thread:")) \(shortID)")
        print(ANSI.dim("Type a message, @file to reference, !cmd for shell, /help for commands, Ctrl+C to stop."))
        print("")
    }

    static func truncateInline(_ text: String, maxLength: Int) -> String {
        let singleLine = text.replacingOccurrences(of: "\n", with: " ")
        if singleLine.count <= maxLength { return singleLine }
        return String(singleLine.prefix(maxLength - 1)) + "…"
    }
}
