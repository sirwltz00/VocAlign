# Known limitations before first real-model validation

This is an initial implementation, not a verified release.

## Inference parity

The decoder and timing export mirror the SOFA ONNX path, but the Android Kotlin and Linux Python ports still need end-to-end comparisons against upstream `onnx_infer.py` using a real checkpoint. The repository's Python unit tests check the port's individual conventions and synthetic decoder behavior; they do not prove model-level parity.

## Audio conversion

Both app backends currently downmix channels by averaging and use linear interpolation when the input sample rate differs from the SOFA model's configured sample rate. This is deliberately simple and not identical to `torchaudio.transforms.Resample`. Feed WAV files at the model's sample rate (normally 44.1 kHz in the standard SOFA config) for closest parity.

## Clip duration and memory

VocAlign accepts multiple WAV/LAB pairs in one ZIP and processes them sequentially, one clip at a time. It does not segment long recordings automatically. Start with short clips. The model's memory use grows with the input length and phoneme sequence length.

## Silence handling

VocAlign currently uses SOFA's no-op AP-detector path and then applies the core small-gap and SP interval behavior. Optional AP detection is not implemented in this MVP.

## Exported model compatibility

The ONNX model and `config.yaml` must originate from the same checkpoint/export. The model must expose SOFA's `waveform`, `num_frames`, and `ph_seq_id` inputs and `edge_diff`, `edge_prob`, and `ph_prob_log` outputs. SOFA uses vocabulary ID 0 for `SP`.


## Iterative refinement

The refinement slider performs a full-clip pass followed by up to nine additional passes over overlapping, boundary-guided audio crops. This is iterative inference with local re-alignment, not diffusion sampling or model-weight updates. Local windows that fail to produce a complete, monotonic phoneme sequence are ignored. Higher step counts increase inference work and are not guaranteed to improve every clip. End-to-end validation against a variety of real SOFA checkpoints and singing recordings is still required.


## Lyrics-to-LAB conversion

The built-in generator currently targets Japanese lyrics and Hepburn-style romaji. Kanji readings are inferred using a Japanese tokenizer dictionary; names, homophones, expressive spellings, and lyric-specific readings can be ambiguous. Always inspect the editable phoneme preview, especially for particles and unusual pronunciations. The generated token inventory is checked against the installed SOFA `config.yaml`, but a token being present in the vocabulary does not prove that the converter selected the best pronunciation for every singing context. TXT inputs are decoded as UTF-8. Batch TXT ZIP conversion preserves relative folders and base filenames but exports converted LAB files (plus a report for failed entries), not the original TXT files.
