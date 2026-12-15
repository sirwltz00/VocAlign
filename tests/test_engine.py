import importlib.util
import pathlib
import tempfile
import unittest
from unittest.mock import patch

import numpy as np

ENGINE_PATH = pathlib.Path(__file__).parents[1] / "engine" / "vocalign_engine.py"
spec = importlib.util.spec_from_file_location("vocalign_engine", ENGINE_PATH)
engine = importlib.util.module_from_spec(spec)
assert spec and spec.loader
spec.loader.exec_module(engine)


class VocAlignEngineTests(unittest.TestCase):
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

    def test_refinement_windows_cover_every_phone_and_overlap(self):
        for count in (1, 2, 3, 4, 5, 10, 24, 100, 300):
            windows = engine.refinement_windows(count)
            covered = {index for start, end in windows for index in range(start, end)}
            self.assertEqual(covered, set(range(count)))
            self.assertLessEqual(len(windows), 8)
            self.assertTrue(all(0 <= start < end <= count for start, end in windows))
            if count > 4:
                self.assertTrue(all(windows[i][1] > windows[i + 1][0] for i in range(len(windows) - 1)))

    def test_refinement_merge_keeps_unproposed_phones_and_bounds_times(self):
        current = np.asarray([[0.1, 0.3], [0.4, 0.6], [0.7, 0.9]], dtype=np.float32)
        proposals = [[(0.12, 0.32)], [], [(0.65, 0.88)]]
        merged = engine.merge_refinement_candidates(current, proposals, duration=1.0)
        self.assertEqual(merged.shape, (3, 2))
        np.testing.assert_allclose(merged[1], current[1])
        self.assertTrue(np.all(merged >= 0.0))
        self.assertTrue(np.all(merged <= 1.0))
        self.assertTrue(np.all(merged[:, 0] <= merged[:, 1]))
        self.assertTrue(np.all(merged[:-1, 1] <= merged[1:, 0] + 1e-6))

    def test_interval_safety_collapses_reversed_local_phones(self):
        result = engine.constrain_phone_intervals(
            np.asarray([[0.8, 0.9], [0.1, 0.2]], dtype=np.float32),
            duration=1.0,
        )
        self.assertTrue(np.all(result[:, 0] <= result[:, 1]))
        self.assertLessEqual(result[0, 1], result[1, 0])
        np.testing.assert_allclose(result, [[0.5, 0.5], [0.5, 0.5]])

    def test_refinement_reruns_inference_on_previous_timing_windows(self):
        tokens = ["a", "b", "c", "d", "e"]
        waveform = np.zeros(500, dtype=np.float32)
        initial = np.asarray([
            [0.50, 0.75], [1.00, 1.25], [1.50, 1.75],
            [2.00, 2.25], [2.50, 2.75],
        ], dtype=np.float32)
        calls = []

        def fake_inference(crop, window_tokens, vocab, sample_rate, hop_length, scale_factor, session):
            calls.append((len(crop), tuple(window_tokens)))
            local_duration = len(crop) / sample_rate
            count = len(window_tokens)
            step = local_duration / max(count + 1, 2)
            return np.asarray([
                [step * (i + 0.5), step * (i + 1.2)]
                for i in range(count)
            ], dtype=np.float32)

        with patch.object(engine, "infer_phone_intervals", side_effect=fake_inference):
            refined = engine.refine_phone_intervals(
                waveform, tokens, initial, sample_rate=100, hop_length=10,
                scale_factor=1, session=object(), steps=3, vocab={"SP": 0, **{p: i + 1 for i, p in enumerate(tokens)}},
            )

        self.assertEqual(len(calls), 4)  # two overlapping windows, on each of two refinement passes
        self.assertFalse(np.allclose(refined, initial))
        self.assertTrue(np.all(refined >= 0.0))
        self.assertTrue(np.all(refined <= 5.0))
        self.assertTrue(np.all(refined[:, 0] <= refined[:, 1]))
        self.assertTrue(np.all(refined[:-1, 1] <= refined[1:, 0] + 1e-6))

    def test_refinement_step_count_is_limited_to_one_through_ten(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            wav = root / "demo.wav"
            lab = root / "demo.lab"
            model = root / "model.onnx"
            config = root / "config.yaml"
            output = root / "out.lab"
            wav.write_bytes(b"")
            lab.write_text("a", encoding="utf-8")
            model.write_bytes(b"model")
            config.write_text("{}", encoding="utf-8")
            for invalid in (0, 11):
                with self.assertRaisesRegex(ValueError, "between 1 and 10"):
                    engine.align(wav, lab, model, config, output, steps=invalid)


if __name__ == "__main__":
    unittest.main()
