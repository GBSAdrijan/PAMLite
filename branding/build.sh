#!/usr/bin/env bash
# Baut branding/pamlite-branding.jar aus branding/src/
# Aufruf: bash branding/build.sh
set -euo pipefail
cd "$(dirname "$0")"
OUT="$(pwd)/pamlite-branding.jar"
rm -f "$OUT"
python3 - src "$OUT" <<'PY'
import sys, os, json, zipfile
src, out = sys.argv[1], sys.argv[2]
m = json.load(open(os.path.join(src, "guac-manifest.json")))
for f in m["css"] + m.get("js", []) + m["translations"] + list(m["resources"]):
    assert os.path.isfile(os.path.join(src, f)), "fehlt: " + f
with zipfile.ZipFile(out, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for name in sorted(files):
            p = os.path.join(root, name)
            z.write(p, os.path.relpath(p, src))
print("gebaut:", out, os.path.getsize(out), "Bytes")
PY
