# Silent Dictation

A standalone macOS 14+ prototype for recognizing a small vocabulary from AirPods motion. It keeps the dataset and models under `~/Library/Application Support/Silent Dictation/`.

## Run

```sh
./scripts/build.sh
open "dist/Silent Dictation.app"
```

Building needs full Xcode selected with `xcode-select`; Command Line Tools alone cannot build the SwiftUI macros.

Wear your AirPods, connect them to the Mac, and select them as sound output. The app enables recording after it receives a live motion stream and shows the observed sample rate. Allow Motion & Fitness access if macOS asks. The app never opens the microphone and never plays a sound: AirPods motion is its only input. The interface is in Taiwan Traditional Chinese.

The **即時動作** sidebar shows the last three seconds of rotation rate and user acceleration on the X, Y, and Z axes. The sidebar button in the header toggles it. The plots update whenever motion is streaming, including between takes.

## Collect, train, and evaluate

- Press **Space** to start and **Space** again to stop. **Esc** cancels the current take. Mouth the phrase silently once per take. The app advances after each take.
- New datasets start with 20 short Traditional Chinese replies and commands. **編輯** adds, deletes, and edits phrases: 1 to 50 distinct phrases of 1 to 40 characters. Each phrase has five rounds; accuracy stopped rising after about four. Collection is interleaved: one take of every phrase per round, then a 保持不動 control at the end of the round; the two head-movement controls follow round one. Datasets recorded back to back continue at the first unfinished round, and their missed idle controls come after round five. Takes from datasets collected with ten rounds, and their extra idle controls, still train. Changing a phrase gives it fresh slots and keeps the earlier recordings in the archive. Selecting a recorded slot and recording again replaces that take.
- The seven training controls are five idle takes, one per round, and two ordinary head-movement takes. Evaluation still uses two of each.
- **訓練** fits one motion-only template classifier on the silent takes. Each take becomes a 64-step shape (motion and velocity, rotation Y and Z weighted up). Banded dynamic time warping and the controls decide whether a take is a phrase at all; the candidates are then ordered by the sum of the warping score and a MiniRocket ridge classifier. Training takes about a second. The app retrains at launch when the saved model is out of date.
- **試用** runs a fresh silent take through the model and shows up to three ranked candidates. Weak matches are marked as a best guess; controls and poor matches are rejected. **評估** saves a shuffled round with one fresh take per phrase (two when there are 10 or fewer phrases) and the four controls. Results include top-1 and top-3 accuracy, controls rejected, and confusions. After a practice prediction, press 1, 2, or 3 (or click a candidate, or pick from 其他句子) to confirm what you mouthed; that take then trains and the model retrains. Unconfirmed practice takes and evaluation recordings stay outside training, and cross-validation leaves confirmed practice takes out.

Recordings include the original Core Motion timestamps and rotation rate (rad/s) and user acceleration (g) on all three axes. Slots, superseded takes, sample rates, and evaluation results are in `dataset.json`. Use **本機錄製檔** to find them. The app resumes evaluation rounds after relaunch. Datasets from the earlier spoken-and-silent version still load: their silent takes keep training, spoken takes are ignored, and old evaluations show the combined model's result.

## Measure

Leave-one-slot-out cross-validation over the stored dataset, without recording anything new. Each fold trains on the other slots plus the controls and tests one slot's takes; each control is also held out once. It prints per-phrase and overall top-1, top-3, and controls rejected, plus top-1 and top-3 for rounds 1 to 5 and rounds 6 to 10, so the earlier back-to-back takes can be compared with interleaved ones.

```sh
"dist/Silent Dictation.app/Contents/MacOS/SilentDictation" --cross-validate [dataset-folder]
```

The folder defaults to `~/Library/Application Support/Silent Dictation/`. Takes whose phrase has no training example in their fold are counted as skipped, not scored.

The recognizer benchmark trains on all collection rounds and tests the evaluation takes (A), and trains on rounds 1 to 5 to test 6 to 10 and the reverse (B). It prints top-1, top-3, controls rejected, and the training time. Run it on a copy of the dataset.

```sh
"dist/Silent Dictation.app/Contents/MacOS/SilentDictation" --benchmark [dataset-folder]
```

## Test

```sh
swift test -c release
```
