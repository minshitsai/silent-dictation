# Silent Dictation

A standalone macOS 14+ prototype for recognizing a small vocabulary from AirPods motion. It keeps the dataset and models under `~/Library/Application Support/Silent Dictation/`.

## Run

```sh
./scripts/build.sh
open "dist/Silent Dictation.app"
```

Building needs full Xcode selected with `xcode-select`; Command Line Tools alone cannot build the SwiftUI macros.

Wear your AirPods, connect them to the Mac, and select them as sound output. The app enables recording after it receives a live motion stream and shows the observed sample rate. Allow Motion & Fitness access if macOS asks. The app never plays a sound. It opens the microphone only while **背景收集出聲資料** is on (see below); silent dictation itself reads AirPods motion only. The interface is in Taiwan Traditional Chinese.

The **即時動作** sidebar shows the last three seconds of rotation rate and user acceleration on the X, Y, and Z axes. The sidebar button in the header toggles it. The plots update whenever motion is streaming, including between takes.

## Collect, train, and evaluate

- Press **Space** to start and **Space** again to stop. **Esc** cancels the current take. Mouth the phrase silently once per take. The app advances after each take.
- New datasets start with 20 short Traditional Chinese replies and commands. **編輯** adds, deletes, and edits phrases: 1 to 50 distinct phrases of 1 to 40 characters. Each phrase has five rounds; accuracy stopped rising after about four. Collection is interleaved: one take of every phrase per round, then a 保持不動 control at the end of the round; the two head-movement controls follow round one. Datasets recorded back to back continue at the first unfinished round, and their missed idle controls come after round five. Takes from datasets collected with ten rounds, and their extra idle controls, still train. Changing a phrase gives it fresh slots and keeps the earlier recordings in the archive. Selecting a recorded slot and recording again replaces that take.
- The seven training controls are five idle takes, one per round, and two ordinary head-movement takes. Evaluation still uses two of each.
- **訓練** fits one motion-only template classifier on the silent takes. It compares time-normalized motion shapes with banded dynamic time warping and uses the controls to filter idle and head motion. The app retrains at launch when the saved model is out of date.
- **試用** runs a fresh silent take through the model and shows up to three ranked candidates. Weak matches are marked as a best guess; controls and poor matches are rejected. **評估** saves a shuffled round with one fresh take per phrase (two when there are 10 or fewer phrases) and the four controls. Results include top-1 and top-3 accuracy, controls rejected, and confusions. After a practice prediction, press 1, 2, or 3 (or click a candidate, or pick from 其他句子) to confirm what you mouthed; that take then trains and the model retrains. Unconfirmed practice takes and evaluation recordings stay outside training, and cross-validation leaves confirmed practice takes out.

Recordings include the original Core Motion timestamps and rotation rate (rad/s) and user acceleration (g) on all three axes. Slots, superseded takes, sample rates, and evaluation results are in `dataset.json`. Use **本機錄製檔** to find them. The app resumes evaluation rounds after relaunch. Datasets from the earlier spoken-and-silent version still load: their silent takes keep training, spoken takes are ignored, and old evaluations show the combined model's result.

## Background voiced collection

Voice is used only to make training data; the product stays silent. **背景收集出聲資料** in the menu bar item (and in the main window footer) is off by default and remembered across launches. The app keeps running in the menu bar after the window closes; quit it from the menu bar item. While collection is on, the icon is filled with a red dot and App Nap is off.

While on, the app listens to the default input device, finds each utterance (speech louder than the adaptive noise floor, ending after 0.7 s of quiet, cut at 15 s), transcribes it on this Mac with Apple's zh-TW speech recognizer (`requiresOnDeviceRecognition`, never the server), and saves the transcript with the AirPods motion around it. Saving pauses while AirPods motion is not streaming, and the menu says why. Utterances with no text or fewer than 8 motion samples are skipped.

What is stored, under `~/Library/Application Support/Silent Dictation/voiced/` (folders are 0700, separate from `dataset.json`):

- `segments.jsonl`: one JSON object per line: `id`, `recordedAt`, `startedAtUptime` and `endedAtUptime` (host uptime seconds, the Core Motion clock; they include 0.3 s before and after the speech), `text`, `words` (`text`, `start` and `duration` in seconds from `startedAtUptime`), `sampleCount`, `observedHz`, `inputDevice`.
- `motion/<id>.motion.json`: the motion samples from 0.5 s before to 0.5 s after the segment, in the recording format.

What is not stored: audio. It stays in memory (at most the last 20 seconds) and is never written to disk. **刪除全部出聲資料** removes the whole `voiced` folder after a confirmation; silent takes and models are not touched.

Check the detector and recognizer on a file, through the app bundle so macOS can ask for speech recognition access:

```sh
say -v Meijia -o /tmp/t.aiff "我晚點回你。[[slnc 1200]] 好，收到。[[slnc 1200]] 明天見。"
open -n -W --stdout /tmp/selftest.txt "dist/Silent Dictation.app" --args --voiced-selftest /tmp/t.aiff
cat /tmp/selftest.txt
```

## Measure

Leave-one-slot-out cross-validation over the stored dataset, without recording anything new. Each fold trains on the other slots plus the controls and tests one slot's takes; each control is also held out once. It prints per-phrase and overall top-1, top-3, and controls rejected, plus top-1 and top-3 for rounds 1 to 5 and rounds 6 to 10, so the earlier back-to-back takes can be compared with interleaved ones.

```sh
"dist/Silent Dictation.app/Contents/MacOS/SilentDictation" --cross-validate [dataset-folder]
```

The folder defaults to `~/Library/Application Support/Silent Dictation/`. Takes whose phrase has no training example in their fold are counted as skipped, not scored.

Compare spoken and silent motion of the same phrases with the classifier's distance:

```sh
"dist/Silent Dictation.app/Contents/MacOS/SilentDictation" --compare-voiced [dataset-folder]
```

Spoken examples are spoken takes from older datasets plus background voiced segments whose transcript is a dataset phrase (ignoring punctuation, spaces, and full-width forms), trimmed to the utterance. To run the experiment, turn on background collection and read each phrase aloud once. It prints mean and median distances for same-phrase and different-phrase pairs, the spoken/silent motion magnitude ratio, and top-1 and top-3 accuracy for silent takes ranked against spoken templates only, beside a silent leave-one-slot-out nearest-phrase baseline and chance. The nearest-phrase rankings skip the classifier's gates, so they are not comparable with `--cross-validate`.

## Test

```sh
swift test -c release
```
