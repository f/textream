import CTranscribe
import Foundation

/// The kinds of work a model serves (`transcribe_model_roles`). ASR is
/// `Session`; DIARIZE is `DiarizeSession`; LANGID is `LangIdSession`; VAD is
/// `VadSession`; TURN is `TurnSession`.
public struct Roles: OptionSet, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let asr = Roles(rawValue: TRANSCRIBE_ROLE_ASR.rawValue)
    public static let diarize = Roles(rawValue: TRANSCRIBE_ROLE_DIARIZE.rawValue)
    public static let langId = Roles(rawValue: TRANSCRIBE_ROLE_LANGID.rawValue)
    public static let vad = Roles(rawValue: TRANSCRIBE_ROLE_VAD.rawValue)
    public static let turn = Roles(rawValue: TRANSCRIBE_ROLE_TURN.rawValue)
}

/// A loaded model. Safe to share across threads (`@unchecked Sendable`): the C
/// API allows concurrent queries and session creation, and the compute path is
/// serialized by an internal lock (the C "one in-flight run per model"
/// contract — the same per-model mutex + stream lease the Rust binding uses). A
/// `Model` outlives every `Session` derived from it; the session holds a strong
/// reference, so close ordering is automatic under ARC.
public final class Model: @unchecked Sendable {
    let ptr: OpaquePointer
    /// Serializes the run/feed/finalize compute path across all sessions, and
    /// guards `streamActive`. Taken only through `withCompute`.
    let runLock = NSLock()
    /// The compute lease: `true` while some session holds an ACTIVE stream.
    /// The C contract allows at most one in-flight run/stream across ALL
    /// sessions of a model, and an active stream spans begin..finalize/reset/
    /// drop — so `run`/`runBatch`/another `stream`/a diarize or langid `run`/a
    /// VAD or TURN `run`/`streamFeed`/`streamFlush` (and a turn batch feed) are refused with `.busy` while it
    /// is held, rather than racing into the documented UB (corrupted decodes on
    /// CPU, command-buffer failures on Metal). Always accessed under `runLock`.
    var streamActive = false

    /// Run `body` (a native compute call and its copy-out) under the model-wide
    /// compute lock; `busyIfStreaming` then refuses an active stream with `.busy`.
    func withCompute<R>(_ body: () throws -> R) rethrows -> R {
        runLock.lock()
        defer { runLock.unlock() }
        return try body()
    }

    func withCompute<R>(busyIfStreaming message: String, _ body: () throws -> R) throws -> R {
        try withCompute {
            if streamActive { throw TranscribeError.busy(message) }
            return try body()
        }
    }

    /// Load a model from a GGUF file or a supported whisper.cpp Whisper/Silero
    /// `.bin` (detected from the header). Runs the pre-1.0 version gate first.
    public init(path: String, options: ModelOptions = .init()) throws {
        try Transcribe.ensureCompatible()
        var params = transcribe_model_load_params()
        transcribe_model_load_params_init(&params)
        params.backend = options.backend.cValue
        params.device = options.device?.handle
        params.no_mmap = options.noMmap
        params.metadata_only = options.metadataOnly
        var out: OpaquePointer?
        let status = transcribe_model_load_file(path, &params, &out)
        try TranscribeError.check(status, context: "loading \(path)")
        guard let out else {
            throw TranscribeError.modelLoad("loading \(path): null model handle")
        }
        ptr = out
    }

    deinit { transcribe_model_free(ptr) }

    /// Create a transcription session bound to this model.
    public func session(_ options: SessionOptions = .init()) throws -> Session {
        var params = transcribe_session_params()
        transcribe_session_params_init(&params)
        params.n_threads = options.nThreads
        params.kv_type = options.kvType.cValue
        params.n_ctx = options.nCtx
        var out: OpaquePointer?
        let status = transcribe_session_init(ptr, &params, &out)
        try TranscribeError.check(status, context: "creating session")
        guard let out else {
            throw TranscribeError.other(status: 0, message: "null session handle")
        }
        return Session(model: self, ptr: out)
    }

    /// The roles this model serves, fixed at load.
    public var roles: Roles { Roles(rawValue: transcribe_model_roles(ptr)) }

    /// ASR capabilities. Throws `.unsupportedRole` when `roles` lacks `.asr`.
    public var capabilities: Capabilities {
        get throws {
            var caps = transcribe_capabilities()
            transcribe_capabilities_init(&caps)
            try TranscribeError.check(
                transcribe_model_get_capabilities(ptr, &caps), context: "capabilities")
            return Capabilities(caps)
        }
    }

    public func supports(_ feature: Feature) -> Bool {
        transcribe_model_supports(ptr, feature.cValue)
    }

    /// `general.architecture`, e.g. "parakeet".
    public var arch: String { String(cString: transcribe_model_arch_string(ptr)) }
    /// `stt.variant`, e.g. "tdt-0.6b-v2" (may be empty).
    public var variant: String { String(cString: transcribe_model_variant_string(ptr)) }
    /// The runtime backend bound to this model, e.g. "metal" / "cpu".
    public var backend: String { String(cString: transcribe_model_backend(ptr)) }

    /// The compute `Device` this model is running on — the one that owns its
    /// weights. `memoryFree` is a live snapshot, so read this again to poll how
    /// much device memory is left after the model loaded. Throws if the model
    /// has no resolved compute device.
    public var device: Device {
        get throws {
            guard let handle = transcribe_model_device(ptr) else {
                throw TranscribeError.backend("model has no resolved compute device")
            }
            var raw = transcribe_device_info()
            transcribe_device_info_init(&raw)
            try TranscribeError.check(
                transcribe_device_get_info(handle, &raw), context: "device_get_info")
            return Device(raw, handle: handle)
        }
    }

    /// Tokenize plain UTF-8 text into the model's vocabulary (no special
    /// tokens). Throws `.notImplemented` for vocabularies without an encoder.
    public func tokenize(_ text: String) throws -> [Int32] {
        var capacity = 256
        while true {
            var buffer = [Int32](repeating: 0, count: capacity)
            let n = transcribe_tokenize(ptr, text, &buffer, capacity)
            if n == Int32.min {
                throw TranscribeError.notImplemented("tokenize is unsupported for this model")
            }
            if n < 0 { capacity = Int(-n); continue }  // buffer too small: retry
            return Array(buffer[0..<Int(n)])
        }
    }
}
