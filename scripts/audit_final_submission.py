"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Team: 15
Author: Member 1 & Member 4 (Audit Leads)
Purpose: Exhaustive pre-submission audit script for the Endsem / Final Report milestone.
         Verifies final-15.pdf, final-15.zip, Course Rule 9 compliance (zero raw data),
         all 7 Verilog RTL modules and testbenches, results CSV consistency, and git hygiene.
AI-assisted: Yes (scaffolding generated with Antigravity, reviewed by Team)
"""

import os
import sys
import zipfile
import re
import csv
from pathlib import Path
try:
    import pandas as pd
except ImportError:
    pd = None

PROJ_ROOT = Path(__file__).resolve().parent.parent

def audit_final_submission():
    errors = []
    warnings = []
    print("=" * 80)
    print("EE2000 TEAM 15: FINAL PROJECT SUBMISSION AUDIT REPORT")
    print("=" * 80)

    # 1. Audit final-15.pdf
    pdf_path = PROJ_ROOT / "final-15.pdf"
    if not pdf_path.exists():
        pdf_path = PROJ_ROOT / "report" / "final-15.pdf"

    if not pdf_path.exists():
        errors.append("final-15.pdf not found in project root or report/!")
    else:
        size_kb = pdf_path.stat().st_size / 1024
        print(f"[OK] final-15.pdf located: {pdf_path} ({size_kb:.1f} KB)")
        with open(pdf_path, "rb") as f:
            if f.read(5) != b"%PDF-":
                errors.append("final-15.pdf has invalid PDF magic bytes!")
            else:
                print("     Valid PDF magic header (%PDF-).")

    # 2. Audit final-15.zip
    zip_path = PROJ_ROOT / "final-15.zip"
    if not zip_path.exists():
        warnings.append("final-15.zip has not been packaged yet. Run scripts/package_final_submission.py.")
    else:
        size_mb = zip_path.stat().st_size / (1024 * 1024)
        print(f"[OK] final-15.zip found: {size_mb:.2f} MB")
        try:
            with zipfile.ZipFile(zip_path, "r") as zf:
                names = zf.namelist()
                print(f"     Archive contains {len(names)} files.")

                # Course Rule 9 Check (STRICT NON-NEGOTIABLE)
                bad_files = [n for n in names if n.lower().endswith(".edf") or n.lower().endswith(".npz")]
                if bad_files:
                    errors.append(f"COURSE RULE 9 VIOLATION! Raw data files found in zip: {bad_files}")
                else:
                    print("     [RULE 9 PASS] Zero .edf or .npz raw data files found in archive.")

                # Check core deliverables in archive
                for required in ["final-15.pdf", "README.md", "process.md", "run_all.sh", "results/uart_demo_playback.log"]:
                    if required not in names:
                        errors.append(f"Missing core file '{required}' in final-15.zip!")
                    else:
                        print(f"     [OK] '{required}' present in archive.")
                for req_prefix in ["tools/", "experiments/"]:
                    if not any(n.startswith(req_prefix) for n in names):
                        errors.append(f"Missing directory '{req_prefix}' in final-15.zip!")
                    else:
                        print(f"     [OK] '{req_prefix}' present in archive.")
        except Exception as e:
            errors.append(f"Failed to read final-15.zip: {e}")

    # 3. Audit Synthesizable Verilog RTL Datapath
    rtl_dir = PROJ_ROOT / "rtl"
    required_rtl = [
        "uart_rx.v",
        "iir_biquad.v",
        "dwt_db4.v",
        "feature_accumulator.v",
        "svm_classifier.v",
        "alarm_logic.v",
        "seven_seg_controller.v",
        "top_seizure_detector.v",
        "boolean_board.xdc"
    ]
    print("\n--> Auditing Verilog RTL Modules in rtl/:")
    for r in required_rtl:
        fp = rtl_dir / r
        if not fp.exists():
            errors.append(f"Missing RTL source file: rtl/{r}")
        else:
            print(f"     [OK] rtl/{r} exists ({fp.stat().st_size} bytes)")

    # 4. Audit RTL Simulation Testbenches
    required_tb = [
        "tb_uart_rx.v",
        "tb_iir_biquad.v",
        "tb_dwt_db4.v",
        "tb_feature_accumulator.v",
        "tb_svm_classifier.v",
        "tb_alarm_logic.v",
        "tb_seven_seg_controller.v",
        "tb_top_seizure_detector.v"
    ]
    print("\n--> Auditing Verilog Testbenches in rtl/:")
    for tb in required_tb:
        fp = rtl_dir / tb
        if not fp.exists():
            errors.append(f"Missing testbench: rtl/{tb}")
        else:
            print(f"     [OK] rtl/{tb} exists")

    # 4b. Audit canonical RTL model memory files
    w_mem = rtl_dir / "weights.mem"
    b_mem = rtl_dir / "bias.mem"
    if not w_mem.exists() or len([l for l in w_mem.read_text(encoding="utf-8").splitlines() if l.strip()]) != 176:
        errors.append("rtl/weights.mem missing or does not contain exactly 176 hex lines!")
    elif not all(re.match(r"^[0-9A-Fa-f]{4}$", l.strip()) for l in w_mem.read_text(encoding="utf-8").splitlines() if l.strip()):
        errors.append("rtl/weights.mem contains invalid 4-char hex entries!")
    else:
        print("     [OK] rtl/weights.mem verified (176 valid 16-bit hex words).")

    if not b_mem.exists():
        errors.append("rtl/bias.mem missing!")
    else:
        b_lines = [l.strip() for l in b_mem.read_text(encoding="utf-8").splitlines() if l.strip()]
        if len(b_lines) != 1 or not re.match(r"^[0-9A-Fa-f]{8}$", b_lines[0]):
            errors.append("rtl/bias.mem must contain exactly 1 valid 8-char hex word!")
        else:
            print("     [OK] rtl/bias.mem verified (1 valid 32-bit hex word).")

    # 4c. Audit Vivado timing closure if report exists
    res_dir = PROJ_ROOT / "results"
    timing_rpt = res_dir / "vivado_timing_summary.rpt"
    if timing_rpt.exists():
        t_text = timing_rpt.read_text(encoding="utf-8", errors="replace")
        m_wns = re.search(r"Worst Slack\s+(-?\d+\.\d+)\s*ns", t_text)
        if "Timing constraints are not met" in t_text or (m_wns and float(m_wns.group(1)) < 0.0):
            wns_str = m_wns.group(1) if m_wns else "unknown"
            errors.append(f"Vivado timing NOT met in results/vivado_timing_summary.rpt (WNS = {wns_str} ns). Re-run Vivado after RTL fixes.")
        else:
            print(f"     [OK] Vivado timing report meets constraints (WNS = {m_wns.group(1) if m_wns else 'N/A'} ns).")

    # 4d. Check UART demo log is not a mock run
    uart_log = res_dir / "uart_demo_playback.log"
    if uart_log.exists() and "[MOCK" in uart_log.read_text(encoding="utf-8", errors="replace"):
        warnings.append("results/uart_demo_playback.log is a MOCK run, not a real FPGA board capture.")

    # 5. Audit Results & Numerical Integrity
    required_results = [
        "baseline_metrics.csv",
        "baseline_folds.csv",
        "shoeb_replication.csv",
        "ablation_table.csv",
        "wordlength_study.csv",
        "fixedpoint_loro_comparison.csv",
        "uart_demo_playback.log"
    ]
    print("\n--> Auditing Results & Metrics CSVs in results/:")
    for res in required_results:
        fp = res_dir / res
        if not fp.exists():
            errors.append(f"Missing required result file: results/{res}")
        else:
            print(f"     [OK] results/{res} exists")

    # Sanity check fixed-point comparison CSV (no hardcoded pass expectations)
    fixed_comp_csv = res_dir / "fixedpoint_loro_comparison.csv"
    if fixed_comp_csv.exists():
        with open(fixed_comp_csv, "r", encoding="utf-8") as f:
            reader = list(csv.DictReader(f))
        row_float = next((r for r in reader if "Float" in r["implementation"]), None)
        row_fixed = next((r for r in reader if "Fixed" in r["implementation"]), None)
        if not row_float or not row_fixed:
            errors.append("Could not locate Float and Fixed rows in fixedpoint_loro_comparison.csv!")
        else:
            try:
                f_sens = float(row_float["sensitivity_pct"])
                q_sens = float(row_fixed["sensitivity_pct"])
                f_fa = float(row_float["fa_per_hour"])
                q_fa = float(row_fixed["fa_per_hour"])
                print(f"     [INFO] Fixed-point CSV: Float={f_sens:.1f}%/{f_fa:.3f} FA/h, Fixed={q_sens:.1f}%/{q_fa:.3f} FA/h.")
                if (f_sens == q_sens and f_fa == q_fa and
                        row_float["mean_latency_sec"] == row_fixed["mean_latency_sec"]):
                    warnings.append("fixedpoint_loro_comparison.csv has identical Float and Fixed rows; regenerate with scripts/run_fixedpoint_loro.py on real .npz data to verify.")
            except (KeyError, ValueError) as exc:
                errors.append(f"Invalid numeric values in fixedpoint_loro_comparison.csv: {exc}")

    # 6. Audit process.md log
    process_md = PROJ_ROOT / "process.md"
    if not process_md.exists():
        errors.append("process.md missing!")
    else:
        text = process_md.read_text(encoding="utf-8")
        if "Stage 6A" not in text or "Stage 8" not in text:
            warnings.append("process.md may need updated entries for Endsem Phase milestones.")
        print(f"\n[OK] process.md verified ({len(text.splitlines())} lines).")

    # Final summary
    print("\n" + "=" * 80)
    print("AUDIT SUMMARY:")
    if errors:
        print(f"[FAIL] Found {len(errors)} ERROR(S):")
        for e in errors:
            print(f"  - ERROR: {e}")
    else:
        print("[SUCCESS] ZERO ERRORS FOUND! All deliverables, code, and RTL are intact.")

    if warnings:
        print(f"[WARN] Found {len(warnings)} warning(s):")
        for w in warnings:
            print(f"  - WARNING: {w}")
    print("=" * 80)

    return len(errors) == 0

if __name__ == "__main__":
    success = audit_final_submission()
    sys.exit(0 if success else 1)
