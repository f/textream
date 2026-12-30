//
//  ImprovisationTracker.swift
//  Textream
//
//  Decides when Word Tracking should hold its position because the speaker has
//  left the script, and when they are reading it again.
//

import Foundation

struct ImprovisationTracker {
    struct Settings: Equatable {
        /// Unmatched spoken words in a row that pause tracking.
        var wordsToPause = 4
        /// Exact script words in a row that resume it.
        var wordsToResume = 2
    }

    enum Decision: Equatable {
        /// Move to the position the matcher proposed.
        case advance
        case hold
        /// The speaker just left the script.
        case pause
        /// The speaker is reading again; continue from this character offset.
        case resume(at: Int)
    }

    private struct ScriptWord {
        let text: String
        let start: Int
        let end: Int
        var endsSentence: Bool
    }

    /// Words shorter than this ("o", "que", "the") turn up in any sentence, so
    /// they are never enough on their own to prove where the speaker is.
    private static let distinctiveLength = 4
    private static let maximumWordsAhead = 12
    private static let maximumWordsBehind = 40

    private(set) var isImprovising = false
    private(set) var unmatchedWordCount = 0
    /// Spoken words already accounted for when the position last moved.
    private var matchedSpokenCount = 0

    mutating func reset() {
        self = ImprovisationTracker()
    }

    mutating func beginImprovising() {
        reset()
        isImprovising = true
    }

    /// The recognizer started over with an empty transcript.
    mutating func transcriptRestarted() {
        matchedSpokenCount = 0
    }

    /// - Parameters:
    ///   - spoken: the transcript since the last anchor, split into words.
    ///   - candidate: the forward offset the matcher found, if any.
    ///   - isConfirmed: false while the matcher waits for another result to agree.
    mutating func evaluate(
        spoken: [String],
        script: String,
        annotationRanges: [Range<Int>],
        current: Int,
        candidate: Int?,
        isConfirmed: Bool = true,
        settings: Settings
    ) -> Decision {
        // Recognizers write "boas-vindas" as one word or two, so compare the parts.
        let spoken = spoken.flatMap { $0.split(whereSeparator: Self.isHyphen) }
            .map { Self.normalize(String($0)) }.filter { !$0.isEmpty }
        let words = Self.words(in: script, annotationRanges: annotationRanges)

        if isImprovising {
            guard let offset = Self.resumeOffset(
                spoken: spoken, words: words, current: current, needed: settings.wordsToResume
            ) else { return .hold }
            reset()
            return .resume(at: offset)
        }

        if spoken.count < matchedSpokenCount {
            // A much shorter transcript is a new one; otherwise the recognizer
            // only merged or dropped a few words.
            matchedSpokenCount = spoken.count < matchedSpokenCount / 2 ? 0 : spoken.count
        }
        let fresh = Array(spoken.dropFirst(matchedSpokenCount))

        if let candidate, candidate > current {
            let passed = words.filter { $0.end > current && $0.start < candidate }.map(\.text)
            if Self.isSupported(passed: passed, by: fresh) {
                // Probably reading. The next result settles it, so don't count
                // these words as unmatched meanwhile.
                guard isConfirmed else { return .hold }
                // The matcher can creep through a single word on stray letters.
                // Only a word that resembles it restarts the count.
                if passed.count != 1 || fresh.contains(where: { Self.resembles($0, passed[0]) }) {
                    matchedSpokenCount = spoken.count
                    unmatchedWordCount = 0
                    return .advance
                }
                if fresh.count < settings.wordsToPause {
                    unmatchedWordCount = fresh.count
                    return .advance
                }
            }
        }

        unmatchedWordCount = fresh.count
        guard unmatchedWordCount >= settings.wordsToPause,
              !Self.mayCompleteScriptWord(fresh.last, words: words, current: current) else { return .hold }
        // The matcher can miss words that were read correctly. What would end an
        // improvisation also proves that none has started.
        if let offset = Self.resumeOffset(
            spoken: fresh, words: words, current: current, needed: settings.wordsToResume
        ), offset > current {
            reset()
            return .resume(at: offset)
        }
        beginImprovising()
        return .pause
    }

    /// The matcher skips script words to find a match, so a stray "o" can move
    /// it several words. Accept a skip only with a distinctive word or two exact
    /// words in a row behind it.
    private static func isSupported(passed: [String], by fresh: [String]) -> Bool {
        guard passed.count > 1, !passed.contains(where: isIdeographic) else { return true }
        // The pair can be anywhere: a burst may end in a misheard word.
        let hasExactPair = zip(fresh, fresh.dropFirst()).contains { spoken in
            zip(passed, passed.dropFirst()).contains { $0 == spoken }
        }
        if hasExactPair { return true }
        return fresh.contains { word in
            word.count >= distinctiveLength && passed.contains { scriptWord in
                zip(word, scriptWord).prefix { $0 == $1 }.count >= distinctiveLength
            }
        }
    }

    private static func resembles(_ spoken: String, _ scriptWord: String) -> Bool {
        let common = zip(spoken, scriptWord).prefix { $0 == $1 }.count
        return common >= min(distinctiveLength, spoken.count, scriptWord.count)
            || isIdeographic(scriptWord)
    }

    /// Live transcripts can end in half a word. Wait for the rest of it before
    /// deciding that the speaker left the script.
    private static func mayCompleteScriptWord(_ newest: String?, words: [ScriptWord], current: Int) -> Bool {
        guard let newest else { return false }
        return words.lazy.filter { $0.end > current }.prefix(6).contains {
            $0.text.count > newest.count && $0.text.hasPrefix(newest)
        }
    }

    private static func resumeOffset(
        spoken: [String], words: [ScriptWord], current: Int, needed: Int
    ) -> Int? {
        guard !spoken.isEmpty, !words.isEmpty else { return nil }
        let next = words.firstIndex { $0.end > current } ?? words.count
        // Speakers often restart the sentence they were interrupted in.
        var first = next
        while first > 0, next - first < maximumWordsBehind, !words[first - 1].endsSentence {
            first -= 1
        }
        let last = min(words.count, next + maximumWordsAhead)

        var best: (length: Int, distance: Int, offset: Int)?
        // The newest word may still be incomplete, so also try the one before.
        for spokenEnd in [spoken.count, spoken.count - 1] where spokenEnd > 0 {
            for index in first..<last {
                var length = 0
                while length < spokenEnd, index - length >= first,
                      spoken[spokenEnd - 1 - length] == words[index - length].text {
                    length += 1
                }
                guard length > 0 else { continue }
                // Going back loses the place if it is wrong, so ask for more.
                let required = index < next ? needed + 1 : needed
                let isDistinctive = words[(index - length + 1)...index].contains {
                    $0.text.count >= distinctiveLength
                }
                guard length >= (isDistinctive ? required : required + 2) else { continue }
                let distance = abs(index - next)
                if best == nil || length > best!.length
                    || (length == best!.length && distance < best!.distance) {
                    best = (length, distance, index + 1 < words.count ? words[index + 1].start : words[index].end)
                }
            }
            if best != nil { break }
        }
        return best?.offset
    }

    private static func words(in script: String, annotationRanges: [Range<Int>]) -> [ScriptWord] {
        var words: [ScriptWord] = []
        var offset = 0
        for raw in script.split(separator: " ", omittingEmptySubsequences: false) {
            let start = offset
            offset += raw.count + 1
            guard !annotationRanges.contains(where: { $0.contains(start) }) else { continue }
            let first = words.count
            var partStart = start
            for part in raw.split(omittingEmptySubsequences: false, whereSeparator: isHyphen) {
                let text = normalize(String(part))
                if !text.isEmpty {
                    words.append(ScriptWord(
                        text: text, start: partStart, end: partStart + part.count, endsSentence: false
                    ))
                }
                partStart += part.count + 1
            }
            if words.count > first, let last = raw.last, ".!?…。！？".contains(last) {
                words[words.count - 1].endsSentence = true
            }
        }
        return words
    }

    private nonisolated static func isHyphen(_ character: Character) -> Bool {
        "-\u{2010}\u{2011}".contains(character)
    }

    private nonisolated static func normalize(_ word: String) -> String {
        word.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private nonisolated static func isIdeographic(_ word: String) -> Bool {
        word.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
    }
}
