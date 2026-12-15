#!/usr/bin/env python3
"""SOFA ONNX inference adapter used by VocAlign's Linux build.

This follows qiuqiao/SOFA's ONNX input, decoder, timing refinement, and HTK
LAB conventions. It intentionally supports phoneme input (SOFA PhonemeG2P).
"""
from __future__ import annotations

import argparse
import math
import pathlib
import sys
import wave
from typing import Any

import numpy as np

HTK_TICKS_PER_SECOND = 10_000_000
MIN_SP_LENGTH = 0.1
SP_MERGE_LENGTH = 0.3


def read_wav_mono(path: pathlib.Path) -> tuple[np.ndarray, int]:
    """Read integer PCM WAV and return float32 mono samples in [-1, 1]."""
    try:
        with wave.open(str(path), "rb") as wav:
            channels = wav.getnchannels()
            sample_rate = wav.getframerate()
            sample_width = wav.getsampwidth()
            frames = wav.getnframes()
            if wav.getcomptype() != "NONE":
                raise ValueError("Compressed WAV files are not supported; use PCM WAV.")
            raw = wav.readframes(frames)
    except (wave.Error, EOFError) as exc:
        raise ValueError(f"Could not read WAV file: {exc}") from exc

    if channels < 1 or sample_rate < 1:
        raise ValueError("The WAV file has invalid audio metadata.")
    if sample_width == 1:
        pcm = np.frombuffer(raw, dtype=np.uint8).astype(np.float32)
        pcm = (pcm - 128.0) / 128.0
    elif sample_width == 2:
        pcm = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    elif sample_width == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
        values = (b[:, 0].astype(np.int32) |
                  (b[:, 1].astype(np.int32) << 8) |
                  (b[:, 2].astype(np.int32) << 16))
        values = np.where(values & 0x800000, values - 0x1000000, values)
        pcm = values.astype(np.float32) / 8388608.0
    elif sample_width == 4:
        # Python's wave reader exposes PCM 32-bit integer as four-byte samples.
        pcm = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2147483648.0
    else:
        raise ValueError(f"Unsupported WAV sample width: {sample_width * 8} bits.")

    if pcm.size % channels != 0:
        raise ValueError("The WAV data is incomplete (channel frame mismatch).")
    if channels > 1:
        pcm = pcm.reshape(-1, channels).mean(axis=1)
    return np.ascontiguousarray(pcm, dtype=np.float32), sample_rate


def resample_linear(samples: np.ndarray, source_rate: int, target_rate: int) -> np.ndarray:
    if source_rate == target_rate:
        return samples.astype(np.float32, copy=False)
    if samples.size == 0:
        raise ValueError("The WAV file contains no audio samples.")
    output_length = max(1, int(round(samples.size * target_rate / source_rate)))
    old_positions = np.arange(samples.size, dtype=np.float64)
    new_positions = np.arange(output_length, dtype=np.float64) * source_rate / target_rate
    result = np.interp(new_positions, old_positions, samples).astype(np.float32)
    return np.ascontiguousarray(result)


def make_phoneme_sequence(lab_path: pathlib.Path, vocab: dict[str, int]) -> tuple[list[str], list[int]]:
    text = lab_path.read_text(encoding="utf-8-sig").strip()
    tokens = [token for token in text.split() if token and token != "SP"]
    if not tokens:
        raise ValueError("The input LAB has no phoneme tokens.")
    missing = sorted({token for token in tokens if token not in vocab})
    if missing:
        preview = ", ".join(missing[:12])
        suffix = "…" if len(missing) > 12 else ""
        raise ValueError(f"These phonemes are not in this SOFA model's vocabulary: {preview}{suffix}")

    # Same sequence convention as SOFA's PhonemeG2P: wrap every input token
    # in SP, and map the boundary SP tokens to no word.
    phonemes = ["SP"]
    for token in tokens:
        phonemes.extend((token, "SP"))
    unknown = [phone for phone in phonemes if phone not in vocab]
    if unknown:
        raise ValueError("The selected model vocabulary does not contain the required SP token.")
    ids = [int(vocab[phone]) for phone in phonemes]
    return phonemes, ids


def _flatten_numeric(value: Any) -> np.ndarray:
    if isinstance(value, np.ndarray):
        return value.reshape(-1)
    if isinstance(value, (list, tuple)):
        return np.asarray(value).reshape(-1)
    return np.asarray([value]).reshape(-1)


def decode(ph_seq_id: np.ndarray, ph_prob_log: np.ndarray, edge_prob: np.ndarray) -> tuple[np.ndarray, np.ndarray]:
    """SOFA's Viterbi-style monotonic phoneme decoder."""
    ph_seq_id = np.asarray(ph_seq_id, dtype=np.int64)
    ph_prob_log = np.asarray(ph_prob_log, dtype=np.float32)
    edge_prob = np.asarray(edge_prob, dtype=np.float32).reshape(-1)
    if ph_prob_log.ndim != 2:
        raise ValueError(f"Unexpected SOFA ph_prob_log dimensions: {ph_prob_log.shape}")
    t_count, vocab_size = ph_prob_log.shape
    s_count = int(ph_seq_id.size)
    if t_count < 2 or s_count < 2:
        raise ValueError("The model output is too short to align this phoneme sequence.")
    if edge_prob.size != t_count:
        raise ValueError("SOFA returned inconsistent frame and edge predictions.")
    if np.any(ph_seq_id < 0) or np.any(ph_seq_id >= vocab_size):
        raise ValueError("The input phoneme IDs are outside the model vocabulary.")

    prob_log = ph_prob_log[:, ph_seq_id]
    edge_prob_log = np.log(edge_prob + 1e-6).astype(np.float32)
    not_edge_prob_log = np.log(1.0 - edge_prob + 1e-6).astype(np.float32)
    curr_ph_max_prob_log = np.full(s_count, -np.inf, dtype=np.float32)
    dp = np.full((t_count, s_count), -np.inf, dtype=np.float32)
    backtrack = np.full((t_count, s_count), -1, dtype=np.int32)

    dp[0, 0] = prob_log[0, 0]
    curr_ph_max_prob_log[0] = prob_log[0, 0]
    if ph_seq_id[0] == 0 and s_count > 1:
        dp[0, 1] = prob_log[0, 1]
        curr_ph_max_prob_log[1] = prob_log[0, 1]

    pad_len = 2 if s_count >= 2 else 1
    ratio = t_count / s_count
    for t in range(1, t_count):
        for i in range(s_count):
            p1 = dp[t - 1, i] + prob_log[t, i] + not_edge_prob_log[t]
            p2 = -np.inf
            if i >= 1:
                p2 = (dp[t - 1, i - 1] + prob_log[t, i - 1] + edge_prob_log[t]
                      + curr_ph_max_prob_log[i - 1] * ratio)
            p3 = -np.inf
            if i >= pad_len:
                source = i - pad_len
                seq_check = source + 1
                if not (seq_check < s_count - 1 and ph_seq_id[seq_check] != 0):
                    p3 = (dp[t - 1, source] + prob_log[t, source] + edge_prob_log[t]
                          + curr_ph_max_prob_log[source] * ratio)
            best = max(p1, p2, p3)
            dp[t, i] = best
            # Keep the original tie-breaking order: stay, then +1, then +2.
            backtrack[t, i] = 0 if p1 >= p2 and p1 >= p3 else (1 if p2 >= p3 else 2)

        for i in range(s_count):
            step = int(backtrack[t, i])
            if step == 0:
                curr_ph_max_prob_log[i] = max(curr_ph_max_prob_log[i], prob_log[t, i])
            else:
                curr_ph_max_prob_log[i] = prob_log[t, i]
            if ph_seq_id[i] == 0:
                curr_ph_max_prob_log[i] = 0.0

    state = s_count - 2 if (dp[-1, -2] > dp[-1, -1] and ph_seq_id[-1] == 0) else s_count - 1
    indexes: list[int] = []
    frame_times: list[int] = []
    for t in range(t_count - 1, -1, -1):
        step = int(backtrack[t, state])
        if step < 0 and t != 0:
            raise ValueError("SOFA could not find a valid alignment path. Check the LAB and model compatibility.")
        if step != 0:
            indexes.append(state)
            frame_times.append(t)
            state -= step
            if state < 0:
                raise ValueError("SOFA decoder moved outside the phoneme sequence.")
    indexes.reverse()
    frame_times.reverse()
    return np.asarray(indexes, dtype=np.int64), np.asarray(frame_times, dtype=np.int64)


def fill_small_gaps(phones: list[str], intervals: np.ndarray, duration: float) -> tuple[list[str], np.ndarray]:
    if len(phones) == 0:
        return ["SP"], np.asarray([[0.0, duration]], dtype=np.float32)
    data = np.asarray(intervals, dtype=np.float32).copy()
    if data[0, 0] > 0 and data[0, 0] < MIN_SP_LENGTH:
        data[0, 0] = 0.0
    for idx in range(len(phones) - 1):
        gap = float(data[idx + 1, 0] - data[idx, 1])
        if 0 < gap < MIN_SP_LENGTH:
            midpoint = (data[idx, 1] + data[idx + 1, 0]) / 2.0
            data[idx, 1] = midpoint
            data[idx + 1, 0] = midpoint
    if data[-1, 1] < duration and duration - data[-1, 1] < MIN_SP_LENGTH:
        data[-1, 1] = duration
    return phones, data


def add_silence(phones: list[str], intervals: np.ndarray, duration: float) -> tuple[list[str], np.ndarray]:
    if not phones:
        return ["SP"], np.asarray([[0.0, duration]], dtype=np.float32)
    out_phones: list[str] = []
    out_intervals: list[list[float]] = []
    first_start = max(0.0, float(intervals[0, 0]))
    if first_start > 0:
        out_phones.append("SP")
        out_intervals.append([0.0, first_start])
    for idx, (phone, (start, end)) in enumerate(zip(phones, intervals)):
        start = max(0.0, min(float(start), duration))
        end = max(start, min(float(end), duration))
        if idx > 0:
            previous_end = out_intervals[-1][1]
            if start > previous_end:
                out_phones.append("SP")
                out_intervals.append([previous_end, start])
        out_phones.append(phone)
        out_intervals.append([start, end])
    if out_intervals[-1][1] < duration:
        out_phones.append("SP")
        out_intervals.append([out_intervals[-1][1], duration])
    return out_phones, np.asarray(out_intervals, dtype=np.float32)


def make_timed_lab(phones: list[str], intervals: np.ndarray) -> str:
    lines = []
    for phone, (start, end) in zip(phones, intervals):
        start_tick = max(0, int(float(start) * HTK_TICKS_PER_SECOND))
        end_tick = max(start_tick, int(float(end) * HTK_TICKS_PER_SECOND))
        lines.append(f"{start_tick} {end_tick} {phone}")
    return "\n".join(lines) + "\n"


def refinement_windows(token_count: int) -> list[tuple[int, int]]:
    """Return overlapping token windows, capped at eight ONNX crops per pass."""
    if token_count < 1:
        return []
    # Very short sequences still benefit from phone-by-phone crops; the
    # neighboring context phones are added by refine_phone_intervals().
    if token_count <= 4:
        return [(index, index + 1) for index in range(token_count)]
    target_count = min(8, max(1, int(math.ceil(token_count / 12.0))))
    if token_count >= 5:
        target_count = max(2, target_count)
    target_count = min(target_count, token_count)
    if target_count == 1:
        return [(0, token_count)]

    overlap = min(4, max(1, int(math.ceil(token_count / 32.0))))
    window_size = min(
        token_count,
        int(math.ceil((token_count + overlap * (target_count - 1)) / target_count)),
    )
    last_start = max(0, token_count - window_size)
    starts = [int(math.floor(i * last_start / (target_count - 1) + 0.5)) for i in range(target_count)]
    windows: list[tuple[int, int]] = []
    for start in starts:
        item = (start, min(token_count, start + window_size))
        if not windows or item != windows[-1]:
            windows.append(item)
    return windows


def constrain_phone_intervals(intervals: np.ndarray, duration: float) -> np.ndarray:
    """Clamp intervals to the clip and remove overlaps without reordering phones."""
    result = np.asarray(intervals, dtype=np.float32).copy().reshape(-1, 2)
    if result.size == 0:
        return result
    result[:, 0] = np.clip(result[:, 0], 0.0, duration)
    result[:, 1] = np.clip(result[:, 1], 0.0, duration)
    for idx in range(len(result)):
        if result[idx, 1] < result[idx, 0]:
            midpoint = (result[idx, 0] + result[idx, 1]) / 2.0
            result[idx] = midpoint
    for idx in range(len(result) - 1):
        if result[idx, 1] > result[idx + 1, 0]:
            if result[idx, 0] > result[idx + 1, 1]:
                # A wildly inconsistent local crop reversed these two phones.
                # Collapse this pair to one safe boundary rather than outputting
                # negative-duration or out-of-order intervals.
                midpoint = (result[idx, 0] + result[idx + 1, 1]) / 2.0
                result[idx] = midpoint
                result[idx + 1] = midpoint
            else:
                boundary = (result[idx, 1] + result[idx + 1, 0]) / 2.0
                boundary = float(np.clip(boundary, result[idx, 0], result[idx + 1, 1]))
                result[idx, 1] = boundary
                result[idx + 1, 0] = boundary
    return result


def merge_refinement_candidates(
    current: np.ndarray,
    proposals: list[list[tuple[float, float]]],
    duration: float,
    blend: float = 0.6,
) -> np.ndarray:
    """Blend successful local proposals into the previous pass, keeping uncovered phones."""
    result = np.asarray(current, dtype=np.float32).copy()
    alpha = float(np.clip(blend, 0.0, 1.0))
    for idx, candidates in enumerate(proposals):
        if not candidates:
            continue
        candidate = np.mean(np.asarray(candidates, dtype=np.float32), axis=0)
        result[idx] = result[idx] * (1.0 - alpha) + candidate * alpha
    return constrain_phone_intervals(result, duration)


def infer_phone_intervals(
    waveform: np.ndarray,
    tokens: list[str],
    vocab: dict[str, int],
    sample_rate: int,
    hop_length: int,
    scale_factor: int,
    session: Any,
) -> np.ndarray:
    """Run one SOFA inference and return one interval for each requested phone."""
    if not tokens:
        raise ValueError("Cannot align an empty phoneme window.")
    phonemes = ["SP"]
    for token in tokens:
        if token not in vocab:
            raise ValueError(f"Phoneme '{token}' is not in the SOFA vocabulary.")
        phonemes.extend((token, "SP"))
    if "SP" not in vocab or int(vocab["SP"]) != 0:
        raise ValueError("This SOFA model must assign vocabulary ID 0 to SP.")
    phoneme_ids = [int(vocab[phone]) for phone in phonemes]

    waveform = np.ascontiguousarray(waveform, dtype=np.float32)
    if waveform.size == 0:
        raise ValueError("The selected audio window is empty.")
    duration = waveform.size / float(sample_rate)
    num_frames = int((duration * scale_factor * sample_rate + 0.5) / hop_length)
    if num_frames <= 1:
        raise ValueError("The audio window is too short for SOFA alignment.")

    inputs = {
        "waveform": waveform[None, :],
        "num_frames": np.asarray(num_frames, dtype=np.int64),
        "ph_seq_id": np.asarray([phoneme_ids], dtype=np.int64),
    }
    results = session.run(["edge_diff", "edge_prob", "ph_prob_log"], inputs)
    edge_diff = _flatten_numeric(results[0]).astype(np.float32)
    edge_prob = _flatten_numeric(results[1]).astype(np.float32)
    raw_ph_prob = np.asarray(results[2], dtype=np.float32)
    vocab_size = max(vocab.values()) + 1
    if raw_ph_prob.size % vocab_size != 0:
        raise ValueError("SOFA output dimensions do not match the vocabulary in config.yaml.")
    ph_prob_log = raw_ph_prob.reshape(-1, vocab_size)
    time_frames = ph_prob_log.shape[0]
    if edge_diff.size != time_frames or edge_prob.size != time_frames:
        raise ValueError("SOFA output frame counts are inconsistent.")

    phone_indexes, boundary_frames = decode(np.asarray(phoneme_ids, dtype=np.int64), ph_prob_log, edge_prob)
    frame_length = hop_length / float(sample_rate * scale_factor)
    fractional = np.clip(edge_diff[boundary_frames] / 2.0, -0.5, 0.5)
    predicted_boundaries = frame_length * np.concatenate((
        boundary_frames.astype(np.float32) + fractional,
        np.asarray([time_frames], dtype=np.float32),
    ))
    if predicted_boundaries.size != phone_indexes.size + 1:
        raise ValueError("SOFA returned an inconsistent number of phoneme boundaries.")

    intervals = np.full((len(tokens), 2), np.nan, dtype=np.float32)
    for position, state_index in enumerate(phone_indexes):
        # Sequence layout is SP, phone[0], SP, phone[1], SP, ... .
        if int(state_index) % 2 == 1:
            token_index = (int(state_index) - 1) // 2
            if 0 <= token_index < len(tokens):
                intervals[token_index] = predicted_boundaries[position:position + 2]
    missing = np.flatnonzero(~np.isfinite(intervals).all(axis=1))
    if missing.size:
        preview = ", ".join(str(int(i) + 1) for i in missing[:8])
        raise ValueError(f"SOFA did not return boundaries for phoneme positions: {preview}.")
    return constrain_phone_intervals(intervals, duration)


def refine_phone_intervals(
    waveform: np.ndarray,
    tokens: list[str],
    initial: np.ndarray,
    sample_rate: int,
    hop_length: int,
    scale_factor: int,
    session: Any,
    steps: int,
    vocab: dict[str, int],
) -> np.ndarray:
    """Re-run SOFA on overlapping audio crops guided by the previous pass.

    Step 1 is the full-clip inference. Every later step creates local crops from
    the latest phone boundaries, aligns the matching phoneme subsequences, and
    blends successful proposals back into the full sequence.
    """
    if steps <= 1 or len(tokens) == 0:
        return initial

    duration = waveform.size / float(sample_rate)
    current = np.asarray(initial, dtype=np.float32).copy()
    windows = refinement_windows(len(tokens))
    for step in range(2, steps + 1):
        # Start with generous context, then tighten it slightly on later passes.
        padding = max(0.18, 0.48 - 0.04 * (step - 2))
        proposals: list[list[tuple[float, float]]] = [[] for _ in tokens]
        succeeded = 0
        for token_start, token_end in windows:
            # Include one neighboring phone on either side as acoustic context,
            # but only update the core window represented by this crop.
            context_start = max(0, token_start - 1)
            context_end = min(len(tokens), token_end + 1)
            region_start = max(0.0, float(current[context_start, 0]) - padding)
            region_end = min(duration, float(current[context_end - 1, 1]) + padding)
            sample_start = max(0, int(math.floor(region_start * sample_rate)))
            sample_end = min(waveform.size, int(math.ceil(region_end * sample_rate)))
            if sample_end - sample_start < max(2, int(sample_rate * 0.08)):
                continue
            crop = waveform[sample_start:sample_end]
            try:
                local = infer_phone_intervals(
                    crop, tokens[context_start:context_end], vocab, sample_rate, hop_length,
                    scale_factor, session,
                )
            except Exception:
                # A failed local crop must not destroy the valid full-clip result.
                continue
            offset = sample_start / float(sample_rate)
            for global_index in range(token_start, token_end):
                local_index = global_index - context_start
                interval = local[local_index]
                proposals[global_index].append((
                    float(interval[0] + offset), float(interval[1] + offset)
                ))
            succeeded += 1

        if succeeded:
            current = merge_refinement_candidates(current, proposals, duration)
            print(f"Refinement step {step}/{steps}: {succeeded}/{len(windows)} local windows re-aligned.", flush=True)
        else:
            print(f"Refinement step {step}/{steps}: no usable local windows; keeping the previous timing.", flush=True)
    return current


def align(wav_path: pathlib.Path, lab_path: pathlib.Path, model_path: pathlib.Path,
          config_path: pathlib.Path, output_path: pathlib.Path, steps: int = 3) -> str:
    if not 1 <= int(steps) <= 10:
        raise ValueError("Refinement steps must be between 1 and 10.")
    if not model_path.is_file():
        raise ValueError(f"ONNX model not found: {model_path}")
    if not config_path.is_file():
        raise ValueError(f"SOFA config not found: {config_path}")
    try:
        import onnxruntime as ort
        import yaml
    except ImportError as exc:
        raise RuntimeError("The Linux engine is missing runtime dependencies. Reinstall the complete VocAlign bundle.") from exc
    with config_path.open("r", encoding="utf-8") as stream:
        config = yaml.safe_load(stream)
    try:
        mel_config = config["melspec_config"]
        vocab = config["vocab"]
        sample_rate = int(mel_config["sample_rate"])
        hop_length = int(mel_config["hop_length"])
        scale_factor = int(mel_config["scale_factor"])
    except (KeyError, TypeError, ValueError) as exc:
        raise ValueError("config.yaml is missing SOFA melspec_config or vocab fields.") from exc
    if not isinstance(vocab, dict) or "SP" not in vocab:
        raise ValueError("This SOFA config must contain a phoneme vocabulary with an SP token.")
    if int(vocab["SP"]) != 0:
        raise ValueError("This SOFA model expects SP to have vocabulary ID 0.")
    vocab = {str(k): int(v) for k, v in vocab.items() if k != "<vocab_size>"}
    phonemes, _ = make_phoneme_sequence(lab_path, vocab)
    tokens = phonemes[1::2]

    waveform, source_rate = read_wav_mono(wav_path)
    if waveform.size == 0:
        raise ValueError("The selected WAV file is empty.")
    waveform = resample_linear(waveform, source_rate, sample_rate)

    options = ort.SessionOptions()
    options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_ALL
    options.execution_mode = ort.ExecutionMode.ORT_SEQUENTIAL
    session = ort.InferenceSession(str(model_path), sess_options=options, providers=["CPUExecutionProvider"])
    actual_inputs = {item.name for item in session.get_inputs()}
    if not {"waveform", "num_frames", "ph_seq_id"}.issubset(actual_inputs):
        raise ValueError("The selected ONNX file is not a compatible SOFA ONNX aligner.")
    print(f"Initial SOFA inference (step 1/{steps})…", flush=True)
    intervals = infer_phone_intervals(
        waveform, tokens, vocab, sample_rate, hop_length, scale_factor, session
    )
    if steps > 1:
        intervals = refine_phone_intervals(
            waveform, tokens, intervals, sample_rate, hop_length,
            scale_factor, session, steps, vocab,
        )
    duration = waveform.size / float(sample_rate)
    aligned_phones, filled_intervals = fill_small_gaps(tokens, intervals, duration)
    aligned_phones, final_intervals = add_silence(aligned_phones, filled_intervals, duration)
    output_text = make_timed_lab(aligned_phones, final_intervals)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(output_text, encoding="utf-8")
    print(f"Completed SOFA alignment with {steps} total inference step(s).", flush=True)
    return output_text


def main() -> int:
    parser = argparse.ArgumentParser(description="Run SOFA ONNX phoneme alignment.")
    subparsers = parser.add_subparsers(dest="command", required=True)
    command = subparsers.add_parser("align", help="Align one WAV and one untimed phoneme LAB.")
    command.add_argument("--wav", required=True, type=pathlib.Path)
    command.add_argument("--lab", required=True, type=pathlib.Path)
    command.add_argument("--model", required=True, type=pathlib.Path)
    command.add_argument("--config", required=True, type=pathlib.Path)
    command.add_argument("--output", required=True, type=pathlib.Path)
    command.add_argument("--steps", type=int, default=3, help="Total SOFA inference/refinement steps (1-10).")
    args = parser.parse_args()
    try:
        align(args.wav, args.lab, args.model, args.config, args.output, steps=args.steps)
        print(f"Timed phoneme LAB saved to: {args.output}")
        return 0
    except Exception as exc:  # surfaced to the Flutter UI
        print(f"VocAlign: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
