import CTranscribe
import Foundation

// MARK: - Enums

/// The run mode: plain transcription, speech translation, or `instruct`
/// (`RunOptions.prompt` replaces the task instruction; free-text output;
/// offline only).
/// Named `TranscriptionTask` (not `Task`) so it does not shadow Swift's
/// `_Concurrency.Task` in files that `import TranscribeCpp`.
public enum TranscriptionTask: Sendable {
    case transcribe, translate, instruct
    var cValue: transcribe_task {
        switch self {
        case .transcribe: return TRANSCRIBE_TASK_TRANSCRIBE
        case .translate: return TRANSCRIBE_TASK_TRANSLATE
        case .instruct: return TRANSCRIBE_TASK_INSTRUCT
        }
    }
}

public enum TimestampKind: Sendable {
    case none, auto, segment, word, token

    var cValue: transcribe_timestamp_kind {
        switch self {
        case .none: return TRANSCRIBE_TIMESTAMPS_NONE
        case .auto: return TRANSCRIBE_TIMESTAMPS_AUTO
        case .segment: return TRANSCRIBE_TIMESTAMPS_SEGMENT
        case .word: return TRANSCRIBE_TIMESTAMPS_WORD
        case .token: return TRANSCRIBE_TIMESTAMPS_TOKEN
        }
    }

    init(_ c: transcribe_timestamp_kind) {
        switch c {
        case TRANSCRIBE_TIMESTAMPS_AUTO: self = .auto
        case TRANSCRIBE_TIMESTAMPS_SEGMENT: self = .segment
        case TRANSCRIBE_TIMESTAMPS_WORD: self = .word
        case TRANSCRIBE_TIMESTAMPS_TOKEN: self = .token
        default: self = .none
        }
    }
}

public enum KvType: Sendable {
    case auto, f32, f16
    var cValue: transcribe_kv_type {
        switch self {
        case .auto: return TRANSCRIBE_KV_TYPE_AUTO
        case .f32: return TRANSCRIBE_KV_TYPE_F32
        case .f16: return TRANSCRIBE_KV_TYPE_F16
        }
    }
}

public enum Pnc: Sendable {
    case `default`, off, on
    var cValue: transcribe_pnc_mode {
        switch self {
        case .default: return TRANSCRIBE_PNC_MODE_DEFAULT
        case .off: return TRANSCRIBE_PNC_MODE_OFF
        case .on: return TRANSCRIBE_PNC_MODE_ON
        }
    }
}

public enum Itn: Sendable {
    case `default`, off, on
    var cValue: transcribe_itn_mode {
        switch self {
        case .default: return TRANSCRIBE_ITN_MODE_DEFAULT
        case .off: return TRANSCRIBE_ITN_MODE_OFF
        case .on: return TRANSCRIBE_ITN_MODE_ON
        }
    }
}

public enum Diarize: Sendable {
    case `default`, off, on
    var cValue: transcribe_diarize_mode {
        switch self {
        case .default: return TRANSCRIBE_DIARIZE_MODE_DEFAULT
        case .off: return TRANSCRIBE_DIARIZE_MODE_OFF
        case .on: return TRANSCRIBE_DIARIZE_MODE_ON
        }
    }
}

/// Transcript style: `.verbatim` keeps disfluencies (fillers, repetitions,
/// false starts), `.clean` removes them. Probe `Feature.transcriptStyle`;
/// elsewhere a non-default value logs a warning and the model's default
/// output is returned.
public enum TranscriptStyle: Sendable {
    case `default`, verbatim, clean
    var cValue: transcribe_transcript_style {
        switch self {
        case .default: return TRANSCRIBE_TRANSCRIPT_STYLE_DEFAULT
        case .verbatim: return TRANSCRIBE_TRANSCRIPT_STYLE_VERBATIM
        case .clean: return TRANSCRIBE_TRANSCRIPT_STYLE_CLEAN
        }
    }
}

public enum Feature: Sendable {
    case initialPrompt, temperatureFallback, longForm, cancellation, pnc, itn, diarization
    case vocabulary, contextPrompt, instruct, transcriptPrefix, transcriptStyle
    var cValue: transcribe_feature {
        switch self {
        case .initialPrompt: return TRANSCRIBE_FEATURE_INITIAL_PROMPT
        case .temperatureFallback: return TRANSCRIBE_FEATURE_TEMPERATURE_FALLBACK
        case .longForm: return TRANSCRIBE_FEATURE_LONG_FORM
        case .cancellation: return TRANSCRIBE_FEATURE_CANCELLATION
        case .pnc: return TRANSCRIBE_FEATURE_PNC
        case .itn: return TRANSCRIBE_FEATURE_ITN
        case .diarization: return TRANSCRIBE_FEATURE_DIARIZATION
        case .vocabulary: return TRANSCRIBE_FEATURE_VOCABULARY
        case .contextPrompt: return TRANSCRIBE_FEATURE_CONTEXT_PROMPT
        case .instruct: return TRANSCRIBE_FEATURE_INSTRUCT
        case .transcriptPrefix: return TRANSCRIBE_FEATURE_TRANSCRIPT_PREFIX
        case .transcriptStyle: return TRANSCRIBE_FEATURE_TRANSCRIPT_STYLE
        }
    }
}

// MARK: - Options

public struct ModelOptions: Sendable {
    public var backend: Backend
    /// Exact process-local device. `nil` applies the backend's automatic policy.
    public var device: Device?
    /// Copy the weights into memory instead of memory-mapping the model file.
    /// Default `false`: on the CPU and on Metal the weights are served from the
    /// file's page cache, which the OS can reclaim and which does not count
    /// toward the app's memory footprint. Don't truncate or rewrite a mapped
    /// model file in place; write a new file and rename it over the old one.
    /// The `TRANSCRIBE_NO_MMAP=1` environment variable forces `true`.
    public var noMmap: Bool
    /// Read only the GGUF header: info calls answer as after a full load;
    /// opening a session throws `.invalidArgument`. Default `false`.
    public var metadataOnly: Bool
    public init(backend: Backend = .auto, device: Device? = nil, noMmap: Bool = false, metadataOnly: Bool = false) {
        self.backend = backend
        self.device = device
        self.noMmap = noMmap
        self.metadataOnly = metadataOnly
    }
}

public struct SessionOptions: Sendable {
    /// CPU threads for CPU ops; 0 = library default.
    public var nThreads: Int32
    public var kvType: KvType
    /// Optional decoder-context cap in tokens; 0 = model max.
    public var nCtx: Int32
    public init(nThreads: Int32 = 0, kvType: KvType = .auto, nCtx: Int32 = 0) {
        self.nThreads = nThreads
        self.kvType = kvType
        self.nCtx = nCtx
    }
}

public struct RunOptions: Sendable {
    public var task: TranscriptionTask
    public var timestamps: TimestampKind
    public var pnc: Pnc
    public var itn: Itn
    public var diarize: Diarize
    /// Verbatim or clean transcript (`Feature.transcriptStyle`; a non-default
    /// value logs a warning elsewhere and the model's default is used).
    public var transcriptStyle: TranscriptStyle
    /// Source language hint (BCP-47-ish short code); `nil` = autodetect.
    public var language: String?
    /// Target language for translation; `nil` otherwise.
    public var targetLanguage: String?
    /// Keep special `<|...|>` tags in the returned text.
    public var keepSpecialTags: Bool
    /// Speculative-decode draft length: -1 = family default, 0 = disabled.
    public var specKDrafts: Int32
    /// Family-specific run extension (whisper run options); M3.
    public var family: RunExtension?
    /// Custom terms in priority order, formatted per family
    /// (`Feature.vocabulary`; ignored with a warning elsewhere).
    public var vocabulary: [String]
    /// Context text under transcribe/translate (`Feature.contextPrompt`);
    /// the required instruction under `.instruct`.
    public var prompt: String?
    /// Transcript text the model continues from (`Feature.transcriptPrefix`;
    /// an error elsewhere, and in batch and streaming runs). `text` holds only
    /// the continuation; `rawText` leads with the prefix.
    public var prefix: String?

    public init(
        task: TranscriptionTask = .transcribe,
        // .auto ("richest the model supports", per-family) mirrors the C
        // transcribe_run_params_init default: whisper resolves it to .segment
        // (its robust path), no-timestamp families resolve to .none.
        timestamps: TimestampKind = .auto,
        pnc: Pnc = .default,
        itn: Itn = .default,
        diarize: Diarize = .default,
        transcriptStyle: TranscriptStyle = .default,
        language: String? = nil,
        targetLanguage: String? = nil,
        keepSpecialTags: Bool = false,
        specKDrafts: Int32 = -1,
        family: RunExtension? = nil,
        vocabulary: [String] = [],
        prompt: String? = nil,
        prefix: String? = nil
    ) {
        self.task = task
        self.timestamps = timestamps
        self.pnc = pnc
        self.itn = itn
        self.diarize = diarize
        self.transcriptStyle = transcriptStyle
        self.language = language
        self.targetLanguage = targetLanguage
        self.keepSpecialTags = keepSpecialTags
        self.specKDrafts = specKDrafts
        self.family = family
        self.vocabulary = vocabulary
        self.prompt = prompt
        self.prefix = prefix
    }

    /// Throws `.invalidArgument` if a string option contains a NUL character,
    /// where C would silently cut it.
    func checkCStrings() throws {
        var strings = [language, targetLanguage, prompt, prefix].compactMap { $0 } + vocabulary
        if case .whisper(let o)? = family, let p = o.initialPrompt { strings.append(p) }
        if strings.contains(where: { $0.contains("\0") }) {
            throw TranscribeError.invalidArgument("a string option contains a NUL character")
        }
    }

    /// Materialize a `transcribe_run_params` and run `body` with a pointer to
    /// it. The C strings (language, target language, vocabulary, prompt,
    /// prefix) are kept alive for the duration of `body` (the C side copies
    /// them before returning).
    func withCParams<R>(_ body: (UnsafePointer<transcribe_run_params>) throws -> R) rethrows -> R {
        var params = transcribe_run_params()
        transcribe_run_params_init(&params)
        params.task = task.cValue
        params.timestamps = timestamps.cValue
        params.pnc = pnc.cValue
        params.itn = itn.cValue
        params.diarize = diarize.cValue
        params.transcript_style = transcriptStyle.cValue
        params.keep_special_tags = keepSpecialTags
        params.spec_k_drafts = specKDrafts
        return try withOptionalCString(language) { lang in
            params.language = lang
            return try withOptionalCString(targetLanguage) { tgt in
                params.target_language = tgt
                return try withRunExtension(family) { ext in
                    params.family = ext
                    return try withCStringArray(vocabulary) { terms, n in
                        params.vocabulary = terms
                        params.n_vocabulary = n
                        return try withOptionalCString(prompt) { p in
                            params.prompt = p
                            return try withOptionalCString(prefix) { x in
                                params.prefix = x
                                return try withUnsafePointer(to: &params) { try body($0) }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Run `body` with a C array of NUL-terminated copies of `strings` (NULL when
/// empty), freed when `body` returns.
func withCStringArray<R>(
    _ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?, Int32) throws -> R
) rethrows -> R {
    if strings.isEmpty { return try body(nil, 0) }
    let copies: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    let ptrs: [UnsafePointer<CChar>?] = copies.map { UnsafePointer($0) }
    return try ptrs.withUnsafeBufferPointer { try body($0.baseAddress, Int32(strings.count)) }
}

func withOptionalCString<R>(
    _ string: String?, _ body: (UnsafePointer<CChar>?) throws -> R
) rethrows -> R {
    if let string { return try string.withCString { try body($0) } }
    return try body(nil)
}
