# Textream Voice

This macOS build opens to dictation settings and a Dynamic Island. Use **Control–Option–D** to dictate at the cursor or replace a selection in another app. Use the shortcut again to finish. Triple-click the island to reopen Settings.

## Build

On macOS 15 or later with Swift 6.2 Command Line Tools (macOS 26 SDK) or newer, run the following from the repository root.

```sh
Textream/build-voice.sh
Tests/run-voice.sh
open "Textream/build/Textream Voice.app"
```

Allow Microphone, Speech Recognition and Accessibility for **Textream Voice**. [Setup, privacy, voice profiles and testing](docs/voice-replacement.md).

## Library

`Package.swift` offers the app's features as a Swift package for macOS 15 or later. It needs Swift 6.2 and the macOS 26 SDK to build.

| Product | Contents |
| --- | --- |
| `TextreamVoice` | Dictation, speech models, speaker profiles and every option. No interface. |
| `TextreamVoiceUI` | Optional settings window and island for a `VoiceEngine` |
| `textream-voice` | Runs the library. Headless unless you pass `-UI`. |

```swift
import TextreamVoice

let voice = VoiceEngine()
voice.configuration.language = "tr-TR"
voice.configuration.speechModel = .dictation
let transcript = try await voice.transcribe(audioFile)
```

```sh
swift run textream-voice                        # shortcut dictation, no interface
swift run textream-voice -UI                    # with settings window and island
swift run textream-voice --file speech.m4a --set language=tr-TR
```

[API, command line and options](docs/voice-library.md).

The macOS target and the package compile the same folders in `Textream/Textream/VoiceReplacement`. The iOS target is unchanged. The original teleprompter sources remain outside the macOS build. See [upstream Textream](https://github.com/f/textream) for the original project.
