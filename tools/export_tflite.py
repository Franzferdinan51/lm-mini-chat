#!/usr/bin/env python3
"""Export a Hugging Face model to TFLite (experimental skeleton).

Modern decoder LLMs generally do NOT pass through the classic
TensorFlow -> TFLite converter cleanly. The realistic routes are:

  * AI Edge Torch (PyTorch -> TFLite, google-ai-edge/ai-edge-torch)
  * MediaPipe LLM Inference conversion (bundles model + tokenizer)
  * A hand-built Keras/TF re-implementation (rarely worth it)

This script imports cleanly and answers --help with none of those
installed, checks what IS available, and prints guidance + TODOs.
GGUF (see quantize_gguf.py) is LM Mini Chat's production format.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

# Guarded imports: none of these are required for --help or guidance.
try:
    import tensorflow as tf  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    tf = None  # type: ignore

try:
    import ai_edge_torch  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    ai_edge_torch = None  # type: ignore

try:
    import torch  # type: ignore
    from transformers import AutoModelForCausalLM  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    torch = None  # type: ignore
    AutoModelForCausalLM = None  # type: ignore


GUIDANCE = """\
TFLite export guidance
----------------------
Route A — AI Edge Torch (recommended if you must ship TFLite):
  pip install ai-edge-torch
  Then: load the PyTorch model, wrap a single-step forward with an
  explicit KV cache, ai_edge_torch.convert(wrapper, sample_args),
  and quantize via the converter's quantization config.

Route B — MediaPipe LLM Inference:
  Use mediapipe's llm_converter on a supported architecture; it
  produces a .task bundle (model + tokenizer + metadata) rather than
  a bare .tflite file.

Route C — classic TF converter (tf.lite.TFLiteConverter):
  Only viable if the model exists as a tf.Module / Keras model with
  static shapes. HF PyTorch checkpoints do not qualify directly.

Whichever route: verify with verify_model.py (expects the TFL3
flatbuffer identifier), compare outputs against the HF model, and
smoke-test on a mid-range Android device before cataloguing.
Until a route is proven for a model, ship GGUF instead.
"""


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export a HF model to TFLite (experimental skeleton; "
        "checks available toolchains and prints guidance)."
    )
    parser.add_argument(
        "--model",
        required=True,
        help="Hugging Face repo id or local model directory.",
    )
    parser.add_argument(
        "--outdir",
        required=True,
        type=Path,
        help="Directory the .tflite file would be written to.",
    )
    parser.add_argument(
        "--quantize",
        choices=("none", "int8", "float16"),
        default="int8",
        help="Target quantization for the export (default: int8).",
    )
    args = parser.parse_args(argv)

    print("Toolchain check:")
    print(f"  tensorflow:   {'installed' if tf is not None else 'not installed'}")
    print(f"  ai_edge_torch: {'installed' if ai_edge_torch is not None else 'not installed'}")
    print(f"  torch + transformers: "
          f"{'installed' if torch is not None and AutoModelForCausalLM is not None else 'not installed'}")

    if ai_edge_torch is None and tf is None:
        print(
            "\nerror: no TFLite conversion toolchain is installed.\n"
            "Install one of:\n"
            "  pip install ai-edge-torch        # Route A (PyTorch -> TFLite)\n"
            "  pip install tensorflow           # Route C (classic converter)\n",
            file=sys.stderr,
        )
        print(GUIDANCE)
        return 1

    # ------------------------------------------------------------------
    # TODO(per-model, Route A — AI Edge Torch):
    #   model = AutoModelForCausalLM.from_pretrained(args.model).eval()
    #   wrapper = SingleStepWrapper(model)  # explicit KV-cache in/out
    #   edge_model = ai_edge_torch.convert(wrapper, sample_args)
    #   # apply int8 / float16 quantization config per args.quantize
    #   edge_model.export(str(args.outdir / "model.tflite"))
    #
    # TODO(per-model, Route C — classic converter):
    #   converter = tf.lite.TFLiteConverter.from_saved_model(...)
    #   if args.quantize == "int8": set optimizations + representative
    #   dataset; if "float16": converter.target_spec.supported_types
    #   tflite_bytes = converter.convert()
    #
    # TODO(validation): TFLite interpreter smoke test, numerical
    #   comparison vs HF outputs, verify_model.py, on-device test.
    # ------------------------------------------------------------------

    args.outdir.mkdir(parents=True, exist_ok=True)
    print(
        "\nSkeleton only: no .tflite file was written. "
        "The conversion steps are per-model TODOs in this file.\n"
    )
    print(GUIDANCE)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
