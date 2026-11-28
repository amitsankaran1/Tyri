"""TSK-173 Duo fold log: summary rules, pruning and CSV export over the real FoldLog model.

Compiles Tyri/Models/FoldLog.swift (Foundation only) with main.swift. The calendar is
fixed to UTC so day boundaries are deterministic.
"""
from pathlib import Path
import subprocess, sys, tempfile
repo = Path(__file__).resolve().parents[2]
here = Path(__file__).resolve().parent
with tempfile.TemporaryDirectory(prefix="tyri-fold-log-qa-") as d:
    out = Path(d) / "fold-log-qa"
    subprocess.run(["swiftc", "-module-cache-path", str(Path(d) / "cache"),
                    str(repo / "Tyri/Models/FoldLog.swift"), str(here / "main.swift"), "-o", str(out)], check=True)
    sys.exit(subprocess.run([str(out)]).returncode)
