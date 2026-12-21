import AVFoundation
import Foundation
import Speech

/// SpeechAnalyzer with DictationTranscriber or SpeechTranscriber. Audio stays on this Mac.
@available(macOS 26, *)
final class AnalyzerLane: TranscriptionLane {
    nonisolated struct Piece: Sendable {
        let text: String
        let runs: [(text: String, start: Double, duration: Double, confidence: Double)]
        let isFinal: Bool
    }

    let language: String
    private let plan: SpeechPlan
    private let samples: AsyncStream<[Float]>
    private let input: AsyncStream<[Float]>.Continuation
    private var work: Task<Void, Never>?
    private var finals = [Piece]()
    private var volatile: Piece?
    private(set) var partial: LaneTranscript?
    private(set) var result: LaneTranscript?
    private(set) var error: Error?
    private(set) var isDone = false

    init(language: String, plan: SpeechPlan) {
        self.language = language
        self.plan = plan
        (samples, input) = AsyncStream.makeStream()
    }

    func start(rate: Double, onChange: @escaping () -> Void) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw VoiceFailure("Unsupported microphone format.")
        }
        let (language, plan, samples) = (language, plan, samples)
        let (pieces, output) = AsyncThrowingStream<Piece, Error>.makeStream()
        let analysis = Task.detached {
            do {
                try await Self.analyze(samples, format: format, language: language, plan: plan) { output.yield($0) }
                output.finish()
            } catch { output.finish(throwing: error) }
        }
        work = Task { [weak self] in
            var failure: Error?
            await withTaskCancellationHandler {
                do { for try await piece in pieces { self?.receive(piece, onChange) } } catch { failure = error }
            } onCancel: { analysis.cancel() }
            guard let self, !self.isDone else { return }
            if let failure { self.error = failure } else { self.result = self.transcript() }
            self.isDone = true
            onChange()
        }
    }

    func append(_ samples: [Float]) throws { input.yield(samples) }
    func end() { input.finish() }

    func cancel() {
        isDone = true
        input.finish()
        work?.cancel()
    }

    private func receive(_ piece: Piece, _ onChange: () -> Void) {
        guard !isDone else { return }
        if piece.isFinal {
            finals.append(piece)
            volatile = nil
        } else { volatile = piece }
        partial = transcript()
        onChange()
    }

    private func transcript() -> LaneTranscript { Self.transcript(finals + (volatile.map { [$0] } ?? [])) }

    /// Results arrive in sections that do not always include the space between them.
    static func transcript(_ pieces: [Piece]) -> LaneTranscript {
        var spans = [SpeechSpan]()
        var confidences = [(text: String, confidence: Double)]()
        for piece in pieces where !piece.text.isEmpty {
            let joins = spans.last?.text.last.map { ".!?…,;:".contains($0) || ($0.isLetter && !$0.isIdeographic) || $0.isNumber } ?? false
            let needsSpace = joins && piece.text.first.map { ($0.isLetter && !$0.isIdeographic) || $0.isNumber } == true
            for (index, run) in piece.runs.enumerated() {
                spans.append(SpeechSpan(text: (index == 0 && needsSpace ? " " : "") + run.text, start: run.start, duration: run.duration))
                confidences.append((run.text, run.confidence))
            }
        }
        return LaneTranscript(text: spans.map(\.text).joined(), spans: spans, confidence: LanguageChoice.confidence(confidences))
    }

    @concurrent nonisolated private static func analyze(_ samples: AsyncStream<[Float]>, format: AVAudioFormat, language: String,
                                                        plan: SpeechPlan, output: @escaping @Sendable (Piece) -> Void) async throws {
        let locale = Locale(identifier: language)
        if plan.model == .transcriber {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults],
                                           attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            try await run(module, samples, format, plan) {
                for try await result in module.results { output(piece(result.text, isFinal: result.isFinal)) }
            }
        } else {
            let module = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: plan.punctuation ? [.punctuation] : [],
                                              reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange, .transcriptionConfidence])
            try await run(module, samples, format, plan) {
                for try await result in module.results { output(piece(result.text, isFinal: result.isFinal)) }
            }
        }
    }

    @concurrent nonisolated private static func run(_ module: any SpeechModule, _ samples: AsyncStream<[Float]>, _ format: AVAudioFormat,
                                                    _ plan: SpeechPlan, results: @escaping @Sendable () async throws -> Void) async throws {
        let analyzer = SpeechAnalyzer(modules: [module])
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: format),
              let converter = AVAudioConverter(from: format, to: target) else {
            throw VoiceFailure("This speech model is not installed.")
        }
        converter.primeMethod = .none
        if !plan.vocabulary.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = plan.vocabulary
            try await analyzer.setContext(context)
        }
        let (inputs, feed) = AsyncStream<AnalyzerInput>.makeStream()
        let reader = Task { try await results() }
        do {
            try await analyzer.start(inputSequence: inputs)
            for await chunk in samples {
                guard let buffer = AVAudioPCMBuffer(mono: chunk[...], format: format) else { continue }
                if let converted = try convert(buffer, with: converter, to: target) { feed.yield(AnalyzerInput(buffer: converted)) }
            }
            try Task.checkCancellation()
            if let rest = try convert(nil, with: converter, to: target) { feed.yield(AnalyzerInput(buffer: rest)) }
            feed.finish()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            try await reader.value
        } catch {
            feed.finish()
            await analyzer.cancelAndFinishNow()
            reader.cancel()
            throw error
        }
    }

    /// Nil input flushes the samples the rate converter still holds.
    nonisolated private static func convert(_ buffer: AVAudioPCMBuffer?, with converter: AVAudioConverter,
                                            to format: AVAudioFormat) throws -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer?.frameLength ?? 4096) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { throw VoiceFailure("Cannot prepare audio.") }
        nonisolated(unsafe) var pending = buffer
        var failure: NSError?
        let status = converter.convert(to: output, error: &failure) { _, state in
            if let next = pending {
                pending = nil
                state.pointee = .haveData
                return next
            }
            state.pointee = buffer == nil ? .endOfStream : .noDataNow
            return nil
        }
        if status == .error { throw failure ?? VoiceFailure("Cannot convert audio.") }
        return output.frameLength > 0 ? output : nil
    }

    nonisolated private static func piece(_ text: AttributedString, isFinal: Bool) -> Piece {
        let runs = text.runs.map { run in
            let start = run.audioTimeRange?.start.seconds ?? 0
            let duration = run.audioTimeRange?.duration.seconds ?? 0
            let timed = start.isFinite && duration.isFinite && start >= 0 && duration > 0
            return (text: String(text[run.range].characters), start: timed ? start : 0, duration: timed ? duration : 0,
                    confidence: run.transcriptionConfidence ?? 0)
        }
        return Piece(text: String(text.characters), runs: runs, isFinal: isFinal)
    }
}

private extension Character {
    /// Scripts written without spaces between words.
    var isIdeographic: Bool {
        unicodeScalars.first.map { $0.properties.isIdeographic || (0x3040...0x30FF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) } ?? false
    }
}
