# VocAlign 0.2.6 build notes

- Fix the Android release build's R8 missing-class failure for `java.beans` symbols referenced by SnakeYAML 2.5. Android does not provide JavaBeans introspection; SnakeYAML detects Android and uses its field-access fallback. The Android ProGuard rules now suppress warnings for the optional `java.beans` package while retaining the targeted package-preservation rules needed to prevent the earlier `Class.getPackage()` initialization crash.
- Keep rules remain narrowly scoped; app-wide shrinking and obfuscation are not disabled.
- Preserve the ONNX Runtime keep rule, ABI-split APK output, all-file model/config picking, and the Ubuntu 24.04 Linux runner.
- Rebrand visible app surfaces to **VocAlign**, including the Android launcher icon, Android application label, Flutter app bar/About dialog, Linux window title, documentation, and generated alignment report filename.
- Add the SVG vector master logo and wordmark under `assets/brand/`; derive PNG assets for Flutter and Android launcher densities.

The R8 missing-class diagnosis is based on the 2026-12-15 Actions log. A new Android APK and Linux bundle still need to be built by GitHub Actions and tested on-device.

- Fix the Dart analyzer failure in the branded app bar: `Image.asset` is not const, so the containing `Row` must not be const. Keep the sibling `SizedBox` and `Text` widgets const.
- Bump the application version to `0.2.6+8` and update the About dialog version.
