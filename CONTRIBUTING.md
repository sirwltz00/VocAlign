# Contributing

Thanks for helping improve VocAlign.

- Keep platform-specific inference changes consistent with the SOFA ONNX contract.
- Add or update Python engine unit tests when changing decoder or LAB formatting behavior.
- Do not commit model checkpoints, ONNX weights, private audio, or other large user data.
- Test changes against a real SOFA checkpoint when possible and record the checkpoint family and SOFA source revision in the issue or pull request.
- Keep the SOFA and ONNX Runtime attribution in `THIRD_PARTY_NOTICES.md`.

Please report Android and Linux results separately: the two native inference implementations are maintained independently.
