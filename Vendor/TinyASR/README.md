# TinyASR in Volaire

[TinyASR](https://github.com/dkaraush/tinyasr) reads English speech on Macs without the larger Parakeet model. It is the only code in Volaire that others wrote.

| | |
| --- | --- |
| Source | commit `c2e03f2`, only `src`, `include` and `LICENSE` |
| Changed by us | every word also says how sure the model is of it, and a module map for Swift: [`volaire.patch`](volaire.patch) |
| Built with | [`Scripts/build-tinyasr.sh`](../../Scripts/build-tinyasr.sh) and Rust 1.101.0. The same source gives the same bytes: `libtinyasr.a` has the SHA-256 `942fefc3944429eefe2fd59115c64110c09c8021e919768a69f09067ff70c74b` |
| Models | `Resources/Speech/English.tzf` and `Voice.onnx` (Silero VAD), as published |
| Licences | Apache 2.0, Silero VAD and what Rust adds: MIT. All are in [`LICENSES.txt`](../../Resources/Speech/LICENSES.txt), which is also in the app |

You only need Rust to change it. To build Volaire, Swift is enough.
