import Darwin
import Foundation
import MLXLMCommon
import ModelCraftKit
import class ModelCraftKit.Thread

@MainActor
final class TurnExecutor {
    struct ToolCallSummary: Encodable {
        let name: String
        let headline: String
        let isError: Bool
        let output: String
    }

    struct JSONTurnSummary: Encodable {
        let threadID: String
        let model: String
        let result: String
        let thinking: String?
        let tokenCount: Int
        let toolCalls: [ToolCallSummary]

        enum CodingKeys: String, CodingKey {
            case threadID = "thread_id"
            case model
            case result
            case thinking
            case tokenCount = "token_count"
            case toolCalls = "tool_calls"
        }
    }

    let threadService: ThreadService
    let workingDirectory: URL
    let outputFormat: OutputFormat
    let isPrintMode: Bool
    var showThinking: Bool

    private var activePatchArgument: String?
    private var interactionTask: Task<Void, Never>?

    init(
        isUnattended: Bool,
        permissionMode: ToolPermissionMode,
        workingDirectory: URL,
        outputFormat: OutputFormat,
        isPrintMode: Bool,
        showThinking: Bool
    ) {
        self.threadService = ThreadService(isUnattended: isUnattended)
        self.threadService.permissionModeOverride = permissionMode
        self.workingDirectory = workingDirectory
        self.outputFormat = outputFormat
        self.isPrintMode = isPrintMode
        self.showThinking = showThinking
    }

    var permissionMode: ToolPermissionMode {
        get { threadService.permissionModeOverride ?? .auto }
        set { threadService.permissionModeOverride = newValue }
    }

    func execute(
        model: LocalModel,
        thread: Thread,
        prompt: String,
        attachments: [URL] = []
    ) async throws {
        let message = Message(role: .user, content: prompt)
        if !attachments.isEmpty {
            message.addFiles(attachments)
        }
        try await run(model: model, thread: thread) {
            try await self.threadService.sendMessage(model: model, thread: thread, message: message)
        }
    }

    func resend(model: LocalModel, thread: Thread, message: Message) async throws {
        try await run(model: model, thread: thread) {
            try await self.threadService.resendMessage(model: model, thread: thread, message: message)
        }
    }

    private func run(
        model: LocalModel,
        thread: Thread,
        operation: @escaping @MainActor () async throws -> Void
    ) async throws {
        let renderer = TerminalRenderer(showThinking: showThinking, isPrintMode: isPrintMode)
        renderer.resetTurnState()

        var collectedAssistantText = ""
        var collectedToolCalls: [ToolCallSummary] = []
        var latestTokenCount = thread.tokenCount

        threadService.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .assistantChunk(let chunk):
                collectedAssistantText.append(chunk)
                switch self.outputFormat {
                case .text:
                    renderer.handleAssistantChunk(chunk)
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON(["type": "assistant_delta", "delta": chunk])
                }

            case .assistantFinished(let content):
                switch self.outputFormat {
                case .text:
                    renderer.handleAssistantFinished()
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON(["type": "assistant_message", "content": content])
                }

            case .toolStarted(let call):
                if call.function.name == ToolNames.applyPatch {
                    self.activePatchArgument = call.function.arguments["patch"]?.stringValue
                } else {
                    self.activePatchArgument = nil
                }
                let headline = TerminalRenderer.toolHeadline(for: call)
                switch self.outputFormat {
                case .text:
                    renderer.handleToolStarted(call)
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON([
                        "type": "tool_start",
                        "tool": call.function.name,
                        "headline": headline,
                    ])
                }

            case .toolProgress(let toolName, let description):
                switch self.outputFormat {
                case .text:
                    renderer.handleToolProgress(toolName: toolName, description: description)
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON([
                        "type": "tool_progress",
                        "tool": toolName,
                        "description": description,
                    ])
                }

            case .toolFinished(let call, let result):
                self.activePatchArgument = nil
                let preview = TerminalRenderer.resultPreview(for: result)
                collectedToolCalls.append(ToolCallSummary(
                    name: call.function.name,
                    headline: TerminalRenderer.toolHeadline(for: call),
                    isError: result.isError,
                    output: preview
                ))
                switch self.outputFormat {
                case .text:
                    renderer.handleToolFinished(call, result: result)
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON([
                        "type": "tool_result",
                        "tool": call.function.name,
                        "is_error": result.isError,
                        "output": preview,
                    ])
                }

            case .contextCompacting(let isCompacting):
                switch self.outputFormat {
                case .text:
                    renderer.handleCompacting(isCompacting)
                case .json:
                    break
                case .streamJSON:
                    self.emitStreamJSON([
                        "type": "compacting",
                        "active": isCompacting,
                    ])
                }

            case .tokenCountUpdated(let count):
                latestTokenCount = count
                if self.outputFormat == .streamJSON {
                    self.emitStreamJSON(["type": "token_count", "tokens": count])
                }
            }
        }

        threadService.interactionCoordinator.onPendingInteraction = { [weak self] interaction in
            guard let self else { return }
            self.interactionTask?.cancel()
            let patch = self.activePatchArgument
            let cwd = self.workingDirectory
            self.interactionTask = Task { @MainActor in
                switch interaction {
                case .approval(let pending):
                    let decision = await InteractivePrompt.askApproval(
                        pending.request,
                        rawPatch: pending.request.toolName == ToolNames.applyPatch ? patch : nil
                    )
                    self.threadService.interactionCoordinator.resolveApproval(decision)

                case .userInput(let pending):
                    let answers = await InteractivePrompt.askUserInput(
                        pending.request,
                        workingDirectory: cwd
                    )
                    self.threadService.interactionCoordinator.submitUserInput(answers)
                }
            }
        }

        // Intercept Ctrl+C during generation to cancel the active turn cleanly.
        signal(SIGINT, SIG_IGN)
        let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        var interruptedByUser = false
        sigintSource.setEventHandler { [weak self] in
            guard let self else { return }
            interruptedByUser = true
            self.interactionTask?.cancel()
            Task { @MainActor in
                await self.threadService.stopGenerating(thread: thread)
            }
        }
        sigintSource.resume()

        defer {
            sigintSource.cancel()
            signal(SIGINT, SIG_DFL)
            interactionTask?.cancel()
            interactionTask = nil
            threadService.onEvent = nil
            threadService.interactionCoordinator.onPendingInteraction = nil
        }

        do {
            try await operation()
        } catch is CancellationError where interruptedByUser {
            if outputFormat == .text {
                renderer.handleAssistantFinished()
                let notice = "\n\(ANSI.yellow("Interrupted."))\n"
                if let data = notice.data(using: .utf8) {
                    FileHandle.standardError.write(data)
                }
            } else if outputFormat == .streamJSON {
                emitStreamJSON(["type": "interrupted"])
            }
            return
        } catch {
            if outputFormat == .streamJSON {
                emitStreamJSON(["type": "error", "message": error.localizedDescription])
            }
            throw error
        }

        let (finalAnswer, finalThinking) = Self.splitThinking(collectedAssistantText)
        switch outputFormat {
        case .text:
            break
        case .json:
            let summary = JSONTurnSummary(
                threadID: thread.id.uuidString,
                model: model.id,
                result: finalAnswer,
                thinking: finalThinking,
                tokenCount: latestTokenCount,
                toolCalls: collectedToolCalls
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(summary)
            FileHandle.standardOutput.write(data)
            FileHandle.standardOutput.write(Data("\n".utf8))
        case .streamJSON:
            emitStreamJSON([
                "type": "done",
                "thread_id": thread.id.uuidString,
                "model": model.id,
                "token_count": latestTokenCount,
            ])
        }
    }

    private func emitStreamJSON(_ payload: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(payload),
              var data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        else { return }
        data.append(contentsOf: "\n".utf8)
        FileHandle.standardOutput.write(data)
    }

    static func splitThinking(_ raw: String) -> (answer: String, thinking: String?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<think>"),
              let end = trimmed.range(of: "</think>") else {
            return (trimmed, nil)
        }
        let thoughtStart = trimmed.index(trimmed.startIndex, offsetBy: "<think>".count)
        let thought = String(trimmed[thoughtStart..<end.lowerBound])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = String(trimmed[end.upperBound...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (answer, thought.isEmpty ? nil : thought)
    }
}
