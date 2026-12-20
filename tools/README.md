# LM Mini Chat — Model Conversion Pipeline

Desktop-side tools to take a Hugging Face model and produce the formats
**LM Studio** can serve to the app. The app is a client — these tools prepare
models for the *server*, not for the phone. **GGUF is the production path.**
Everything else in this folder is experimental scaffolding.

## Pipeline overview

```
Hugging Face model (safetensors / PyTorch)
        │
        ├──► GGUF  ──► llama-quantize ──► F16 / Q8_0 / Q4_K_M   [PRODUCTION]
        │
        ├──► ONNX       (optimum)                                [experimental]
        ├──► Core ML    (coremltools)                            [experimental]
        └──► TFLite     (TensorFlow / AI Edge Torch)             [experimental]
        │
        └──► verify_model.py  (magic-byte sniff + sha256 / size vs manifest)
```

### 1. HF → GGUF (primary format for LM Studio)

Uses llama.cpp's own tooling — do not reimplement it:

1. `convert_hf_to_gguf.py` from a llama.cpp checkout converts the HF model
   to an F16 (or BF16) GGUF.
2. `llama-quantize` (built from the same checkout) produces quantized
   variants.

Supported quants in this project:

| Quant    | Notes                                              |
|----------|----------------------------------------------------|
| `F16`    | Unquantized baseline. Largest, reference quality.  |
| `Q8_0`   | 8-bit. Near-lossless, ~half the F16 size.          |
| `Q4_K_M` | 4-bit K-quant, medium. **Default pick** — best size/quality trade-off for desktop serving. |

Driver script: [`quantize_gguf.py`](quantize_gguf.py)

```bash
python3 quantize_gguf.py \
  --model <hf-repo-id-or-local-path> \
  --outdir ./out \
  --quants Q4_K_M,Q8_0 \
  --llama-cpp /path/to/llama.cpp
```

Requires: a llama.cpp checkout with `convert_hf_to_gguf.py` present and
`llama-quantize` built (e.g. `cmake -B build && cmake --build build -j`).

### 2. HF → ONNX (experimental)

[`export_onnx.py`](export_onnx.py) shells out to
`optimum-cli export onnx`. Useful for ONNX Runtime Mobile experiments.
Transformer decoder exports often need a merged / with-past variant for
usable generation speed, and KV-cache handling differs per architecture —
validate any export in a real runtime before trusting it.

### 3. HF → Core ML (experimental)

[`export_coreml.py`](export_coreml.py) is a **skeleton**. coremltools can
trace/script many models, but LLM conversion is not turnkey: attention
masking, KV-cache state, and tokenizer wiring all need per-model code.
The script loads the model, marks the TODOs, and prints guidance.

### 4. HF → TFLite (experimental)

[`export_tflite.py`](export_tflite.py) is likewise a **skeleton**.
Modern decoder LLMs generally do not go through the classic TF/TFLite
converter cleanly; the realistic routes are AI Edge Torch (PyTorch →
TFLite) or MediaPipe LLM conversion, both per-model efforts. The script
checks what is installed and explains the options.

### 5. Verification

Every artifact added to the LM Studio model library must pass
[`verify_model.py`](verify_model.py):

```bash
python3 verify_model.py ./out/model-Q4_K_M.gguf --manifest ../models.json
```

It sniffs the format from magic bytes (GGUF header, TFLite `TFL3`
flatbuffer identifier, ZIP container, ONNX protobuf), prints
format / size / sha256, and — with a manifest — compares size and sha256
against the catalog entry and prints `PASS` / `FAIL`. A model that fails
verification must never be published to the catalog.

## Honest status

- **GGUF via llama.cpp: production.** This is what LM Studio serves
  (GGUF files, Q4_K_M by default).
- **ONNX: experimental.** Export works for many architectures via Optimum;
  generation performance and correctness in a real runtime are not guaranteed.
- **Core ML: experimental / skeleton.** No shipped model uses this path yet.
- **TFLite: experimental / skeleton.** No shipped model uses this path yet.

Do not list ONNX / Core ML / TFLite artifacts in the production catalog
until they have passed `verify_model.py` **and** a serving smoke test in LM Studio.

## Setup

```bash
pip install -r requirements.txt
# plus a local llama.cpp checkout for the GGUF path (not a pip package)
```

## Catalog format

See [`models.example.json`](models.example.json) for the manifest shape
`verify_model.py` checks against: `id`, `name`, `url`, `sha256`,
`sizeBytes`, `quant`, `format`, `license`. Always record the upstream
model's license — provenance and license checks are part of shipping.
