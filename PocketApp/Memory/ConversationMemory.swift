import Foundation
import Combine

struct ChatEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let role: String // "user", "assistant", "tool"
    let content: String
    let toolName: String?
    let imagePath: String?
    let timestamp: Date

    init(role: String, content: String, toolName: String? = nil, imagePath: String? = nil) {
        self.id = UUID()
        self.role = role
        self.content = content
        self.toolName = toolName
        self.imagePath = imagePath
        self.timestamp = Date()
    }
}

@MainActor
final class ConversationMemory: ObservableObject {
    @Published private(set) var entries: [ChatEntry] = []

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return dir.appendingPathComponent("pocket_memory.json")
    }

    init() {
        load()
    }

    func addUser(_ text: String, maxTurns: Int) {
        append(ChatEntry(role: "user", content: text), maxTurns: maxTurns)
    }

    func addAssistant(_ text: String, maxTurns: Int) {
        append(ChatEntry(role: "assistant", content: text), maxTurns: maxTurns)
    }

    func addToolLog(toolName: String, summary: String, maxTurns: Int, imagePath: String? = nil) {
        append(ChatEntry(role: "tool", content: summary, toolName: toolName, imagePath: imagePath), maxTurns: maxTurns)
    }

    func recentDialogueForLlm(maxTurns: Int) -> [ChatEntry] {
        let dialogue = entries.filter { $0.role == "user" || $0.role == "assistant" }
        let limit = max(1, maxTurns) * 2
        return Array(dialogue.suffix(limit))
    }

    func clear() {
        entries = []
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func append(_ entry: ChatEntry, maxTurns: Int) {
        let maxItems = max(2, maxTurns) * 4
        entries.append(entry)
        if entries.count > maxItems {
            entries = Array(entries.suffix(maxItems))
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([ChatEntry].self, from: data) else { return }
        entries = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
