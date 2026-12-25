# Real-Time EEG Seizure Detection on FPGA (DWT + Linear SVM)
**EE2000 Project (Team 15) — Department of Electrical Engineering, IIT Hyderabad**

[![Course Deliverable](https://img.shields.io/badge/Course-EE2000%20Fall%202026-blue.svg)](final-15.pdf)
[![Spartan-7 FPGA](https://img.shields.io/badge/FPGA-Xilinx%20Spartan--7%20XC7S50-green.svg)](https://www.realdigital.org/hardware/boolean)
[![PhysioNet CHB-MIT](https://img.shields.io/badge/Dataset-PhysioNet%20CHB--MIT-orange.svg)](https://physionet.org/content/chbmit/1.0.0/)
[![Submission Audit](https://img.shields.io/badge/Audit-audit__final__submission.py-blue.svg)](scripts/audit_final_submission.py)

---

## 1. Executive Summary & Pipeline Boundary

This repository contains two clearly separated configurations for multichannel scalp EEG seizure detection targeting the RealDigital Boolean Board (Xilinx Spartan-7 XC7S50, 100 MHz):

1. **Historical 2 s software baseline (`src/`):** 2.0 s overlapping windows (1.0 s hop), `mode="periodization"` db4 DWT, one-shot `== k` alarm rule, producing the mid-term report tables under `results/baseline_*.csv`, `results/shoeb_*.csv`, and `results/ablation_table.csv`.
2. **Active 1 s FPGA-aligned pipeline (`experiments/window_alignment/`, `golden/`, `rtl/`):** 1.0 s non-overlapping windows (256 samples/ch at 256 Hz, `20.0 LSB/uV`), continuous causal IIR (0.5–25 Hz, 38-bit Q20 feedback state) + 5-level db4 DWT (D3, D4, D5, A5), Energy & Line-Length (176 features), Q15 Linear SVM (`int32` bias, 40-bit accumulator), and `>= k` persistence with 30 s refractory blanking.

> **Deployed FPGA model note:** `rtl/weights.mem` and `rtl/bias.mem` currently hold **`chb03_candidate_1s`** (a **patient-specific** deployment candidate trained on all `chb03` records, `trained_on_all_records: true`). It has no held-out score of its own; refer to the Leave-One-Record-Out (LORO) reports in `experiments/window_alignment/reports/` for generalization metrics.

### Historical 2 s Baseline Results (`results/baseline_metrics.csv`)

| Pipeline Configuration | Event Sensitivity | False Alarms / hr | Median Latency | Notes |
| :--- | :---: | :---: | :---: | :--- |
| **Proposed DWT + Linear SVM (2 s)** | **100.0% (17/17)** | **0.373 FA/h** | **3.0 s** | Software baseline (47 records, 45.63 h) |
| Replicated Shoeb (2010) | 88.2% (15/17) | 0.307 FA/h | 5.0 s | Software RBF-SVM (528 features) |
| Published Shoeb (2010) | 96.0% (166/173) | 0.083 FA/h | 3.0 s | 24-patient cohort (916 hours) |

### Latest Routed Vivado Snapshot (Pre-Wave-2 Fix)

From `results/vivado_utilization_placed.rpt` and `results/vivado_timing_summary.rpt` (captured **before** the `feature_accumulator.v` pipelining and `dwt_level.v` sync-RAM updates — **re-run Vivado to refresh**):

- **Slice LUTs:** 7,285 / 32,600 (22.35%) — includes 976 LUTRAM
- **Slice Registers:** 14,355 / 65,200 (22.02%)
- **Slices:** 6,358 / 8,150 (78.01%) — expected to drop sharply after moving `dwt_level.v` history to sync RAM
- **DSPs:** 22 / 120 (18.33%)
- **Timing:** `WNS = -0.201 ns` (22 failing endpoints, pre-fix) — `scripts/run_vivado_synth.tcl` now aborts `write_bitstream` whenever `WNS < 0.0`

---

## 2. Directory Layout

```text
fpga-eeg-seizure-detection/
├── final-15.pdf                   # Final project report
├── mtr-15.pdf                     # Mid-term project report
├── run_all.sh                     # 8/8 RTL regression suite (outputs in build/sim/)
├── src/                           # Historical 2 s baseline pipeline
├── rtl/                           # Synthesizable Verilog RTL, XDC, 8 testbenches, canonical weights.mem/bias.mem
├── golden/                        # Golden float/fixed reference model & test vectors
├── tools/export_svm.py            # Shared CLI exporter for weights.mem / bias.mem
├── experiments/window_alignment/  # Active 1 s FPGA-aligned training, causal DWT, shared fixed-point core & tests
├── scripts/                       # Vivado flow, UART streamer, packager, verification & audit scripts
├── data/                          # Frozen CHB-MIT manifest.csv & summary files (no .edf/.npz)
├── results/                       # Evaluation CSVs, figures, fold-0 models, Vivado reports
└── report/                        # LaTeX sources
```

---

## 3. Environment & Verification Commands

Requires Python 3.10+ (for full training: `numpy scipy PyWavelets pyedflib scikit-learn pandas matplotlib pyserial`).

```bash
# Run all 8 self-checking Verilog testbenches (shows -Wall warnings, isolates build/sim/)
bash run_all.sh

# Run Python infrastructure tests + Icarus Verilog SVM co-simulation
python3 experiments/window_alignment/tests/run_tests.py

# Run golden float-vs-fixed parity report (uses chb01 fold-0 model in golden/)
python3 golden/golden.py --mode both --duration 60 --onset 30

# Audit deliverables, RTL memory files, Vivado WNS, and mock-log status
python3 scripts/audit_final_submission.py

# Package Rule-9 compliant submission archive (final-15.zip)
python3 scripts/package_final_submission.py
```

### Vivado Synthesis & Bitstream (requires Vivado host)
```bash
vivado -mode batch -source scripts/run_vivado_synth.tcl
```

### Real-Time Hardware Demo (requires RealDigital Boolean Board)
```bash
python3 scripts/stream_eeg_uart.py --port <COM_OR_TTY> --duration 60 --onset 30
# Offline dry-run (explicit flag required):
python3 scripts/stream_eeg_uart.py --mock --duration 10 --onset 5
```

### Fixed-Point LORO (requires local CHB-MIT `.edf` / `.npz` data)
`scripts/run_fixedpoint_loro.py` runs real bit-exact fixed-point evaluation and exits with status `2` when `data/processed/*.npz` is absent (never fabricates placeholder numbers).

---

## 4. Academic Integrity & Rule 9 Compliance

1. **Zero raw data:** No `.edf` or `.npz` files are committed or packaged (governed by `data/manifest.csv`).
2. **Deterministic seeds:** `RANDOM_SEED = 42`.
3. **AI usage disclosure:** Logged chronologically in `process.md`.
