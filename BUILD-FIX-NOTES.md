# VocAlign 0.2.6 build notes

- Fix the Android release build's R8 missing-class failure for `java.beans` symbols referenced by SnakeYAML 2.5. Android does not provide JavaBeans introspection; SnakeYAML detects Android and uses its field-access fallback. The Android ProGuard rules now suppress warnings for the optional `java.beans` package while retaining the targeted package-preservation rules needed to prevent the earlier `Class.getPackage()` initialization crash.
- Keep rules remain narrowly scoped; app-wide shrinking and obfuscation are not disabled.
- Preserve the ONNX Runtime keep rule, ABI-split APK output, all-file model/config picking, and the Ubuntu 24.04 Linux runner.
- Rebrand visible app surfaces to **VocAlign**, including the Android launcher icon, Android application label, Flutter app bar/About dialog, Linux window title, documentation, and generated alignment report filename.
- Add the SVG vector master logo and wordmark under `assets/brand/`; derive PNG assets for Flutter and Android launcher densities.

The R8 missing-class diagnosis is based on the 2026-12-15 Actions log. A new Android APK and Linux bundle still need to be built by GitHub Actions and tested on-device.

- Fix the Dart analyzer failure in the branded app bar: `Image.asset` is not const, so the containing `Row` must not be const. Keep the sibling `SizedBox` and `Text` widgets const.
- Bump the application version to `0.2.6+8` and update the About dialog version.


# VocAlign 0.2.7 — refinement steps

- Add a 1–10 Refinement Steps control (default 3). Step 1 is the full-clip ONNX inference; each subsequent step re-runs the same SOFA ONNX model on overlapping local audio crops derived from the latest phone boundaries.
- Keep the phoneme subsequence paired with each crop, offset local predictions back into the full clip, blend overlapping candidates with the previous timing, and clamp/split overlaps to preserve the original token order.
- Wire the same step count through Flutter, Android MethodChannel inference, and the Linux engine CLI.
- Failed refinement crops are skipped, leaving their last valid intervals intact. The setting does not modify or retrain the ONNX model.
- Add tests for window coverage/overlap, interval merging, and step-count validation.


# VocAlign 0.2.8 brand rasterization

- Render the tracked SVG mark and wordmark to committed PNG exports from 16 px through 2048 px (mark) and five wordmark scales.
- Provide Flutter 1x/2x/3x/4x image variants for the in-app app bar.
- Regenerate Android legacy launcher PNGs at all six density buckets and adaptive-icon foreground PNGs at all six density buckets.
- Load the 512 px SVG-rendered PNG from the Flutter asset bundle as the Linux GTK window icon.
- The normal build does not require CairoSVG; PNGs are committed. `scripts/render_brand_assets.py` is only needed when SVG artwork changes.


# VocAlign 0.2.9 — Japanese Lyrics to LAB

- Add an in-app Lyrics → LAB Generator accepting pasted lyrics, a single UTF-8 `.txt` file, or a ZIP containing multiple `.txt` files.
- Resolve Japanese kanji readings with Kuroshiro/Kuromoji; accept hiragana, katakana, and Hepburn-style romaji, including mixed Japanese/romaji input.
- Convert readings into phoneme tokens chosen from the installed SOFA `config.yaml` vocabulary. Prefer whole mora tokens when present and otherwise decompose to the model's consonant/vowel inventory, including common ARPABET-style tokens.
- Add an editable phoneme preview and validate every edited token against the selected model vocabulary before writing an untimed LAB.
- Preserve a single TXT's basename when exporting (`song.txt` → `song.lab`). For TXT ZIP imports, preserve relative folders and basenames while replacing `.txt` with `.lab`; export the converted labels as `<archive>_labs.zip` and report individual failures.
- Reject unsafe ZIP paths, symbolic links, duplicate paths, oversized expanded archives, and invalid UTF-8 inputs.
- Copy checked-in Flutter unit tests into the generated build project and run `flutter test` as part of the Android CI build.
- Bump the app version to `0.2.9+11`.

The converter targets Japanese lyrics. Kanji readings and lyric-specific pronunciations can be ambiguous; users should review the editable phoneme preview before export. Generated tokens are checked against the installed model vocabulary, but vocabulary presence alone cannot guarantee a model's phonetic convention is a perfect linguistic match.


# VocAlign 0.2.9+12 — Lyrics-to-LAB analyzer fix

- Remove the repeated `じゃ`, `じゅ`, and `じょ` keys from the Japanese kana-to-mora map in `lib/lyrics_to_lab.dart`. The duplicates caused Dart analyzer `equal_keys_in_const_map` errors in both Android and Linux jobs, stopping CI before tests or packaging.
- Preserve the canonical `じゃ` / `じゅ` / `じょ` entries in the preceding map row.
- Bump the package build number to `0.2.9+12`.


# VocAlign 0.2.9+13 — ARPABET vowel stress aliases

- Fix Japanese G2P conversion for SOFA vocabularies that label vowels with ARPABET stress suffixes. The previous candidate lists omitted `AA1` (and several other stress-level variants), so words containing `a` or another vowel failed despite the model containing the needed phone.
- Add stress-aware candidates for levels 0, 1, and 2 across the Japanese `a/i/u/e/o` vowel mappings.
- Add a Flutter regression test covering all five Japanese vowels and stress-marked model tokens.

The failing GitHub Actions run `49484919466` had already passed Dart analysis and the Linux build; its Android Flutter test step failed because the `AA1` candidate was missing. This change addresses that exact test failure.
