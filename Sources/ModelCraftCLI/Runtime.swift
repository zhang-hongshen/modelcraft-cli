import AppKit
import Darwin
import Foundation
import ModelCraftKit
import class ModelCraftKit.Thread
import SwiftData
import UniformTypeIdentifiers

enum PermissionLevel: String, CaseIterable {
    case ask = "ask"
    case auto = "auto"
    case fullAccess = "full-access"

    init?(argument: String) {
        switch argument.lowercased() {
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

    init(kitMode: ToolPermissionMode) {
        switch kitMode {
        case .ask: self = .ask
        case .auto: self = .auto
        case .fullAccess: self = .fullAccess
        }
    }

    var kitMode: ToolPermissionMode {
        switch self {
        case .ask: .ask
        case .auto: .auto
        case .fullAccess: .fullAccess
        }
    }

    var label: String { rawValue }

    var summary: String {
        switch self {
        case .ask: "Prompt for approval before edits or commands"
        case .auto: "Edit inside workspace automatically; ask for sensitive actions"
        case .fullAccess: "Run tools without asking for approval"
        }
    }

    var next: PermissionLevel {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .auto }
        return all[(index + 1) % all.count]
    }
}

enum StatusLineItem: String, CaseIterable {
    case currentDir = "current-dir"
    case permission = "permission"
    case model = "model"
    case contextUsed = "context-used"
    case gitBranch = "git-branch"
    case contextRemaining = "context-remaining"
    case contextWindow = "context-window"
    case threadName = "thread-name"

    static let defaultItems: [StatusLineItem] = [
        .currentDir,
        .permission,
        .model,
        .contextUsed,
    ]

    var label: String { rawValue }

    var description: String {
        switch self {
        case .model: "Active local model"
        case .permission: "Current permission level"
        case .currentDir: "Working directory"
        case .gitBranch: "Current Git branch (hidden outside Git repos)"
        case .contextRemaining: "Remaining context window percentage"
        case .contextUsed: "Used context window percentage"
        case .contextWindow: "Model context window size"
        case .threadName: "Current thread title or ID"
        }
    }
}

struct PastedAttachment {
    let placeholder: String
    let url: URL
}

enum ClipboardPasteResult {
    case attachments([PastedAttachment])
    case text(String)
    case empty
}

struct CLIInterruptedError: Error {}

enum CLIError: LocalizedError {
    case noInstalledModels
    case modelNotFound(String, available: [String])
    case threadNotFound(String)
    case invalidDirectory(String)

    var errorDescription: String? {
        switch self {
        case .noInstalledModels:
            return "No compatible local models installed. Run `/model search <query>` and `/model pull <org/model-id>`."
        case .modelNotFound(let query, let available):
            let list = available.map { "  - \($0)" }.joined(separator: "\n")
            return "Model '\(query)' not found.\nInstalled models:\n\(list)"
        case .threadNotFound(let query):
            return "No thread matching '\(query)'."
        case .invalidDirectory(let path):
            return "Directory does not exist: \(path)"
        }
    }
}

@MainActor
enum CLIRuntime {
    private static let defaultModelKey = "cliDefaultModelID"
    private static let statusLineItemsKey = "cliStatusLineItems"
    private static var bootstrapped = false

    static func bootstrap(storeURL: URL? = nil) throws {
        guard !bootstrapped else { return }
        bootstrapped = true

        if let storeURL {
            ModelContainer.configureShared(url: storeURL)
        } else {
            ModelContainer.configureShared(isStoredInMemoryOnly: false)
        }

        URL.moveLegacyAppSupportDirectory()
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

    static var statusLineItems: [StatusLineItem] {
        get {
            guard let raw = UserDefaults.modelCraft.stringArray(forKey: statusLineItemsKey) else {
                return StatusLineItem.defaultItems
            }
            return raw.compactMap(StatusLineItem.init(rawValue:))
        }
        set {
            UserDefaults.modelCraft.set(newValue.map(\.rawValue), forKey: statusLineItemsKey)
        }
    }

    static func resetStatusLineItems() {
        UserDefaults.modelCraft.removeObject(forKey: statusLineItemsKey)
    }

    static func loadModelStore() async -> LocalModelStore {
        let store = LocalModelStore()
        await store.reload()
        return store
    }

    static func resolveOptionalModel(in store: LocalModelStore) -> LocalModel? {
        let models = store.models
        guard !models.isEmpty else { return nil }
        if let saved = defaultModelID,
           let match = models.first(where: { $0.id == saved }) {
            return match
        }
        return models[0]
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

    static func findThread(prefix: String, project: Project) throws -> Thread {
        let needle = prefix.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let scoped = try fetchThreads(project: project)
        if let match = matchThread(needle: needle, in: scoped) {
            return match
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

    static func abbreviatedPath(_ url: URL) -> String {
        let path = url.path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home {
            return "~"
        }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    /// Reads the macOS clipboard for `Ctrl+V` pasting: returns media/document attachments
    /// (with `[IMAGE #N]` / `[VIDEO #N]` / `[AUDIO #N]` / `[PDF #N]` placeholders) or plain text.
    static func readClipboardPaste(
        existingCounts: inout [String: Int]
    ) -> ClipboardPasteResult {
        let pasteboard = NSPasteboard.general

        // 1. Check copied file URLs first (Finder copy).
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty {
            var attachments: [PastedAttachment] = []
            var nonMediaPaths: [String] = []
            for rawURL in urls {
                let url = rawURL.standardizedFileURL
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
                if !isDir.boolValue, let kind = attachmentKindLabel(for: url) {
                    let nextNumber = (existingCounts[kind] ?? 0) + 1
                    existingCounts[kind] = nextNumber
                    attachments.append(PastedAttachment(placeholder: "[\(kind) #\(nextNumber)]", url: url))
                } else {
                    nonMediaPaths.append(url.path)
                }
            }
            if !attachments.isEmpty {
                return .attachments(attachments)
            }
            if !nonMediaPaths.isEmpty {
                return .text(nonMediaPaths.joined(separator: " "))
            }
        }

        // 2. Check raw image data (e.g. screenshot or copied image from browser/Preview).
        if let imageURL = saveClipboardImageIfPresent(from: pasteboard) {
            let kind = "IMAGE"
            let nextNumber = (existingCounts[kind] ?? 0) + 1
            existingCounts[kind] = nextNumber
            return .attachments([
                PastedAttachment(placeholder: "[\(kind) #\(nextNumber)]", url: imageURL),
            ])
        }

        // 3. Fallback to plain text.
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            let singleLine = text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
            return .text(singleLine)
        }

        return .empty
    }

    static func attachmentKindLabel(for url: URL) -> String? {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return nil }
        if type.conforms(to: .image) { return "IMAGE" }
        if type.conforms(to: .movie) { return "VIDEO" }
        if type.conforms(to: .audio) { return "AUDIO" }
        if type.conforms(to: .pdf) { return "PDF" }
        return nil
    }

    private static func saveClipboardImageIfPresent(from pasteboard: NSPasteboard) -> URL? {
        let pngData: Data?
        if let directPNG = pasteboard.data(forType: .png) {
            pngData = directPNG
        } else if let tiffData = pasteboard.data(forType: .tiff),
                  let rep = NSBitmapImageRep(data: tiffData) {
            pngData = rep.representation(using: .png, properties: [:])
        } else {
            pngData = nil
        }

        guard let pngData, !pngData.isEmpty else { return nil }
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("modelcraft-cli-paste", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent("paste-\(UUID().uuidString.prefix(8)).png")
        do {
            try pngData.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    /// Resolves Codex-style `$skill-name` tokens in a prompt and injects the matching
    /// `SKILL.md` content blocks into the turn prompt.
    static func resolveSkillMentions(from prompt: String) -> (prompt: String, activatedSkills: [String]) {
        SkillManager.shared.loadSkills()
        let skills = SkillManager.shared.skills
        guard !skills.isEmpty else { return (prompt, []) }

        let pattern = #"(?:^|(?<=\s))\$([A-Za-z0-9._-]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return (prompt, [])
        }
        let nsPrompt = prompt as NSString
        let matches = regex.matches(in: prompt, range: NSRange(location: 0, length: nsPrompt.length))
        guard !matches.isEmpty else { return (prompt, []) }

        var canonicalByLower: [String: String] = [:]
        for key in skills.keys {
            canonicalByLower[key.lowercased()] = key
        }

        var seen: Set<String> = []
        var activatedNames: [String] = []
        var activatedBlocks: [String] = []
        for match in matches {
            let rawName = nsPrompt.substring(with: match.range(at: 1))
            guard let canonicalName = canonicalByLower[rawName.lowercased()],
                  seen.insert(canonicalName).inserted,
                  let content = SkillManager.shared.activateSkill(name: canonicalName) else {
                continue
            }
            activatedNames.append(canonicalName)
            activatedBlocks.append(content)
        }

        guard !activatedBlocks.isEmpty else {
            return (prompt, [])
        }

        let combined = activatedBlocks.joined(separator: "\n\n") + "\n\n" + prompt
        return (combined, activatedNames)
    }

    static func readPipedStdinIfAvailable() -> String? {
        guard isatty(STDIN_FILENO) == 0 else { return nil }
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty else { return nil }
        let text = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static func withSIGINT<T>(
        onInterrupt: @escaping @MainActor () -> Void,
        operation: () async throws -> T
    ) async rethrows -> T {
        let previousHandler = signal(SIGINT, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        source.setEventHandler {
            Task { @MainActor in
                onInterrupt()
            }
        }
        source.resume()
        defer {
            source.cancel()
            signal(SIGINT, previousHandler)
        }
        return try await operation()
    }

    static func runInterruptible<T>(
        onInterrupt: (@MainActor () -> Void)? = nil,
        operation: @escaping @MainActor () async throws -> T
    ) async throws -> T {
        var interrupted = false
        let task = Task { @MainActor in
            try await operation()
        }
        return try await withSIGINT(onInterrupt: {
            interrupted = true
            task.cancel()
            onInterrupt?()
        }) {
            do {
                let value = try await task.value
                if interrupted {
                    throw CLIInterruptedError()
                }
                return value
            } catch {
                if interrupted {
                    throw CLIInterruptedError()
                }
                throw error
            }
        }
    }

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
