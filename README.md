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
- **訓練** fits one motion-only template classifier on the silent takes. It compares time-normalized motion shapes with banded dynamic time warping and uses the controls to filter idle and head motion. The app retrains at launch when the saved model is out of date.
- **試用** runs a fresh silent take through the model and shows up to three ranked candidates. Weak matches are marked as a best guess; controls and poor matches are rejected. **評估** saves a shuffled round with one fresh take per phrase (two when there are 10 or fewer phrases) and the four controls. Results include top-1 and top-3 accuracy, controls rejected, and confusions. After a practice prediction, press 1, 2, or 3 (or click a candidate, or pick from 其他句子) to confirm what you mouthed; that take then trains and the model retrains. Unconfirmed practice takes and evaluation recordings stay outside training, and cross-validation leaves confirmed practice takes out.

Recordings include the original Core Motion timestamps and rotation rate (rad/s) and user acceleration (g) on all three axes. Slots, superseded takes, sample rates, and evaluation results are in `dataset.json`. Use **本機錄製檔** to find them. The app resumes evaluation rounds after relaunch. Datasets from the earlier spoken-and-silent version still load: their silent takes keep training, spoken takes are ignored, and old evaluations show the combined model's result.

## Dictate into any app

Press **⌃⌥D** in any app to start a silent take, mouth one trained phrase, and press **⌃⌥D** again to paste it into the frontmost app. After 12 seconds the take stops and pastes by itself. It needs a current trained model, streaming AirPods motion, and Accessibility access: the first press with a model and streaming motion asks for it, so allow Silent Dictation in System Settings → Privacy & Security → Accessibility. While a hotkey take runs, the Dock icon shows a dot. Only confident top-1 predictions are pasted. A best guess, an unsure result, or a failed take bounces the Dock icon once and shows the reason in **試用**. Hotkey takes are stored like practice takes: they stay outside training unless you confirm one in **試用**.

The phrase is pasted through the clipboard, and the previous clipboard comes back half a second later unless you copied something in between. Pasting bypasses the composition of Chinese input methods such as Zhuyin and Pinyin, so Traditional Chinese phrases arrive exactly. ⌃⌥D avoids ⌃Space and ⌃⌥Space, which switch input sources.

Closing the window keeps the app and ⌃⌥D running. Choose **Window → Silent Dictation** to bring the window back, or press ⌘Q to quit. The default ad-hoc signature changes with each rebuild, which can invalidate the Accessibility grant. Set `SILENT_DICTATION_SIGNING_IDENTITY` to a stable signing identity, or turn Silent Dictation off and on again in Accessibility settings after rebuilding.

Untested: whether AirPods motion keeps streaming while another app is frontmost. If the stream stops, the take is cancelled and the Dock icon bounces.

## Measure

Leave-one-slot-out cross-validation over the stored dataset, without recording anything new. Each fold trains on the other slots plus the controls and tests one slot's takes; each control is also held out once. It prints per-phrase and overall top-1, top-3, and controls rejected, plus top-1 and top-3 for rounds 1 to 5 and rounds 6 to 10, so the earlier back-to-back takes can be compared with interleaved ones.

```sh
"dist/Silent Dictation.app/Contents/MacOS/SilentDictation" --cross-validate [dataset-folder]
```

The folder defaults to `~/Library/Application Support/Silent Dictation/`. Takes whose phrase has no training example in their fold are counted as skipped, not scored.

## Test

```sh
swift test -c release
```
