# Vocalign 0.2.4 build notes

- Fix Android SnakeYAML startup under R8 by keeping the two SnakeYAML classes that derive logger names from `Class.getPackage().getName()` in their original packages: `TypeDescription` and `PropertySubstitute`.
- Keep rules remain narrowly scoped; app-wide shrinking and obfuscation are not disabled.
- Preserve the ONNX Runtime keep rule.
- Retain Android all-file model/config picking, content-extension validation, ABI-split APK output, and the Ubuntu 24.04 Linux runner.
- Android diagnostics continue to report the failing stage, exception cause chain, and stack trace.

The failure reported on-device was a SnakeYAML class-initializer crash: Android returned a null `Package` for a class repackaged into the default package, and SnakeYAML called `getName()` on it. This patch preserves the original package for the affected classes.

Note: the patch has been source-checked and Python engine tests can be run in CI. A new Android APK still needs to be built and tested on the device.
