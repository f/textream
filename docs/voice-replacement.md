# Textream Voice for macOS

Open **Textream/build/Textream Voice.app**. The main window contains only dictation settings. The red close button switches to the island. Command-Q quits.

1. Select your microphone and a language mode. **Fixed** recognizes one spoken language. **Multilingual** follows up to three languages in one dictation (see below). Choose **Request access** to allow Microphone and Speech Recognition. If you previously denied either, use the corresponding privacy button.
2. Choose **Enable Accessibility…** and enable **Textream Voice** in macOS System Settings for automatic insertion. This build has a separate app identity. An older Textream permission may not cover it. A rebuilt ad-hoc binary may require renewed approval. The build script uses a single available Apple Development identity, or ad-hoc signing if none is uniquely available. Set `SIGNING_IDENTITY` to override this choice. This does not grant permissions.
3. Place a cursor in an editable field or select words in another app. Press **Control–Option–D** to start. Textream Voice types partial speech in the field while you speak. Corrections reselect the changed suffix of the current draft when the field exposes enough information. Press the same shortcut again to finish. You can also click the island to start and stop.
4. Keep the same field and selection until the edit finishes. Triple-click the island or click the gear to stop and reopen Settings. Changes already typed remain. The app never presses Return. The default click window is 500 ms.
5. If the island asks for Accessibility, return to Settings. Confirm **Automatic insertion** reads **Enabled**. If macOS lists an outdated entry, remove it and add the current app under Privacy & Security → Accessibility. Quit and reopen the app after changing access.

## Speech and privacy

Choose **Computer audio** as the audio source to dictate from audio playing on the Mac. macOS asks for system audio recording access when you first start capture. The same source can record a speaker profile from an isolated voice in the playback. Apple Speech receives audio from the selected source and may process it remotely. Long dictations rotate speech requests while the selected source continues capturing. Pauses near request boundaries can affect punctuation and speaker labels. Apple service availability, the audio source and the network can interrupt recognition.

Automatic editing requires macOS Accessibility. Textream Voice checks focus, window, text value and cursor position when available before each write. Changing fields or manually editing a draft can pause insertion. A zero-length range means insertion at the cursor. Some web editors expose limited selection information. The app writes through Accessibility or Unicode keyboard events. It never copies or pastes a transcript and never sends Return. Password fields are excluded when detected. If the target changes or the app cannot safely revise text, dictation stops and text already entered remains in place.

## Multilingual dictation

Apple Speech recognizes one language per request and has no built-in language detection. Multilingual mode runs one recognition request per selected language on the same microphone audio. When a request finalizes, the transcript with the highest character-weighted segment confidence is typed. A transcript that NaturalLanguage identifies as a different selected language loses 0.1. The language that won the previous phrase wins near ties (+0.03) and supplies the live partial text.

To follow a switch inside one session, multilingual mode ends the request after at least 4 seconds of speech and a 0.4-second pause. After a switch, the first words of a phrase can appear in the previous language. The draft is corrected when that phrase finalizes. Switching languages inside a sentence without a pause is not detected. Shorter requests carry less context for punctuation. Each selected language adds a parallel Apple Speech request and increases network usage and service quota consumption. Variants of one language, such as en-US and en-GB, are separated by confidence alone.

## Speaker settings

Excluding unprofiled speech delays insertion until a turn has been matched. Speaker labels appear when recognition finalizes. Textream looks for changes in voice around word boundaries as well as pauses. It leaves uncertain matches unprofiled. Record 5–10 seconds of clear speech from one person for each profile. **Re-record** keeps the profile name and replaces its voice sample. New recordings include short examples for matching short turns. Older profiles still work. Overlapping voices, short or noisy clips and similar voices remain difficult to distinguish. Remove deletes the profile from local preferences.

| Key | Default | Effect |
| --- | --- | --- |
| `mode` | `single` | One speaker, `labeled` turns or `plain` turns |
| `recognitionEnabled` | true | Match local profiles. Off bypasses profile filtering. |
| `labelsEnabled` | true | Prefix labeled turns with `(name):` or `(unprofiled):` |
| `includeUnprofiled` | true | Keep unmatched turns |
| `matchThreshold` | 0.88 | Minimum cosine similarity |
| `clickWindowMS` | 500 | Triple-click window in milliseconds |

UserDefaults stores these options in `voiceReplacement.config`, profile vectors in `voiceReplacement.profiles`, microphone selection in `selectedMicUID`, the fixed language in `speechLocale`, the mode (`fixed` or `multilingual`) in `speechLanguageMode` and multilingual languages in `speechLocales`.

## Verification

Run `Tests/run-voice.sh` for compiler, framework, plist, signing and native NSTextView streaming checks. To verify real dictation, open a blank TextEdit document, dictate a phrase, select part of it and dictate again. Repeat in a browser text field. Try moving focus before stopping and verify the new field is unchanged. For multilingual mode, select English and Turkish, dictate an English sentence, pause, then a Turkish sentence, and verify that the island shows the active language and that each sentence is typed in its own language. These live checks need the user's macOS permissions.
