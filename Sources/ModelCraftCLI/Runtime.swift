import ArgumentParser
import Darwin
import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftData
import UniformTypeIdentifiers

enum PermissionModeOption: String, CaseIterable, ExpressibleByArgument {
    case readOnly = "read-only"
    case ask = "ask"
    case auto = "auto"
    case fullAccess = "full-access"

    init?(argument: String) {
        switch argument.lowercased() {
        case "read-only", "readonly", "ro":
            self = .readOnly
        case "ask":
            self = .ask
        case "auto":
            self = .auto
        case "full-access", "full", "yolo":
            self = .fullAccess
        default:
            return nil
        }
    }

    var kitMode: ToolPermissionMode {
        switch self {
        case .readOnly: .readOnly
        case .ask: .ask
        case .auto: .auto
        case .fullAccess: .fullAccess
        }
    }

    var label: String { rawValue }
}

enum OutputFormat: String, CaseIterable, ExpressibleByArgument {
    case text
    case json
    case streamJSON = "stream-json"
}

enum CLIError: LocalizedError {
    case noInstalledModels
    case modelNotFound(String, available: [String])
    case threadNotFound(String)
    case missingPrompt
    case invalidDirectory(String)
    case attachmentNotFound(String)

    var errorDescription: String? {
        switch self {
        case .noInstalledModels:
            return """
            No compatible local models found.
            Search and download one first:
              modelcraft models search qwen
              modelcraft models pull <org/model-id>
            """
        case .modelNotFound(let query, let available):
            let list = available.map { "  - \($0)" }.joined(separator: "\n")
            return "Model '\(query)' not found.\nInstalled models:\n\(list)"
        case .threadNotFound(let query):
            return "No thread matching '\(query)'."
        case .missingPrompt:
            return "No prompt provided. Pass a prompt argument or pipe input via stdin."
        case .invalidDirectory(let path):
            return "Directory does not exist: \(path)"
        case .attachmentNotFound(let path):
            return "File not found: \(path)"
        }
    }
}

@MainActor
enum CLIRuntime {
    private static let defaultModelKey = "cliDefaultModelID"
    private static var bootstrapped = false

    static func bootstrap(ephemeral: Bool = false, storeURL: URL? = nil) throws {
        guard !bootstrapped else { return }
        bootstrapped = true

        if let storeURL {
            ModelContainer.configureShared(url: storeURL)
        } else {
            ModelContainer.configureShared(isStoredInMemoryOnly: ephemeral)
        }

        if !ephemeral {
            URL.moveLegacyAppSupportDirectory()
        }
        Thread.linkLegacyMessages()
        try? Message.recoverInterruptedGenerationGroups()
        try? Ticket.recoverInterrupted()
        SkillManager.shared.loadSkills()
    }

    static var defaultModelID: String? {
        get { UserDefaults.modelCraft.string(forKey: defaultModelKey) }
        set {
            if let newValue, !newValue.isEmpty {
                UserDefaults.modelCraft.set(newValue, forKey: defaultModelKey)
            } else {
                UserDefaults.modelCraft.removeObject(forKey: defaultModelKey)
            }
        }
    }

    static func loadModelStore() async -> LocalModelStore {
        let store = LocalModelStore()
        await store.reload()
        return store
    }

    static func resolveModel(query: String?, in store: LocalModelStore) throws -> LocalModel {
        let models = store.models
        guard !models.isEmpty else {
            throw CLIError.noInstalledModels
        }
        if let query, !query.isEmpty {
            if let exact = models.first(where: { $0.id.caseInsensitiveCompare(query) == .orderedSame }) {
                return exact
            }
            if let suffix = models.first(where: {
                $0.id.lowercased().hasSuffix("/" + query.lowercased())
            }) {
                return suffix
            }
            if let partial = models.first(where: {
                $0.id.localizedCaseInsensitiveContains(query)
            }) {
                return partial
            }
            throw CLIError.modelNotFound(query, available: models.map(\.id))
        }
        if let saved = defaultModelID,
           let match = models.first(where: { $0.id == saved }) {
            return match
        }
        return models[0]
    }

    static func resolveWorkingDirectory(_ path: String?) throws -> URL {
        let raw = path ?? FileManager.default.currentDirectoryPath
        let expanded = (raw as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw CLIError.invalidDirectory(url.path)
        }
        return url
    }

    /// Finds an existing Project whose working directory matches `directory`, or creates one.
    static func projectForDirectory(_ directory: URL) throws -> Project {
        let target = directory.standardizedFileURL.resolvingSymlinksInPath()
        let context = ModelContainer.shared.mainContext
        let projects = try context.fetch(Project.fetch())
        if let existing = projects.first(where: {
            $0.workingDirectory?.standardizedFileURL.resolvingSymlinksInPath() == target
        }) {
            return existing
        }
        let title = target.lastPathComponent.isEmpty ? target.path : target.lastPathComponent
        let project = Project(title: title, workingDirectory: target)
        context.insert(project)
        try context.save()
        return project
    }

    static func fetchThreads(project: Project? = nil, limit: Int? = nil) throws -> [Thread] {
        let context = ModelContainer.shared.mainContext
        var descriptor = FetchDescriptor<Thread>(
            sortBy: [.init(\.createdAt, order: .reverse)]
        )
        if let project {
            let projectID = project.id
            descriptor.predicate = #Predicate { $0.project?.id == projectID }
        }
        if let limit {
            descriptor.fetchLimit = limit
        }
        return try context.fetch(descriptor)
    }

    static func findThread(prefix: String, project: Project? = nil) throws -> Thread {
        let needle = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scoped = try fetchThreads(project: project)
        if let match = matchThread(needle: needle, in: scoped) {
            return match
        }
        if project != nil {
            let all = try fetchThreads(project: nil)
            if let match = matchThread(needle: needle, in: all) {
                return match
            }
        }
        throw CLIError.threadNotFound(prefix)
    }

    private static func matchThread(needle: String, in threads: [Thread]) -> Thread? {
        if let exact = threads.first(where: { $0.id.uuidString.lowercased() == needle }) {
            return exact
        }
        if let prefix = threads.first(where: { $0.id.uuidString.lowercased().hasPrefix(needle) }) {
            return prefix
        }
        if let titleMatch = threads.first(where: {
            ($0.title ?? "").lowercased().contains(needle)
        }) {
            return titleMatch
        }
        return nil
    }

    static func gitBranch(in directory: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["rev-parse", "--abbrev-ref", "HEAD"]
        process.currentDirectoryURL = directory
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let branch = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return branch.isEmpty ? nil : branch
        } catch {
            return nil
        }
    }

    static func resolveFileURL(_ path: String, relativeTo directory: URL) throws -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        let url: URL
        if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded).standardizedFileURL
        } else {
            url = URL(fileURLWithPath: expanded, relativeTo: directory).standardizedFileURL
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw CLIError.attachmentNotFound(url.path)
        }
        return url
    }

    /// Parses `@path` mentions in a prompt. Images, videos, audio, and PDFs are extracted as
    /// message attachments; text/code file mentions are resolved to clean paths in the prompt.
    static func extractMentions(
        from prompt: String,
        workingDirectory: URL
    ) -> (prompt: String, attachments: [URL]) {
        var attachments: [URL] = []
        let pattern = #"(?:^|(?<=\s))@(?:"([^"]+)"|([^\s,;:!?]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (prompt, [])
        }
        let nsPrompt = prompt as NSString
        let matches = regex.matches(in: prompt, range: NSRange(location: 0, length: nsPrompt.length))
        var rewritten = prompt
        for match in matches.reversed() {
            let pathRange = match.range(at: 1).location != NSNotFound
                ? match.range(at: 1)
                : match.range(at: 2)
            let rawPath = nsPrompt.substring(with: pathRange)
            guard let url = try? resolveFileURL(rawPath, relativeTo: workingDirectory) else {
                continue
            }
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if !isDir.boolValue, isMediaOrDocumentAttachment(url) {
                attachments.append(url)
            }
            if let swiftRange = Range(match.range, in: rewritten) {
                rewritten.replaceSubrange(swiftRange, with: url.path)
            }
        }
        return (rewritten, attachments.reversed())
    }

    private static func isMediaOrDocumentAttachment(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image)
            || type.conforms(to: .movie)
            || type.conforms(to: .audio)
            || type.conforms(to: .pdf)
    }

    static func readPipedStdinIfAvailable() -> String? {
        guard isatty(STDIN_FILENO) == 0 else { return nil }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
