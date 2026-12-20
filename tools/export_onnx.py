#!/usr/bin/env python3
"""Export a Hugging Face model to ONNX via Optimum (experimental).

Shells out to:
  optimum-cli export onnx --model <model> --opset <opset> <outdir>

GGUF is LM Mini Chat's production format; ONNX exports are for
ONNX Runtime Mobile experiments only. Validate on-device before use.
"""
from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
from pathlib import Path


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Export a HF model to ONNX using optimum-cli (experimental)."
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
        help="Directory to write the ONNX export into (created if needed).",
    )
    parser.add_argument(
        "--opset",
        type=int,
        default=14,
        help="ONNX opset version (default: 14).",
    )
    parser.add_argument(
        "--task",
        default="text-generation-with-past",
        help="Optimum export task (default: text-generation-with-past). "
        "Use text-generation for a no-KV-cache export.",
    )
    args = parser.parse_args(argv)

    optimum_cli = shutil.which("optimum-cli")
    if optimum_cli is None:
        print(
            "error: optimum-cli not found on PATH.\n"
            "Install it:  pip install 'optimum[onnxruntime]'\n"
            "(see requirements.txt in this directory)",
            file=sys.stderr,
        )
        return 1

    args.outdir.mkdir(parents=True, exist_ok=True)

    cmd = [
        optimum_cli,
        "export",
        "onnx",
        "--model",
        args.model,
        "--task",
        args.task,
        "--opset",
        str(args.opset),
        str(args.outdir),
    ]
    print("+", " ".join(cmd), flush=True)
    result = subprocess.run(cmd, check=False)
    if result.returncode != 0:
        print(
            f"error: optimum-cli failed with exit code {result.returncode}.",
            file=sys.stderr,
        )
        return result.returncode

    onnx_files = sorted(args.outdir.rglob("*.onnx"))
    if onnx_files:
        print("\nExported ONNX files:")
        for path in onnx_files:
            print(f"  {path}  ({path.stat().st_size} bytes)")
    else:
        # An export that produced no artifacts is a failure, not a warning:
        # exiting 0 would let pipelines treat an empty directory as a model.
        print(
            "error: optimum-cli exited 0 but no .onnx files were found "
            f"under {args.outdir}",
            file=sys.stderr,
        )
        return 1
    print(
        "\nnote: ONNX is an experimental format for LM Mini Chat. "
        "Run verify_model.py on the export and smoke-test on-device "
        "before adding it to any catalog."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
