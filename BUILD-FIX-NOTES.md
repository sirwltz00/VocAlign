# Build fix notes

This package includes the Kotlin compile fix for the Android APK build failure
reported in GitHub Actions run 49271068393.

`platform/android/MainActivity.kt` uses Kotlin's `ln()` function when computing
SOFA edge log probabilities. The source now imports `kotlin.math.ln` so those
calls resolve during `:app:compileReleaseKotlin`.

No model checkpoint, ONNX file, or application behavior was changed.
