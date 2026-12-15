import pathlib
import struct
import unittest

ROOT = pathlib.Path(__file__).parents[1]


def png_size(path: pathlib.Path) -> tuple[int, int]:
    data = path.read_bytes()
    if data[:8] != b"\x89PNG\r\n\x1a\n":
        raise AssertionError(f"Not a PNG file: {path}")
    return struct.unpack(">II", data[16:24])


class VocAlignBrandAssetTests(unittest.TestCase):
    def test_flutter_resolution_variants_are_rendered(self):
        expected = {
            "assets/brand/vocalign-mark.png": (128, 128),
            "assets/brand/2.0x/vocalign-mark.png": (256, 256),
            "assets/brand/3.0x/vocalign-mark.png": (384, 384),
            "assets/brand/4.0x/vocalign-mark.png": (512, 512),
        }
        for relative, dimensions in expected.items():
            with self.subTest(asset=relative):
                self.assertEqual(png_size(ROOT / relative), dimensions)

    def test_android_legacy_icons_cover_all_launcher_densities(self):
        expected = {
            "mipmap-ldpi": 36,
            "mipmap-mdpi": 48,
            "mipmap-hdpi": 72,
            "mipmap-xhdpi": 96,
            "mipmap-xxhdpi": 144,
            "mipmap-xxxhdpi": 192,
        }
        for folder, size in expected.items():
            for filename in ("ic_launcher.png", "ic_launcher_round.png"):
                with self.subTest(folder=folder, filename=filename):
                    self.assertEqual(
                        png_size(ROOT / "platform/android/res" / folder / filename),
                        (size, size),
                    )

    def test_adaptive_launcher_foreground_is_svg_rendered_at_each_density(self):
        expected = {
            "drawable-ldpi": 81,
            "drawable-mdpi": 108,
            "drawable-hdpi": 162,
            "drawable-xhdpi": 216,
            "drawable-xxhdpi": 324,
            "drawable-xxxhdpi": 432,
        }
        for folder, size in expected.items():
            path = ROOT / "platform/android/res" / folder / "vocalign_launcher_foreground.png"
            with self.subTest(folder=folder):
                self.assertEqual(png_size(path), (size, size))

    def test_multiple_size_render_exports_exist(self):
        render_dir = ROOT / "assets/brand/renders"
        sizes = [16, 20, 24, 28, 32, 36, 40, 48, 56, 64, 72, 80, 96, 108, 128,
                 144, 160, 192, 216, 256, 288, 320, 384, 432, 512, 640, 768,
                 1024, 1536, 2048]
        self.assertEqual(len(list(render_dir.glob("vocalign-mark-*.png"))), len(sizes))
        for size in sizes:
            with self.subTest(size=size):
                self.assertEqual(
                    png_size(render_dir / f"vocalign-mark-{size}.png"),
                    (size, size),
                )


    def test_platform_builds_reference_svg_rendered_png_assets(self):
        pubspec = (ROOT / "pubspec.yaml").read_text(encoding="utf-8")
        generator = (ROOT / "scripts/prepare_flutter_project.py").read_text(encoding="utf-8")
        adaptive = (ROOT / "platform/android/res/mipmap-anydpi-v26/ic_launcher.xml").read_text(encoding="utf-8")
        self.assertIn("assets/brand/vocalign-mark.png", pubspec)
        self.assertIn("assets/brand/renders/vocalign-mark-512.png", pubspec)
        self.assertIn("/data/flutter_assets/assets/brand/renders/vocalign-mark-512.png", generator)
        self.assertIn("@drawable/vocalign_launcher_foreground", adaptive)
        self.assertTrue((ROOT / "platform/android/res/drawable-xxxhdpi/vocalign_launcher_foreground.png").is_file())


if __name__ == "__main__":
    unittest.main()
