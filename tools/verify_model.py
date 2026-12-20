#!/usr/bin/env python3
"""Verify a model artifact: sniff its format and check it against a manifest.

Format detection is by magic bytes, not file extension:
  * GGUF   - starts with the ASCII bytes 'GGUF'
  * TFLite - flatbuffer identifier 'TFL3' at byte offset 4
  * ZIP    - starts with 'PK\\x03\\x04' (e.g. .mlpackage / .task bundles,
             some PyTorch checkpoints)
  * ONNX   - protobuf: first byte 0x08 (field 1, varint) followed by a
             version varint; '.onnx' extension used as a tiebreaker

With --manifest (a JSON catalog like models.example.json), the entry whose
'id' or 'url' basename matches this file is looked up, and its sha256 and
sizeBytes are compared against the file on disk: prints PASS or FAIL.

Examples:
  python3 verify_model.py model-Q4_K_M.gguf
  python3 verify_model.py model-Q4_K_M.gguf --manifest models.json
"""
from __future__ import annotations

import argparse
import hashlib
import json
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


def sniff_format(path: Path, head: bytes) -> str:
    """Identify the format from magic bytes (extension only as tiebreak)."""
    if head[:4] == b"GGUF":
        return "gguf"
    if len(head) >= 8 and head[4:8] == b"TFL3":
        return "tflite"
    if head[:4] == b"PK\x03\x04":
        return "zip"
    # ONNX files are protobufs: byte 0 is 0x08 (field 1, wire type 0 =
    # ir_version varint). Heuristic, confirmed by the .onnx suffix or by
    # the 'onnx' marker that appears in the producer-name field early in
    # most exports.
    if head[:1] == b"\x08" and (path.suffix == ".onnx" or b"onnx" in head.lower()):
        return "onnx"
    if path.suffix == ".onnx":
        return "onnx (unconfirmed magic)"
    if path.suffix == ".tflite":
        return "tflite (unconfirmed magic)"
    if path.suffix == ".gguf":
        return "gguf (unconfirmed magic)"
    return "unknown"


def find_manifest_entry(manifest: list, path: Path) -> dict | None:
    """Find the manifest entry for a file.

    Matching is exact and ordered: first an entry whose url basename is
    exactly the file name, then an entry whose id is exactly the file name
    or stem. Substring matching is deliberately not used — one model's id
    appearing inside another's file name must not select the wrong entry.
    Non-dict entries are skipped rather than crashing the lookup.
    """
    entries = [e for e in manifest if isinstance(e, dict)]
    for entry in entries:
        url = str(entry.get("url", ""))
        if url and Path(url.split("?")[0]).name == path.name:
            return entry
    for entry in entries:
        entry_id = str(entry.get("id", ""))
        if entry_id and (entry_id == path.name or entry_id == path.stem):
            return entry
    return None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Sniff a model file's format and optionally verify it "
        "against a catalog manifest."
    )
    parser.add_argument("file", type=Path, help="Model file to verify.")
    parser.add_argument(
        "--manifest",
        type=Path,
        default=None,
        help="Optional models.json catalog to check sha256 + size against.",
    )
    args = parser.parse_args(argv)

    path = args.file
    if not path.is_file():
        print(f"error: file not found: {path}", file=sys.stderr)
        return 1

    with path.open("rb") as f:
        head = f.read(4096)
    size = path.stat().st_size
    digest = sha256_of(path)
    fmt = sniff_format(path, head)

    print(f"file:   {path}")
    print(f"format: {fmt}")
    print(f"size:   {size} bytes ({human_size(size)})")
    print(f"sha256: {digest}")

    if fmt == "unknown":
        print("warning: could not identify the format from magic bytes.",
              file=sys.stderr)

    if args.manifest is None:
        return 0

    # --- Manifest comparison ---
    if not args.manifest.is_file():
        print(f"error: manifest not found: {args.manifest}", file=sys.stderr)
        return 1
    try:
        manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        print(f"error: manifest is not valid JSON: {exc}", file=sys.stderr)
        return 1
    if isinstance(manifest, dict):  # tolerate {"models": [...]} wrappers
        manifest = manifest.get("models", [])
    if not isinstance(manifest, list):
        print("error: manifest must be a JSON list of entries.", file=sys.stderr)
        return 1
    invalid = sum(1 for e in manifest if not isinstance(e, dict))
    if invalid:
        print(f"warning: ignoring {invalid} malformed manifest "
              "entries (not JSON objects).", file=sys.stderr)

    entry = find_manifest_entry(manifest, path)
    if entry is None:
        print(f"FAIL: no manifest entry matches {path.name}")
        return 1

    print(f"\nmanifest entry: {entry.get('id', '(no id)')} — {entry.get('name', '')}")
    failures = []

    expected_sha = str(entry.get("sha256", "")).lower()
    if not expected_sha or set(expected_sha) == {"0"}:
        print("  sha256: manifest entry has a placeholder sha256 — cannot verify")
        failures.append("sha256 placeholder in manifest")
    elif expected_sha == digest:
        print("  sha256: match")
    else:
        print(f"  sha256: MISMATCH (manifest: {expected_sha})")
        failures.append("sha256 mismatch")

    expected_size = entry.get("sizeBytes")
    if isinstance(expected_size, int) and expected_size > 0:
        if expected_size == size:
            print("  size:   match")
        else:
            print(f"  size:   MISMATCH (manifest: {expected_size} bytes)")
            failures.append("size mismatch")
    else:
        print("  size:   manifest entry has no usable sizeBytes — cannot verify")
        failures.append("sizeBytes missing/placeholder in manifest")

    manifest_format = str(entry.get("format", "")).lower()
    if manifest_format:
        if fmt == manifest_format:
            print(f"  format: match ({manifest_format})")
        elif fmt.startswith(manifest_format):
            # e.g. "gguf (unconfirmed magic)": the extension agrees but the
            # magic bytes did not confirm it — that is not a verification.
            print(f"  format: UNCONFIRMED (manifest: {manifest_format}, "
                  f"sniffed: {fmt}) — magic bytes did not confirm the format")
            failures.append("format unconfirmed")
        else:
            print(f"  format: MISMATCH (manifest: {manifest_format}, "
                  f"sniffed: {fmt})")
            failures.append("format mismatch")

    if failures:
        print("\nFAIL: " + "; ".join(failures))
        return 1
    print("\nPASS")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
