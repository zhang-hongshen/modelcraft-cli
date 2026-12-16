import Foundation
import MLXLMCommon
import ModelCraftKit
import class ModelCraftKit.Message
import class ModelCraftKit.Thread

@MainActor
final class TurnExecutor {
    let threadService: ThreadService
    let workingDirectory: URL

    private var activePatchArgument: String?
    private var interactionTask: Task<Void, Never>?

    init(
        permissionLevel: PermissionLevel,
        workingDirectory: URL
    ) {
        self.threadService = ThreadService(isUnattended: false)
        self.threadService.permissionModeOverride = permissionLevel.kitMode
        self.workingDirectory = workingDirectory
    }

    var permissionLevel: PermissionLevel {
        get { PermissionLevel(kitMode: threadService.permissionModeOverride ?? .auto) }
        set { threadService.permissionModeOverride = newValue.kitMode }
    }

    var additionalWorkingDirectories: [URL] {
        get { threadService.additionalWorkingDirectories }
        set { threadService.additionalWorkingDirectories = newValue }
    }

    func execute(
        model: LocalModel,
        thread: Thread,
        prompt: String,
        attachments: [URL] = [],
        statusLineProvider: (@MainActor () -> String)? = nil,
        onCyclePermission: (@MainActor () -> Void)? = nil
    ) async throws -> (text: String, attachments: [PastedAttachment]) {
        let message = Message(role: .user, content: prompt)
        if !attachments.isEmpty {
            message.addFiles(attachments)
        }
        return try await run(
            model: model,
            thread: thread,
            initialMessage: message,
            statusLineProvider: statusLineProvider,
            onCyclePermission: onCyclePermission
        )
    }

    private func run(
        model: LocalModel,
        thread: Thread,
        initialMessage: Message,
        statusLineProvider: (@MainActor () -> String)?,
        onCyclePermission: (@MainActor () -> Void)?
    ) async throws -> (text: String, attachments: [PastedAttachment]) {
        let renderer = TerminalRenderer()
        renderer.resetTurnState()

        var interruptedByUser = false
        var queuedMeta: [(message: Message, rawText: String, attachments: [PastedAttachment])] = []

        func triggerInterrupt() {
            interruptedByUser = true
            for queued in threadService.queuedMessages {
                threadService.removeQueuedMessage(queued)
            }
            queuedMeta.removeAll()
            interactionTask?.cancel()
            Task { @MainActor in
                await threadService.stopGenerating(thread: thread)
            }
        }

        let dock: LiveTurnComposer?
        if let statusLineProvider {
            let composer = LiveTurnComposer(
                placeholder: "Ask Anything.",
                statusLineProvider: statusLineProvider,
                queuedPreviewsProvider: {
                    let activeIDs = Set(self.threadService.queuedMessages.map(\.id))
                    return queuedMeta
                        .filter { activeIDs.contains($0.message.id) }
                        .map(\.rawText)
                },
                onQueueMessage: { rawText, pastedAttachments in
                    let (resolvedPrompt, _) = CLIRuntime.resolveSkillMentions(from: rawText)
                    let queued = Message(role: .user, content: resolvedPrompt)
                    if !pastedAttachments.isEmpty {
                        queued.addFiles(pastedAttachments.map(\.url))
                    }
                    queuedMeta.append((message: queued, rawText: rawText, attachments: pastedAttachments))
                    self.threadService.enqueue(queued)
                },
                onPopLastQueued: {
                    let activeIDs = Set(self.threadService.queuedMessages.map(\.id))
                    while let last = queuedMeta.last, !activeIDs.contains(last.message.id) {
                        queuedMeta.removeLast()
                    }
                    guard let last = queuedMeta.popLast() else { return nil }
                    self.threadService.removeQueuedMessage(last.message)
                    return (last.rawText, last.attachments)
                },
                onCyclePermission: {
                    onCyclePermission?()
                },
                onInterrupt: {
                    triggerInterrupt()
                }
            )
            composer.start()
            if composer.isActive {
                dock = composer
                renderer.outputHandler = { chunk in
                    composer.appendOutput(chunk)
                }
                renderer.statusHandler = { status in
                    composer.setStatus(status)
                }
            } else {
                dock = nil
            }
        } else {
            dock = nil
        }

        func flushConsumedQueuedMessages() {
            let remainingIDs = Set(threadService.queuedMessages.map(\.id))
            var consumed: [(message: Message, rawText: String, attachments: [PastedAttachment])] = []
            queuedMeta.removeAll { entry in
                if !remainingIDs.contains(entry.message.id) {
                    consumed.append(entry)
                    return true
                }
                return false
            }
            guard !consumed.isEmpty else { return }
            renderer.handleAssistantFinished()
            for entry in consumed {
                let line = "\n \(ANSI.rgb("›", 235, 72, 42, bold: true)) \(ANSI.bold(entry.rawText))\n"
                if let dock {
                    dock.appendOutput(line)
                } else if let data = line.data(using: .utf8) {
                    FileHandle.standardOutput.write(data)
                }
            }
            dock?.refreshDock()
        }

        threadService.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .assistantChunk(let chunk):
                flushConsumedQueuedMessages()
                renderer.handleAssistantChunk(chunk)
            case .assistantFinished:
                renderer.handleAssistantFinished()
            case .toolStarted(let call):
                flushConsumedQueuedMessages()
                if call.function.name == ToolNames.applyPatch {
                    self.activePatchArgument = call.function.arguments["patch"]?.stringValue
                } else {
                    self.activePatchArgument = nil
                }
                renderer.handleToolStarted(call)
            case .toolProgress(let toolName, let description):
                renderer.handleToolProgress(toolName: toolName, description: description)
            case .toolFinished(let call, let result):
                self.activePatchArgument = nil
                renderer.handleToolFinished(call, result: result)
            case .contextCompacting(let isCompacting):
                renderer.handleCompacting(isCompacting)
            case .tokenCountUpdated:
                flushConsumedQueuedMessages()
                dock?.refreshDock()
            }
        }

        threadService.interactionCoordinator.onPendingInteraction = { [weak self] interaction in
            guard let self else { return }
            self.interactionTask?.cancel()
            let patch = self.activePatchArgument
            let cwd = self.workingDirectory
            self.interactionTask = Task { @MainActor in
                await dock?.suspend()
                defer {
                    if !Task.isCancelled && !interruptedByUser {
                        dock?.resume()
                    }
                }
                switch interaction {
                case .approval(let pending):
                    let decision = await InteractivePrompt.askApproval(
                        pending.request,
                        rawPatch: pending.request.toolName == ToolNames.applyPatch ? patch : nil
                    )
                    guard !Task.isCancelled else { return }
                    self.threadService.interactionCoordinator.resolveApproval(decision)

                case .userInput(let pending):
                    let answers = await InteractivePrompt.askUserInput(
                        pending.request,
                        workingDirectory: cwd
                    )
                    guard !Task.isCancelled else { return }
                    self.threadService.interactionCoordinator.submitUserInput(answers)
                }
            }
        }

        defer {
            interactionTask?.cancel()
            interactionTask = nil
            threadService.onEvent = nil
            threadService.interactionCoordinator.onPendingInteraction = nil
        }

        do {
            try await CLIRuntime.withSIGINT(onInterrupt: {
                triggerInterrupt()
            }) {
                try await self.threadService.sendMessage(
                    model: model,
                    thread: thread,
                    message: initialMessage
                )
                flushConsumedQueuedMessages()

                // Drain any message queued right as the primary run completed.
                while !interruptedByUser, let nextQueued = self.threadService.queuedMessages.first {
                    self.threadService.removeQueuedMessage(nextQueued)
                    if let idx = queuedMeta.firstIndex(where: { $0.message.id == nextQueued.id }) {
                        let meta = queuedMeta.remove(at: idx)
                        renderer.handleAssistantFinished()
                        let line = "\n \(ANSI.rgb("›", 235, 72, 42, bold: true)) \(ANSI.bold(meta.rawText))\n"
                        if let dock {
                            dock.appendOutput(line)
                        } else if let data = line.data(using: .utf8) {
                            FileHandle.standardOutput.write(data)
                        }
                        dock?.refreshDock()
                    }
                    renderer.resetTurnState()
                    try await self.threadService.sendMessage(
                        model: model,
                        thread: thread,
                        message: nextQueued
                    )
                    flushConsumedQueuedMessages()
                }
            }
            renderer.handleAssistantFinished()
            return await dock?.stop() ?? ("", [])
        } catch where interruptedByUser {
            renderer.handleAssistantFinished()
            let draft = await dock?.stop() ?? ("", [])
            let notice = "\n\(ANSI.yellow("Interrupted."))\n"
            if let data = notice.data(using: .utf8) {
                FileHandle.standardError.write(data)
            }
            return draft
        } catch {
            renderer.handleAssistantFinished()
            _ = await dock?.stop()
            throw error
        }
    }
}
