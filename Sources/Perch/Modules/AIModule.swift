import SwiftUI

struct ChatMessage: Identifiable, Equatable, Codable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    var text: String
    /// Attached clipboard / selected text, sent along with the question.
    var context: String? = nil
    var contextLabel: String? = nil

    /// What the model sees: the question plus any attached context.
    var apiText: String {
        guard let context else { return text }
        return "\(text)\n\n<\(contextLabel ?? "context")>\n\(context)\n</\(contextLabel ?? "context")>"
    }
}

struct Conversation: Identifiable, Codable, Equatable {
    var id = UUID()
    var updated = Date()
    var messages: [ChatMessage]

    var title: String {
        let first = messages.first { $0.role == .user }?.text ?? "Conversation"
        return String(first.split(whereSeparator: \.isNewline).first ?? "").prefix(48).description
    }
}

/// Text attached to the next question.
struct AIAttachment: Equatable {
    enum Kind: String { case clipboard, selection }
    let kind: Kind
    let text: String

    var label: String { kind == .clipboard ? "Clipboard" : "Selection" }
}

enum AIProvider: String, CaseIterable, Identifiable {
    case opencodeGo = "opencode-go"
    case anthropic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .opencodeGo: return "OpenCode Go"
        case .anthropic: return "Anthropic"
        }
    }

    var keychainAccount: String {
        switch self {
        case .opencodeGo: return "opencode-go-api-key"
        case .anthropic: return "anthropic-api-key"
        }
    }

    var keyPlaceholder: String {
        switch self {
        case .opencodeGo: return "OpenCode API key"
        case .anthropic: return "Anthropic API key (sk-ant-…)"
        }
    }

    var keyHelp: String {
        switch self {
        case .opencodeGo:
            return "Use a personal API key from opencode.ai/console on a workspace with Go. DeepSeek models need Regions → Global under Settings › Privacy."
        case .anthropic:
            return "Get a key at console.anthropic.com."
        }
    }

    var models: [(id: String, name: String)] {
        switch self {
        case .opencodeGo:
            return [
                ("deepseek-v4.1-flash", "DeepSeek V4.1 Flash"),
            ]
        case .anthropic:
            return [
                ("claude-haiku-5-5", "Claude Haiku 5.5 (fastest)"),
                ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
                ("claude-opus-5-5", "Claude Opus 5.5 (smartest)"),
            ]
        }
    }

    var modelPrefKey: String { "ai.model.\(rawValue)" }

    static var current: AIProvider {
        AIProvider(rawValue: UserDefaults.standard.string(forKey: Prefs.aiProvider) ?? "") ?? .opencodeGo
    }

    var selectedModel: String {
        let saved = UserDefaults.standard.string(forKey: modelPrefKey)
        return models.first { $0.id == saved }?.id ?? models[0].id
    }

    var selectedModelName: String { models.first { $0.id == selectedModel }?.name ?? selectedModel }
}

/// Quick AI prompt. Streams from OpenCode Go (OpenAI-compatible chat
/// completions) or the Anthropic Messages API. Keys live in SecretStore.
@MainActor
final class AIModule: IslandModule {
    private static let systemPrompt = "You are a quick assistant living in a small popover at the top of a Mac screen. Be brief and direct. Use short Markdown (bold, inline code, short lists) only when it helps, and put any code in fenced code blocks. If the user attaches <clipboard> or <selection> text, it's what they're asking about."
    private static let maxHistory = 30

    @Published var input = ""
    @Published private(set) var messages: [ChatMessage] = []
    @Published var attachment: AIAttachment?
    /// Past conversations, newest first (current one included once it has an answer).
    @Published private(set) var history: [Conversation] = []
    private var conversationID = UUID()
    @Published private(set) var isStreaming = false
    @Published private(set) var isReasoning = false
    @Published private(set) var error: String?
    /// Providers that have a key saved.
    @Published private(set) var providersWithKey: Set<AIProvider> = []

    private var task: Task<Void, Never>?
    /// One ID per conversation; OpenCode Go uses it for routing and prompt caching.
    private var sessionID = UUID().uuidString

    init() { super.init(id: "ai", name: "Ask AI", icon: "sparkles", basePriority: 70) }

    override var expandedHeight: CGFloat { 220 }
    override var isLive: Bool { isFlashing || isStreaming }

    var provider: AIProvider { AIProvider.current }
    var hasKey: Bool { providersWithKey.contains(provider) }

    override func start() {
        loadHistory()
        reloadKeys()
        NotificationCenter.default.addObserver(forName: .perchAPIKeyChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadKeys() }
        }
    }

    private func reloadKeys() {
        providersWithKey = Set(AIProvider.allCases.filter { SecretStore.get($0.keychainAccount) != nil })
    }

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        let provider = self.provider
        guard let key = SecretStore.get(provider.keychainAccount) else {
            reloadKeys()
            return
        }
        input = ""
        error = nil
        messages.append(ChatMessage(role: .user, text: text,
                                    context: attachment?.text, contextLabel: attachment?.kind.rawValue))
        attachment = nil
        messages.append(ChatMessage(role: .assistant, text: ""))
        isStreaming = true
        let startedIn = conversationID
        task = Task {
            let request = makeRequest(provider: provider, apiKey: key)
            await stream(request, provider: provider)
            // Switched to another chat while this answer was running (newChat/open
            // already cleaned up and saved): don't touch the chat now on screen.
            guard conversationID == startedIn else { return }
            isStreaming = false
            isReasoning = false
            dropEmptyTrailingAnswer()
            saveCurrent()
            if !isTabVisible, error == nil {
                ToastModule.log("sparkles", "Answer ready", messages.last { $0.role == .user }?.text)
                if !ToastModule.isQuiet { flash(for: 5) }
            }
        }
    }

    func stop() { task?.cancel() }

    /// Starts a fresh conversation; the previous one stays in history.
    /// An answer that never produced text (stopped while thinking) must not be
    /// kept: it shows as a stuck "…" and Anthropic rejects empty assistant turns.
    private func dropEmptyTrailingAnswer() {
        if messages.last?.role == .assistant, messages.last?.text.isEmpty == true { messages.removeLast() }
    }

    /// Stops a running answer and resets the streaming state right away.
    private func stopForSwitch() {
        stop()
        isStreaming = false
        isReasoning = false
        dropEmptyTrailingAnswer()
    }

    func newChat() {
        stopForSwitch()
        saveCurrent()
        messages.removeAll()
        attachment = nil
        error = nil
        conversationID = UUID()
        sessionID = UUID().uuidString
    }

    func open(_ conversation: Conversation) {
        stopForSwitch()
        saveCurrent()
        messages = conversation.messages
        conversationID = conversation.id
        sessionID = UUID().uuidString
        error = nil
    }

    func clearHistory() {
        history.removeAll()
        persistHistory()
    }

    func copyLastAnswer() {
        guard let answer = messages.last(where: { $0.role == .assistant })?.text else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(answer, forType: .string)
    }

    // MARK: Attachments

    /// Attach the clipboard's text to the next question.
    func attachClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        attachment = AIAttachment(kind: .clipboard, text: String(text.prefix(20_000)))
    }

    /// Text selected in the frontmost app, read through Accessibility.
    /// Must be called before Perch activates (the selection belongs to the other app).
    func captureSelection() {
        guard AXIsProcessTrusted(),
              let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused else { return }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = (selected as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return }
        attachment = AIAttachment(kind: .selection, text: String(text.prefix(20_000)))
    }

    // MARK: History

    private static var historyURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Perch", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("conversations.json")
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: Self.historyURL),
              let saved = try? JSONDecoder().decode([Conversation].self, from: data) else { return }
        history = saved
    }

    private func saveCurrent() {
        guard messages.contains(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return }
        history.removeAll { $0.id == conversationID }
        history.insert(Conversation(id: conversationID, updated: Date(), messages: messages), at: 0)
        if history.count > Self.maxHistory { history.removeLast(history.count - Self.maxHistory) }
        persistHistory()
    }

    private func persistHistory() {
        if let data = try? JSONEncoder().encode(history) {
            try? data.write(to: Self.historyURL, options: .atomic)
        }
    }

    // MARK: Requests

    private func makeRequest(provider: AIProvider, apiKey: String) -> URLRequest {
        let history = messages.dropLast().map { ["role": $0.role.rawValue, "content": $0.apiText] }
        var request: URLRequest
        var body: [String: Any]

        switch provider {
        case .opencodeGo:
            request = URLRequest(url: URL(string: "https://opencode.ai/inference/go/openai/v1/chat/completions")!)
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.setValue(sessionID, forHTTPHeaderField: "x-opencode-session")
            body = [
                "model": provider.selectedModel,
                "max_tokens": 4096, // reasoning models spend part of this thinking
                "stream": true,
                "messages": [["role": "system", "content": Self.systemPrompt]] + history,
                "reasoning_effort": "low", // quick answers: keep thinking short
            ]
        case .anthropic:
            request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
            body = [
                "model": provider.selectedModel,
                "max_tokens": 1024,
                "stream": true,
                "system": Self.systemPrompt,
                "messages": history,
            ]
        }

        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("Perch/0.1 (macOS island)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 90
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return request
    }

    /// Reads a Server-Sent Events stream and appends text deltas.
    private func stream(_ request: URLRequest, provider: AIProvider) async {
        do {
            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status != 200 {
                var raw = ""
                for try await line in bytes.lines { raw += line }
                error = Self.apiErrorMessage(raw) ?? "Request failed (HTTP \(status))"
                if status == 401 { error = "\(provider.displayName) rejected the API key. Check it in Settings." }
                return
            }
            for try await line in bytes.lines {
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let json = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                if let message = (json["error"] as? [String: Any])?["message"] as? String {
                    error = message
                    continue
                }
                switch provider {
                case .opencodeGo:
                    guard let delta = (json["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any] else { continue }
                    if let reasoning = delta["reasoning_content"] as? String, !reasoning.isEmpty { isReasoning = true }
                    if let text = delta["content"] as? String, !text.isEmpty { append(text) }
                case .anthropic:
                    if json["type"] as? String == "content_block_delta",
                       let text = (json["delta"] as? [String: Any])?["text"] as? String {
                        append(text)
                    }
                }
            }
        } catch is CancellationError {
        } catch let urlError as URLError where urlError.code == .cancelled {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func append(_ text: String) {
        isReasoning = false
        guard !messages.isEmpty else { return }
        messages[messages.count - 1].text += text
    }

    private static func apiErrorMessage(_ raw: String) -> String? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
              let err = json["error"] as? [String: Any] else { return nil }
        return err["message"] as? String
    }

    override func compactLeading() -> AnyView {
        AnyView(
            HStack(spacing: 6) {
                Image(systemName: "sparkles").foregroundStyle(.orange)
                Text(isStreaming ? (isReasoning ? "Thinking…" : "Answering…") : "Answer ready").foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))
        )
    }

    override func compactTrailing() -> AnyView {
        AnyView(Group {
            if isStreaming { Spinner().frame(width: 11, height: 11) }
            else { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.green) }
        })
    }

    override func expanded() -> AnyView { AnyView(AIExpanded(module: self)) }
}

private struct AIExpanded: View {
    @ObservedObject var module: AIModule
    @EnvironmentObject var controller: IslandController
    @FocusState private var focused: Bool

    var body: some View {
        if !module.hasKey {
            VStack(spacing: 10) {
                Image(systemName: "key.fill").font(.system(size: 20)).foregroundStyle(.orange)
                Text("Add your \(module.provider.displayName) API key in Settings to ask \(module.provider.selectedModelName) from anywhere with ⌥Space.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Open Settings") { NotificationCenter.default.post(name: .perchOpenSettings, object: nil) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 8) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            if module.messages.isEmpty {
                                Text("↩ send · esc close")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.tertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 6)
                            }
                            ForEach(module.messages) { MessageRow(message: $0, isReasoning: module.isReasoning) }
                            if let error = module.error {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.red)
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                    }
                    .onChange(of: module.messages) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                }

                if let attachment = module.attachment {
                    AttachmentChip(attachment: attachment) { withAnimation(Motion.fade) { module.attachment = nil } }
                        .transition(.opacity)
                }

                HStack(spacing: 6) {
                    TextField("Ask...", text: $module.input, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .lineLimit(1...3)
                        .focused($focused)
                        .onSubmit { module.send() }
                        .simultaneousGesture(TapGesture().onEnded {
                            controller.activateForTyping()
                            focused = true
                        })
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.09)))
                    IslandButton(icon: "paperclip", size: 10) {
                        withAnimation(Motion.fade) { module.attachClipboard() }
                    }
                    .help("Attach clipboard")
                    if module.isStreaming {
                        IslandButton(icon: "stop.fill", size: 11) { module.stop() }
                    } else {
                        IslandButton(icon: "arrow.up", size: 12, prominent: !module.input.isEmpty) { module.send() }
                            .disabled(module.input.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                    if module.messages.contains(where: { $0.role == .assistant }) {
                        CopyButton(size: 10) { module.copyLastAnswer() }
                            .help("Copy last answer")
                    }
                    HistoryMenu(module: module)
                    if !module.messages.isEmpty {
                        IslandButton(icon: "square.and.pencil", size: 10) { module.newChat() }
                            .help("New chat")
                    }
                }
            }
            .padding(.bottom, 2)
            .animation(Motion.fade, value: module.attachment)
            .onAppear {
                if controller.wantsAIFocus {
                    controller.wantsAIFocus = false
                    DispatchQueue.main.async { focused = true }
                }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused { controller.holdOpen = true }
            }
        }
    }
}

private struct AttachmentChip: View {
    let attachment: AIAttachment
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: attachment.kind == .clipboard ? "doc.on.clipboard" : "text.cursor")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.orange)
            Text(attachment.label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
            Text(attachment.text.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
            Spacer(minLength: 4)
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.white.opacity(0.5))
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(.orange.opacity(0.12)))
    }
}

private struct HistoryMenu: View {
    @ObservedObject var module: AIModule

    var body: some View {
        Menu {
            if module.history.isEmpty {
                Text("No past conversations")
            } else {
                ForEach(module.history) { conversation in
                    Button("\(conversation.title) — \(conversation.updated.formatted(.relative(presentation: .named)))") {
                        module.open(conversation)
                    }
                }
                Divider()
                Button("Clear History", role: .destructive) { module.clearHistory() }
            }
        } label: {
            Image(systemName: "clock.arrow.circlepath")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 23, height: 23)
                .background(Circle().fill(.white.opacity(0.1)))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Past conversations")
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let isReasoning: Bool

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(message.text)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 12).fill(.blue.opacity(0.55)))
                        .textSelection(.enabled)
                    if let label = message.contextLabel {
                        Label("with \(label)", systemImage: "paperclip")
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.4))
                    }
                }
            }
        } else if message.text.isEmpty {
            Text(isReasoning ? "Thinking…" : "…")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(Self.segments(of: message.text).enumerated()), id: \.offset) { _, segment in
                    switch segment {
                    case .text(let text):
                        Text(Self.markdown(text))
                            .font(.system(size: 12.5))
                            .foregroundStyle(.white.opacity(0.92))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .code(let language, let code):
                        CodeBlock(language: language, code: code)
                    }
                }
            }
        }
    }

    enum Segment { case text(String), code(language: String, code: String) }

    /// Splits text on ``` fences. An unclosed fence (still streaming) is code.
    static func segments(of text: String) -> [Segment] {
        var result: [Segment] = []
        let parts = text.components(separatedBy: "```")
        for (index, part) in parts.enumerated() {
            if index % 2 == 0 {
                let trimmed = part.trimmingCharacters(in: .newlines)
                if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty { result.append(.text(trimmed)) }
            } else {
                var lines = part.components(separatedBy: "\n")
                let language = lines.first?.trimmingCharacters(in: .whitespaces) ?? ""
                lines.removeFirst()
                let code = lines.joined(separator: "\n").trimmingCharacters(in: .newlines)
                result.append(.code(language: language, code: code))
            }
        }
        return result
    }

    static func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct CodeBlock: View {
    let language: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                Spacer()
                CopyButton(size: 9, label: "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.white.opacity(0.05))

            ScrollView(.horizontal, showsIndicators: false) {
                Text(code)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.9))
                    .textSelection(.enabled)
                    .padding(10)
            }
        }
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(0.06)))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.white.opacity(0.08)))
    }
}
