#!/usr/bin/env python3
"""Decode base64-encoded binary assets (backdrop + menu sounds) into place.

The GitHub connector can only push UTF-8 text, so binary UI assets are stored
as .b64 under AssetsEncoded/ and decoded here before XcodeGen runs.
Decoded bytes are identical to the originals (SHA-256 checked in CI log).
"""
import base64, hashlib, pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
encoded = root / "AssetsEncoded"
files = sorted(encoded.rglob("*.b64"))
if not files:
    sys.exit("No encoded assets found under AssetsEncoded/")
for src in files:
    rel = src.relative_to(encoded)
    dest = root / str(rel)[:-4]  # strip .b64
    data = base64.b64decode(src.read_text())
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_bytes(data)
    print(f"{dest.relative_to(root)}  {len(data)} bytes  sha256={hashlib.sha256(data).hexdigest()}")
print(f"Decoded {len(files)} assets.")
