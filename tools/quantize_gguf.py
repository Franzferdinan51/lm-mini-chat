#!/usr/bin/env python3
"""Convert a Hugging Face model to GGUF and quantize it with llama.cpp.

Pipeline:
  1. convert_hf_to_gguf.py  (from a llama.cpp checkout) -> F16 GGUF
  2. llama-quantize         (built binary from the same checkout)
     once per requested quant -> <name>-<QUANT>.gguf

Examples:
  python3 quantize_gguf.py --model Qwen/Qwen2.5-0.5B-Instruct \
      --outdir ./out --llama-cpp ~/llama.cpp
  python3 quantize_gguf.py --model ./local-model --outdir ./out \
      --quants Q4_K_M,Q8_0,F16 --llama-cpp ~/llama.cpp
"""
from __future__ import annotations

import argparse
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def human_size(n: int) -> str:
    size = float(n)
    for unit in ("B", "KiB", "MiB", "GiB"):
        if size < 1024 or unit == "GiB":
            return f"{size:.1f} {unit}"
        size /= 1024
    return f"{n} B"


def find_quantize_binary(llama_cpp: Path) -> Path | None:
    """Locate a built llama-quantize binary in common build locations."""
    candidates = [
        llama_cpp / "build" / "bin" / "llama-quantize",
        llama_cpp / "build" / "bin" / "Release" / "llama-quantize",
        llama_cpp / "llama-quantize",
        llama_cpp / "build" / "llama-quantize",
    ]
    for c in candidates:
        if c.is_file():
            return c
    on_path = shutil.which("llama-quantize")
    return Path(on_path) if on_path else None


def run(cmd: list[str]) -> None:
    print("+", " ".join(cmd), flush=True)
    result = subprocess.run(cmd, check=False)
    if result.returncode != 0:
        raise SystemExit(
            f"error: command failed with exit code {result.returncode}: "
            + " ".join(cmd)
        )


def resolve_model(model: str) -> str:
    """Return a local directory for --model.

    convert_hf_to_gguf.py cannot fetch a Hugging Face repo id on its own
    (without llama.cpp's --remote mode it expects a local path), so repo
    ids are downloaded first with huggingface_hub.snapshot_download and
    the local snapshot path is what gets converted.
    """
    local = Path(model).expanduser()
    if local.is_dir():
        return str(local)
    try:
        from huggingface_hub import snapshot_download
    except ImportError:
        raise SystemExit(
            f"error: '{model}' is not a local directory, and huggingface_hub "
            "is not installed to download it.\n"
            "Install it:  pip install huggingface_hub  (see requirements.txt)"
        )
    print(f"downloading '{model}' from Hugging Face (snapshot_download)...",
          flush=True)
    try:
        snapshot = snapshot_download(repo_id=model)
    except Exception as exc:  # network error, bad repo id, gated repo, ...
        raise SystemExit(f"error: snapshot_download failed for '{model}': {exc}")
    print(f"downloaded to: {snapshot}")
    return snapshot


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Convert a HF model to GGUF (F16) and quantize with llama.cpp."
    )
    parser.add_argument(
        "--model",
        required=True,
        help="Hugging Face repo id (e.g. org/model) or a local model directory.",
    )
    parser.add_argument(
        "--outdir",
        required=True,
        type=Path,
        help="Directory to write GGUF files into (created if needed).",
    )
    parser.add_argument(
        "--quants",
        default="Q4_K_M,Q8_0",
        help="Comma-separated llama.cpp quant types (default: Q4_K_M,Q8_0). "
        "Use F16 to keep just the unquantized conversion.",
    )
    parser.add_argument(
        "--llama-cpp",
        required=True,
        type=Path,
        help="Path to a llama.cpp checkout (must contain convert_hf_to_gguf.py "
        "and a built llama-quantize binary).",
    )
    args = parser.parse_args(argv)

    llama_cpp = args.llama_cpp.expanduser().resolve()
    convert_script = llama_cpp / "convert_hf_to_gguf.py"

    # --- Preflight checks: fail clearly before doing any work. ---
    if not llama_cpp.is_dir():
        print(
            f"error: llama.cpp checkout not found: {llama_cpp}\n"
            "Clone it first: git clone https://github.com/ggml-org/llama.cpp",
            file=sys.stderr,
        )
        return 1
    if not convert_script.is_file():
        print(
            f"error: convert_hf_to_gguf.py not found in {llama_cpp}\n"
            "Point --llama-cpp at the root of a llama.cpp checkout.",
            file=sys.stderr,
        )
        return 1

    quants = [q.strip().upper() for q in args.quants.split(",") if q.strip()]
    if not quants:
        print("error: --quants must name at least one quant type.", file=sys.stderr)
        return 1

    quantize_bin: Path | None = None
    if any(q != "F16" for q in quants):
        quantize_bin = find_quantize_binary(llama_cpp)
        if quantize_bin is None:
            print(
                "error: llama-quantize binary not found.\n"
                f"Looked in {llama_cpp}/build/bin and on PATH.\n"
                "Build it:  cmake -B build -S "
                f"{llama_cpp} && cmake --build {llama_cpp}/build -j --target llama-quantize",
                file=sys.stderr,
            )
            return 1

    # Repo ids are fetched up front: convert_hf_to_gguf.py needs a local
    # directory (see resolve_model).
    model_path = resolve_model(args.model)

    args.outdir.mkdir(parents=True, exist_ok=True)
    outdir = args.outdir.resolve()

    # --- Step 1: HF -> F16 GGUF ---
    model_name = Path(args.model.rstrip("/")).name or "model"
    f16_gguf = outdir / f"{model_name}-F16.gguf"
    run(
        [
            sys.executable,
            str(convert_script),
            model_path,
            "--outfile",
            str(f16_gguf),
            "--outtype",
            "f16",
        ]
    )
    if not f16_gguf.is_file():
        print(f"error: conversion did not produce {f16_gguf}", file=sys.stderr)
        return 1

    produced: list[Path] = []
    if "F16" in quants:
        produced.append(f16_gguf)

    # --- Step 2: quantize per requested quant ---
    for quant in quants:
        if quant == "F16":
            continue
        out_gguf = outdir / f"{model_name}-{quant}.gguf"
        assert quantize_bin is not None  # checked in preflight
        run([str(quantize_bin), str(f16_gguf), str(out_gguf), quant])
        if not out_gguf.is_file():
            print(f"error: quantization did not produce {out_gguf}", file=sys.stderr)
            return 1
        produced.append(out_gguf)

    # If F16 was not requested, it was only an intermediate.
    if "F16" not in quants:
        print(f"note: intermediate {f16_gguf.name} kept (needed as quantize input).")

    # --- Report ---
    print("\nProduced files:")
    for path in produced:
        size = path.stat().st_size
        print(f"  {path}  ({human_size(size)}, {size} bytes)")
        print(f"    sha256: {sha256_of(path)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
