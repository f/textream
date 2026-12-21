import Foundation

enum LanguageMode: String, CaseIterable {
    case fixed, multilingual
}

// One recognizer's final reading of a request.
struct LanguageCandidate {
    let language: String
    let spans: [SpeechSpan]
    /// Character-weighted mean segment confidence, 0...1.
    let confidence: Double
    /// Whether the text looks like the recognizer's language. Nil when unknown.
    let textMatches: Bool?
}

enum LanguageChoice {
    static let maximum = 3
    // Keeps the current language through near ties so output does not flip.
    static let stickiness = 0.03
    static let mismatchPenalty = 0.1

    static func score(_ candidate: LanguageCandidate, current: String?) -> Double {
        var value = candidate.confidence
        if candidate.textMatches == false { value -= mismatchPenalty }
        if candidate.language == current { value += stickiness }
        return value
    }

    /// Index of the best candidate with text, or nil when none has text.
    static func best(_ candidates: [LanguageCandidate], current: String?) -> Int? {
        var best: (index: Int, score: Double)?
        for (index, candidate) in candidates.enumerated() {
            guard candidate.spans.contains(where: { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { continue }
            let value = score(candidate, current: current)
            if best == nil || value > best!.score { best = (index, value) }
        }
        return best?.index
    }

    static func confidence(_ parts: [(text: String, confidence: Double)]) -> Double {
        var weight = 0.0
        var total = 0.0
        for part in parts {
            let length = Double(part.text.count)
            weight += length
            total += length * min(1, max(0, part.confidence))
        }
        return weight > 0 ? total / weight : 0
    }

    /// Valid, unique selection, capped at the supported maximum.
    static func normalized(_ languages: [String], supported: Set<String>, fallback: String) -> [String] {
        var seen = Set<String>()
        let list = languages.filter { supported.contains($0) && seen.insert($0).inserted }
        return list.isEmpty ? [fallback] : Array(list.prefix(maximum))
    }
}
