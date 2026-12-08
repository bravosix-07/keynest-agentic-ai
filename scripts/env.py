"""Tiny .env loader (stdlib only). Imported by diagnose.py and run_eval.py.
Reads <project>/.env and sets os.environ. Values in .env OVERRIDE stale shell variables, except
placeholders (anything containing YOUR / <...> or an empty value), which are ignored.
"""
import os

def load_env():
    path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", ".env")
    if not os.path.exists(path):
        return
    for line in open(path, encoding="utf-8-sig"):
        line = line.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        val = val.split("  #")[0].split(" #")[0].strip().strip('"').strip("'")   # drop trailing comments/quotes
        if not val or "YOUR" in val or "<" in val:
            continue
        os.environ[key] = val

load_env()