# VocAlign

![VocAlign logo](VocAlign-Logo.svg)

VocAlign converts Japanese lyrics into model-compatible phoneme LAB files and aligns singing audio with those phonemes. It takes lyrics or existing untimed LAB files together with WAV recordings, then creates timed LAB files using a SOFA alignment model.

## 1. Prepare your input ZIP

Put each WAV file beside its matching untimed `.lab` file. Both files must have the same name before the extension.

```text
my-songs.zip
├── song-one.wav
├── song-one.lab
├── song-two.wav
├── song-two.lab
└── another-folder/
    ├── chorus.wav
    └── chorus.lab
```

You can include as many pairs and subfolders as you need. Each `.wav` must have a matching `.lab` in the same folder. VocAlign matches them by their relative path and filename, ignoring capitalization.

The `.lab` files must contain **untimed DiffSinger-style phoneme tokens**, separated by spaces or line breaks. Do not put timestamps in the input LAB files. For example:

```text
k ae n t s iy
```

Use uncompressed PCM WAV files. Every phoneme in the LAB must exist in the vocabulary of the SOFA model you install.

## 2. Install your SOFA model

The first time you use VocAlign, install both files from the same SOFA model export:

- `model.onnx`
- `config.yaml`

On the VocAlign home screen, tap **Choose ONNX** and select `model.onnx`. Then tap **Choose config** and select its matching `config.yaml`.
On Android, the picker opens **All files** so `.onnx`, `.yaml`, and `.yml` files are not hidden by an extension filter. VocAlign checks the selected filename after you choose it: the model slot accepts `.onnx`, and the config slot accepts `.yaml` or `.yml`. Other file types are rejected with an import error. A successful import confirms the file type and copy; model/config compatibility is checked when alignment runs.

The ONNX model and config must belong together. The config contains the phoneme vocabulary and audio settings VocAlign needs to interpret the model correctly.

## 3. Align your ZIP

1. Tap **WAV + LAB ZIP** and choose your prepared ZIP.
2. Check that the correct filename appears on the screen.
3. Tap **Align ZIP and export**.
4. Let VocAlign process the matching pairs. The status line shows which file is being aligned.
5. Choose where to save the resulting ZIP when prompted.

VocAlign processes the files locally in the app. The Lyrics → LAB Generator can create untimed phoneme labels from Japanese lyrics; the alignment engine then matches those labels to the singing audio. VocAlign does not synthesize vocals.

## 4. Use the result

VocAlign creates a ZIP named after the input archive with `_aligned` added to the filename. The result keeps the WAV files and replaces each successfully aligned untimed LAB with its timed version.

If a pair cannot be aligned, its original LAB is kept. VocAlign adds `VocAlign-report.txt` to the result ZIP, listing successful files and any files that could not be aligned.

The output LAB files use timed HTK-style intervals, with timestamps in 100-nanosecond units.

## Tips

- Make sure each WAV and LAB pair has exactly the same filename, apart from `.wav` and `.lab`.
- Use the phoneme notation expected by your installed SOFA model.
- Use WAV files at the sample rate expected by your model when possible.
- If VocAlign reports missing phonemes, check that the LAB tokens match the model's vocabulary.

## Logo and application icons

The logo masters are `assets/brand/vocalign-mark.svg` and `assets/brand/vocalign-wordmark.svg`. The repository includes SVG-rendered PNG exports at many sizes. Android uses density-specific PNG launcher assets (including adaptive-icon foregrounds); Flutter uses 1x/2x/3x/4x PNG variants; Linux loads the 512 px PNG from its Flutter asset bundle as the GTK window icon. The release build does not need an SVG renderer installed.

To regenerate the PNGs after editing either SVG, install `scripts/requirements-brand.txt` and run `python scripts/render_brand_assets.py`.

## Android APK downloads

The Actions build publishes one APK per processor architecture to avoid bundling all ONNX Runtime native libraries into one oversized universal APK:

- `app-arm64-v8a-release.apk`: most modern Android phones and tablets.
- `app-armeabi-v7a-release.apk`: older 32-bit ARM devices.
- `app-x86_64-release.apk`: x86-64 Android devices and compatible emulators.

Install only the APK matching the device architecture. Do not install all three.

## Branding

The app is branded **VocAlign**. The vector mark and wordmark are available as SVG files in `assets/brand/` and at the repository root. Android launcher resources and the Flutter app-bar image are generated from the same vector artwork. See `docs/BRANDING.md`.


## Refinement steps

VocAlign starts with one full-clip SOFA ONNX inference. The **Refinement steps** slider controls the total number of inference stages (1–10, default 3). Each additional stage re-runs the same ONNX model on a set of overlapping audio windows. The windows are cut using the previous stage's phone boundaries, and each crop is aligned with the matching phoneme subsequence. Successful local timings are blended with the previous timings while preserving phoneme order and keeping intervals inside the audio.

A value of 1 performs only the original full-clip inference. Values 2–10 add local refinement sweeps and increase processing time. More steps are not guaranteed to improve every recording; unusable local windows are skipped and the previous valid timings are kept. This does not retrain or modify the ONNX model.

## Lyrics to LAB

VocAlign 0.2.9 adds a Japanese Lyrics-to-LAB generator. It accepts lyrics pasted into the app, one `.txt` file, or a `.zip` archive containing `.txt` files.

### Single lyrics input

1. Install the matching `model.onnx` and `config.yaml` for the SOFA model you plan to use.
2. Paste lyrics, or import a UTF-8 `.txt` file.
3. Generate the phoneme preview. The preview is editable so you can correct readings or phoneme tokens before exporting.
4. Export an untimed `.lab` file. When a TXT file was imported, VocAlign defaults to the same basename with `.lab` instead of `.txt`.

Japanese text may contain kanji, hiragana, katakana, and romaji, including mixed-script lyrics. The Japanese reading resolver uses a tokenizer dictionary to infer kanji readings. Names, unusual spellings, homophones, and lyric-specific readings can be ambiguous; always review the phoneme preview before exporting.

### Batch TXT ZIP input

Import a ZIP containing UTF-8 `.txt` files. Every TXT entry is converted to a LAB entry while preserving its relative folders and basename; only the extension changes from `.txt` to `.lab`. The output archive is named `<input-name>_labs.zip`. Failed TXT entries are skipped and listed in `VocAlign-Lyrics-Report.txt` when at least one entry succeeds.

The ZIP reader rejects unsafe paths, symbolic links, duplicate entry paths, archives with more than 5,000 entries, and archives that expand beyond 4 GB. Only `.txt` entries are converted.

### Model-aware phoneme inventory

VocAlign reads the `vocab` mapping from the installed `config.yaml`. It prefers a complete mora token when the model has one; otherwise it decomposes the mora into consonant and vowel tokens selected from that model's vocabulary, including common ARPABET-style symbols. Each generated or edited token is validated against the installed vocabulary before export. `SP` separators and timestamps are not written: the existing SOFA alignment engine adds silence boundaries and creates timed LAB intervals.

Phoneme conversion is a practical starting point, not a guarantee that every language, accent, proper name, or singing pronunciation will be resolved perfectly. The feature currently targets Japanese; unsupported romaji spellings or kana sequences produce a readable conversion error instead of silently writing an unrecognized token.
