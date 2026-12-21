import Foundation

@main struct LanguageChoiceChecks {
    static func span(_ text: String) -> [SpeechSpan] { [SpeechSpan(text: text, start: 0, duration: 1)] }

    static func main() {
        let english = LanguageCandidate(language: "en-US", spans: span("Please write this down."), confidence: 0.91, textMatches: true)
        let turkish = LanguageCandidate(language: "tr-TR", spans: span("Pliz rayt dis davn."), confidence: 0.42, textMatches: false)
        precondition(LanguageChoice.best([turkish, english], current: "tr-TR") == 1)

        let switched = LanguageCandidate(language: "tr-TR", spans: span("Bunu not al lütfen."), confidence: 0.88, textMatches: true)
        let wrong = LanguageCandidate(language: "en-US", spans: span("Bono not all low then."), confidence: 0.47, textMatches: false)
        precondition(LanguageChoice.best([wrong, switched], current: "en-US") == 1)

        // Near ties keep the current language.
        let a = LanguageCandidate(language: "en-US", spans: span("Okay."), confidence: 0.80, textMatches: nil)
        let b = LanguageCandidate(language: "tr-TR", spans: span("Okey."), confidence: 0.82, textMatches: nil)
        precondition(LanguageChoice.best([a, b], current: "en-US") == 0)
        precondition(LanguageChoice.best([a, b], current: nil) == 1)

        let empty = LanguageCandidate(language: "de-DE", spans: span("  "), confidence: 1, textMatches: nil)
        precondition(LanguageChoice.best([empty], current: nil) == nil)
        precondition(LanguageChoice.best([empty, a], current: "de-DE") == 1)

        precondition(abs(LanguageChoice.confidence([("ab", 1), ("abcd", 0.25)]) - 0.5) < 1e-9)
        precondition(LanguageChoice.confidence([]) == 0)

        let supported: Set = ["en-US", "tr-TR", "de-DE", "fr-FR"]
        precondition(LanguageChoice.normalized(["tr-TR", "xx-XX", "tr-TR", "en-US", "de-DE", "fr-FR"],
                                               supported: supported, fallback: "en-US") == ["tr-TR", "en-US", "de-DE"])
        precondition(LanguageChoice.normalized([], supported: supported, fallback: "en-US") == ["en-US"])
        print("Language choice selection passed")
    }
}
