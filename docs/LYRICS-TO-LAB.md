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
