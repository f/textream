import AVFoundation
import Foundation
import Speech

/// SFSpeechRecognizer, by network or on this Mac.
final class ClassicLane: TranscriptionLane {
    let language: String
    private let recognizer: SFSpeechRecognizer
    private let request = SFSpeechAudioBufferRecognitionRequest()
    private var task: SFSpeechRecognitionTask?
    private var format: AVAudioFormat?
    private(set) var partial: LaneTranscript?
    private(set) var result: LaneTranscript?
    private(set) var error: Error?
    private(set) var isDone = false

    init?(language: String, plan: SpeechPlan) {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)), recognizer.isAvailable else { return nil }
        self.language = language
        self.recognizer = recognizer
        recognizer.queue = .main
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = plan.punctuation
        request.requiresOnDeviceRecognition = plan.onDeviceOnly
        request.contextualStrings = plan.vocabulary
    }

    func start(rate: Double, onChange: @escaping () -> Void) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
            throw VoiceFailure("Unsupported microphone format.")
        }
        self.format = format
        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            guard let self, !self.isDone else { return }
            if let result {
                let transcript = Self.transcript(result.bestTranscription)
                if result.isFinal {
                    self.result = transcript
                    self.isDone = true
                } else { self.partial = transcript }
            }
            if let error, !self.isDone {
                self.error = error
                self.isDone = true
            }
            onChange()
        }
    }

    func append(_ samples: [Float]) throws {
        guard !isDone, let format else { return }
        for start in stride(from: 0, to: samples.count, by: 4096) {
            let count = min(4096, samples.count - start)
            guard let buffer = AVAudioPCMBuffer(mono: samples[start..<(start + count)], format: format) else {
                throw VoiceFailure("Cannot prepare audio.")
            }
            request.append(buffer)
        }
    }

    func end() { request.endAudio() }

    func cancel() {
        isDone = true
        task?.cancel()
    }

    private static func transcript(_ transcription: SFTranscription) -> LaneTranscript {
        let string = transcription.formattedString as NSString
        let confidence = LanguageChoice.confidence(transcription.segments.compactMap { segment in
            let range = segment.substringRange
            guard range.location >= 0, range.location <= string.length,
                  range.length >= 0, range.length <= string.length - range.location else { return nil }
            return (string.substring(with: range), Double(segment.confidence))
        })
        return LaneTranscript(text: transcription.formattedString, spans: spans(transcription), confidence: confidence)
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
}

nonisolated extension AVAudioPCMBuffer {
    convenience init?(mono samples: ArraySlice<Float>, format: AVAudioFormat) {
        self.init(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))
        guard let data = floatChannelData?[0] else { return nil }
        frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { if let base = $0.baseAddress { data.update(from: base, count: $0.count) } }
    }
}
