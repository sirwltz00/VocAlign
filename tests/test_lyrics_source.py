import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).parents[1]


class LyricsSourceTests(unittest.TestCase):
    def test_kana_mora_constant_map_has_unique_keys(self):
        source = (ROOT / "lib" / "lyrics_to_lab.dart").read_text(encoding="utf-8")
        match = re.search(
            r"static const Map<String, String> _kanaMora = \{(.*?)\n  \};",
            source,
            flags=re.DOTALL,
        )
        self.assertIsNotNone(match, "Could not find the _kanaMora map")
        entries = re.findall(r"'([^']+)'\s*:", match.group(1))
        duplicates = sorted({key for key in entries if entries.count(key) > 1})
        self.assertEqual(duplicates, [], f"Duplicate _kanaMora keys: {duplicates}")


if __name__ == "__main__":
    unittest.main()
