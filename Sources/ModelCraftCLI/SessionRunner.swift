import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftData

@MainActor
final class SessionRunner {
    private let modelStore: LocalModelStore
    private var model: LocalModel
    private let project: Project
    private var thread: Thread
    private let workingDirectory: URL
    private let executor: TurnExecutor
    private var stagedAttachments: [URL] = []

    init(
        modelStore: LocalModelStore,
        model: LocalModel,
        project: Project,
        thread: Thread,
        workingDirectory: URL,
        permissionMode: ToolPermissionMode,
        showThinking: Bool,
        initialAttachments: [URL] = []
    ) {
        self.modelStore = modelStore
        self.model = model
        self.project = project
        self.thread = thread
        self.workingDirectory = workingDirectory
        self.stagedAttachments = initialAttachments
        self.executor = TurnExecutor(
            isUnattended: false,
            permissionMode: permissionMode,
            workingDirectory: workingDirectory,
            outputFormat: .text,
            isPrintMode: false,
            showThinking: showThinking
        )
    }

    func run(initialPrompt: String? = nil) async {
        let branch = CLIRuntime.gitBranch(in: workingDirectory)
        TerminalRenderer.printBanner(
            model: model,
            directory: workingDirectory,
            branch: branch,
            mode: executor.permissionMode,
            thread: thread
        )

        if let title = thread.title, !title.isEmpty, !thread.conversation.isEmpty {
            print("\(ANSI.dim("Resumed thread:")) \(ANSI.bold(title)) \(ANSI.dim("(\(thread.conversation.count) messages)"))")
            print("")
        }

        if let initialPrompt, !initialPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await handleUserMessage(initialPrompt)
        }

        while true {
            guard let input = await readComposerInput() else {
                print("\n\(ANSI.dim("Goodbye."))")
                return
            }

            let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if trimmed.hasPrefix("/") {
                let shouldExit = await handleSlashCommand(trimmed)
                if shouldExit { return }
                continue
            }

            if trimmed.hasPrefix("!") {
                let shellCommand = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
                if !shellCommand.isEmpty {
                    runLocalShellCommand(shellCommand)
                }
                continue
            }

            await handleUserMessage(trimmed)
        }
    }

    private func readComposerInput() async -> String? {
        let promptPrefix: String
        if stagedAttachments.isEmpty {
            promptPrefix = "\(ANSI.boldCyan("❯")) "
        } else {
            promptPrefix = "\(ANSI.dim("[\(stagedAttachments.count) attached]")) \(ANSI.boldCyan("❯")) "
        }

        guard let firstLine = await InteractivePrompt.readLineAsync(prompt: promptPrefix) else {
            return nil
        }

        // Triple-quote multi-line block mode
        if firstLine.trimmingCharacters(in: .whitespaces) == "\"\"\"" {
            var lines: [String] = []
            while let next = await InteractivePrompt.readLineAsync(prompt: "\(ANSI.dim("… "))") {
                if next.trimmingCharacters(in: .whitespaces) == "\"\"\"" { break }
                lines.append(next)
            }
            return lines.joined(separator: "\n")
        }

        // Backslash line continuation
        if firstLine.hasSuffix("\\") {
            var lines = [String(firstLine.dropLast())]
            while let next = await InteractivePrompt.readLineAsync(prompt: "\(ANSI.dim("… "))") {
                if next.hasSuffix("\\") {
                    lines.append(String(next.dropLast()))
                } else {
                    lines.append(next)
                    break
                }
            }
            return lines.joined(separator: "\n")
        }

        return firstLine
    }

    private func handleUserMessage(_ rawInput: String) async {
        let (resolvedPrompt, mentionedAttachments) = CLIRuntime.extractMentions(
            from: rawInput,
            workingDirectory: workingDirectory
        )
        let attachments = stagedAttachments + mentionedAttachments
        stagedAttachments.removeAll()

        do {
            try await executor.execute(
                model: model,
                thread: thread,
                prompt: resolvedPrompt,
                attachments: attachments
            )
            print("")
        } catch {
            print("\n\(ANSI.boldRed("Error:")) \(error.localizedDescription)\n")
        }
    }

    private func runLocalShellCommand(_ command: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["sh", "-c", command]
        process.currentDirectoryURL = workingDirectory
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        do {
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                print(ANSI.yellow("Exited with status \(process.terminationStatus)"))
            }
        } catch {
            print("\(ANSI.boldRed("Shell error:")) \(error.localizedDescription)")
        }
        print("")
    }

    /// Returns `true` if the REPL should exit.
    private func handleSlashCommand(_ raw: String) async -> Bool {
        let parts = raw.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let command = String(parts[0]).lowercased()
        let argument = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""

        switch command {
        case "/exit", "/quit", "/q":
            print(ANSI.dim("Goodbye."))
            return true

        case "/help", "/?":
            printHelp()

        case "/model", "/models":
            await handleModelCommand(argument)

        case "/mode":
            handleModeCommand(argument)

        case "/compact":
            await handleCompactCommand()

        case "/clear", "/new":
            thread = executor.threadService.createThread(project: project)
            stagedAttachments.removeAll()
            let shortID = String(thread.id.uuidString.prefix(8)).lowercased()
            print("\(ANSI.green("✓")) Started new thread \(ANSI.dim(shortID))\n")

        case "/resume", "/threads":
            await handleResumeCommand(argument)

        case "/history":
            printHistory()

        case "/rewind":
            await handleRewindCommand()

        case "/retry":
            await handleRetryCommand()

        case "/status":
            printStatus()

        case "/tasks":
            printTasks()

        case "/memory":
            handleMemoryCommand(argument)

        case "/skills":
            printSkills()

        case "/skill":
            if argument.isEmpty {
                printSkills()
            } else {
                await handleUserMessage("Use the \(argument) skill.")
            }

        case "/thinking":
            executor.showThinking.toggle()
            print("Show thinking: \(executor.showThinking ? ANSI.green("on") : ANSI.dim("off"))\n")

        case "/attach":
            handleAttachCommand(argument)

        case "/diff":
            runLocalShellCommand("git status -s && echo '' && git diff --stat")

        default:
            print("\(ANSI.yellow("Unknown command:")) \(command). Type \(ANSI.bold("/help")) to see available commands.\n")
        }
        return false
    }

    private func printHelp() {
        let items: [(String, String)] = [
            ("/help", "Show this help"),
            ("/model [query]", "Switch or list installed local models"),
            ("/mode [name]", "Set permission mode (read-only, ask, auto, full-access)"),
            ("/status", "Show model, context usage, workspace, and active thread"),
            ("/compact", "Compact conversation context now"),
            ("/clear, /new", "Start a new conversation thread"),
            ("/resume [id]", "List or switch to a previous thread"),
            ("/history", "Show messages in the current thread"),
            ("/rewind", "Discard the last user turn and its replies"),
            ("/retry", "Regenerate the response for the last user message"),
            ("/tasks", "Show tasks/tickets in this project"),
            ("/memory [add <text>]", "List or add persistent project memory notes"),
            ("/skills", "List available skills (/skill <name> to invoke)"),
            ("/thinking", "Toggle displaying model <think> reasoning"),
            ("/attach <path>", "Attach an image, PDF, or audio file to the next message"),
            ("/diff", "Show git status and diff summary in the working folder"),
            ("!<command>", "Run a local shell command immediately"),
            ("@<path>", "Reference or attach a file inline in your prompt"),
            ("/exit, /quit", "Exit ModelCraft CLI"),
        ]
        print("")
        for (cmd, desc) in items {
            let padded = cmd.padding(toLength: 22, withPad: " ", startingAt: 0)
            print("  \(ANSI.cyan(padded)) \(ANSI.dim(desc))")
        }
        print("")
    }

    private func handleModelCommand(_ argument: String) async {
        await modelStore.reload()
        if argument.isEmpty {
            print("")
            for (index, item) in modelStore.models.enumerated() {
                let marker = item.id == model.id ? ANSI.green("●") : " "
                let size = CLIRuntime.formatBytes(item.size)
                print("  \(marker) \(ANSI.cyan("\(index + 1).")) \(ANSI.bold(item.id)) \(ANSI.dim("(\(size), \(item.contextWindow.formatted()) ctx)"))")
            }
            print("")
            guard let choice = await InteractivePrompt.readLineAsync(
                prompt: "  \(ANSI.dim("Select model number or press Enter to keep current")) > "
            ) else { return }
            let trimmed = choice.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = Int(trimmed), idx >= 1, idx <= modelStore.models.count {
                model = modelStore.models[idx - 1]
                CLIRuntime.defaultModelID = model.id
                print("  \(ANSI.green("✓")) Switched model to \(ANSI.bold(model.id))\n")
            }
            return
        }

        do {
            model = try CLIRuntime.resolveModel(query: argument, in: modelStore)
            CLIRuntime.defaultModelID = model.id
            print("\(ANSI.green("✓")) Switched model to \(ANSI.bold(model.id))\n")
        } catch {
            print("\(ANSI.boldRed("Error:")) \(error.localizedDescription)\n")
        }
    }

    private func handleModeCommand(_ argument: String) {
        if argument.isEmpty {
            print("Current mode: \(ANSI.bold(executor.permissionMode.rawValue))")
            print(ANSI.dim("Options: read-only, ask, auto, full-access\n"))
            return
        }
        guard let option = PermissionModeOption(argument: argument) else {
            print("\(ANSI.yellow("Invalid mode:")) \(argument). Choose read-only, ask, auto, or full-access.\n")
            return
        }
        executor.permissionMode = option.kitMode
        print("\(ANSI.green("✓")) Permission mode set to \(ANSI.bold(option.label))\n")
    }

    private func handleCompactCommand() async {
        do {
            print(ANSI.dim("Compacting context…"))
            try await executor.threadService.compactContext(model: model, thread: thread)
            let usage = TerminalRenderer.tokenUsageBar(used: thread.tokenCount, total: model.contextWindow)
            print("\(ANSI.green("✓")) Context compacted. \(usage)\n")
        } catch {
            print("\(ANSI.boldRed("Compact failed:")) \(error.localizedDescription)\n")
        }
    }

    private func handleResumeCommand(_ argument: String) async {
        do {
            if !argument.isEmpty {
                thread = try CLIRuntime.findThread(prefix: argument, project: project)
                let shortID = String(thread.id.uuidString.prefix(8)).lowercased()
                print("\(ANSI.green("✓")) Resumed \(ANSI.bold(thread.title ?? "Untitled")) \(ANSI.dim("(\(shortID))"))\n")
                return
            }

            let threads = try CLIRuntime.fetchThreads(project: project, limit: 15)
            guard !threads.isEmpty else {
                print(ANSI.dim("No saved threads in this project.\n"))
                return
            }
            print("")
            for (index, item) in threads.enumerated() {
                let marker = item.id == thread.id ? ANSI.green("●") : " "
                let shortID = String(item.id.uuidString.prefix(8)).lowercased()
                let title = item.title ?? "(untitled)"
                print("  \(marker) \(ANSI.cyan("\(index + 1).")) \(ANSI.dim(shortID))  \(title)  \(ANSI.dim("(\(item.conversation.count) msgs, \(item.displayCreatedAt))"))")
            }
            print("")
            guard let choice = await InteractivePrompt.readLineAsync(
                prompt: "  \(ANSI.dim("Select thread number or Enter to cancel")) > "
            ) else { return }
            let trimmed = choice.trimmingCharacters(in: .whitespacesAndNewlines)
            if let idx = Int(trimmed), idx >= 1, idx <= threads.count {
                thread = threads[idx - 1]
                print("  \(ANSI.green("✓")) Resumed \(ANSI.bold(thread.title ?? "Untitled"))\n")
            }
        } catch {
            print("\(ANSI.boldRed("Error:")) \(error.localizedDescription)\n")
        }
    }

    private func printHistory() {
        let messages = thread.conversation
        guard !messages.isEmpty else {
            print(ANSI.dim("Thread is empty.\n"))
            return
        }
        print("")
        for msg in messages {
            switch msg.role {
            case .user:
                print("\(ANSI.boldCyan("You:")) \(msg.content)")
            case .assistant:
                let (answer, _) = TurnExecutor.splitThinking(msg.content)
                if !answer.isEmpty {
                    print("\(ANSI.boldGreen("Assistant:")) \(answer)")
                }
            case .tool:
                let name = msg.toolCall?.function.name ?? "tool"
                let icon = msg.toolCallResult?.isError == true ? ANSI.red("✗") : ANSI.green("✓")
                let desc = msg.toolCall?.localizedDescription(msg.toolCallStatus) ?? name
                print("  \(icon) \(ANSI.dim("\(name): \(desc)"))")
            case .system:
                break
            }
        }
        print("")
    }

    private func handleRewindCommand() async {
        guard let lastUser = thread.conversation.last(where: { $0.role == .user }) else {
            print(ANSI.dim("No user turn to rewind.\n"))
            return
        }
        do {
            if let draft = try await executor.threadService.rewindMessage(thread: thread, message: lastUser) {
                print("\(ANSI.green("✓")) Rewound last turn: \(ANSI.dim(TerminalRenderer.truncateInline(draft.content, maxLength: 80)))\n")
            }
        } catch {
            print("\(ANSI.boldRed("Rewind failed:")) \(error.localizedDescription)\n")
        }
    }

    private func handleRetryCommand() async {
        guard let lastUser = thread.conversation.last(where: { $0.role == .user }) else {
            print(ANSI.dim("No user turn to retry.\n"))
            return
        }
        do {
            try await executor.resend(model: model, thread: thread, message: lastUser)
            print("")
        } catch {
            print("\(ANSI.boldRed("Retry failed:")) \(error.localizedDescription)\n")
        }
    }

    private func printStatus() {
        let shortID = String(thread.id.uuidString.prefix(8)).lowercased()
        let usage = TerminalRenderer.tokenUsageBar(used: thread.tokenCount, total: model.contextWindow)
        print("")
        print("  \(ANSI.dim("Model:"))      \(ANSI.bold(model.id))")
        print("  \(ANSI.dim("Context:"))    \(usage)")
        print("  \(ANSI.dim("Mode:"))       \(executor.permissionMode.rawValue)")
        print("  \(ANSI.dim("Project:"))    \(project.title) (\(workingDirectory.path))")
        print("  \(ANSI.dim("Thread:"))     \(shortID) — \(thread.title ?? "Untitled") (\(thread.conversation.count) messages)")
        if let ticket = thread.activeTicket {
            print("  \(ANSI.dim("Active Task:")) \(ticket.title) [\(ticket.status.rawValue)]")
        }
        print("  \(ANSI.dim("Skills:"))     \(SkillManager.shared.skills.count) loaded")
        print("")
    }

    private func printTasks() {
        let context = ModelContainer.shared.mainContext
        let tickets = (try? context.fetch(Ticket.fetch(thread: thread, project: project))) ?? []
        guard !tickets.isEmpty else {
            print(ANSI.dim("No tasks recorded for this project.\n"))
            return
        }
        print("")
        for ticket in tickets.prefix(15) {
            let statusColor: String = switch ticket.status {
            case .completed: ANSI.green(ticket.status.rawValue)
            case .working: ANSI.cyan(ticket.status.rawValue)
            case .failed: ANSI.red(ticket.status.rawValue)
            case .blocked, .paused: ANSI.yellow(ticket.status.rawValue)
            case .waiting: ANSI.dim(ticket.status.rawValue)
            }
            print("  [\(statusColor)] \(ANSI.bold(ticket.title))")
            if !ticket.progress.isEmpty {
                print("    \(ANSI.dim(TerminalRenderer.truncateInline(ticket.progress, maxLength: 100)))")
            }
        }
        print("")
    }

    private func handleMemoryCommand(_ argument: String) {
        let context = ModelContainer.shared.mainContext
        if argument.lowercased().hasPrefix("add ") {
            let text = String(argument.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return }
            let note = MemoryNote(text: text, project: project)
            context.insert(note)
            try? context.save()
            print("\(ANSI.green("✓")) Saved project memory note.\n")
            return
        }

        let notes = (try? context.fetch(FetchDescriptor<MemoryNote>(
            sortBy: [.init(\.updatedAt, order: .reverse)]
        ))) ?? []
        let relevant = notes.filter { $0.project == nil || $0.project?.id == project.id }
        guard !relevant.isEmpty else {
            print(ANSI.dim("No memory notes yet. Add one with /memory add <note>.\n"))
            return
        }
        print("")
        for note in relevant {
            let scope = note.project == nil ? ANSI.blue("user") : ANSI.cyan("project")
            print("  [\(scope)] \(note.text)")
        }
        print("")
    }

    private func printSkills() {
        let skills = SkillManager.shared.skills.values.sorted { $0.name < $1.name }
        guard !skills.isEmpty else {
            print(ANSI.dim("No skills discovered.\n"))
            return
        }
        print("")
        for skill in skills {
            print("  \(ANSI.cyan(skill.name)) — \(ANSI.dim(TerminalRenderer.truncateInline(skill.description, maxLength: 90)))")
        }
        print("")
    }

    private func handleAttachCommand(_ argument: String) {
        if argument.isEmpty {
            if stagedAttachments.isEmpty {
                print(ANSI.dim("No staged attachments. Usage: /attach <path>\n"))
            } else {
                for url in stagedAttachments {
                    print("  \(ANSI.cyan("•")) \(url.path)")
                }
                print("")
            }
            return
        }
        if argument == "clear" {
            stagedAttachments.removeAll()
            print("\(ANSI.green("✓")) Cleared staged attachments.\n")
            return
        }
        do {
            let url = try CLIRuntime.resolveFileURL(argument, relativeTo: workingDirectory)
            stagedAttachments.append(url)
            print("\(ANSI.green("✓")) Staged \(url.lastPathComponent)\n")
        } catch {
            print("\(ANSI.boldRed("Error:")) \(error.localizedDescription)\n")
        }
    }
}
