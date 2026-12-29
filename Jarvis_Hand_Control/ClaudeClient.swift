import Foundation
import AppKit
import Security

// Cheia API stă în Keychain, niciodată în cod sau în depozitul Git.
enum APIKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "Jarvis_Hand_Control",
        kSecAttrAccount as String: "anthropic-api-key"
    ]

    static var value: String? {
        var request = query
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ key: String?) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard let key = key?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return true }
        var item = query
        item[kSecValueData as String] = Data(key.utf8)
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    // Aplicația nu are meniu Edit, așa că există un buton separat pentru lipire.
    @MainActor
    static func askUser() {
        let alert = NSAlert()
        alert.messageText = "Cheie API Anthropic"
        alert.informativeText = (value == nil ? "Nicio cheie salvată." : "Există o cheie salvată.")
            + " Copiază cheia, apoi apasă „Lipește și salvează”."
        alert.addButton(withTitle: "Lipește și salvează")
        alert.addButton(withTitle: "Șterge cheia")
        alert.addButton(withTitle: "Anulează")
        NSApplication.shared.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let pasted = NSPasteboard.general.string(forType: .string) ?? ""
            let trimmed = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = NSAlert()
            if trimmed.hasPrefix("sk-ant-"), save(trimmed) {
                message.messageText = "Cheie salvată"
            } else {
                message.messageText = "Nu am salvat: textul copiat nu pare o cheie Anthropic"
            }
            message.runModal()
        case .alertSecondButtonReturn:
            save(nil)
        default:
            break
        }
    }
}

struct ClaudeError: Error {
    let spoken: String
}

@MainActor
final class ClaudeClient {
    private var history: [[String: Any]] = []
    private var lastUse = Date.distantPast

    func ask(_ question: String, key: String) async throws -> String {
        // Conversația se uită după 5 minute de liniște.
        if Date().timeIntervalSince(lastUse) > 300 { history = [] }
        lastUse = Date()

        var messages = history + [["role": "user", "content": question]]
        var answer = ""
        // Căutarea pe web poate întrerupe răspunsul (pause_turn); atunci continuăm.
        for _ in 0..<3 {
            let reply = try await send(messages, key: key)
            guard let content = reply["content"] as? [[String: Any]] else {
                throw ClaudeError(spoken: "I got an unreadable answer.")
            }
            answer += content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
            guard reply["stop_reason"] as? String == "pause_turn" else { break }
            messages.append(["role": "assistant", "content": content])
        }
        answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw ClaudeError(spoken: "I have no answer for that.") }
        history.append(["role": "user", "content": question])
        history.append(["role": "assistant", "content": answer])
        if history.count > 8 { history.removeFirst(2) }
        return answer
    }

    private func send(_ messages: [[String: Any]], key: String) async throws -> [String: Any] {
        let today = Date().formatted(.iso8601.year().month().day())
        let body: [String: Any] = [
            "model": "claude-sonnet-5-6",
            "max_tokens": 2048,
            "system": "You are Jarvis, a voice assistant on a Mac. Today is \(today). Your reply is read aloud: "
                + "use plain English, no markdown, no links, at most three short sentences. "
                + "Search the web when the answer depends on current information.",
            "tools": [["type": "web_search_20250305", "name": "web_search", "max_uses": 3]],
            "messages": messages
        ]
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200, let json else {
            let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
            print("Claude API \(status): \(detail)")
            switch status {
            case 401: throw ClaudeError(spoken: "The API key was rejected.")
            case 429: throw ClaudeError(spoken: "The API limit was reached.")
            default: throw ClaudeError(spoken: "The online service returned an error.")
            }
        }
        return json
    }
}
