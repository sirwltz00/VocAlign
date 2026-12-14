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
    keep_rule = "-keep class ai.onnxruntime.** { *; }\n"
    if keep_rule.strip() not in old:
        proguard.write_text(old + "\n" + keep_rule, encoding="utf-8")

    manifest = app_dir / "src" / "main" / "AndroidManifest.xml"
    if manifest.exists():
        manifest.write_text(
            manifest.read_text(encoding="utf-8").replace('android:label="vocalign"', 'android:label="Vocalign"'),
            encoding="utf-8",
        )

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
    shutil.copy2(ROOT / "pubspec.yaml", PROJECT / "pubspec.yaml")
    shutil.copy2(ROOT / "analysis_options.yaml", PROJECT / "analysis_options.yaml")
    patch_gradle(PROJECT)
    os.chdir(PROJECT)
    run("flutter", "pub", "get")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
