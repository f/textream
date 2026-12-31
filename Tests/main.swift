import Foundation
import AppKit
var failures = 0
func expectEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #file, line: UInt = #line) {
    if actual != expected { print("FAIL \(file):\(line): got \(actual), expected \(expected)"); failures += 1 }
}
func expectTrue(_ actual: Bool) { expectEqual(actual, true) }
func expectFalse(_ actual: Bool) { expectEqual(actual, false) }
func expectGreaterThan<T: Comparable>(_ actual: T, _ expected: T) { expectTrue(actual > expected) }

final class PromptNavigationTests {
    // Catches rewinding by words instead of actual display height, and choosing
    // the last word of a wrapped line instead of its first word.
    func testRewindsOneViewportToStartOfTargetLine() {
        let positions: [Int: CGFloat] = [0: 30, 1: 30, 2: 130, 3: 130, 4: 230, 5: 330, 6: 430]
        expectEqual(PromptNavigation.targetWord(for: .backOneScreen, currentWord: 6, viewportHeight: 150, wordPositions: positions), 4)
    }
    func testRewindClampsAtBeginning() {
        expectEqual(PromptNavigation.targetWord(for: .backOneScreen, currentWord: 1, viewportHeight: 500, wordPositions: [0: 30, 1: 130]), 0)
    }
    func testBeginningIgnoresCurrentPosition() {
        expectEqual(PromptNavigation.targetWord(for: .beginning, currentWord: 500, viewportHeight: 600, wordPositions: [:]), 0)
    }
    func testRewindCanReachWordsOutsideVisibleRows() {
        let positions = Dictionary(uniqueKeysWithValues: (0..<100).map { ($0, CGFloat($0 * 50 + 25)) })
        expectEqual(PromptNavigation.targetWord(for: .backOneScreen, currentWord: 90, viewportHeight: 800, wordPositions: positions), 74)
    }
    func testMissingLayoutDoesNotUnexpectedlyRestart() {
        expectEqual(PromptNavigation.targetWord(for: .backOneScreen, currentWord: 12, viewportHeight: 800, wordPositions: [:]), 12)
    }
    func testExternalFirstLineStartsAtCenter() {
        expectEqual(PromptNavigation.centeredOffset(wordY: 35, viewportHeight: 800), 365)
    }
    func testExternalCurrentLineRemainsCentered() {
        expectEqual(PromptNavigation.centeredOffset(wordY: 1235, viewportHeight: 800), -835)
    }
    func testSeekPreservesPauseAndSignalsRepeatedReset() {
        let playback = PrompterPlayback()
        playback.wordProgress = 80
        playback.isPaused = true
        playback.isUserScrolling = true
        playback.seek(to: 10)
        expectEqual(playback.wordProgress, 10)
        expectTrue(playback.isPaused)
        expectFalse(playback.isUserScrolling)
        let revision = playback.positionRevision
        playback.seek(to: 10)
        expectGreaterThan(playback.positionRevision, revision)
    }
    func testRewindIgnoresStaleVisibleWordMeasurements() {
        // Immediately after a jump, SwiftUI may still report the previous
        // visible rows. The complete layout already knows the destination.
        let positions = PromptNavigation.positionsForTracking(
            layout: [0: 40.5, 1: 40.5, 2: 129.5], measured: [0: 744, 10: 833]
        )
        expectEqual(PromptNavigation.centeredOffset(wordY: positions[0]!, viewportHeight: 420), 169.5)
        expectEqual(positions[10], 833)
    }
    func testReadingKeyboardBindings() {
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 123, modifiers: []), .backSentence)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 126, modifiers: []), .backOneScreen)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 124, modifiers: []), .forwardSentence)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 125, modifiers: []), .forwardOneScreen)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 126, modifiers: [.command]), .beginning)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 126, modifiers: [.capsLock, .numericPad]), .backOneScreen)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 123, modifiers: [.shift]), .backWord)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 124, modifiers: [.shift]), .forwardWord)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 124, modifiers: [.shift, .numericPad]), .forwardWord)
    }
    func testReadingKeysDoNotCaptureEditingCombinations() {
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 123, modifiers: [.command]), nil)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 126, modifiers: [.command, .option]), nil)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 126, modifiers: [.shift]), nil)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 124, modifiers: [.command]), nil)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 124, modifiers: [.shift, .option]), nil)
        expectEqual(PrompterKeyboardShortcuts.command(keyCode: 123, modifiers: [.shift, .command]), nil)
    }
    func testReadingWindowActionBindings() {
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 49, modifiers: []), .togglePlayback)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 123, modifiers: [.command, .numericPad, .function]), .previousPage)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 124, modifiers: [.command, .numericPad, .function]), .nextPage)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 38, modifiers: [.command], characters: "j"), .showPagePicker)
        // Dvorak puts J on another key: the typed letter decides.
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 8, modifiers: [.command], characters: "j"), .showPagePicker)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 38, modifiers: [.command], characters: "h"), nil)
        // Non-Latin layouts fall back to the key position, like menu shortcuts.
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 38, modifiers: [.command], characters: "о"), .showPagePicker)
        // Plain arrows stay sentence navigation; other combinations are left alone.
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 123, modifiers: []), nil)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 49, modifiers: [.shift]), nil)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 124, modifiers: [.command, .shift]), nil)
        expectEqual(PrompterKeyboardShortcuts.action(keyCode: 38, modifiers: [], characters: "j"), nil)
    }
    func testWordStepMovesOneWordAndClampsAtPageEdges() {
        let words = ["One", "two", "three."]
        expectEqual(PromptNavigation.targetWord(for: .forwardWord, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: words), 1)
        expectEqual(PromptNavigation.targetWord(for: .forwardWord, currentWord: 2, viewportHeight: 0, wordPositions: [:], words: words), 2)
        expectEqual(PromptNavigation.targetWord(for: .forwardWord, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: []), 0)
        expectEqual(PromptNavigation.targetWord(for: .backWord, currentWord: 2, viewportHeight: 0, wordPositions: [:], words: words), 1)
        expectEqual(PromptNavigation.targetWord(for: .backWord, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: words), 0)
    }
    func testSentenceRewindFindsStartOfCurrentSentence() {
        let words = ["Первое", "предложение.", "Второе", "предложение", "подлиннее.", "Третье", "предложение."]
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 4, viewportHeight: 0, wordPositions: [:], words: words), 2)
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 6, viewportHeight: 0, wordPositions: [:], words: words), 5)
    }
    func testRepeatedSentenceRewindGoesToPreviousSentence() {
        let words = ["Первое", "предложение.", "Второе", "предложение.", "Третье", "предложение."]
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 4, viewportHeight: 0, wordPositions: [:], words: words), 2)
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 2, viewportHeight: 0, wordPositions: [:], words: words), 0)
    }
    func testSentenceRewindHandlesBeginningAndUnpunctuatedText() {
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: []), 0)
        expectEqual(PromptNavigation.targetWord(for: .backSentence, currentWord: 2, viewportHeight: 0, wordPositions: [:], words: ["Текст", "без", "пунктуации"]), 0)
    }
    func testForwardSentenceFindsNextSentence() {
        let words = ["Первое", "предложение.", "Второе", "предложение.", "Третье", "предложение."]
        expectEqual(PromptNavigation.targetWord(for: .forwardSentence, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: words), 2)
        expectEqual(PromptNavigation.targetWord(for: .forwardSentence, currentWord: 3, viewportHeight: 0, wordPositions: [:], words: words), 4)
    }
    func testForwardSentenceDoesNotRewindOrFinishAtLastSentence() {
        let words = ["Первое", "предложение.", "Последнее", "длинное", "предложение."]
        expectEqual(PromptNavigation.targetWord(for: .forwardSentence, currentWord: 3, viewportHeight: 0, wordPositions: [:], words: words), 3)
        expectEqual(PromptNavigation.targetWord(for: .forwardSentence, currentWord: 4, viewportHeight: 0, wordPositions: [:], words: words), 4)
        expectEqual(PromptNavigation.targetWord(for: .forwardSentence, currentWord: 0, viewportHeight: 0, wordPositions: [:], words: []), 0)
    }
    func testForwardScreenUsesNextRowAtOneViewportDistance() {
        let positions: [Int: CGFloat] = [0: 30, 1: 30, 2: 130, 3: 130, 4: 230, 5: 330, 6: 430]
        expectEqual(PromptNavigation.targetWord(for: .forwardOneScreen, currentWord: 2, viewportHeight: 150, wordPositions: positions), 5)
    }
    func testForwardScreenClampsAtLastRowWithoutRewinding() {
        let positions: [Int: CGFloat] = [0: 30, 1: 130, 2: 230, 3: 230]
        expectEqual(PromptNavigation.targetWord(for: .forwardOneScreen, currentWord: 0, viewportHeight: 800, wordPositions: positions), 2)
        expectEqual(PromptNavigation.targetWord(for: .forwardOneScreen, currentWord: 3, viewportHeight: 800, wordPositions: positions), 3)
    }
    func testForwardScreenNeedsLayout() {
        expectEqual(PromptNavigation.targetWord(for: .forwardOneScreen, currentWord: 10, viewportHeight: 800, wordPositions: [:]), 10)
    }
    func testSeekClampsNegativeProgress() {
        let playback = PrompterPlayback()
        playback.seek(to: -8)
        expectEqual(playback.wordProgress, 0)
    }
}

/// Mirrors `SpeechRecognizer`'s exact word-splitting and matching pipeline
/// using `SpeechTextAlignment` so tests exercise the production matcher.
private struct SpeechTrackingHarness {
    let sourceText: String
    let annotationRanges: [Range<Int>]
    var recognizedCharCount: Int = 0
    var matchStartOffset: Int = 0
    var recentMatchPositions: [Int] = []

    init(script: String) {
        let collapsed = Self.splitWords(script).joined(separator: " ")
        self.sourceText = collapsed
        self.annotationRanges = SpeechTextAlignment.annotationRanges(in: collapsed)
        self.recognizedCharCount = SpeechTextAlignment.advancePastAnnotations(
            in: collapsed,
            ranges: annotationRanges,
            from: 0
        )
        self.matchStartOffset = self.recognizedCharCount
    }

    static func splitWords(_ text: String) -> [String] {
        let separated: String
        if text.contains("[") {
            let ranges = SpeechTextAlignment.annotationRanges(in: text)
            if ranges.isEmpty {
                separated = text
            } else {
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
                separated = result
            }
        } else {
            separated = text
        }

        let tokens = separated
            .split(omittingEmptySubsequences: true, whereSeparator: { $0.isWhitespace })
            .map(String.init)

        var result: [String] = []
        for token in tokens {
            guard token.contains(where: SpeechTextAlignment.isCJKCharacter) else {
                result.append(token)
                continue
            }
            var buffer = ""
            for char in token {
                if SpeechTextAlignment.isCJKCharacter(char) {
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

    mutating func restartTask() {
        matchStartOffset = recognizedCharCount
        recentMatchPositions = []
    }

    @discardableResult
    mutating func match(spoken: String) -> Int {
        guard !spoken.isEmpty, matchStartOffset < sourceText.count else {
            return recognizedCharCount
        }
        let remainingSource = String(sourceText.dropFirst(matchStartOffset))
        let charResult = SpeechTextAlignment.characterLevelMatch(
            remainingSource: remainingSource,
            spoken: spoken
        )
        let wordResult = SpeechTextAlignment.wordLevelMatch(
            remainingSource: remainingSource,
            spokenWords: Self.splitWords(spoken.lowercased())
        )
        let best = SpeechTextAlignment.bestOffset(
            characterResult: charResult,
            wordResult: wordResult
        )
        let rawCandidate = min(matchStartOffset + best, sourceText.count)
        let candidate = SpeechTextAlignment.advancePastAnnotations(
            in: sourceText,
            ranges: annotationRanges,
            from: rawCandidate
        )
        guard candidate > recognizedCharCount else { return recognizedCharCount }

        recentMatchPositions.append(candidate)
        if recentMatchPositions.count > 3 {
            recentMatchPositions.removeFirst()
        }
        let confirmed = recentMatchPositions.filter { abs($0 - candidate) <= 10 }.count >= 2

        if SpeechTextAlignment.shouldCommit(
            characterResult: charResult,
            wordResult: wordResult,
            current: recognizedCharCount,
            rawCandidate: rawCandidate,
            candidate: candidate,
            confirmed: confirmed
        ) {
            recognizedCharCount = candidate
        }
        return recognizedCharCount
    }

    /// Streams cumulative partial transcripts in chunks to simulate live STT.
    @discardableResult
    mutating func stream(spoken: String, chunkSize: Int = 3) -> Int {
        let chars = Array(spoken)
        var end = 0
        while end < chars.count {
            end = min(end + chunkSize, chars.count)
            match(spoken: String(chars[0..<end]))
        }
        return recognizedCharCount
    }
}

final class SpeechTextAlignmentCJKTests {
    // Realistic 60+ char Chinese passage for issue #171 reproduction
    private let chinesePassage =
        "今天我们来聊聊人工智能的发展趋势，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"

    func testChineseVerbatimTracksToEnd() {
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: chinesePassage)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseOneMisrecognizedCharEveryTwelveTracksToEnd() {
        // Replace every 12th character with an unrelated character
        var chars = Array(chinesePassage)
        for index in stride(from: 11, to: chars.count - 4, by: 12) {
            if SpeechTextAlignment.isCJKCharacter(chars[index]) {
                chars[index] = "丙"
            }
        }
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: String(chars))
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseAdLibExtraSentenceThenContinueTracksToEnd() {
        let spoken =
            "今天我们来聊聊人工智能的发展趋势，其实这个话题最近大家讨论得非常多，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseSkipFourCharsTracksToEnd() {
        // Skip "人工智能" (4 chars)
        let spoken =
            "今天我们来聊聊的发展趋势，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseSkipEightCharsRecoversAndTracksToEnd() {
        // Skip "人工智能的发展趋" (8 chars)
        let spoken =
            "今天我们来聊聊势，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseSkipTwentyCharsRecoversAndTracksToEnd() {
        // Skip "人工智能的发展趋势，以及它如何深刻地改变我" (~20 chars)
        let spoken =
            "今天我们来聊聊们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseParaphraseEightCharsThenReturnRecoversAndTracksToEnd() {
        // Paraphrase "人工智能的发展趋势" with "前沿科技领域新动向" (no shared bridge char) then return verbatim
        let spoken =
            "今天我们来聊聊前沿科技领域新动向，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseSevenConsecutiveMisrecognizedCharsRecoversAndTracksToEnd() {
        // 7 consecutive STT errors replacing "人工智能的发展"
        let spoken =
            "今天我们来聊聊甲乙丙丁戊己庚趋势，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。"
        var tracker = SpeechTrackingHarness(script: chinesePassage)
        tracker.stream(spoken: spoken)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }

    func testChineseRestartTaskLagSixAndFifteenCharsRecoversAndTracksToEnd() {
        // Case A: restartTask() with tracker 8 chars behind where speaker resumes
        var trackerA = SpeechTrackingHarness(script: chinesePassage)
        trackerA.stream(spoken: "今天我们来聊聊")
        let beforeRestartA = trackerA.recognizedCharCount
        expectTrue(beforeRestartA > 0)
        trackerA.restartTask()
        // New recognition task starts 8 CJK chars ahead (skipping "人工智能的发展趋")
        trackerA.stream(spoken: "势，以及它如何深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。")
        expectEqual(trackerA.recognizedCharCount, trackerA.sourceText.count)

        // Case B: restartTask() with tracker 15 CJK chars behind where speaker resumes
        var trackerB = SpeechTrackingHarness(script: chinesePassage)
        trackerB.stream(spoken: "今天我们来聊聊")
        trackerB.restartTask()
        // New recognition task starts 15 CJK chars ahead ("深刻地改变...")
        trackerB.stream(spoken: "深刻地改变我们的日常工作和生活方式，让每个人都能更高效地完成复杂的创作任务。")
        expectEqual(trackerB.recognizedCharCount, trackerB.sourceText.count)
    }

    func testUnrelatedChineseOffScriptSpeechDoesNotFalseJump() {
        let script =
            "人工智能技术正在深刻地改变医疗诊断、金融风控和自动驾驶等核心领域的发展方向，为各行各业带来前所未有的效率提升。"
        let unrelated =
            "我觉得这个问题是很重要的，大家在平时一定要注意一下了，你说对不对呢？其实我昨天在家的时候也是这么想的。"
        var tracker = SpeechTrackingHarness(script: script)
        tracker.stream(spoken: unrelated)
        expectEqual(tracker.recognizedCharCount, 0)
    }

    func testRepeatedTwoAndThreeCharChinesePhraseDoesNotFalseJump() {
        // Script contains "我们的" far ahead; off-script speech also says "我们的" (only 3 chars)
        let script =
            "请先确认麦克风电量充足，然后检查灯光亮度与镜头构图，最后调整我们的日常工作和生活方式。"
        let offScriptWithCommonPhrases =
            "不好意思打断一下，我们的是否需要重新测试？我们的会议改到明天下午了，大家记得通知。"
        var tracker = SpeechTrackingHarness(script: script)
        tracker.stream(spoken: offScriptWithCommonPhrases)
        expectEqual(tracker.recognizedCharCount, 0)
    }

    func testBoundedForwardWindowDoesNotJumpToFarRepeatedPhrase() {
        // Place the same 4-char phrase >70 CJK chars ahead; speaking it at offset 0 must NOT jump across the whole script
        let filler =
            "第一段内容介绍背景情况与历史演进过程，详细梳理过去十年间各个阶段的关键节点与核心里程碑，同时对比不同行业在实际落地过程中的挑战与应对策略。"
        let script = "开场白先做简单介绍，\(filler)核心里程碑之后继续深入讨论未来规划。"
        var tracker = SpeechTrackingHarness(script: script)
        // "未来规划" is >80 CJK chars ahead — outside the bounded look-ahead window
        tracker.stream(spoken: "随便聊聊未来规划的事情")
        expectEqual(tracker.recognizedCharCount, 0)
    }

    func testMixedEnglishChineseAndBracketAnnotationsTrackCleanly() {
        let script =
            "今天我们来演示 Textream [微笑停顿两秒] 如何通过 Swift 实现高效的语音追踪功能。"
        // Skip "Textream" + annotation and 3 chars? No, read verbatim across annotation first
        var verbatim = SpeechTrackingHarness(script: script)
        verbatim.stream(spoken: "今天我们来演示 Textream 如何通过 Swift 实现高效的语音追踪功能。")
        expectEqual(verbatim.recognizedCharCount, verbatim.sourceText.count)

        // Also test skipping past the annotation + 6 Chinese chars
        var skipped = SpeechTrackingHarness(script: script)
        skipped.stream(spoken: "今天我们来演示实现高效的语音追踪功能。")
        expectEqual(skipped.recognizedCharCount, skipped.sourceText.count)
    }

    func testEnglishScriptNoRegressions() {
        let script = "Welcome everyone to our presentation today. We are excited to share our latest progress with the team."
        var verbatim = SpeechTrackingHarness(script: script)
        verbatim.stream(spoken: script, chunkSize: 12)
        expectEqual(verbatim.recognizedCharCount, verbatim.sourceText.count)

        // Ad-lib in the middle then continue
        var adlib = SpeechTrackingHarness(script: script)
        adlib.stream(
            spoken: "Welcome everyone to our presentation today. Thanks for joining us early. We are excited to share our latest progress with the team.",
            chunkSize: 12
        )
        expectEqual(adlib.recognizedCharCount, adlib.sourceText.count)

        // Skip 1 word in English then continue
        var skipped = SpeechTrackingHarness(script: script)
        skipped.stream(
            spoken: "Welcome everyone our presentation today. We are excited to share our latest progress with the team.",
            chunkSize: 12
        )
        expectEqual(skipped.recognizedCharCount, skipped.sourceText.count)
    }

    func testJapaneseScriptVerbatimAndSkipRecovers() {
        let script = "本日は新しい製品の発表にお越しいただき誠にありがとうございます。これから主な機能について詳しくご説明いたします。"
        var verbatim = SpeechTrackingHarness(script: script)
        verbatim.stream(spoken: script)
        expectEqual(verbatim.recognizedCharCount, verbatim.sourceText.count)

        // Skip 10 Japanese characters ("製品の発表にお越しいただ")
        let skippedSpoken = "本日は新しいき誠にありがとうございます。これから主な機能について詳しくご説明いたします。"
        var skipped = SpeechTrackingHarness(script: script)
        skipped.stream(spoken: skippedSpoken)
        expectEqual(skipped.recognizedCharCount, skipped.sourceText.count)
    }

    func testKoreanScriptNoRegressions() {
        let script = "안녕하세요 [웃으며 말하기] 오늘 발표에 참석해 주셔서 진심으로 감사합니다."
        var tracker = SpeechTrackingHarness(script: script)
        tracker.stream(spoken: "안녕하세요 오늘 발표에 참석해 주셔서 진심으로 감사합니다.", chunkSize: 6)
        expectEqual(tracker.recognizedCharCount, tracker.sourceText.count)
    }
}

let tests = PromptNavigationTests()
tests.testRewindsOneViewportToStartOfTargetLine()
tests.testRewindClampsAtBeginning()
tests.testBeginningIgnoresCurrentPosition()
tests.testRewindCanReachWordsOutsideVisibleRows()
tests.testMissingLayoutDoesNotUnexpectedlyRestart()
tests.testExternalFirstLineStartsAtCenter()
tests.testExternalCurrentLineRemainsCentered()
tests.testSeekPreservesPauseAndSignalsRepeatedReset()
tests.testSeekClampsNegativeProgress()
tests.testRewindIgnoresStaleVisibleWordMeasurements()
tests.testReadingKeyboardBindings()
tests.testReadingKeysDoNotCaptureEditingCombinations()
tests.testSentenceRewindFindsStartOfCurrentSentence()
tests.testRepeatedSentenceRewindGoesToPreviousSentence()
tests.testSentenceRewindHandlesBeginningAndUnpunctuatedText()
tests.testForwardSentenceFindsNextSentence()
tests.testForwardSentenceDoesNotRewindOrFinishAtLastSentence()
tests.testForwardScreenUsesNextRowAtOneViewportDistance()
tests.testForwardScreenClampsAtLastRowWithoutRewinding()
tests.testForwardScreenNeedsLayout()
tests.testWordStepMovesOneWordAndClampsAtPageEdges()
tests.testReadingWindowActionBindings()

let cjkTests = SpeechTextAlignmentCJKTests()
cjkTests.testChineseVerbatimTracksToEnd()
cjkTests.testChineseOneMisrecognizedCharEveryTwelveTracksToEnd()
cjkTests.testChineseAdLibExtraSentenceThenContinueTracksToEnd()
cjkTests.testChineseSkipFourCharsTracksToEnd()
cjkTests.testChineseSkipEightCharsRecoversAndTracksToEnd()
cjkTests.testChineseSkipTwentyCharsRecoversAndTracksToEnd()
cjkTests.testChineseParaphraseEightCharsThenReturnRecoversAndTracksToEnd()
cjkTests.testChineseSevenConsecutiveMisrecognizedCharsRecoversAndTracksToEnd()
cjkTests.testChineseRestartTaskLagSixAndFifteenCharsRecoversAndTracksToEnd()
cjkTests.testUnrelatedChineseOffScriptSpeechDoesNotFalseJump()
cjkTests.testRepeatedTwoAndThreeCharChinesePhraseDoesNotFalseJump()
cjkTests.testBoundedForwardWindowDoesNotJumpToFarRepeatedPhrase()
cjkTests.testMixedEnglishChineseAndBracketAnnotationsTrackCleanly()
cjkTests.testEnglishScriptNoRegressions()
cjkTests.testJapaneseScriptVerbatimAndSkipRecovers()
cjkTests.testKoreanScriptNoRegressions()

print("38 tests; \(failures) failed")
exit(failures == 0 ? 0 : 1)
