"""In-app TestFlight ticket payloads for the Tyri Notion Backlog.

Compiles the production Foundation-only BacklogTicket builder and checks the
Status/Owner routing, metadata line, Direct File Upload bodies and image block.
No network access; Notion acceptance of these payloads is verified separately.
"""
from pathlib import Path
import subprocess, sys, tempfile
repo = Path(__file__).resolve().parents[2]
here = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix="tyri-feedback-qa-") as d:
    d = Path(d)
    files = [repo / "Tyri/Services/BacklogTicket.swift", here / "main.swift"]
    subprocess.run(["swiftc", "-module-cache-path", str(d / "cache"), *map(str, files), "-o", str(d / "run")], check=True)
    r = subprocess.run([str(d / "run")], capture_output=True, text=True)
    print(r.stdout, end=""); print(r.stderr, end="", file=sys.stderr)
    if r.returncode or "FAIL:" in r.stdout: sys.exit(r.returncode or 1)
