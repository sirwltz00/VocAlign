#!/usr/bin/env python3
"""Generate Flutter's platform scaffolding, then overlay the tracked app sources.

Keeping generated Gradle/Linux boilerplate out of git makes the source repo
compact while ensuring GitHub Actions creates a normal Flutter project.
"""
from __future__ import annotations

import os
import pathlib
import re
import shutil
import subprocess
import sys

ROOT = pathlib.Path(__file__).resolve().parents[1]
BUILD_ROOT = pathlib.Path(os.environ.get("VOCALIGN_BUILD_ROOT", ROOT / ".build"))
PROJECT = BUILD_ROOT / "flutter_project"


def run(*command: str) -> None:
    print("+", " ".join(command), flush=True)
    subprocess.run(command, check=True)


def copy_tree(source: pathlib.Path, destination: pathlib.Path) -> None:
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(source, destination)


def patch_gradle(project: pathlib.Path) -> None:
    app_dir = project / "android" / "app"
    gradle_kts = app_dir / "build.gradle.kts"
    gradle_groovy = app_dir / "build.gradle"
    gradle_file = gradle_kts if gradle_kts.exists() else gradle_groovy
    if not gradle_file.exists():
        raise RuntimeError("Flutter did not generate android/app/build.gradle[.kts].")

    text = gradle_file.read_text(encoding="utf-8")
    if "proguard-rules.pro" not in text:
        if gradle_file.suffix == ".kts":
            release_rules = """release {\n            proguardFiles(\n                getDefaultProguardFile(\"proguard-android-optimize.txt\"),\n                \"proguard-rules.pro\"\n            )\n"""
        else:
            release_rules = """release {\n            proguardFiles getDefaultProguardFile('proguard-android-optimize.txt'), 'proguard-rules.pro'\n"""
        text, inserted = re.subn(r"(\brelease\s*\{\s*)", lambda match: release_rules, text, count=1)
        if inserted != 1:
            raise RuntimeError("Could not attach proguard-rules.pro to the Android release build type.")

    if gradle_file.suffix == ".kts":
        text = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = 24", text)
        deps = '''\n\ndependencies {\n    implementation("com.microsoft.onnxruntime:onnxruntime-android:1.32.0")\n    implementation("org.yaml:snakeyaml:2.5")\n}\n'''
    else:
        text = re.sub(r"minSdkVersion\s+flutter\.minSdkVersion", "minSdkVersion 24", text)
        deps = '''\n\ndependencies {\n    implementation 'com.microsoft.onnxruntime:onnxruntime-android:1.32.0'\n    implementation 'org.yaml:snakeyaml:2.5'\n}\n'''
    if "onnxruntime-android" not in text:
        text += deps
    gradle_file.write_text(text, encoding="utf-8")

    proguard = app_dir / "proguard-rules.pro"
    old = proguard.read_text(encoding="utf-8") if proguard.exists() else ""
    # SnakeYAML 2.5 derives logger names from Class.getPackage().getName()
    # in these two classes. R8 can repackage a class into the default package,
    # where getPackage() is null on Android, causing a crash during YAML init.
    # Keep only the affected classes in their original packages; do not disable
    # shrinking/obfuscation for the whole app or the entire SnakeYAML library.
    keep_rules = [
        "-keep class ai.onnxruntime.** { *; }",
        "-keep class org.yaml.snakeyaml.TypeDescription { *; }",
        "-keep class org.yaml.snakeyaml.introspector.PropertySubstitute { *; }",
        # Android deliberately does not ship java.beans; SnakeYAML feature detection
        # disables JavaBeans introspection on Android and uses field access instead.
        "-dontwarn java.beans.**",
    ]
    missing_rules = [rule for rule in keep_rules if rule not in old]
    if missing_rules:
        proguard.write_text(old.rstrip() + "\n\n" + "\n".join(missing_rules) + "\n", encoding="utf-8")

    manifest = app_dir / "src" / "main" / "AndroidManifest.xml"
    if manifest.exists():
        manifest_text = manifest.read_text(encoding="utf-8")
        manifest_text = re.sub(r'android:label="[^"]*"', 'android:label="VocAlign"', manifest_text, count=1)
        if 'android:icon=' not in manifest_text:
            manifest_text = re.sub(r'(<application\b)', r'\1\n        android:icon="@mipmap/ic_launcher"\n        android:roundIcon="@mipmap/ic_launcher_round"', manifest_text, count=1)
        else:
            manifest_text = re.sub(r'android:icon="[^"]*"', 'android:icon="@mipmap/ic_launcher"', manifest_text, count=1)
            if 'android:roundIcon=' not in manifest_text:
                manifest_text = re.sub(r'(android:icon="@mipmap/ic_launcher")', r'\1\n        android:roundIcon="@mipmap/ic_launcher_round"', manifest_text, count=1)
        manifest.write_text(manifest_text, encoding="utf-8")

    # Merge our adaptive/legacy launcher icon resources into Flutter's generated
    # Android resource tree without deleting its launch-theme resources.
    source_res = ROOT / "platform" / "android" / "res"
    target_res = app_dir / "src" / "main" / "res"
    for resource in source_res.rglob("*"):
        if resource.is_file():
            relative = resource.relative_to(source_res)
            target = target_res / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(resource, target)

    # Flutter's generated Kotlin package follows --org + --project-name.
    kotlin_target = app_dir / "src" / "main" / "kotlin" / "com" / "vocalign" / "vocalign" / "MainActivity.kt"
    kotlin_target.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(ROOT / "platform" / "android" / "MainActivity.kt", kotlin_target)


def main() -> int:
    BUILD_ROOT.mkdir(parents=True, exist_ok=True)
    if PROJECT.exists():
        shutil.rmtree(PROJECT)
    run(
        "flutter", "create", "--platforms=android,linux", "--project-name", "vocalign",
        "--org", "com.vocalign", str(PROJECT),
    )
    copy_tree(ROOT / "lib", PROJECT / "lib")
    # Remove the untouched counter-app test generated by `flutter create`.
    # It references MyApp and package imports that do not exist in VocAlign.
    generated_tests = PROJECT / "test"
    if generated_tests.exists():
        shutil.rmtree(generated_tests)
    source_tests = ROOT / "test"
    if source_tests.exists():
        copy_tree(source_tests, PROJECT / "test")
    shutil.copy2(ROOT / "pubspec.yaml", PROJECT / "pubspec.yaml")
    shutil.copy2(ROOT / "analysis_options.yaml", PROJECT / "analysis_options.yaml")
    required_brand_assets = [
        ROOT / "assets/brand/vocalign-mark.png",
        ROOT / "assets/brand/2.0x/vocalign-mark.png",
        ROOT / "assets/brand/3.0x/vocalign-mark.png",
        ROOT / "assets/brand/4.0x/vocalign-mark.png",
    ]
    missing_brand_assets = [str(asset.relative_to(ROOT)) for asset in required_brand_assets if not asset.is_file()]
    if missing_brand_assets:
        raise RuntimeError(
            "Missing SVG-rendered PNG brand assets: " + ", ".join(missing_brand_assets)
            + ". Run scripts/render_brand_assets.py to regenerate them."
        )
    if (ROOT / "assets").exists():
        copy_tree(ROOT / "assets", PROJECT / "assets")
    patch_gradle(PROJECT)

    # Use the branded executable name, window title, and SVG-rendered PNG icon
    # in the generated Linux app. Resolve the asset relative to the executable
    # so the icon also loads when launched outside the bundle working directory.
    linux_cmake = PROJECT / "linux" / "CMakeLists.txt"
    if linux_cmake.exists():
        cmake_text = linux_cmake.read_text(encoding="utf-8")
        cmake_text = re.sub(r'(set\(BINARY_NAME\s+")vocalign("\))', r'\1VocAlign\2', cmake_text, count=1)
        linux_cmake.write_text(cmake_text, encoding="utf-8")

    linux_runner = PROJECT / "linux" / "runner" / "my_application.cc"
    if linux_runner.exists():
        runner_text = linux_runner.read_text(encoding="utf-8")
        runner_text = re.sub(
            r'(gtk_window_set_title\s*\(\s*window\s*,\s*)"[^"]*"',
            r'\1"VocAlign"', runner_text, count=1,
        )
        if "gtk_window_set_icon_from_file" not in runner_text:
            if "#include <string>" not in runner_text:
                runner_text = runner_text.replace(
                    '#include <flutter_linux/flutter_linux.h>',
                    '#include <flutter_linux/flutter_linux.h>\n\n#include <string>\n#include <unistd.h>',
                    1,
                )
            icon_code = """
  // Load the high-resolution PNG rendered from assets/brand/vocalign-mark.svg.
  char executable_path[4096] = {};
  const ssize_t executable_path_length =
      readlink("/proc/self/exe", executable_path, sizeof(executable_path) - 1);
  if (executable_path_length > 0) {
    executable_path[executable_path_length] = '\\0';
    const std::string executable(executable_path);
    const std::size_t separator = executable.find_last_of('/');
    if (separator != std::string::npos) {
      const std::string icon_path = executable.substr(0, separator) +
          "/data/flutter_assets/assets/brand/renders/vocalign-mark-512.png";
      GError* icon_error = nullptr;
      if (!gtk_window_set_icon_from_file(window, icon_path.c_str(), &icon_error) &&
          icon_error != nullptr) {
        g_warning("Could not load VocAlign window icon: %s", icon_error->message);
        g_error_free(icon_error);
      }
    }
  }
"""
            title_line = re.compile(r'(?m)^(\s*gtk_window_set_title\s*\(\s*window\s*,\s*"[^"]*"\s*\);\s*)$')
            runner_text, count = title_line.subn(lambda match: match.group(1) + icon_code, runner_text, count=1)
            if count != 1:
                raise RuntimeError("Could not attach the rendered VocAlign PNG icon to the Linux GTK window.")
        linux_runner.write_text(runner_text, encoding="utf-8")

    os.chdir(PROJECT)
    run("flutter", "pub", "get")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
