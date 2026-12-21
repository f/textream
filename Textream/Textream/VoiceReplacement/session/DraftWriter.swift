import Foundation

/// Serializes editor changes. When several updates arrive during a write, only the
/// most recent one reaches the field.
final class DraftWriter {
    private let draft: any DictationDraft
    private let completion: (Error?) -> Void
    private var task: Task<Void, Never>?
    private var pending: String?
    private var isFinishing = false

    var canRevise: Bool { draft.canRevise }

    /// `completion` runs once: after the final text is written or on the first error.
    init(_ draft: any DictationDraft, completion: @escaping (Error?) -> Void) {
        self.draft = draft
        self.completion = completion
    }

    func write(_ text: String) {
        guard !text.isEmpty else { return }
        pending = text
        guard task == nil else { return }
        task = Task {
            do {
                while let next = pending {
                    pending = nil
                    try await draft.update(next)
                    try Task.checkCancellation()
                }
                task = nil
                if isFinishing { completion(nil) }
            } catch {
                if !Task.isCancelled { completion(error) }
            }
        }
    }

    func finish(with text: String) {
        isFinishing = true
        write(text)
    }

    func cancel() {
        task?.cancel()
        pending = nil
    }
}

/// Hands text to the caller instead of an editor.
struct CallbackDraft: DictationDraft {
    let canRevise = true
    let action: (String) -> Void
    func update(_ text: String) async throws { action(text) }
}
