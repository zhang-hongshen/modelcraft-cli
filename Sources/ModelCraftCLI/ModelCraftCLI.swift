import ArgumentParser
import Darwin
import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread

struct SessionOptions: ParsableArguments {
    @Option(name: [.short, .long], help: "Model ID or substring match (defaults to saved CLI default or newest local model).")
    var model: String?

    @Option(name: .long, help: "Tool permission mode: read-only, ask, auto, or full-access.")
    var mode: PermissionModeOption = .auto

    @Flag(
        name: [.customLong("yolo"), .customLong("dangerously-skip-permissions")],
        help: "Run in full-access mode without asking for tool approvals."
    )
    var fullAccess: Bool = false

    @Option(name: [.customShort("C"), .long], help: "Working directory for file and shell tools (defaults to current directory).")
    var cd: String?

    @Flag(name: [.short, .long], help: "Continue the most recent thread in the working directory.")
    var `continue`: Bool = false

    @Option(name: [.short, .long], help: "Resume a specific thread by ID prefix or title.")
    var resume: String?

    @Option(name: .long, help: "Attach a file (image, video, audio, or PDF). May be repeated.")
    var attach: [String] = []

    @Option(name: .long, help: "Output format for non-interactive runs: text, json, or stream-json.")
    var outputFormat: OutputFormat = .text

    @Flag(name: .long, help: "Display model <think> reasoning blocks.")
    var showThinking: Bool = false

    @Flag(name: .long, help: "Do not persist conversation threads to disk (in-memory session).")
    var ephemeral: Bool = false

    @Flag(name: .long, help: "Unattended mode: never block for approvals or user input prompts.")
    var unattended: Bool = false

    var effectivePermissionMode: ToolPermissionMode {
        fullAccess ? .fullAccess : mode.kitMode
    }
}

@main
struct ModelCraftCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "modelcraft",
        abstract: "Local-first terminal AI coding assistant powered by ModelCraftKit.",
        version: "0.1.0",
        subcommands: [
            ExecCommand.self,
            ModelsCommand.self,
            ThreadsCommand.self,
            SkillsCommand.self,
            ProjectsCommand.self,
        ]
    )

    @OptionGroup var options: SessionOptions

    @Flag(name: [.short, .long], help: "Print response and exit without entering interactive mode.")
    var print: Bool = false

    @Argument(parsing: .remaining, help: "Optional initial prompt (or full prompt in --print mode).")
    var prompt: [String] = []

    mutating func run() async throws {
        let options = self.options
        let isPrint = self.print
        let prompt = self.prompt
        try await runRootCommand(options: options, isPrint: isPrint, prompt: prompt)
    }
}

@MainActor
func runRootCommand(options: SessionOptions, isPrint: Bool, prompt: [String]) async throws {
    let hasPipedStdin = isatty(STDIN_FILENO) == 0
    if isPrint || options.outputFormat != .text || (hasPipedStdin && !prompt.isEmpty) {
        try await runHeadless(options: options, promptParts: prompt)
        return
    }

    try CLIRuntime.bootstrap(ephemeral: options.ephemeral)
    let workingDirectory = try CLIRuntime.resolveWorkingDirectory(options.cd)
    let project = try CLIRuntime.projectForDirectory(workingDirectory)
    let modelStore = await CLIRuntime.loadModelStore()
    let selectedModel = try CLIRuntime.resolveModel(query: options.model, in: modelStore)

    let attachments = try options.attach.map {
        try CLIRuntime.resolveFileURL($0, relativeTo: workingDirectory)
    }

    let thread = try resolveSessionThread(options: options, project: project)

    let initialPrompt: String?
    if !prompt.isEmpty {
        initialPrompt = prompt.joined(separator: " ")
    } else if hasPipedStdin {
        initialPrompt = CLIRuntime.readPipedStdinIfAvailable()
    } else {
        initialPrompt = nil
    }

    let runner = SessionRunner(
        modelStore: modelStore,
        model: selectedModel,
        project: project,
        thread: thread,
        workingDirectory: workingDirectory,
        permissionMode: options.effectivePermissionMode,
        showThinking: options.showThinking,
        initialAttachments: attachments
    )
    await runner.run(initialPrompt: initialPrompt)
}

@MainActor
func resolveSessionThread(options: SessionOptions, project: Project) throws -> Thread {
    if let resumeQuery = options.resume {
        return try CLIRuntime.findThread(prefix: resumeQuery, project: project)
    }
    if options.continue,
       let latest = try CLIRuntime.fetchThreads(project: project, limit: 1).first {
        return latest
    }
    let service = ThreadService()
    return service.createThread(project: project)
}

@MainActor
func runHeadless(options: SessionOptions, promptParts: [String]) async throws {
    try CLIRuntime.bootstrap(ephemeral: options.ephemeral)
    let workingDirectory = try CLIRuntime.resolveWorkingDirectory(options.cd)
    let project = try CLIRuntime.projectForDirectory(workingDirectory)
    let modelStore = await CLIRuntime.loadModelStore()
    let selectedModel = try CLIRuntime.resolveModel(query: options.model, in: modelStore)

    let piped = CLIRuntime.readPipedStdinIfAvailable()
    let argPrompt = promptParts.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    let rawPrompt: String
    switch (argPrompt.isEmpty, piped) {
    case (false, .some(let stdinText)):
        rawPrompt = "\(argPrompt)\n\n\(stdinText)"
    case (false, .none):
        rawPrompt = argPrompt
    case (true, .some(let stdinText)):
        rawPrompt = stdinText
    case (true, .none):
        throw CLIError.missingPrompt
    }

    let explicitAttachments = try options.attach.map {
        try CLIRuntime.resolveFileURL($0, relativeTo: workingDirectory)
    }
    let (resolvedPrompt, mentionedAttachments) = CLIRuntime.extractMentions(
        from: rawPrompt,
        workingDirectory: workingDirectory
    )

    let thread = try resolveSessionThread(options: options, project: project)
    let isUnattended = options.unattended || (isatty(STDIN_FILENO) == 0 && fopen("/dev/tty", "r") == nil)

    let executor = TurnExecutor(
        isUnattended: isUnattended,
        permissionMode: options.effectivePermissionMode,
        workingDirectory: workingDirectory,
        outputFormat: options.outputFormat,
        isPrintMode: true,
        showThinking: options.showThinking
    )

    try await executor.execute(
        model: selectedModel,
        thread: thread,
        prompt: resolvedPrompt,
        attachments: explicitAttachments + mentionedAttachments
    )
}
