import CTranscribe
import Foundation

/// Static facts about a diarization model.
public struct DiarizeInfo: Sendable, Equatable {
    /// Input PCM rate (16000).
    public let sampleRate: Int32
    /// `SpeakerSegment.speakerId` is in `1...maxSpeakers`.
    public let maxSpeakers: Int32
    /// `DiarizeSession.stream(options:)` is available.
    public let supportsStreaming: Bool

    public init(sampleRate: Int32, maxSpeakers: Int32, supportsStreaming: Bool = false) {
        self.sampleRate = sampleRate
        self.maxSpeakers = maxSpeakers
        self.supportsStreaming = supportsStreaming
    }
}

/// Every turn since a diarization stream began. A turn with
/// `t1Ms == processedMs` is still open; the rest are final. After `flush` all
/// are closed and equal a run over the same audio.
public struct DiarizeUpdate: Sendable, Equatable {
    public let segments: [SpeakerSegment]
    public let processedMs: Int64
}

public struct DiarizeOptions: Sendable {
    public var family: DiarizeExtension?
    public init(family: DiarizeExtension? = nil) { self.family = family }
}

extension Model {
    /// Throws `.unsupportedRole` when `roles` lacks `.diarize`.
    public var diarizeInfo: DiarizeInfo {
        get throws {
            var info = transcribe_diarize_info()
            transcribe_diarize_info_init(&info)
            try TranscribeError.check(transcribe_diarize_get_info(ptr, &info), context: "diarize_get_info")
            return DiarizeInfo(
                sampleRate: info.sample_rate, maxSpeakers: info.max_speakers,
                supportsStreaming: info.supports_streaming)
        }
    }

    /// Create a DIARIZE session (`threads` 0 = library default). Throws
    /// `.unsupportedRole` when `roles` lacks `.diarize`.
    public func diarizeSession(threads: Int32 = 0) throws -> DiarizeSession {
        var params = transcribe_diarize_session_params()
        transcribe_diarize_session_params_init(&params)
        params.n_threads = threads
        var out: OpaquePointer?
        try TranscribeError.check(
            transcribe_diarize_session_init(ptr, &params, &out), context: "creating diarize session")
        guard let out else {
            throw TranscribeError.other(status: 0, message: "null diarize session handle")
        }
        return DiarizeSession(model: self, ptr: out)
    }
}

/// A DIARIZE-role session: who spoke when. Same threading and lifetime
/// contract as `Session` (single-threaded; holds its `Model` alive), and its
/// runs share the model's compute lock and stream lease with every `Session`.
public final class DiarizeSession {
    let model: Model
    let ptr: OpaquePointer
    /// Strong ref to the installed cancellation token (see `Session`).
    var cancelToken: CancellationToken?
    /// Bumped by `stream` and by a `run` past validation (it ends the stream);
    /// older `DiarizeStream`s have ended. Guarded by the compute lock.
    var streamGeneration = 0

    /// `transcribe_diarize_run` statuses that leave a live stream untouched.
    static let preClearRejections: [transcribe_status] = [
        TRANSCRIBE_ERR_INVALID_ARG, TRANSCRIBE_ERR_BAD_STRUCT_SIZE, TRANSCRIBE_ERR_UNSUPPORTED_ROLE,
    ]

    init(model: Model, ptr: OpaquePointer) {
        self.model = model
        self.ptr = ptr
    }

    deinit { transcribe_diarize_session_free(ptr) }

    /// Diarize one recording (16 kHz mono float32). Rows are grouped by
    /// speaker, time-ordered within a speaker; speakers may overlap.
    public func run(_ pcm: [Float], options: DiarizeOptions = .init()) throws -> [SpeakerSegment] {
        try model.withCompute(
            busyIfStreaming: "a stream is active on this model; finish or drop it before diarize run()"
        ) {
            let status = withDiarizeExtension(options.family) { ext in
                var params = transcribe_diarize_params()
                transcribe_diarize_params_init(&params)
                params.family = ext
                return pcm.withUnsafeBufferPointer {
                    transcribe_diarize_run(ptr, $0.baseAddress, Int32($0.count), &params)
                }
            }
            if !Self.preClearRejections.contains(status) {
                streamGeneration += 1  // the run got past validation: it ended a live stream
            }
            try TranscribeError.check(status, context: "diarize_run")
            return copySegments()
        }
    }

    /// Start a stream (ending any live one); `options` as for `run`. The default
    /// preset is the offline one: pass `.lowLatency` for live use. Throws
    /// `.busy` under an ASR stream lease, `.notImplemented` unless
    /// `supportsStreaming`.
    public func stream(options: DiarizeOptions = .init()) throws -> DiarizeStream {
        try model.withCompute(
            busyIfStreaming: "a stream is active on this model; finish or drop it before diarize stream()"
        ) {
            let status = withDiarizeExtension(options.family) { ext in
                var params = transcribe_diarize_params()
                transcribe_diarize_params_init(&params)
                params.family = ext
                return transcribe_diarize_stream_begin(ptr, &params)
            }
            try TranscribeError.check(status, context: "diarize_stream_begin")
            streamGeneration += 1
            return DiarizeStream(session: self, generation: streamGeneration)
        }
    }

    /// Call under the compute lock.
    func copySegments() -> [SpeakerSegment] {
        (0..<transcribe_diarize_n_segments(ptr)).map { i in
            var s = transcribe_speaker_segment(); transcribe_speaker_segment_init(&s)
            _ = transcribe_diarize_get_segment(ptr, i, &s)
            return SpeakerSegment(s)
        }
    }

    /// Call under the compute lock.
    func copyUpdate() throws -> DiarizeUpdate {
        var res = transcribe_diarize_result(); transcribe_diarize_result_init(&res)
        try TranscribeError.check(transcribe_diarize_get_result(ptr, &res), context: "diarize_get_result")
        return DiarizeUpdate(segments: copySegments(), processedMs: res.processed_ms)
    }

    /// `run` hopped off the caller's thread/actor onto a background queue, with
    /// Swift task cancellation bridged to the native abort. Same contract as
    /// `Session.run(_:options:) async`: a caller-installed token takes
    /// precedence, and the bridged token is removed when the call returns.
    public func run(_ pcm: [Float], options: DiarizeOptions = .init()) async throws -> [SpeakerSegment] {
        nonisolated(unsafe) let this = self
        let bridged = (cancelToken == nil) ? CancellationToken() : nil
        if let bridged { setCancellationToken(bridged) }
        defer { if bridged != nil { clearCancellationToken() } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (cont: CheckedContinuation<[SpeakerSegment], Error>) in
                DispatchQueue.global().async {
                    cont.resume(with: Result { try this.run(pcm, options: options) })
                }
            }
        } onCancel: {
            bridged?.cancel()
        }
    }

    /// Timings of the last run, stream begin, feed or flush (`decodeMs` is 0).
    public var timings: Timings {
        var t = transcribe_timings(); transcribe_timings_init(&t)
        _ = transcribe_diarize_get_timings(ptr, &t)
        return Timings(t)
    }
}

/// A live diarization stream: feed 16 kHz mono pieces of any size; each call
/// returns the whole `DiarizeUpdate`. `flush` equals `run` on all fed audio.
/// `reset` or release ends it; after any end (also abort, error, `run`, a newer
/// stream) `feed` / `flush` throw `.invalidArgument`. Single-threaded.
public final class DiarizeStream {
    let session: DiarizeSession
    let generation: Int

    init(session: DiarizeSession, generation: Int) {
        self.session = session
        self.generation = generation
    }

    deinit { reset() }

    /// Call under the compute lock.
    private func livePtr() throws -> OpaquePointer {
        guard session.streamGeneration == generation else {
            throw TranscribeError.invalidArgument(
                "this diarize stream has ended (a newer stream or run replaced it)")
        }
        return session.ptr
    }

    /// Append audio (may be empty). Invalid input (e.g. NaN) leaves the stream
    /// intact; an abort or processing error ends it.
    public func feed(_ pcm: [Float]) throws -> DiarizeUpdate {
        try session.model.withCompute(
            busyIfStreaming: "a stream is active on this model; finish or drop it before diarize feed()"
        ) {
            let ptr = try livePtr()
            let status = pcm.withUnsafeBufferPointer {
                transcribe_diarize_stream_feed(ptr, $0.baseAddress, Int32($0.count))
            }
            try TranscribeError.check(status, context: "diarize_stream_feed")
            return try session.copyUpdate()
        }
    }

    /// Process the rest, close open turns and end the stream.
    public func flush() throws -> DiarizeUpdate {
        try session.model.withCompute(
            busyIfStreaming: "a stream is active on this model; finish or drop it before diarize flush()"
        ) {
            let ptr = try livePtr()
            try TranscribeError.check(transcribe_diarize_stream_flush(ptr), context: "diarize_stream_flush")
            return try session.copyUpdate()
        }
    }

    /// End the stream and drop its pending audio. Idempotent.
    public func reset() {
        session.model.withCompute {
            if session.streamGeneration == generation {
                transcribe_diarize_stream_reset(session.ptr)
            }
        }
    }
}
