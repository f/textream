import Foundation

enum SpeechTextAlignment {
    static func annotationFlags(for words: [String]) -> [Bool] {
        var closingAtOrAfter = Array(repeating: false, count: words.count)
        var hasClosing = false
        for index in words.indices.reversed() {
            if words[index].contains("]") {
                hasClosing = true
            }
            closingAtOrAfter[index] = hasClosing
        }

        var flags: [Bool] = []
        var isInsideAnnotation = false
        for (index, word) in words.enumerated() {
            let beginsAnnotation = word.hasPrefix("[") && closingAtOrAfter[index]
            let isAnnotation = isInsideAnnotation || beginsAnnotation
            flags.append(isAnnotation)
            if beginsAnnotation {
                isInsideAnnotation = true
            }
            if isInsideAnnotation && word.contains("]") {
                isInsideAnnotation = false
            }
        }
        return flags
    }

    static func annotationRanges(in text: String) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var openingIndex: Int?

        for (index, character) in text.enumerated() {
            if character == "[" && openingIndex == nil {
                openingIndex = index
            } else if character == "]", let start = openingIndex {
                ranges.append(start..<(index + 1))
                openingIndex = nil
            }
        }

        return ranges
    }

    static func advancePastAnnotations(
        in text: String,
        ranges: [Range<Int>],
        from offset: Int
    ) -> Int {
        let characters = Array(text)
        var current = max(0, min(offset, characters.count))
        var skippedAnnotation = false

        while current < characters.count {
            if let range = ranges.first(where: { $0.contains(current) }) {
                current = range.upperBound
                skippedAnnotation = true
                continue
            }

            var next = current
            while next < characters.count && characters[next].isWhitespace {
                next += 1
            }

            if let range = ranges.first(where: { $0.lowerBound == next }) {
                current = range.upperBound
                skippedAnnotation = true
                continue
            }

            return skippedAnnotation ? next : current
        }

        return current
    }

    /// Combine the character-level and word-level match results into a single
    /// forward offset. When they roughly agree, average them. When they
    /// disagree, prefer the further match: the word-level scan advances
    /// in-order and monotonically, so trusting it lets fast reading catch up
    /// instead of being dragged back by the brittle character scan that
    /// desyncs over long spans. `shouldCommit` still gates single-strategy
    /// (one result is zero) jumps behind confirmation.
    static func bestOffset(
        characterResult: Int,
        wordResult: Int,
        agreementTolerance: Int = 20
    ) -> Int {
        if abs(characterResult - wordResult) <= agreementTolerance {
            return (characterResult + wordResult) / 2
        }
        return max(characterResult, wordResult)
    }

    static func shouldCommit(
        characterResult: Int,
        wordResult: Int,
        current: Int,
        rawCandidate: Int,
        candidate: Int,
        confirmed: Bool
    ) -> Bool {
        // When both the character and word strategies independently found
        // forward progress, trust the (conservative) match even if they land
        // at different offsets. A false positive would require both strategies
        // to hallucinate the same advance, which is unlikely — so this keeps
        // multi-word phrases (e.g. "following your voice") responsive without
        // waiting for a streaming partial to repeat the same position.
        let bothProgressed = min(characterResult, wordResult) > 0
        // A single strategy matching forward is riskier, so it still needs
        // either a small step or confirmation from repeated results.
        let skippedAnnotation = candidate > rawCandidate
        let smallStep = candidate - current <= 15
        return bothProgressed || skippedAnnotation || confirmed || smallStep
    }

    /// Minimum consecutive readable CJK characters required to re-sync past a
    /// divergence longer than the local 5-token look-ahead window. Requiring 4
    /// consecutive characters prevents false jumps on frequent 1–3 char phrases
    /// (e.g. "的", "的是", "我们的").
    static let cjkAnchorLength = 4
    /// Maximum number of readable source characters/tokens to scan ahead when
    /// searching for a CJK re-sync anchor (~2–3 sentences), preventing runaway
    /// jumps to repeated phrases far ahead in long scripts.
    static let cjkAnchorMaxLookahead = 60

    nonisolated static func isCJKCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)    // CJK Unified Ideographs
            || (v >= 0x3400 && v <= 0x4DBF)    // CJK Extension A
            || (v >= 0x20000 && v <= 0x2A6DF)  // CJK Extension B
            || (v >= 0xF900 && v <= 0xFAFF)    // CJK Compatibility Ideographs
            || (v >= 0x3040 && v <= 0x309F)    // Hiragana
            || (v >= 0x30A0 && v <= 0x30FF)    // Katakana
    }

    nonisolated static func isSingleCJKToken(_ token: String) -> Bool {
        token.count == 1 && token.first.map(isCJKCharacter) == true
    }

    static func findForwardCharacterAnchor(
        in src: [Character],
        from si: Int,
        matching spk: [Character],
        from ri: Int,
        anchorLength: Int = cjkAnchorLength,
        maxLookahead: Int = cjkAnchorMaxLookahead
    ) -> Int? {
        guard ri < spk.count, isCJKCharacter(spk[ri]) else { return nil }

        var anchor: [Character] = []
        anchor.reserveCapacity(anchorLength)
        var spkIdx = ri
        while spkIdx < spk.count && anchor.count < anchorLength {
            let ch = spk[spkIdx]
            if ch.isLetter || ch.isNumber {
                anchor.append(ch)
            }
            spkIdx += 1
        }
        guard anchor.count == anchorLength,
              anchor.filter(isCJKCharacter).count >= anchorLength - 1 else {
            return nil
        }

        var scanIdx = si + 1
        var readableSeen = 0
        while scanIdx < src.count && readableSeen < maxLookahead {
            let ch = src[scanIdx]
            if ch == "[",
               let closingIndex = src[scanIdx...].firstIndex(of: "]") {
                scanIdx = closingIndex + 1
                continue
            }
            if !ch.isLetter && !ch.isNumber {
                scanIdx += 1
                continue
            }
            readableSeen += 1
            if ch == anchor[0] {
                var verifyIdx = scanIdx
                var matched = 0
                while verifyIdx < src.count && matched < anchorLength {
                    let vch = src[verifyIdx]
                    if vch == "[",
                       let closingIndex = src[verifyIdx...].firstIndex(of: "]") {
                        verifyIdx = closingIndex + 1
                        continue
                    }
                    if !vch.isLetter && !vch.isNumber {
                        verifyIdx += 1
                        continue
                    }
                    if vch != anchor[matched] { break }
                    matched += 1
                    verifyIdx += 1
                }
                if matched == anchorLength {
                    return scanIdx
                }
            }
            scanIdx += 1
        }
        return nil
    }

    static func findForwardWordAnchor(
        sourceRange: Range<Int>,
        isAnnotation: (Int) -> Bool,
        normalizedSourceWord: (Int) -> String,
        from si: Int,
        spokenWords: [String],
        from ri: Int,
        anchorLength: Int = cjkAnchorLength,
        maxLookahead: Int = cjkAnchorMaxLookahead
    ) -> Int? {
        guard ri < spokenWords.count else { return nil }
        let firstSpk = spokenWords[ri].lowercased().filter { $0.isLetter || $0.isNumber }
        guard isSingleCJKToken(firstSpk) else { return nil }

        var anchor: [String] = []
        anchor.reserveCapacity(anchorLength)
        var spkIdx = ri
        while spkIdx < spokenWords.count && anchor.count < anchorLength {
            let token = spokenWords[spkIdx].lowercased().filter { $0.isLetter || $0.isNumber }
            if !token.isEmpty {
                anchor.append(token)
            }
            spkIdx += 1
        }
        guard anchor.count == anchorLength,
              anchor.filter(isSingleCJKToken).count >= anchorLength - 1 else {
            return nil
        }

        var scanIdx = si + 1
        var readableSeen = 0
        while scanIdx < sourceRange.upperBound && readableSeen < maxLookahead {
            if isAnnotation(scanIdx) {
                scanIdx += 1
                continue
            }
            let word = normalizedSourceWord(scanIdx)
            if word.isEmpty {
                scanIdx += 1
                continue
            }
            readableSeen += 1
            if word == anchor[0] {
                var verifyIdx = scanIdx
                var matched = 0
                while verifyIdx < sourceRange.upperBound && matched < anchorLength {
                    if isAnnotation(verifyIdx) {
                        verifyIdx += 1
                        continue
                    }
                    let vWord = normalizedSourceWord(verifyIdx)
                    if vWord.isEmpty {
                        verifyIdx += 1
                        continue
                    }
                    if vWord != anchor[matched] { break }
                    matched += 1
                    verifyIdx += 1
                }
                if matched == anchorLength {
                    return scanIdx
                }
            }
            scanIdx += 1
        }
        return nil
    }

    static func isAnnotationWord(_ word: String) -> Bool {
        if word.hasPrefix("[") && word.hasSuffix("]") { return true }
        let stripped = word.filter { $0.isLetter || $0.isNumber }
        return stripped.isEmpty
    }

    static func normalize(_ text: String) -> String {
        text.lowercased()
            .filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
    }

    static func characterLevelMatch(remainingSource: String, spoken: String) -> Int {
        // Use Character arrays (not unicodeScalars) so counts match sourceText.count
        let src = Array(remainingSource.lowercased())
        let spk = Array(normalize(spoken))

        var si = 0
        var ri = 0
        var lastGoodOrigIndex = 0

        while si < src.count && ri < spk.count {
            let sc = src[si]
            let rc = spk[ri]

            if sc == "[",
               let closingIndex = src[si...].firstIndex(of: "]") {
                si = closingIndex + 1
                lastGoodOrigIndex = si
                continue
            }

            // Skip non-alphanumeric in source
            if !sc.isLetter && !sc.isNumber {
                si += 1
                continue
            }
            // Skip non-alphanumeric in spoken
            if !rc.isLetter && !rc.isNumber {
                ri += 1
                continue
            }

            if sc == rc {
                si += 1
                ri += 1
                lastGoodOrigIndex = si
            } else {
                // Try to re-sync: look ahead in both strings
                var found = false

                // Skip up to 5 chars in spoken (STT inserted extra chars, or
                // fast reading outran the scan)
                let maxSkipR = min(5, spk.count - ri - 1)
                if maxSkipR >= 1 {
                    for skipR in 1...maxSkipR {
                        let nextRI = ri + skipR
                        if nextRI < spk.count && spk[nextRI] == sc {
                            ri = nextRI
                            found = true
                            break
                        }
                    }
                }
                if found { continue }

                // Skip up to 5 chars in source (STT missed some chars, or
                // fast reading outran the scan)
                let maxSkipS = min(5, src.count - si - 1)
                if maxSkipS >= 1 {
                    for skipS in 1...maxSkipS {
                        let nextSI = si + skipS
                        if nextSI < src.count && src[nextSI] == rc {
                            si = nextSI
                            found = true
                            break
                        }
                    }
                }
                if found { continue }

                // For CJK scripts, a 5-char raw look-ahead covers only ~2–3
                // spaced characters. Re-sync on a strong multi-character CJK
                // anchor within a bounded forward window.
                if let anchorSI = findForwardCharacterAnchor(
                    in: src,
                    from: si,
                    matching: spk,
                    from: ri
                ) {
                    si = anchorSI
                    continue
                }

                // No resync found — advance spoken pointer only.
                // Do NOT advance lastGoodOrigIndex; this is a genuine mismatch,
                // not a confirmed match position.
                ri += 1
            }
        }

        while si < src.count {
            if src[si] == "[",
               let closingIndex = src[si...].firstIndex(of: "]") {
                si = closingIndex + 1
                lastGoodOrigIndex = si
            } else if !src[si].isLetter && !src[si].isNumber {
                si += 1
                lastGoodOrigIndex = si
            } else {
                break
            }
        }

        return lastGoodOrigIndex
    }

    static func wordLevelMatch(remainingSource: String, spokenWords: [String]) -> Int {
        let sourceWords = remainingSource.split(separator: " ").map { String($0) }
        let annotationFlags = Self.annotationFlags(for: sourceWords)

        var si = 0 // source word index
        var ri = 0 // spoken word index
        var matchedCharCount = 0
        var isInsideAnnotation = false

        while si < sourceWords.count && ri < spokenWords.count {
            // Auto-skip annotation words in source (brackets, emoji)
            let beginsAnnotation = sourceWords[si].hasPrefix("[")
                && sourceWords[si...].contains(where: { $0.contains("]") })
            let skipsAnnotation = isInsideAnnotation || beginsAnnotation || isAnnotationWord(sourceWords[si])
            if skipsAnnotation {
                if beginsAnnotation {
                    isInsideAnnotation = true
                }
                if sourceWords[si].contains("]") {
                    isInsideAnnotation = false
                }
                matchedCharCount += sourceWords[si].count
                if si < sourceWords.count - 1 { matchedCharCount += 1 }
                si += 1
                continue
            }

            let srcWord = sourceWords[si].lowercased()
                .filter { $0.isLetter || $0.isNumber }
            let spkWord = spokenWords[ri]
                .filter { $0.isLetter || $0.isNumber }

            if srcWord == spkWord || isFuzzyMatch(srcWord, spkWord) {
                // Count original chars including trailing punctuation
                matchedCharCount += sourceWords[si].count
                si += 1
                ri += 1
                // Add space separator only if there's a following word
                if si < sourceWords.count {
                    matchedCharCount += 1
                }
            } else {
                // Try skipping up to 5 spoken words (STT hallucinated words,
                // or fast reading produced a burst)
                var foundSpk = false
                let maxSpkSkip = min(5, spokenWords.count - ri - 1)
                for skip in 1...max(1, maxSpkSkip) where skip <= maxSpkSkip {
                    let nextSpk = spokenWords[ri + skip].filter { $0.isLetter || $0.isNumber }
                    if srcWord == nextSpk || isFuzzyMatch(srcWord, nextSpk) {
                        ri += skip
                        foundSpk = true
                        break
                    }
                }
                if foundSpk { continue }

                // Try skipping up to 5 source words (user read fast, STT missed words)
                var foundSrc = false
                let maxSrcSkip = min(5, sourceWords.count - si - 1)
                for skip in 1...max(1, maxSrcSkip) where skip <= maxSrcSkip {
                    let nextSrc = sourceWords[si + skip].lowercased().filter { $0.isLetter || $0.isNumber }
                    if nextSrc == spkWord || isFuzzyMatch(nextSrc, spkWord) {
                        // Add all skipped source words' char counts
                        for s in 0..<skip {
                            matchedCharCount += sourceWords[si + s].count + 1
                        }
                        si += skip
                        foundSrc = true
                        break
                    }
                }
                if foundSrc { continue }

                // For CJK scripts where each character is a single token,
                // 5 tokens is ~1s of speech. Re-sync on a multi-character
                // consecutive CJK anchor within a bounded forward window.
                if let anchorSI = findForwardWordAnchor(
                    sourceRange: 0..<sourceWords.count,
                    isAnnotation: { annotationFlags[$0] || isAnnotationWord(sourceWords[$0]) },
                    normalizedSourceWord: {
                        sourceWords[$0].lowercased().filter { $0.isLetter || $0.isNumber }
                    },
                    from: si,
                    spokenWords: spokenWords,
                    from: ri
                ) {
                    for s in si..<anchorSI {
                        matchedCharCount += sourceWords[s].count + 1
                    }
                    si = anchorSI
                    isInsideAnnotation = false
                    continue
                }

                // Try treating current source word as punctuation-only and skip it
                if srcWord.isEmpty {
                    matchedCharCount += sourceWords[si].count
                    if si < sourceWords.count - 1 { matchedCharCount += 1 }
                    si += 1
                    continue
                }
                // No match, advance spoken
                ri += 1
            }
        }

        // Auto-skip trailing annotation words at end of source
        while si < sourceWords.count {
            let beginsAnnotation = sourceWords[si].hasPrefix("[")
                && sourceWords[si...].contains(where: { $0.contains("]") })
            let skipsAnnotation = isInsideAnnotation || beginsAnnotation || isAnnotationWord(sourceWords[si])
            guard skipsAnnotation else { break }
            if beginsAnnotation {
                isInsideAnnotation = true
            }
            if sourceWords[si].contains("]") {
                isInsideAnnotation = false
            }
            matchedCharCount += sourceWords[si].count
            if si < sourceWords.count - 1 { matchedCharCount += 1 }
            si += 1
        }

        return matchedCharCount
    }

    static func isFuzzyMatch(_ a: String, _ b: String) -> Bool {
        if a.isEmpty || b.isEmpty { return false }
        // Exact match
        if a == b { return true }
        let shorter = min(a.count, b.count)
        // Prefix match — only for words with at least 3 chars to avoid
        // false positives like "or" matching "organization"
        if shorter >= 3 && (a.hasPrefix(b) || b.hasPrefix(a)) { return true }
        // Shared prefix >= 60% of shorter word (min 3 chars shared)
        let shared = zip(a, b).prefix(while: { $0 == $1 }).count
        if shorter >= 3 && shared >= max(3, shorter * 3 / 5) { return true }
        // Edit distance tolerance — stricter for very short words
        let dist = editDistance(a, b)
        if shorter <= 2 { return false } // 2-char words must be exact
        if shorter <= 4 { return dist <= 1 }
        if shorter <= 8 { return dist <= 2 }
        return dist <= max(a.count, b.count) / 3
    }

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        guard !a.isEmpty else { return b.count }
        guard !b.isEmpty else { return a.count }
        var dp = Array(0...b.count)
        for i in 1...a.count {
            var prev = dp[0]
            dp[0] = i
            for j in 1...b.count {
                let temp = dp[j]
                dp[j] = a[i-1] == b[j-1] ? prev : min(prev, dp[j], dp[j-1]) + 1
                prev = temp
            }
        }
        return dp[b.count]
    }
}
