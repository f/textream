import Foundation
import NaturalLanguage

protocol VoiceTranscriber {
    /// Language of the lane currently shown, if known.
    var activeLanguage: String? { get }
    func begin(rate: Double, plan: SpeechPlan, partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws
    func append(_ samples: [Float]) throws
    func end()
    func cancel()
}

// Runs one lane per language on the same audio. In fixed mode there is one lane.
// In multilingual mode each request is decided by the lane with the most confident
// final transcript, so a session follows language changes at every request boundary.
final class LaneTranscriber: VoiceTranscriber {
    typealias LaneFactory = (_ language: String, _ plan: SpeechPlan) -> (any TranscriptionLane)?

    private let makeLane: LaneFactory
    private let grace: Duration
    private var lanes = [any TranscriptionLane]()
    private var generation = 0
    private var partialHandler: (([SpeechSpan]) -> Void)?
    private var completionHandler: ((Result<[SpeechSpan], Error>) -> Void)?
    private var deadline: Task<Void, Never>?
    /// Language that won the previous request. It leads the next one and wins near ties.
    private var winner: String?
    private(set) var activeLanguage: String?

    init(grace: Duration = .seconds(3), makeLane: @escaping LaneFactory = LaneTranscriber.appleLane) {
        self.grace = grace
        self.makeLane = makeLane
    }

    static func appleLane(_ language: String, _ plan: SpeechPlan) -> (any TranscriptionLane)? {
        if plan.model == .dictation || plan.model == .transcriber {
            guard #available(macOS 26, *) else { return nil }
            return AnalyzerLane(language: language, plan: plan)
        }
        return ClassicLane(language: language, plan: plan)
    }

    func cancel() {
        generation += 1
        deadline?.cancel()
        for lane in lanes { lane.cancel() }
        lanes.removeAll()
        partialHandler = nil
        completionHandler = nil
    }

    func begin(rate: Double, plan: SpeechPlan, partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws {
        cancel()
        let token = generation
        let lanes = plan.languages.compactMap { makeLane($0, plan) }
        guard !lanes.isEmpty else { throw VoiceFailure("Speech unavailable. Check language and network.") }
        self.lanes = lanes
        partialHandler = partial
        completionHandler = completion
        if !lanes.contains(where: { $0.language == winner }) { winner = nil }
        activeLanguage = winner ?? lanes[0].language
        do {
            for lane in lanes {
                try lane.start(rate: rate) { [weak self, weak lane] in
                    guard let self, let lane, token == self.generation else { return }
                    if lane.isDone { self.settle() } else { self.showPartial() }
                }
            }
        } catch {
            cancel()
            throw error
        }
    }

    func append(_ samples: [Float]) throws {
        guard !lanes.isEmpty else { throw VoiceFailure("Speech session ended.") }
        for lane in lanes where !lane.isDone { try lane.append(samples) }
    }

    func end() {
        for lane in lanes where !lane.isDone { lane.end() }
        guard lanes.count > 1 else { return }
        // One stalled language must not hold back a finished one.
        let token = generation
        deadline = Task { [weak self, grace] in
            while !Task.isCancelled {
                try? await Task.sleep(for: grace)
                guard let self, !Task.isCancelled, token == self.generation, self.completionHandler != nil else { return }
                if self.lanes.contains(where: { $0.result?.text.isEmpty == false }) { self.settle(force: true) }
            }
        }
    }

    // Partial results carry no reliable confidence. Show the previous winner and fall
    // back to another lane only while it has heard nothing.
    private func showPartial() {
        let heard = lanes.filter { $0.error == nil && $0.partial?.text.isEmpty == false }
        guard let lane = heard.first(where: { $0.language == winner })
                ?? heard.max(by: { $0.partial!.text.count < $1.partial!.text.count }), let partial = lane.partial else { return }
        activeLanguage = lane.language
        partialHandler?(partial.spans)
    }

    private func settle(force: Bool = false) {
        guard force || lanes.allSatisfy(\.isDone), let completion = completionHandler else { return }
        completionHandler = nil
        deadline?.cancel()
        let shown = lanes.first { $0.language == activeLanguage } ?? lanes[0]
        var candidates = lanes.compactMap { lane in
            lane.result.map {
                LanguageCandidate(language: lane.language, spans: $0.spans, confidence: $0.confidence,
                                  textMatches: textMatches($0.text, lane.language))
            }
        }
        let finished = !candidates.isEmpty
        // The shown lane heard speech but lost its result. Replace its text only with
        // a transcript that is convincing on its own.
        let interrupted = shown.result == nil ? shown.partial.flatMap { $0.text.isEmpty ? nil : $0 } : nil
        if interrupted != nil { candidates.removeAll { $0.textMatches == false || $0.confidence < 0.5 } }
        if let index = LanguageChoice.best(candidates, current: winner) {
            winner = candidates[index].language
            activeLanguage = winner
            completion(.success(candidates[index].spans))
        } else if let interrupted, finished {
            completion(.success(interrupted.spans))
        } else if finished {
            completion(.success([]))
        } else {
            completion(.failure(shown.error ?? VoiceFailure("Speech ended without a result.")))
        }
    }

    private func textMatches(_ text: String, _ language: String) -> Bool? {
        let candidates = Set(lanes.compactMap { Self.textLanguage($0.language) })
        guard candidates.count > 1, text.count >= 12, let own = Self.textLanguage(language) else { return nil }
        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = Array(candidates)
        recognizer.processString(text)
        return recognizer.dominantLanguage.map { $0 == own }
    }

    private static func textLanguage(_ identifier: String) -> NLLanguage? {
        let locale = Locale(identifier: identifier)
        guard let code = locale.language.languageCode?.identifier else { return nil }
        if code == "zh" {
            let region = locale.region?.identifier
            return region == "TW" || region == "HK" || region == "MO" ? .traditionalChinese : .simplifiedChinese
        }
        // NaturalLanguage does not know Cantonese or Wu and reads romanized Hindi as English.
        if code == "yue" || code == "wuu" || identifier.hasSuffix("translit") { return nil }
        return NLLanguage(rawValue: code)
    }
}
