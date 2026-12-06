import Darwin
import Foundation
import ModelCraftKit

enum InteractivePrompt {
    private static let inputQueue = DispatchQueue(label: "com.zhanghongshen.modelcraft-cli.tty-input")

    /// Reads a single line from `/dev/tty` when available (falling back to stdin) without
    /// blocking the MainActor.
    static func readLineAsync(prompt: String? = nil) async -> String? {
        if let prompt {
            writePrompt(prompt)
        }
        return await withCheckedContinuation { continuation in
            inputQueue.async {
                let line = readLineBlocking()
                continuation.resume(returning: line)
            }
        }
    }

    private static func writePrompt(_ text: String) {
        if let data = text.data(using: .utf8) {
            FileHandle.standardError.write(data)
        }
    }

    private static func readLineBlocking() -> String? {
        if let tty = fopen("/dev/tty", "r") {
            defer { fclose(tty) }
            var buffer: UnsafeMutablePointer<CChar>?
            var capacity: Int = 0
            let length = getline(&buffer, &capacity, tty)
            defer { free(buffer) }
            guard length >= 0, let buffer else { return nil }
            var result = String(cString: buffer)
            while result.last == "\n" || result.last == "\r" {
                result.removeLast()
            }
            return result
        }
        return Swift.readLine(strippingNewline: true)
    }

    @MainActor
    static func askApproval(
        _ request: ToolApprovalRequest,
        rawPatch: String? = nil
    ) async -> ToolApprovalDecision {
        writePrompt("\n\(ANSI.boldYellow("⚠ Approval required"))  \(ANSI.bold(request.toolName))\n")
        writePrompt("  \(request.title)\n")
        if let rawPatch, !rawPatch.isEmpty {
            let formatted = TerminalRenderer.formatPatchDiff(rawPatch)
            for line in formatted.components(separatedBy: .newlines) {
                writePrompt("  \(line)\n")
            }
        } else if let detail = request.detail, !detail.isEmpty {
            for line in detail.components(separatedBy: .newlines).prefix(20) {
                writePrompt("  \(ANSI.cyan(line))\n")
            }
        }

        let options = request.allowsAlways
            ? "[\(ANSI.boldGreen("y"))] Allow once  [\(ANSI.boldCyan("a"))] Always allow  [\(ANSI.boldRed("n"))] Deny"
            : "[\(ANSI.boldGreen("y"))] Allow once  [\(ANSI.boldRed("n"))] Deny"

        while true {
            guard let input = await readLineAsync(prompt: "  \(options) > ") else {
                return .deny
            }
            switch input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "y", "yes":
                return .allowOnce
            case "a", "always" where request.allowsAlways:
                return .alwaysAllow
            case "n", "no", "":
                return .deny
            default:
                writePrompt("  \(ANSI.dim("Enter y, \(request.allowsAlways ? "a, " : "")or n."))\n")
            }
        }
    }

    @MainActor
    static func askUserInput(
        _ request: RequestUserInput,
        workingDirectory: URL
    ) async -> [UserInputAnswer] {
        writePrompt("\n\(ANSI.boldCyan("? Input requested"))\n")
        var answers: [UserInputAnswer] = []

        for field in request.fields {
            writePrompt("\n  \(ANSI.bold(field.label))\n")
            if let description = field.description, !description.isEmpty {
                writePrompt("  \(ANSI.dim(description))\n")
            }

            switch field.type {
            case .singleChoice:
                let options = field.options ?? []
                for (index, option) in options.enumerated() {
                    let badge = option.id == field.recommendedOptionID ? " " + ANSI.green("(recommended)") : ""
                    let desc = option.description.map { " — " + ANSI.dim($0) } ?? ""
                    writePrompt("    \(ANSI.cyan("\(index + 1).")) \(option.label)\(badge)\(desc)\n")
                }
                let hint = field.allowsCustomAnswer == true
                    ? "Number or custom answer (blank to skip)"
                    : "Number (blank to skip)"
                let raw = (await readLineAsync(prompt: "  \(ANSI.dim(hint)) > ") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty {
                    answers.append(UserInputAnswer(fieldID: field.id, values: []))
                } else if let idx = Int(raw), idx >= 1, idx <= options.count {
                    answers.append(UserInputAnswer(fieldID: field.id, values: [options[idx - 1].id]))
                } else if let matched = options.first(where: { $0.id.caseInsensitiveCompare(raw) == .orderedSame }) {
                    answers.append(UserInputAnswer(fieldID: field.id, values: [matched.id]))
                } else if field.allowsCustomAnswer == true {
                    answers.append(UserInputAnswer(fieldID: field.id, values: [raw]))
                } else {
                    answers.append(UserInputAnswer(fieldID: field.id, values: []))
                }

            case .multipleChoice:
                let options = field.options ?? []
                for (index, option) in options.enumerated() {
                    let badge = option.id == field.recommendedOptionID ? " " + ANSI.green("(recommended)") : ""
                    let desc = option.description.map { " — " + ANSI.dim($0) } ?? ""
                    writePrompt("    \(ANSI.cyan("\(index + 1).")) \(option.label)\(badge)\(desc)\n")
                }
                let raw = (await readLineAsync(prompt: "  \(ANSI.dim("Comma-separated numbers (blank to skip)")) > ") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty {
                    answers.append(UserInputAnswer(fieldID: field.id, values: []))
                } else {
                    let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    var selected: [String] = []
                    for part in parts {
                        if let idx = Int(part), idx >= 1, idx <= options.count {
                            selected.append(options[idx - 1].id)
                        } else if field.allowsCustomAnswer == true, !part.isEmpty {
                            selected.append(part)
                        }
                    }
                    answers.append(UserInputAnswer(fieldID: field.id, values: selected))
                }

            case .text:
                let placeholder = field.placeholder.map { " (\($0))" } ?? ""
                let raw = (await readLineAsync(prompt: "  \(ANSI.dim("Text\(placeholder)")) > ") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                answers.append(UserInputAnswer(fieldID: field.id, values: raw.isEmpty ? [] : [raw]))

            case .multilineText:
                writePrompt("  \(ANSI.dim("Enter multiple lines; enter a single '.' line to finish:"))\n")
                var lines: [String] = []
                while let line = await readLineAsync(prompt: "  | ") {
                    if line == "." { break }
                    lines.append(line)
                }
                let value = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                answers.append(UserInputAnswer(fieldID: field.id, values: value.isEmpty ? [] : [value]))

            case .file, .directory:
                let kind = field.type == .file ? "file" : "directory"
                let multi = field.allowsMultipleSelection == true ? " (comma-separated for multiple)" : ""
                let raw = (await readLineAsync(prompt: "  \(ANSI.dim("Path to \(kind)\(multi)")) > ") ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if raw.isEmpty {
                    answers.append(UserInputAnswer(fieldID: field.id, values: []))
                } else {
                    let rawPaths = field.allowsMultipleSelection == true
                        ? raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                        : [raw]
                    let resolved = rawPaths.map { item -> String in
                        let expanded = (item as NSString).expandingTildeInPath
                        if expanded.hasPrefix("/") {
                            return URL(fileURLWithPath: expanded).standardizedFileURL.path
                        }
                        return URL(fileURLWithPath: expanded, relativeTo: workingDirectory)
                            .standardizedFileURL.path
                    }
                    answers.append(UserInputAnswer(fieldID: field.id, values: resolved))
                }
            }
        }
        return answers
    }
}
