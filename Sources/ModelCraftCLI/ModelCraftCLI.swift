import ArgumentParser
import Darwin
import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread

@main
struct ModelCraftCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "modelcraft",
        abstract: "Local-first terminal AI coding assistant.",
        version: "0.2.1"
    )

    @Option(
        name: [.customShort("C"), .long],
        help: ArgumentHelp(
            "Tell the agent to use the specified directory as its working root.",
            valueName: "DIR"
        )
    )
    var cd: String?

    @Argument(parsing: .remaining, help: "Optional initial prompt.")
    var prompt: [String] = []

    mutating func run() async throws {
        let cd = self.cd
        let prompt = self.prompt
        try await runInteractive(cd: cd, promptParts: prompt)
    }
}

@MainActor
func runInteractive(cd: String?, promptParts: [String]) async throws {
    try CLIRuntime.bootstrap()
    let workingDirectory = try CLIRuntime.resolveWorkingDirectory(cd)
    let project = try CLIRuntime.projectForDirectory(workingDirectory)
    let modelStore = await CLIRuntime.loadModelStore()
    let selectedModel = CLIRuntime.resolveOptionalModel(in: modelStore)

    let initialPrompt: String?
    if !promptParts.isEmpty {
        initialPrompt = promptParts.joined(separator: " ")
    } else if isatty(STDIN_FILENO) == 0 {
        initialPrompt = CLIRuntime.readPipedStdinIfAvailable()
    } else {
        initialPrompt = nil
    }

    let runner = SessionRunner(
        modelStore: modelStore,
        model: selectedModel,
        project: project,
        workingDirectory: workingDirectory
    )
    await runner.run(initialPrompt: initialPrompt)
}
