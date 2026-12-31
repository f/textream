import Foundation

enum SpeechTextAlignment {
    static func annotationRanges(in text: String) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var openingIndex: Int?
        for (index, character) in text.enumerated() {
            if character == "[", openingIndex == nil {
                openingIndex = index
            } else if character == "]", let start = openingIndex {
                // Speech ranges intentionally include `[]`, matching the
                // macOS follower. Editor visuals use their own nonempty regex.
                ranges.append(start..<(index + 1))
                openingIndex = nil
            }
        }
        return ranges
    }

    static func advancePastAnnotations(in text: String, ranges: [Range<Int>], from offset: Int) -> Int {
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
            while next < characters.count && characters[next].isWhitespace { next += 1 }
            if let range = ranges.first(where: { $0.lowerBound == next }) {
                current = range.upperBound
                skippedAnnotation = true
                continue
            }
            return skippedAnnotation ? next : current
        }
        return current
    }

    static func bestOffset(characterResult: Int, wordResult: Int, agreementTolerance: Int = 20) -> Int {
        abs(characterResult - wordResult) <= agreementTolerance
            ? (characterResult + wordResult) / 2
            : max(characterResult, wordResult)
    }

    static func shouldCommit(
        characterResult: Int,
        wordResult: Int,
        current: Int,
        rawCandidate: Int,
        candidate: Int,
        confirmed: Bool
    ) -> Bool {
        let bothProgressed = min(characterResult, wordResult) > 0
        let skippedAnnotation = candidate > rawCandidate
        let smallStep = candidate - current <= 15
        return bothProgressed || skippedAnnotation || confirmed || smallStep
    }

    static let cjkAnchorLength = 4
    static let cjkAnchorMaxLookahead = 60

    nonisolated static func isCJKCharacter(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0x20000 && v <= 0x2A6DF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x3040 && v <= 0x309F)
            || (v >= 0x30A0 && v <= 0x30FF)
    }

    nonisolated static func isSingleCJKToken(_ token: String) -> Bool {
        token.count == 1 && token.first.map(isCJKCharacter) == true
    }

    static func normalize(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber || $0.isWhitespace }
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

    static func characterLevelMatch(remainingSource: String, spoken: String) -> Int {
        let sourceCharacters = Array(remainingSource.lowercased())
        let spokenCharacters = Array(normalize(spoken))
        var sourceIndex = 0
        var spokenIndex = 0
        var lastGoodSourceIndex = 0

        while sourceIndex < sourceCharacters.count && spokenIndex < spokenCharacters.count {
            let sourceCharacter = sourceCharacters[sourceIndex]
            let spokenCharacter = spokenCharacters[spokenIndex]

            if sourceCharacter == "[",
               let closingIndex = sourceCharacters[sourceIndex...].firstIndex(of: "]") {
                sourceIndex = closingIndex + 1
                lastGoodSourceIndex = sourceIndex
                continue
            }
            if !sourceCharacter.isLetter && !sourceCharacter.isNumber {
                sourceIndex += 1
                continue
            }
            if !spokenCharacter.isLetter && !spokenCharacter.isNumber {
                spokenIndex += 1
                continue
            }

            if sourceCharacter == spokenCharacter {
                sourceIndex += 1
                spokenIndex += 1
                lastGoodSourceIndex = sourceIndex
                continue
            }

            var found = false
            let maxSpokenSkip = min(5, spokenCharacters.count - spokenIndex - 1)
            if maxSpokenSkip >= 1 {
                for skip in 1...maxSpokenSkip where spokenCharacters[spokenIndex + skip] == sourceCharacter {
                    spokenIndex += skip
                    found = true
                    break
                }
            }
            if found { continue }

            let maxSourceSkip = min(5, sourceCharacters.count - sourceIndex - 1)
            if maxSourceSkip >= 1 {
                for skip in 1...maxSourceSkip where sourceCharacters[sourceIndex + skip] == spokenCharacter {
                    sourceIndex += skip
                    found = true
                    break
                }
            }
            if found { continue }

            if let anchorIndex = findForwardCharacterAnchor(
                in: sourceCharacters,
                from: sourceIndex,
                matching: spokenCharacters,
                from: spokenIndex
            ) {
                sourceIndex = anchorIndex
                continue
            }

            spokenIndex += 1
        }

        while sourceIndex < sourceCharacters.count {
            if sourceCharacters[sourceIndex] == "[",
               let closingIndex = sourceCharacters[sourceIndex...].firstIndex(of: "]") {
                sourceIndex = closingIndex + 1
                lastGoodSourceIndex = sourceIndex
            } else if !sourceCharacters[sourceIndex].isLetter && !sourceCharacters[sourceIndex].isNumber {
                sourceIndex += 1
                lastGoodSourceIndex = sourceIndex
            } else {
                break
            }
        }
        return lastGoodSourceIndex
    }
}
