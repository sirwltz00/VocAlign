# Third-party notices

## SOFA — Singing-Oriented Forced Aligner

- Upstream: https://github.com/qiuqiao/SOFA
- Copyright: Copyright (c) 2023 suco
- License: MIT

VocAlign's SOFA inference adapters follow the upstream SOFA ONNX input/output conventions, phoneme-sequence construction, boundary decoder, and HTK label time-unit convention. The original SOFA project is distributed under the MIT License:

> MIT License
>
> Copyright (c) 2023 suco
>
> Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:
>
> The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.
>
> THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY.

See the upstream `LICENSE` file for the complete license text.

## ONNX Runtime

- Upstream: https://github.com/microsoft/onnxruntime
- Android dependency: `com.microsoft.onnxruntime:onnxruntime-android`
- Linux dependency: Python package `onnxruntime`
- License: MIT

## Flutter packages

- `file_picker`: MIT
- `path_provider`: MIT
- Flutter SDK: BSD-3-Clause

Refer to each dependency's published license for complete terms.

## Japanese text processing

- `kuroshiro` (Dart): Japanese script and reading conversion; MIT License.
- `kuromoji` (transitive dependency of `kuroshiro`): Japanese morphological tokenizer and dictionary; MIT License.
- `yaml` (Dart): YAML parser for reading the installed SOFA model vocabulary; MIT License.

See each package's published license and version metadata on pub.dev for the complete license text.
