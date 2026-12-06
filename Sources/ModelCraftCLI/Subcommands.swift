import ArgumentParser
import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftData

// MARK: - exec (Codex-style non-interactive headless run)

struct ExecCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "exec",
        abstract: "Run a single prompt non-interactively (alias for --print)."
    )

    @OptionGroup var options: SessionOptions

    @Argument(parsing: .remaining, help: "Prompt to execute (reads stdin when omitted or piped).")
    var prompt: [String] = []

    mutating func run() async throws {
        try await runHeadless(options: options, promptParts: prompt)
    }
}

// MARK: - models

struct ModelsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "List, search, download, and manage local models.",
        subcommands: [
            ListModels.self,
            SearchModels.self,
            PullModel.self,
            RemoveModel.self,
            DefaultModel.self,
        ],
        defaultSubcommand: ListModels.self
    )

    struct ListModels: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List installed local models."
        )

        mutating func run() async throws {
            await Self.execute()
        }

        @MainActor
        private static func execute() async {
            let store = await CLIRuntime.loadModelStore()
            let defaultID = CLIRuntime.defaultModelID
            if store.models.isEmpty {
                print("No local models installed.")
                print("Run `modelcraft models search <query>` to find compatible models.")
                return
            }
            for model in store.models {
                let marker = model.id == defaultID ? ANSI.green("*") : " "
                let size = CLIRuntime.formatBytes(model.size)
                let ctx = "\(model.contextWindow.formatted()) ctx"
                let evo = model.supportsEvolution ? "  [LoRA]" : ""
                print("\(marker) \(ANSI.bold(model.id))  \(ANSI.dim("(\(size), \(ctx))"))\(ANSI.dim(evo))")
            }
        }
    }

    struct SearchModels: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "search",
            abstract: "Search compatible Hugging Face models."
        )

        @Argument(help: "Search keyword (leave empty for top models).")
        var query: String = ""

        @Option(name: .shortAndLong, help: "Category: text, vision, or omni.")
        var category: String = "text"

        @Option(name: .shortAndLong, help: "Maximum number of results to display.")
        var limit: Int = 15

        mutating func run() async throws {
            try await Self.execute(query: query, category: category, limit: limit)
        }

        @MainActor
        private static func execute(query: String, category: String, limit: Int) async throws {
            let modelCategory: ModelCategory = switch category.lowercased() {
            case "vision", "vlm": .vision
            case "omni", "audio": .omni
            default: .text
            }
            let (models, _) = try await ModelService.searchModel(
                keyword: query,
                category: modelCategory,
                page: 0,
                pageSize: max(1, min(limit, 50))
            )
            guard !models.isEmpty else {
                print("No compatible models found.")
                return
            }
            for item in models {
                let fit: String = switch item.deviceFit {
                case .recommended: ANSI.green("recommended")
                case .limited: ANSI.yellow("limited")
                case .incompatible: ANSI.red("incompatible")
                }
                let size = item.downloadSizeInBytes.map(CLIRuntime.formatBytes) ?? "size unknown"
                print("  \(ANSI.bold(item.id))  [\(fit)]  \(ANSI.dim("\(size), \(item.downloads.formatted()) downloads"))")
            }
        }
    }

    struct PullModel: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "pull",
            abstract: "Download a model from Hugging Face into the shared cache."
        )

        @Argument(help: "Model repository ID (e.g. mlx-community/Qwen3-8B-4bit).")
        var modelID: String

        mutating func run() async throws {
            try await Self.execute(modelID: modelID)
        }

        @MainActor
        private static func execute(modelID: String) async throws {
            print("Downloading \(ANSI.bold(modelID))…")
            var lastPercent = -1
            for try await progress in ModelService.downloadModel(modelID: modelID) {
                let percent = Int((progress.fractionCompleted * 100).rounded())
                guard percent != lastPercent else { continue }
                lastPercent = percent
                let width = 28
                let filled = Int((progress.fractionCompleted * Double(width)).rounded())
                let bar = String(repeating: "█", count: min(width, max(0, filled)))
                    + String(repeating: "░", count: max(0, width - filled))
                let line = "\r  \(ANSI.cyan(bar)) \(percent)%"
                if let data = line.data(using: .utf8) {
                    FileHandle.standardOutput.write(data)
                }
            }
            print("\n\(ANSI.green("✓")) Downloaded \(ANSI.bold(modelID))")
        }
    }

    struct RemoveModel: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "remove",
            abstract: "Delete a downloaded model from the local cache."
        )

        @Argument(help: "Model repository ID to delete.")
        var modelID: String

        mutating func run() async throws {
            try await Self.execute(modelID: modelID)
        }

        @MainActor
        private static func execute(modelID: String) throws {
            try ModelService.deleteModel(modelID: modelID)
            if CLIRuntime.defaultModelID == modelID {
                CLIRuntime.defaultModelID = nil
            }
            print("\(ANSI.green("✓")) Removed \(modelID)")
        }
    }

    struct DefaultModel: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "default",
            abstract: "Show or set the default local model for modelcraft-cli."
        )

        @Argument(help: "Model ID or substring match (omit to show current default).")
        var query: String?

        mutating func run() async throws {
            try await Self.execute(query: query)
        }

        @MainActor
        private static func execute(query: String?) async throws {
            guard let query else {
                if let current = CLIRuntime.defaultModelID {
                    print(current)
                } else {
                    print(ANSI.dim("No default model set (uses newest installed model)."))
                }
                return
            }
            let store = await CLIRuntime.loadModelStore()
            let model = try CLIRuntime.resolveModel(query: query, in: store)
            CLIRuntime.defaultModelID = model.id
            print("\(ANSI.green("✓")) Default model set to \(ANSI.bold(model.id))")
        }
    }
}

// MARK: - threads

struct ThreadsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "threads",
        abstract: "Inspect and manage saved conversation threads.",
        subcommands: [
            ListThreads.self,
            ShowThread.self,
            DeleteThread.self,
        ],
        defaultSubcommand: ListThreads.self
    )

    struct ListThreads: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "list",
            abstract: "List recent conversation threads."
        )

        @Flag(name: .shortAndLong, help: "Show threads across all projects instead of only the current folder.")
        var all: Bool = false

        @Option(name: .shortAndLong, help: "Maximum number of threads to show.")
        var limit: Int = 20

        mutating func run() async throws {
            try await Self.execute(all: all, limit: limit)
        }

        @MainActor
        private static func execute(all: Bool, limit: Int) throws {
            try CLIRuntime.bootstrap(ephemeral: false)
            let project: Project?
            if all {
                project = nil
            } else {
                let cwd = try CLIRuntime.resolveWorkingDirectory(nil)
                let projects = try ModelContainer.shared.mainContext.fetch(Project.fetch())
                project = projects.first {
                    $0.workingDirectory?.standardizedFileURL.resolvingSymlinksInPath() == cwd
                }
            }
            let threads = try CLIRuntime.fetchThreads(project: project, limit: limit)
            guard !threads.isEmpty else {
                print("No threads found.")
                return
            }
            for item in threads {
                let shortID = String(item.id.uuidString.prefix(8)).lowercased()
                let title = item.title ?? "(untitled)"
                let projectTag = item.project.map { " [\($0.title)]" } ?? ""
                print("  \(ANSI.cyan(shortID))  \(title)\(ANSI.dim(projectTag))  \(ANSI.dim("(\(item.conversation.count) msgs, \(item.displayCreatedAt))"))")
            }
        }
    }

    struct ShowThread: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "show",
            abstract: "Print the messages in a saved thread."
        )

        @Argument(help: "Thread ID prefix or title substring.")
        var id: String

        mutating func run() async throws {
            try await Self.execute(id: id)
        }

        @MainActor
        private static func execute(id: String) throws {
            try CLIRuntime.bootstrap(ephemeral: false)
            let thread = try CLIRuntime.findThread(prefix: id)
            print("\(ANSI.bold(thread.title ?? "Untitled")) \(ANSI.dim("(\(thread.id.uuidString))"))\n")
            for msg in thread.conversation {
                switch msg.role {
                case .user:
                    print("\(ANSI.boldCyan("You:")) \(msg.content)\n")
                case .assistant:
                    let (answer, _) = TurnExecutor.splitThinking(msg.content)
                    if !answer.isEmpty {
                        print("\(ANSI.boldGreen("Assistant:")) \(answer)\n")
                    }
                case .tool:
                    let name = msg.toolCall?.function.name ?? "tool"
                    let desc = msg.toolCall?.localizedDescription(msg.toolCallStatus) ?? name
                    print("  \(ANSI.dim("[\(name)] \(desc)"))\n")
                case .system:
                    break
                }
            }
        }
    }

    struct DeleteThread: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "delete",
            abstract: "Delete a saved conversation thread."
        )

        @Argument(help: "Thread ID prefix or title substring.")
        var id: String

        mutating func run() async throws {
            try await Self.execute(id: id)
        }

        @MainActor
        private static func execute(id: String) throws {
            try CLIRuntime.bootstrap(ephemeral: false)
            let thread = try CLIRuntime.findThread(prefix: id)
            let title = thread.title ?? String(thread.id.uuidString.prefix(8))
            try thread.deleteFromApp()
            print("\(ANSI.green("✓")) Deleted thread \(title)")
        }
    }
}

// MARK: - skills

struct SkillsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skills",
        abstract: "List discovered agent skills."
    )

    mutating func run() async throws {
        await Self.execute()
    }

    @MainActor
    private static func execute() {
        SkillManager.shared.loadSkills()
        let skills = SkillManager.shared.skills.values.sorted { $0.name < $1.name }
        guard !skills.isEmpty else {
            print("No skills discovered.")
            return
        }
        for skill in skills {
            print("  \(ANSI.cyan(skill.name))  \(ANSI.dim(skill.location.deletingLastPathComponent().path))")
            print("    \(ANSI.dim(skill.description))")
        }
    }
}

// MARK: - projects

struct ProjectsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "projects",
        abstract: "List persisted ModelCraft projects."
    )

    mutating func run() async throws {
        try await Self.execute()
    }

    @MainActor
    private static func execute() throws {
        try CLIRuntime.bootstrap(ephemeral: false)
        let projects = try ModelContainer.shared.mainContext.fetch(Project.fetch())
        guard !projects.isEmpty else {
            print("No projects saved yet.")
            return
        }
        for project in projects {
            let dir = project.workingDirectory?.path ?? "(no working directory)"
            print("  \(ANSI.bold(project.title))  \(ANSI.dim("(\(project.threads.count) threads)"))")
            print("    \(ANSI.dim(dir))")
        }
    }
}
