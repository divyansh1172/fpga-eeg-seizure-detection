#!/usr/bin/env python3
"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Script: tools/export_svm.py
Purpose: Exports trained Linear SVM weights and folded bias to Verilog $readmemh
         hex files (weights.mem, bias.mem) reusing the shared fixedpoint_evaluation helpers.
"""

import argparse
import sys
from pathlib import Path

PROJ_ROOT = Path(__file__).resolve().parent.parent
GOLDEN_DIR = PROJ_ROOT / "golden"
VECTORS_DIR = GOLDEN_DIR / "vectors"
_EXP_CODE_DIR = PROJ_ROOT / "experiments" / "window_alignment" / "code"
if str(_EXP_CODE_DIR) not in sys.path:
    sys.path.insert(0, str(_EXP_CODE_DIR))

from config_loader import load_config
from fixedpoint_evaluation import load_svm_effective_params, derive_scales_from_effective


def export_weights(w_fixed, b_fixed: int, out_dir: Path):
    out_dir.mkdir(parents=True, exist_ok=True)
    w_file = out_dir / "weights.mem"
    b_file = out_dir / "bias.mem"

    with open(w_file, "w", encoding="utf-8") as f:
        for val in w_fixed:
            f.write(f"{int(val) & 0xFFFF:04X}\n")

    with open(b_file, "w", encoding="utf-8") as f:
        f.write(f"{int(b_fixed) & 0xFFFFFFFF:08X}\n")

    print(f"[EXPORT] Wrote {len(w_fixed)} weights to {w_file}")
    print(f"[EXPORT] Wrote 32-bit bias ({b_fixed} = 0x{b_fixed & 0xFFFFFFFF:08X}) to {b_file}")


def main():
    parser = argparse.ArgumentParser(description="Export Linear SVM weights/bias to Verilog .mem files.")
    parser.add_argument("--subject", default="chb01", help="Subject model to export (default: chb01)")
    parser.add_argument("--out-dir", type=Path, default=VECTORS_DIR,
                        help="Destination directory (default: golden/vectors; pass rtl to deploy)")
    args = parser.parse_args()

    w_eff, b_eff = load_svm_effective_params(
        args.subject, PROJ_ROOT / "results" / "models", cache_dir=GOLDEN_DIR
    )
    _K, _w_hw, S_M, w_fixed, b_fixed = derive_scales_from_effective(load_config("1s"), w_eff, b_eff)

    print(f"Subject={args.subject} S_M={S_M} w=[{w_fixed.min()}, {w_fixed.max()}] b={b_fixed}")
    export_weights(w_fixed, b_fixed, args.out_dir)


if __name__ == "__main__":
    main()
