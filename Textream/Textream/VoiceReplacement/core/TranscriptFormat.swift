import Foundation

nonisolated public struct ChatMessage: Codable, Equatable, Sendable {
    public let role: String
    /// Speaker label, such as `Efe` or `unprofiled 1`.
    public let name: String
    public let content: String
}

nonisolated extension VoiceTurn {
    /// Joins neighboring turns of the same speakers. Turns without a known speaker stay apart.
    static func joined(_ turns: [VoiceTurn]) -> [VoiceTurn] {
        turns.reduce(into: []) { result, turn in
            if let last = result.last, !turn.speakers.isEmpty, Set(last.speakers) == Set(turn.speakers) {
                result[result.count - 1] = VoiceTurn(text: last.text + " " + turn.text, speakers: last.speakers, start: last.start, end: turn.end)
            } else {
                result.append(turn)
            }
        }
    }

    /// Fills `{speaker}`, `{text}`, `{start}` and `{end}`. Other text stays as it is.
    func formatted(_ template: String) -> String {
        var result = "", rest = template[...]
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            rest = rest[open...]
            // Reading the template once keeps braces in the spoken text.
            let values = ["{speaker}": label, "{text}": text, "{start}": Self.clock(start), "{end}": Self.clock(end)]
            if let (name, value) = values.first(where: { rest.hasPrefix($0.key) }) {
                result += value
                rest = rest.dropFirst(name.count)
            } else {
                result.append(rest.removeFirst())
            }
        }
        return result + rest
    }

    /// `m:ss`, or `h:mm:ss` from one hour.
    private static func clock(_ time: Double) -> String {
        let seconds = Int(max(0, time))
        return seconds < 3600 ? String(format: "%d:%02d", seconds / 60, seconds % 60)
            : String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

nonisolated extension VoiceTranscript {
    /// The turns as chat messages for a language model. Every message has the role `user`.
    public var chatMessages: [ChatMessage] {
        VoiceTurn.joined(turns).map { ChatMessage(role: "user", name: $0.label, content: $0.text) }
    }

    /// Stable JSON. `version` changes when a field changes its meaning or goes away.
    public func json() throws -> Data {
        struct Speaker: Encodable { let kind: String, name: String?, number: Int? }
        struct Turn: Encodable { let speakers: [Speaker], label: String, overlap: Bool, start: Double, end: Double, text: String }
        struct Document: Encodable { let version: Int, text: String, incompleteReason: String?, turns: [Turn] }
        func rounded(_ time: Double) -> Double { (time * 100).rounded() / 100 }
        let document = Document(version: 1, text: text, incompleteReason: incompleteReason, turns: turns.map { turn in
            Turn(speakers: turn.speakers.map {
                switch $0 {
                case .profile(let name): Speaker(kind: "profile", name: name, number: nil)
                case .unprofiled(let number): Speaker(kind: "unprofiled", name: nil, number: number)
                }
            }, label: turn.label, overlap: turn.isOverlapping, start: rounded(turn.start), end: rounded(turn.end), text: turn.text)
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(document)
    }
}
