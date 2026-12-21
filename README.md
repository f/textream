# Textream Voice

This macOS build opens to dictation settings and a Dynamic Island. Use **Control–Option–D** to dictate at the cursor or replace a selection in another app. Use the shortcut again to finish. Triple-click the island to reopen Settings.

## Build

On macOS 15 or later with recent Swift Command Line Tools, run the following from the repository root.

```sh
Textream/build-voice.sh
Tests/run-voice.sh
open "Textream/build/Textream Voice.app"
```

Allow Microphone, Speech Recognition and Accessibility for **Textream Voice**. [Setup, privacy, voice profiles and testing](docs/voice-replacement.md).

The macOS target compiles only `Textream/Textream/VoiceReplacement`. Its six layers separate models and preferences, audio, recognition, editor access, UI and orchestration. The iOS target is unchanged. The original teleprompter sources remain outside the macOS build. See [upstream Textream](https://github.com/f/textream) for the original project.
