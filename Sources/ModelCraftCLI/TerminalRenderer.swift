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

    static let supportsTrueColor: Bool = {
        let env = ProcessInfo.processInfo.environment
        if let colorterm = env["COLORTERM"]?.lowercased(),
           colorterm.contains("truecolor") || colorterm.contains("24bit") {
            return true
        }
        if env["TERM_PROGRAM"] == "Apple_Terminal" {
            return false
        }
        return true
    }()

    static func rgb256Index(r: UInt8, g: UInt8, b: UInt8) -> Int {
        let ri = Int(r), gi = Int(g), bi = Int(b)
        if abs(ri - gi) < 10 && abs(gi - bi) < 10 && abs(ri - bi) < 10 {
            let avg = (ri + gi + bi) / 3
            if avg < 8 { return 16 }
            if avg > 248 { return 231 }
            return 232 + Int(((Double(avg - 8) / 247.0) * 24.0).rounded(.down))
        }
        let r6 = Int((Double(ri) / 255.0 * 5.0).rounded())
        let g6 = Int((Double(gi) / 255.0 * 5.0).rounded())
        let b6 = Int((Double(bi) / 255.0 * 5.0).rounded())
        return 16 + 36 * r6 + 6 * g6 + b6
    }

    static func fgCode(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
        supportsTrueColor ? "38;2;\(r);\(g);\(b)" : "38;5;\(rgb256Index(r: r, g: g, b: b))"
    }

    static func bgCode(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> String {
        supportsTrueColor ? "48;2;\(r);\(g);\(b)" : "48;5;\(rgb256Index(r: r, g: g, b: b))"
    }

    static func rgb(_ text: String, _ r: UInt8, _ g: UInt8, _ b: UInt8, bold: Bool = false) -> String {
        guard isColorEnabled else { return text }
        let prefix = bold ? "1;" : ""
        return "\u{001B}[\(prefix)\(fgCode(r, g, b))m\(text)\u{001B}[0m"
    }

    static func style(_ text: String, _ codes: String) -> String {
        guard isColorEnabled else { return text }
        return "\u{001B}[\(codes)m\(text)\u{001B}[0m"
    }

    static func bold(_ text: String) -> String { style(text, "1") }
    static func dim(_ text: String) -> String { style(text, "2") }
    static func italic(_ text: String) -> String { style(text, "3") }
    static func inverse(_ text: String) -> String { style(text, "7") }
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

    static func permissionBadge(_ level: PermissionLevel) -> String {
        switch level {
        case .ask: yellow(level.label)
        case .auto: green(level.label)
        case .fullAccess: boldRed(level.label)
        }
    }

    static func visualRowCount(of text: String, termCols: Int) -> Int {
        guard !text.isEmpty else { return 0 }
        let cols = max(1, termCols)
        var rows = 1
        var col = 0
        var i = text.startIndex
        while i < text.endIndex {
            if text[i] == "\u{001B}" {
                let next = text.index(after: i)
                if next < text.endIndex && text[next] == "[" {
                    var j = text.index(after: next)
                    while j < text.endIndex {
                        let scalar = text[j].unicodeScalars.first?.value ?? 0
                        j = text.index(after: j)
                        if (0x40...0x7E).contains(scalar) { break }
                    }
                    i = j
                    continue
                }
            }
            let ch = text[i]
            let w = charDisplayWidth(ch)
            if col + w > cols && col > 0 {
                rows += 1
                col = w
            } else {
                col += w
            }
            i = text.index(after: i)
        }
        return rows
    }

    static func strip(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{001B}\\[[0-9;?]*[A-Za-z]", with: "", options: .regularExpression)
    }

    static func displayWidth(_ text: String) -> Int {
        var width = 0
        for scalar in strip(text).unicodeScalars {
            width += scalarDisplayWidth(scalar)
        }
        return width
    }

    static func charDisplayWidth(_ char: Character) -> Int {
        var width = 0
        for scalar in char.unicodeScalars {
            width += scalarDisplayWidth(scalar)
        }
        return max(1, width)
    }

    private static func scalarDisplayWidth(_ scalar: Unicode.Scalar) -> Int {
        let v = scalar.value
        if v == 0 || v < 0x20 || (v >= 0x7F && v < 0xA0) { return 0 }
        // Combining marks
        if (0x0300...0x036F).contains(v)
            || (0x1AB0...0x1AFF).contains(v)
            || (0x1DC0...0x1DFF).contains(v)
            || (0x20D0...0x20FF).contains(v)
            || (0xFE20...0xFE2F).contains(v) {
            return 0
        }
        // Wide East Asian & Emoji ranges
        if (0x1100...0x115F).contains(v)
            || (0x2E80...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE10...0xFE19).contains(v)
            || (0xFE30...0xFE6F).contains(v)
            || (0xFF00...0xFF60).contains(v)
            || (0xFFE0...0xFFE6).contains(v)
            || (0x1F300...0x1FAFF).contains(v)
            || (0x20000...0x3FFFD).contains(v) {
            return 2
        }
        return 1
    }
}

struct StatusLineSnapshot {
    let modelID: String?
    let contextWindow: Int
    let tokenCount: Int
    let permission: PermissionLevel
    let directory: URL
    let gitBranch: String?
    let threadTitle: String?
    let threadShortID: String
}

final class TerminalRenderer {
    var outputHandler: ((String) -> Void)?
    var statusHandler: ((String?) -> Void)?

    private var thinkBuffer = ""
    private var inThinkBlock = false
    private var showedThinkingIndicator = false
    private var hasPrintedAssistantText = false
    private var lastToolProgressLineLength = 0

    init() {}

    private func writeStdout(_ text: String) {
        if let outputHandler {
            outputHandler(text)
            return
        }
        if let data = text.data(using: .utf8) {
            FileHandle.standardOutput.write(data)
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
                    thinkBuffer.removeSubrange(..<range.upperBound)
                    inThinkBlock = false
                    clearThinkingIndicatorIfNeeded()
                    while thinkBuffer.first == "\n" {
                        thinkBuffer.removeFirst()
                    }
                } else if flushRemainder {
                    thinkBuffer = ""
                } else {
                    let keep = trailingTagPrefixLength(in: thinkBuffer, tag: closeTag)
                    let safeCount = thinkBuffer.count - keep
                    if safeCount > 0 {
                        let splitIndex = thinkBuffer.index(thinkBuffer.startIndex, offsetBy: safeCount)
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
                    if !showedThinkingIndicator {
                        showedThinkingIndicator = true
                        if let statusHandler {
                            statusHandler("Thinking…")
                        } else {
                            writeStdout(ANSI.dim("Thinking…"))
                        }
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

    private func emitAnswer(_ text: String) {
        guard !text.isEmpty else { return }
        if !hasPrintedAssistantText {
            let trimmed = text.drop(while: { $0 == "\n" })
            guard !trimmed.isEmpty else { return }
            clearThinkingIndicatorIfNeeded()
            writeStdout("\n")
            writeStdout(String(trimmed))
            hasPrintedAssistantText = true
            return
        }
        writeStdout(text)
    }

    private func clearThinkingIndicatorIfNeeded() {
        guard showedThinkingIndicator else { return }
        showedThinkingIndicator = false
        if let statusHandler {
            statusHandler(nil)
            return
        }
        if ANSI.isColorEnabled {
            writeStdout("\r\u{001B}[2K")
        } else {
            writeStdout("\n")
        }
    }

    func handleToolStarted(_ toolCall: ToolCall) {
        clearThinkingIndicatorIfNeeded()
        if hasPrintedAssistantText {
            writeStdout("\n")
            hasPrintedAssistantText = false
        }
        let summary = Self.toolHeadline(for: toolCall)
        writeStdout("\n\(ANSI.cyan("●")) \(ANSI.bold(toolCall.function.name)) \(ANSI.dim(summary))\n")
        statusHandler?("Running \(toolCall.function.name)…")
    }

    func handleToolProgress(toolName: String, description: String) {
        if let statusHandler {
            statusHandler(description)
            return
        }
        let line = "  \(ANSI.dim(description))"
        if ANSI.isColorEnabled {
            writeStdout("\r\u{001B}[2K\(line)")
            lastToolProgressLineLength = line.count
        } else {
            writeStdout("\(line)\n")
        }
    }

    func handleToolFinished(_ toolCall: ToolCall, result: CallToolResult) {
        if let statusHandler {
            statusHandler(nil)
        } else if lastToolProgressLineLength > 0, ANSI.isColorEnabled {
            writeStdout("\r\u{001B}[2K")
            lastToolProgressLineLength = 0
        }
        let icon = result.isError ? ANSI.boldRed("✗") : ANSI.green("✓")
        let title = toolCall.localizedDescription(result.isError ? .failed : .completed)
        let preview = Self.resultPreview(for: result)
        writeStdout("  \(icon) \(ANSI.dim(title))\n")
        if !preview.isEmpty {
            for line in preview.split(separator: "\n", omittingEmptySubsequences: false) {
                writeStdout("    \(ANSI.dim(String(line)))\n")
            }
        }
    }

    func handleCompacting(_ isCompacting: Bool) {
        if isCompacting {
            statusHandler?("Compacting conversation context…")
            writeStdout("\n\(ANSI.yellow("↻")) \(ANSI.dim("Compacting conversation context…"))\n")
        } else {
            statusHandler?(nil)
            writeStdout("\(ANSI.green("✓")) \(ANSI.dim("Context compacted."))\n")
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

    @MainActor
    static func renderStatusLine(items: [StatusLineItem], snapshot: StatusLineSnapshot) -> String {
        var parts: [String] = []
        for item in items {
            switch item {
            case .model:
                if let modelID = snapshot.modelID {
                    parts.append(ANSI.bold(modelID))
                } else {
                    parts.append(ANSI.yellow("no model"))
                }
            case .permission:
                parts.append(ANSI.permissionBadge(snapshot.permission))
            case .currentDir:
                parts.append(ANSI.dim(CLIRuntime.abbreviatedPath(snapshot.directory)))
            case .gitBranch:
                if let branch = snapshot.gitBranch, !branch.isEmpty {
                    parts.append(ANSI.magenta("git:\(branch)"))
                }
            case .contextRemaining:
                if snapshot.contextWindow > 0 {
                    let used = min(max(Double(snapshot.tokenCount) / Double(snapshot.contextWindow), 0), 1)
                    let left = Int(((1 - used) * 100).rounded())
                    let text = "\(left)% left"
                    parts.append(left <= 20 ? ANSI.red(text) : ANSI.dim(text))
                }
            case .contextUsed:
                if snapshot.contextWindow > 0 {
                    let used = min(max(Double(snapshot.tokenCount) / Double(snapshot.contextWindow), 0), 1)
                    let percent = Int((used * 100).rounded())
                    let text = "\(percent)% used"
                    parts.append(percent >= 80 ? ANSI.red(text) : ANSI.dim(text))
                }
            case .contextWindow:
                if snapshot.contextWindow > 0 {
                    parts.append(ANSI.dim("\(snapshot.contextWindow.formatted()) ctx"))
                }
            case .threadName:
                if let title = snapshot.threadTitle, !title.isEmpty {
                    parts.append(ANSI.dim(truncateInline(title, maxLength: 32)))
                } else if !snapshot.threadShortID.isEmpty {
                    parts.append(ANSI.dim(snapshot.threadShortID))
                }
            }
        }
        guard !parts.isEmpty else { return "" }
        return parts.joined(separator: ANSI.dim(" · "))
    }

    // MARK: - Startup Banner & Pixel Logo

    private typealias RGB = (UInt8, UInt8, UInt8)

    private static let logoPalette: [Character: RGB] = [
        "K": (22, 26, 43),
        "S": (146, 224, 255),
        "W": (248, 252, 255),
        "M": (78, 102, 194),
        "G": (38, 168, 92),
        "g": (22, 118, 68),
        "R": (235, 72, 42),
        "r": (176, 40, 34),
        "O": (245, 132, 58),
        "P": (250, 192, 156),
        "D": (76, 58, 86),
        "F": (255, 214, 170),
        "f": (226, 162, 122),
        "B": (245, 148, 140),
        "p": (232, 70, 108),
        "Y": (255, 214, 82),
        "y": (255, 242, 166),
        "L": (142, 184, 248),
        "l": (96, 140, 222),
        "A": (156, 120, 114),
    ]

    /// 16x16 pixel-art portrait of the ModelCraft icon (rendered as 8 terminal rows x 16 cols).
    private static let logoGrid: [[Character]] = [
        Array("..KKKKKKKKKKKK.."),
        Array(".KSSSSSSSSSSSSK."),
        Array("KSSSSKRRRRKSSSSK"),
        Array("KSSSKPPOORRKWWWK"),
        Array("KWWKPRRRRRRDKSSK"),
        Array("KSSKFFKKFFKKrKSK"),
        Array("KSSKFFFFFFFFrKSK"),
        Array("KSSKFFWKFFWKfRSK"),
        Array("KMMKFFKKFFKKfRMK"),
        Array("KGGKFFBFpFBffKGK"),
        Array("KGGKKFFFFFFfKGGK"),
        Array("KGGyYKlLLLlKYyGK"),
        Array("KGGYOKLLLLLKOOGK"),
        Array("KGGGGKORKAAKGGgK"),
        Array(".KGGGKORKAAKGGK."),
        Array("..KKKKKKKKKKKK.."),
    ]

    private static func stdoutWidth() -> Int {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 20 {
            return Int(ws.ws_col)
        }
        return 80
    }

    private static func renderHalfBlockCell(top: RGB?, bottom: RGB?) -> String {
        switch (top, bottom) {
        case (nil, nil):
            return " "
        case let (t?, nil):
            return "\u{001B}[\(ANSI.fgCode(t.0, t.1, t.2))m▀\u{001B}[0m"
        case let (nil, b?):
            return "\u{001B}[\(ANSI.fgCode(b.0, b.1, b.2))m▄\u{001B}[0m"
        case let (t?, b?):
            if t.0 == b.0 && t.1 == b.1 && t.2 == b.2 {
                return "\u{001B}[\(ANSI.bgCode(t.0, t.1, t.2))m \u{001B}[0m"
            }
            return "\u{001B}[\(ANSI.fgCode(t.0, t.1, t.2));\(ANSI.bgCode(b.0, b.1, b.2))m▀\u{001B}[0m"
        }
    }

    private static func renderLogoRows() -> [String] {
        var rows: [String] = []
        let height = logoGrid.count
        let width = logoGrid[0].count
        for pair in stride(from: 0, to: height, by: 2) {
            var line = ""
            for col in 0..<width {
                let topColor = logoPalette[logoGrid[pair][col]]
                let bottomColor = logoPalette[logoGrid[pair + 1][col]]
                line += renderHalfBlockCell(top: topColor, bottom: bottomColor)
            }
            rows.append(line)
        }
        return rows
    }

    static func clearTerminal() {
        guard isatty(STDOUT_FILENO) != 0 else { return }
        fflush(stdout)
        if let data = "\u{001B}[2J\u{001B}[3J\u{001B}[H".data(using: .utf8) {
            FileHandle.standardOutput.write(data)
        }
    }

    @MainActor
    static func printBanner(
        version: String = "0.1.0",
        model: LocalModel?,
        directory: URL,
        branch: String?
    ) {
        let width = stdoutWidth()
        let maxWidth = max(24, width - 1)
        let dirText = CLIRuntime.abbreviatedPath(directory)
        let branchSuffix = branch.map { " (\($0))" } ?? ""

        guard ANSI.isColorEnabled, isatty(STDOUT_FILENO) != 0, maxWidth >= 46 else {
            let modelLabel = model?.id ?? "No local model installed (run /model search or /model pull)"
            print("")
            print("\(ANSI.boldCyan("ModelCraft")) \(ANSI.dim("CLI \(version)"))  \(ANSI.dim("•"))  \(modelLabel)")
            print("\(ANSI.dim("cwd:")) \(dirText)\(branchSuffix)")
            print("")
            return
        }

        let logoRows = renderLogoRows()
        let infoBudget = max(16, maxWidth - 22)

        let titleLine = ANSI.rgb(
            truncateDisplayWidth("ModelCraft CLI \(version)", maxWidth: infoBudget),
            235, 72, 42,
            bold: true
        )
        let modelLine: String
        if let model {
            modelLine = ANSI.dim(truncateDisplayWidth(model.id, maxWidth: infoBudget))
        } else {
            modelLine = ANSI.yellow(
                truncateDisplayWidth("No local model installed · /model search · /model pull", maxWidth: infoBudget)
            )
        }
        let dirLine = ANSI.dim(truncateDisplayWidth(dirText + branchSuffix, maxWidth: infoBudget))

        let infoByRow: [Int: String] = [
            2: titleLine,
            3: modelLine,
            4: dirLine,
        ]

        print("")
        for idx in 0..<logoRows.count {
            let iconPart = "  " + logoRows[idx]
            if let info = infoByRow[idx] {
                print("\(iconPart)   \(info)")
            } else {
                print(iconPart)
            }
        }
        print("")
        print(ANSI.dim(String(repeating: "─", count: maxWidth)))
        print("")
    }

    static func truncateInline(_ text: String, maxLength: Int) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        if singleLine.count <= maxLength { return singleLine }
        return String(singleLine.prefix(maxLength - 1)) + "…"
    }

    static func truncateDisplayWidth(_ text: String, maxWidth: Int) -> String {
        let singleLine = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        guard maxWidth > 1 else { return maxWidth == 1 ? "…" : "" }
        if ANSI.displayWidth(singleLine) <= maxWidth {
            return singleLine
        }
        var out = ""
        var width = 0
        for ch in singleLine {
            let w = ANSI.charDisplayWidth(ch)
            if width + w + 1 > maxWidth {
                out.append("…")
                break
            }
            out.append(ch)
            width += w
        }
        return out
    }
}
