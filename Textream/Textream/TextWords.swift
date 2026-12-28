import Foundation

// MARK: - CJK-aware word splitting

private extension Unicode.Scalar {
    var wrapsIndividually: Bool {
        let v = value
        return (v >= 0x4E00 && v <= 0x9FFF)    // CJK Unified Ideographs
            || (v >= 0x3400 && v <= 0x4DBF)    // CJK Extension A
            || (v >= 0x20000 && v <= 0x2A6DF)  // CJK Extension B
            || (v >= 0xF900 && v <= 0xFAFF)    // CJK Compatibility Ideographs
            || (v >= 0x3040 && v <= 0x309F)    // Hiragana
            || (v >= 0x30A0 && v <= 0x30FF)    // Katakana
    }
}

/// Splits text into display-ready words. Chinese and Japanese characters can
/// wrap individually. Korean text follows the whitespace boundaries in the script.
func splitTextIntoWords(_ text: String) -> [String] {
    wordsInPromptText(separatingBracketCues(in: text))
}

private func separatingBracketCues(in text: String) -> String {
    guard text.contains("[") else { return text }
    let ranges = SpeechTextAlignment.annotationRanges(in: text)
    guard !ranges.isEmpty else { return text }

    var result = ""
    var cursor = text.startIndex
    var offset = 0
    for range in ranges {
        let start = text.index(cursor, offsetBy: range.lowerBound - offset)
        let end = text.index(start, offsetBy: range.count)
        result += text[cursor..<start]
        result += " "
        result += text[start..<end]
        result += " "
        cursor = end
        offset = range.upperBound
    }
    result += text[cursor...]
    return result
}

private func wordsInPromptText(_ text: String) -> [String] {
    let tokens = text
        .split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
        .map { String($0) }

    var result: [String] = []
    for token in tokens {
        guard token.unicodeScalars.contains(where: \.wrapsIndividually) else {
            result.append(token)
            continue
        }
        // Keep consecutive characters that don't wrap individually together.
        var buffer = ""
        for char in token {
            if char.unicodeScalars.first?.wrapsIndividually == true {
                if !buffer.isEmpty {
                    result.append(buffer)
                    buffer = ""
                }
                result.append(String(char))
            } else {
                buffer.append(char)
            }
        }
        if !buffer.isEmpty {
            result.append(buffer)
        }
    }
    return result
}

/// Returns the word indices that begin a new paragraph. Consecutive and
/// whitespace-only lines collapse into a single visual separator.
func paragraphBreakWordIndices(in text: String) -> Set<Int> {
    let normalizedLineEndings = separatingBracketCues(in: text)
        .replacingOccurrences(of: "\r\n", with: "\n")
        .replacingOccurrences(of: "\r", with: "\n")
    let lines = normalizedLineEndings.split(
        separator: "\n",
        omittingEmptySubsequences: false
    )

    var result = Set<Int>()
    var wordCount = 0
    var hasContent = false
    var hasPendingBreak = false

    for (index, line) in lines.enumerated() {
        let lineWords = wordsInPromptText(String(line))
        if !lineWords.isEmpty {
            if hasContent && hasPendingBreak {
                result.insert(wordCount)
            }
            wordCount += lineWords.count
            hasContent = true
            hasPendingBreak = false
        }

        if index < lines.count - 1, hasContent {
            hasPendingBreak = true
        }
    }

    return result
}
