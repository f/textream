import Foundation
import AVFoundation
import NaturalLanguage
import Speech

protocol VoiceTranscriber {
    /// Language of the lane currently shown, if known.
    var activeLanguage: String? { get }
    func authorize() async -> Bool
    func begin(rate: Double, languages: [String], partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws
    func append(_ samples: [Float]) throws
    func end()
    func cancel()
}

// Runs one Apple Speech request per language on the same audio. In fixed mode
// there is one lane. In multilingual mode each request is decided by the lane
// with the most confident final transcript, so a session follows language
// changes at every request boundary.
final class AppleTranscriber: VoiceTranscriber {
    private final class Lane {
        let language: String
        let recognizer: SFSpeechRecognizer
        let request: SFSpeechAudioBufferRecognitionRequest
        var task: SFSpeechRecognitionTask?
        var partial: SFTranscription?
        var result: SFTranscription?
        var error: Error?
        var done = false

        init(language: String, recognizer: SFSpeechRecognizer, request: SFSpeechAudioBufferRecognitionRequest) {
            self.language = language
            self.recognizer = recognizer
            self.request = request
        }
    }

    private var lanes = [Lane]()
    private var format: AVAudioFormat?
    private var generation = 0
    private var partialHandler: (([SpeechSpan]) -> Void)?
    private var completionHandler: ((Result<[SpeechSpan], Error>) -> Void)?
    private(set) var activeLanguage: String?

    static var supported: Set<String> { Set(SFSpeechRecognizer.supportedLocales().map(\.identifier)) }

    static var languages: [String] {
        supported.sorted { name($0) < name($1) }
    }

    static func name(_ id: String) -> String { Locale.current.localizedString(forIdentifier: id) ?? id }

    static var language: String {
        let preferred = UserDefaults.standard.string(forKey: "speechLocale") ?? Locale.current.identifier
        if supported.contains(preferred) { return preferred }
        return SFSpeechRecognizer()?.locale.identifier ?? preferred
    }

    func authorize() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
    }

    func cancel() {
        generation += 1
        for lane in lanes { lane.task?.cancel() }
        lanes.removeAll()
        format = nil
        partialHandler = nil
        completionHandler = nil
    }

    func begin(rate: Double, languages: [String], partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws {
        let sticky = activeLanguage
        cancel()
        let token = generation
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw VoiceFailure("Unsupported microphone format.")
        }
        var lanes = [Lane]()
        for language in languages {
            guard let service = SFSpeechRecognizer(locale: Locale(identifier: language)), service.isAvailable else { continue }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.taskHint = .dictation
            request.addsPunctuation = true
            service.queue = .main
            lanes.append(Lane(language: language, recognizer: service, request: request))
        }
        guard !lanes.isEmpty else { throw VoiceFailure("Speech unavailable. Check language and network.") }
        self.format = format
        self.lanes = lanes
        partialHandler = partial
        completionHandler = completion
        // Live text starts in the language that won the previous request.
        activeLanguage = lanes.contains { $0.language == sticky } ? sticky : lanes[0].language
        for lane in lanes {
            lane.task = lane.recognizer.recognitionTask(with: lane.request) { [weak self, weak lane] result, error in
                guard let self, let lane, token == self.generation, !lane.done else { return }
                if let result {
                    if result.isFinal {
                        lane.result = result.bestTranscription
                        lane.done = true
                        self.settle()
                        return
                    }
                    lane.partial = result.bestTranscription
                    self.showPartial()
                }
                if let error {
                    lane.error = error
                    lane.done = true
                    self.settle()
                }
            }
        }
    }

    // Partial results carry no confidence. Show the sticky lane and fall back
    // to another lane only while the sticky lane has heard nothing.
    private func showPartial() {
        let current = lanes.first { $0.language == activeLanguage }
        let lane = current.flatMap { $0.partial?.formattedString.isEmpty == false ? $0 : nil }
            ?? lanes.max { ($0.partial?.formattedString.count ?? 0) < ($1.partial?.formattedString.count ?? 0) }
        guard let lane, let partial = lane.partial, !partial.formattedString.isEmpty else { return }
        activeLanguage = lane.language
        partialHandler?(Self.spans(partial))
    }

    private func settle() {
        guard lanes.allSatisfy(\.done), let completion = completionHandler else { return }
        completionHandler = nil
        let finished = lanes.filter { $0.result != nil }
        let candidates = finished.map { lane -> LanguageCandidate in
            let transcript = lane.result!
            let string = transcript.formattedString as NSString
            let confidence = LanguageChoice.confidence(transcript.segments.compactMap { segment in
                let range = segment.substringRange
                guard range.location >= 0, range.location <= string.length,
                      range.length >= 0, range.length <= string.length - range.location else { return nil }
                return (string.substring(with: range), Double(segment.confidence))
            })
            return LanguageCandidate(language: lane.language, spans: Self.spans(transcript),
                                     confidence: confidence, textMatches: textMatches(transcript.formattedString, lane.language))
        }
        if let index = LanguageChoice.best(candidates, current: activeLanguage) {
            activeLanguage = candidates[index].language
            completion(.success(candidates[index].spans))
        } else if !finished.isEmpty {
            completion(.success([]))
        } else {
            let lane = lanes.first { $0.language == activeLanguage } ?? lanes[0]
            completion(.failure(lane.error ?? VoiceFailure("Speech ended without a result.")))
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
        if code == "yue" { return nil }
        return NLLanguage(rawValue: code)
    }

    private static func spans(_ transcript: SFTranscription) -> [SpeechSpan] {
        let string = transcript.formattedString as NSString
        let segments = transcript.segments
        var cursor = 0
        var spans = [SpeechSpan]()
        for (index, segment) in segments.enumerated() {
            let range = segment.substringRange
            guard range.location >= 0, range.location <= string.length,
                  range.length >= 0, range.length <= string.length - range.location else {
                spans.removeAll()
                break
            }
            let end = index == segments.count - 1 ? string.length : NSMaxRange(range)
            guard end >= cursor, end <= string.length, segment.timestamp.isFinite, segment.duration.isFinite else {
                spans.removeAll()
                break
            }
            let piece = string.substring(with: NSRange(location: cursor, length: end - cursor))
            if segment.duration > 0, segment.timestamp >= 0 {
                spans.append(SpeechSpan(text: piece, start: segment.timestamp, duration: segment.duration))
            } else if !spans.isEmpty {
                let last = spans.removeLast()
                spans.append(SpeechSpan(text: last.text + piece, start: last.start, duration: last.duration))
            } else {
                spans.append(SpeechSpan(text: piece, start: 0, duration: 0))
            }
            cursor = end
        }
        if spans.isEmpty && string.length > 0 {
            return [SpeechSpan(text: transcript.formattedString, start: 0, duration: 0)]
        }
        return spans
    }

    func append(_ samples: [Float]) throws {
        guard let format, !lanes.isEmpty else { throw VoiceFailure("Speech session ended.") }
        for start in stride(from: 0, to: samples.count, by: 4096) {
            let count = min(4096, samples.count - start)
            for lane in lanes where !lane.done {
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                      let data = buffer.floatChannelData?[0] else { throw VoiceFailure("Cannot prepare audio.") }
                buffer.frameLength = buffer.frameCapacity
                samples.withUnsafeBufferPointer { data.update(from: $0.baseAddress!.advanced(by: start), count: count) }
                lane.request.append(buffer)
            }
        }
    }

    func end() { for lane in lanes { lane.request.endAudio() } }
}
