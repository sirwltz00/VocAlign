import importlib.util
import pathlib
import tempfile
import unittest

import numpy as np

ENGINE_PATH = pathlib.Path(__file__).parents[1] / "engine" / "vocalign_engine.py"
spec = importlib.util.spec_from_file_location("vocalign_engine", ENGINE_PATH)
engine = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(engine)


class VocalignEngineTests(unittest.TestCase):
    def test_phoneme_sequence_matches_sofa_phoneme_g2p_convention(self):
        with tempfile.TemporaryDirectory() as tmp:
            lab = pathlib.Path(tmp) / "demo.lab"
            lab.write_text("k a n a SP\n", encoding="utf-8")
            phonemes, ids = engine.make_phoneme_sequence(lab, {"SP": 0, "k": 1, "a": 2, "n": 3})
        self.assertEqual(phonemes, ["SP", "k", "SP", "a", "SP", "n", "SP", "a", "SP"])
        self.assertEqual(ids, [0, 1, 0, 2, 0, 3, 0, 2, 0])

    def test_timed_lab_uses_htk_100ns_units(self):
        result = engine.make_timed_lab(["SP", "a"], np.asarray([[0.0, 0.25], [0.25, 0.5]], dtype=np.float32))
        self.assertEqual(result, "0 2500000 SP\n2500000 5000000 a\n")

    def test_silence_is_added_around_phones(self):
        phones, intervals = engine.add_silence(["a"], np.asarray([[0.2, 0.7]], dtype=np.float32), 1.0)
        self.assertEqual(phones, ["SP", "a", "SP"])
        np.testing.assert_allclose(intervals, [[0.0, 0.2], [0.2, 0.7], [0.7, 1.0]])

    def test_decoder_returns_monotonic_sequence(self):
        # Synthetic two-phone distribution with a clear transition.
        t_count, vocab_size = 24, 3
        ph_ids = np.asarray([0, 1, 0, 2, 0], dtype=np.int64)
        probs = np.full((t_count, vocab_size), -6.0, dtype=np.float32)
        probs[:12, 0] = -0.05
        probs[12:, 0] = -5.0
        probs[:12, 1] = -0.1
        probs[12:, 1] = -4.0
        probs[12:, 2] = -0.1
        edges = np.full(t_count, 0.05, dtype=np.float32)
        edges[12] = 0.95
        indexes, times = engine.decode(ph_ids, probs, edges)
        self.assertGreaterEqual(len(indexes), 1)
        self.assertTrue(np.all(np.diff(times) >= 0))
        self.assertTrue(np.all(indexes >= 0))
        self.assertTrue(np.all(indexes < len(ph_ids)))


if __name__ == "__main__":
    unittest.main()
