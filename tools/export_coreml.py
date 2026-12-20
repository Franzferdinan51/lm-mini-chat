#!/usr/bin/env python3
"""Export a Hugging Face model to Core ML (experimental skeleton).

Core ML conversion of decoder LLMs is NOT turnkey: attention masking,
KV-cache state, positional handling, and tokenizer wiring all need
per-model code. This script:

  * imports cleanly and answers --help even when coremltools /
    transformers / torch are not installed (imports are guarded),
  * loads the HF model when the dependencies are present,
  * marks exactly where the per-model conversion code goes (TODOs),
  * prints guidance instead of pretending to produce a working .mlpackage.

GGUF (see quantize_gguf.py) is LM Mini Chat's production format.
"""
from __future__ import annotations

import argparse
import sys
from pathlib import Path

# Guarded imports: --help and the guidance path must work on machines
# without the (large, macOS-centric) Core ML toolchain installed.
try:
    import coremltools as ct  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    ct = None  # type: ignore

try:
    import torch  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    torch = None  # type: ignore

try:
    from transformers import AutoModelForCausalLM, AutoTokenizer  # type: ignore
except ImportError:  # pragma: no cover - depends on environment
    AutoModelForCausalLM = None  # type: ignore
    AutoTokenizer = None  # type: ignore


GUIDANCE = """\
Core ML export guidance
-----------------------
1. There is no generic HF -> Core ML one-liner for decoder LLMs.
   Expect to write a per-model wrapper that:
     - exposes a fixed-shape (or flexibly-shaped) forward pass,
     - manages the KV cache as explicit inputs/outputs or Core ML state,
     - bakes in (or externalises) the attention mask / position ids.
2. Two tracing routes:
     - torch.jit.trace / torch.jit.script the wrapper, then
       ct.convert(traced, inputs=[ct.TensorType(...)],
                  convert_to="mlprogram")
     - or export to ONNX first (see export_onnx.py) and convert the
       ONNX graph with ct.convert — attention ops often need surgery.
3. Quantization on the Core ML side: use coremltools.optimize
   (e.g. palettization / linear 8-bit) AFTER a floating-point package
   converts and matches PyTorch outputs numerically.
4. Validate: compare package outputs vs the HF model on identical
   token ids before shipping, then smoke-test on a real device.
5. Until all of that exists for a given model, ship GGUF instead.
"""


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export a HF model to Core ML (experimental skeleton; "
        "prints guidance and per-model TODOs)."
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
        help="Directory the .mlpackage would be written to.",
    )
    parser.add_argument(
        "--max-seq-len",
        type=int,
        default=512,
        help="Sequence length to trace for (default: 512).",
    )
    args = parser.parse_args(argv)

    missing = []
    if ct is None:
        missing.append("coremltools")
    if torch is None:
        missing.append("torch")
    if AutoModelForCausalLM is None:
        missing.append("transformers")
    if missing:
        print(
            "error: missing dependencies: " + ", ".join(missing) + "\n"
            "Install them (macOS recommended for Core ML work):\n"
            "  pip install coremltools torch transformers\n",
            file=sys.stderr,
        )
        print(GUIDANCE)
        return 1

    print(f"Loading {args.model} ...")
    tokenizer = AutoTokenizer.from_pretrained(args.model)
    model = AutoModelForCausalLM.from_pretrained(args.model)
    model.eval()
    print(f"Loaded model with {sum(p.numel() for p in model.parameters()):,} parameters.")
    _ = tokenizer  # tokenizers ship beside the app, not inside the package

    # ------------------------------------------------------------------
    # TODO(per-model): wrap `model` in an nn.Module whose forward()
    #   takes (input_ids, kv_cache_state...) and returns
    #   (logits, new_kv_cache_state...) with static/flexible shapes
    #   suitable for tracing at args.max_seq_len.
    #
    # TODO(per-model): trace or script the wrapper:
    #   example_ids = torch.zeros((1, args.max_seq_len), dtype=torch.long)
    #   traced = torch.jit.trace(wrapper, example_ids)
    #
    # TODO(per-model): convert:
    #   mlmodel = ct.convert(
    #       traced,
    #       inputs=[ct.TensorType(shape=(1, args.max_seq_len))],
    #       convert_to="mlprogram",
    #   )
    #   mlmodel.save(str(args.outdir / "model.mlpackage"))
    #
    # TODO(validation): numerical comparison vs the HF model, then
    #   coremltools.optimize quantization, then on-device smoke test.
    # ------------------------------------------------------------------

    args.outdir.mkdir(parents=True, exist_ok=True)
    print(
        "\nSkeleton only: no .mlpackage was written. "
        "The conversion steps are per-model TODOs in this file.\n"
    )
    print(GUIDANCE)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
