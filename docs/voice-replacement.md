# Textream Voice for macOS

Open **Textream/build/Textream Voice.app**. The main window contains only dictation settings. The red close button switches to the island. Command-Q quits.

1. Select your microphone and a language mode. **Fixed** recognizes one spoken language. **Multilingual** follows up to three languages in one dictation (see below). Choose **Request access** to allow Microphone and Speech Recognition. If you previously denied either, use the corresponding privacy button.
2. Choose **Enable Accessibility…** and enable **Textream Voice** in macOS System Settings for automatic insertion. This build has a separate app identity. An older Textream permission may not cover it. A rebuilt ad-hoc binary may require renewed approval. The build script uses a single available Apple Development identity, or ad-hoc signing if none is uniquely available. Set `SIGNING_IDENTITY` to override this choice. This does not grant permissions.
3. Place a cursor in an editable field or select words in another app. Press **Control–Option–D** to start. Textream Voice types partial speech in the field while you speak. Corrections reselect the changed suffix of the current draft when the field exposes enough information. Fields that do not support corrections receive each phrase when it is final. Press the same shortcut again to finish. Settings can change the shortcut. The default follows the key that types D on your keyboard layout. You can also click the island to start and stop.
4. Keep the same field and selection until the edit finishes. Triple-click the island or click the gear to stop and reopen Settings. Changes already typed remain. The app never presses Return. The default click window is 500 ms.
5. If the island asks for Accessibility, return to Settings. Confirm **Automatic insertion** reads **Enabled**. If macOS lists an outdated entry, remove it and add the current app under Privacy & Security → Accessibility. Quit and reopen the app after changing access.

## Speech models

| Model | Where it runs | Notes |
| --- | --- | --- |
| Automatic | See the other rows | Apple Speech. Uses an installed on-device model when Apple Speech lacks permission or cannot run every selected language. |
| Apple Speech | Apple's servers or this Mac | Supports the most languages. **On-device only** never sends audio and excludes languages without a local model. |
| On-device dictation | This Mac, macOS 26 or later | Needs one download per language. Punctuation depends on the language. |
| On-device transcription | This Mac, macOS 26 or later | Fewer languages, without Turkish at the time of writing. Always punctuates. |

Settings lists the state of each selected language and downloads models from Apple. The on-device models do not need the Speech Recognition permission. **Vocabulary** passes names and terms to the model.

## Speech and privacy

Choose **Computer audio** as the audio source to dictate from audio playing on the Mac. macOS asks for system audio recording access when you first start capture. The same source can record a speaker profile from an isolated voice in the playback. Apple Speech receives audio from the selected source and may process it remotely unless **On-device only** is on. The on-device models never send audio. Long dictations rotate speech requests while the selected source continues capturing. Pauses near request boundaries can affect punctuation and speaker labels. A failed request is repeated with the same audio. When the input device or its format changes, capture reopens and dictation continues. If it cannot, the text recognized so far is kept.

Automatic editing requires macOS Accessibility. Textream Voice checks focus, window, text value and cursor position when available before each write. Changing fields or manually editing a draft can pause insertion. A zero-length range means insertion at the cursor. Some web editors expose limited selection information. The app writes through Accessibility or Unicode keyboard events. It never copies or pastes a transcript and never sends Return. Password fields are excluded when detected. If the target changes or the app cannot safely revise text, dictation stops and text already entered remains in place.

## Multilingual dictation

The models recognize one language per request. Multilingual mode runs one request per selected language on the same audio. When a request finalizes, the transcript with the highest character-weighted segment confidence is typed. A transcript that NaturalLanguage identifies as a different selected language loses 0.1. The language that won the previous phrase wins near ties (+0.03) and supplies the live partial text. A language that does not answer within about three seconds no longer holds back the others.

To follow a switch inside one session, multilingual mode ends the request after at least 4 seconds of speech and a 0.4-second pause. After a switch, the first words of a phrase can appear in the previous language. The draft is corrected when that phrase finalizes. Switching languages inside a sentence without a pause is not detected. Shorter requests carry less context for punctuation. Each selected language adds a parallel request. Variants of one language, such as en-US and en-GB, are separated by confidence alone.

## Speaker settings

Excluding unprofiled speech delays insertion until a turn has been matched and drops other voices in every mode. Speaker labels appear when recognition finalizes. Textream looks for changes in voice around word boundaries as well as pauses. It leaves uncertain matches unprofiled.

In **Multiple · labeled** mode, each person without a profile gets a number, such as `(unprofiled 1)` and `(unprofiled 2)`. The number stays the same until dictation stops. Numbers start again in the next dictation, and voices are not stored. `(unprofiled)` without a number means that the turn was too short, mixed voices, or was close to a profile or to several voices. Similar voices can share a number, and one person can get two. Numbers need **Recognize speakers** on. **Number unprofiled speakers** turns them off.

When two people talk at the same time for about 1.6 seconds or longer, the line names both, such as `(Efe + unprofiled 1)`. Both voices must be known already, from a profile or, with numbers on, from an earlier turn. Profiles marked as made by an older version do not count until they get a new sample. Speech recognition still returns one text for the mixed audio, usually from the louder voice, so words of the other person can be missing. Marks are cautious: in simulated overlaps about 30% of the words were marked, and about 1% of ordinary words were marked by mistake (up to 3% for a new person). **Label overlapping speech** turns this off.

Record 5–10 seconds of clear speech from one person for each profile. Microphones, playback filtering and computer audio change how a voice sounds, so a profile holds up to four samples. **Add sample** records the selected input or replaces its earlier sample. Settings points out profiles without a sample for the selected input. **Re-record** replaces all samples. Profiles from older versions still work with the older, less accurate matching. Settings marks them, and one new sample upgrades them. Overlapping voices, short or noisy clips and similar voices remain difficult to distinguish. Remove deletes the profile from local preferences.

Matching compares how a voice differs from average speech for each of 32 kinds of sound. It runs on this Mac and needs no download. `Tests/run-speaker-accuracy.sh` measures how often strangers are accepted and the owner is missed, and how often unprofiled people keep their number, and how well overlaps are found, with 22 macOS voices and simulated microphones. Use it to compare changes, because rates for real people will differ. `Tests/run-speaker-accuracy.sh train` rebuilds the average speech in `SpeakerBackground.swift`.

[All options and their defaults](voice-library.md#options). UserDefaults stores them in `voiceReplacement.config` and profiles in `voiceReplacement.profiles`. Options that older builds kept under separate keys are read once and then saved together. If part of the stored profiles cannot be read, the original data is copied to `voiceReplacement.profiles.backup`.

## Verification

Run `Tests/run-voice.sh` for compiler, package, framework, plist, signing, engine and native NSTextView streaming checks. `check`, `package` or `app` runs one part. To verify real dictation, open a blank TextEdit document, dictate a phrase, select part of it and dictate again. Repeat in a browser text field. Try moving focus before stopping and verify the new field is unchanged. For multilingual mode, select English and Turkish, dictate an English sentence, pause, then a Turkish sentence, and verify that the island shows the active language and that each sentence is typed in its own language. These live checks need the user's macOS permissions.
