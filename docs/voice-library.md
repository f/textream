# TextreamVoice library

A Swift package for macOS 15 or later. `TextreamVoice` has no interface. `TextreamVoiceUI` adds one.

## Add it

```swift
.package(url: "<this repository>", branch: "<branch>")
// target dependencies
.product(name: "TextreamVoice", package: "textream")
.product(name: "TextreamVoiceUI", package: "textream")   // optional
```

Building needs Swift 6.2 and the macOS 26 SDK. The package does not support iOS. Your app needs these Info.plist keys for the features it uses: `NSMicrophoneUsageDescription`, `NSSpeechRecognitionUsageDescription` for Apple Speech and `NSAudioCaptureUsageDescription` for computer audio. Typing in other apps needs Accessibility and does not work in a sandboxed app. A hardened app also needs the `com.apple.security.device.audio-input` entitlement.

## VoiceEngine

`VoiceEngine` runs on the main actor and is `@Observable`. It runs one session at a time.

| Task | API |
| --- | --- |
| Type in the focused editor | `start()`, `stop()`, `toggle()`, `cancel()` |
| Receive the text yourself | `for try await update in voice.transcripts()` |
| Transcribe a file | `try await transcribe(url)`, `transcripts(of: url)` |
| Global shortcut | `enableShortcut()`, `disableShortcut()`, `shortcutReady`, `shortcutAction` |
| Session state | `phase`, `status`, `level`, `isEnrolling` |
| Options | `configuration`, `resetConfiguration()` |
| Speech models | `models.refresh()`, `models.models`, `models.languages(for:)`, `models.state(of:language:)`, `models.install(_:language:)` |
| Speaker profiles | `profiles`, `enroll(_:)`, `renameProfile(_:to:)`, `removeProfile(_:)`, `suggestedProfileName`, `currentSource` |
| Permissions | `permissions`, `refresh()`, `requestPermissions()`, `requestAccessibility()` |
| Inputs | `microphones` |

Each `VoiceTurn` has `text`, `speakers`, `start` and `end` in seconds of audio. A speaker is `.profile(name)` or `.unprofiled(number)`, and a number stays with one voice during a session. `speakers` is empty when no voice clearly fits. It holds two entries, louder voice first, when two known voices talk at the same time. `label` holds the name used in labeled text.

`json()` returns the turns in a fixed form with a `version`. `chatMessages` returns them as `role`, `name` and `content` for a language model. Some model APIs limit the characters in `name`.

A final `VoiceTranscript` has an `incompleteReason` when a failure ended the session early. It then holds the text recognized up to that point.

`VoiceEngine()` keeps options and profiles in UserDefaults. Pass `MemoryVoiceStorage` to keep nothing, or your own `VoiceStorage`.

```swift
let voice = VoiceEngine(storage: MemoryVoiceStorage())
voice.configuration.speechModel = .dictation
voice.configuration.language = "tr-TR"
await voice.models.refresh()
if voice.models.state(of: .dictation, language: "tr-TR") == .notInstalled {
    try await voice.models.install(.dictation, language: "tr-TR")
}
for try await update in voice.transcripts() {
    print(update.isFinal, update.text)
}
```

With the interface:

```swift
import TextreamVoiceUI

let interface = VoiceInterface(engine: voice)
interface.showSettings()   // or showIsland()
```

## Options

| Option | Default | Effect |
| --- | --- | --- |
| `audioSource` | `microphone` | `microphone` or `computerAudio` |
| `microphoneUID` | empty | CoreAudio device UID. Empty uses the system default. |
| `filterComputerPlayback` | false | Reduce this Mac's playback in the microphone |
| `speechModel` | `automatic` | `automatic`, `classic`, `dictation` or `transcriber` |
| `onDeviceOnly` | false | Keep Apple Speech on this Mac |
| `punctuation` | true | Automatic punctuation. `transcriber` always adds it. |
| `vocabulary` | empty | Names and terms separated by commas or lines, up to 100 |
| `languageMode` | `fixed` | `fixed` or `multilingual` |
| `language` | system | Language in fixed mode, such as `tr-TR` |
| `languages` | system | Up to three languages in multilingual mode |
| `mode` | `single` | One speaker, `labeled` turns or `plain` turns |
| `recognitionEnabled` | true | Match profiles, number other voices and split turns where the voice changes. Off bypasses profile filtering. |
| `labelsEnabled` | true | Prefix labeled turns with `(name):`, `(unprofiled 1):` or `(unprofiled):` |
| `includeUnprofiled` | true | Keep unmatched turns |
| `numberUnprofiled` | true | Give each voice without a profile its own number in `labeled` and `plain` mode. Needs `recognitionEnabled`. |
| `labelOverlaps` | true | Name both speakers when two known voices talk at the same time, in `labeled` and `plain` mode. Needs `recognitionEnabled`, and `numberUnprofiled` for voices without a profile. |
| `lineTemplate` | `({speaker}): {text}` | Labeled line, with `{speaker}`, `{text}`, `{start}` and `{end}`. `{text}` is required. |
| `matchThreshold` | 0.88 | Minimum speaker similarity, 0.80 to 0.97. Higher values accept fewer strangers. |
| `shortcut` | ⌃⌥D | `keyCode` and Carbon `modifiers` |
| `clickWindowMS` | 500 | Triple-click window of the island, 250 to 1200 ms |

`VoiceConfiguration` is `Codable`. Decoding keeps the default for missing or unknown values, and `merging(_:)` applies partial JSON to an existing configuration.

## Command line

`textream-voice` has no interface by default. Without a command it waits for the shortcut and types in the focused editor.

```sh
swift run textream-voice -UI
swift run textream-voice --dictate --set language=en-US
swift run textream-voice --file meeting.m4a --set mode=labeled --json
swift run textream-voice --file meeting.m4a --set mode=labeled --chat
swift run textream-voice --config options.json --save
swift run textream-voice --install dictation:tr-TR
```

`--help` lists every command. `--set` and `--config` accept the options above and last for one run unless you add `--save`. Options changed in the settings window are always saved. `--set shortcut=null` restores the default shortcut. The text goes to standard output and messages to standard error. An incomplete transcript is printed and the exit status is 1.

macOS gives a command line tool the permissions of the terminal that starts it, and Apple Speech cannot ask for permission there. `automatic` then uses an installed on-device model. The tool and the app keep separate settings. **Textream Voice.app** contains the same program and opens the interface because its Info.plist sets `TextreamVoiceUI`.
