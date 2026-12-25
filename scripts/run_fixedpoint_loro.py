"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Team: 15
Purpose: Full-cohort Leave-One-Record-Out (LORO) comparison of 64-bit floating-point
         vs bit-exact 16-bit Q1.15 fixed-point RTL pipeline across processed .npz records.
         Refuses to run or fabricate metrics when data/processed/*.npz is missing.
"""

import csv
import sys
from pathlib import Path
import numpy as np

PROJ_ROOT = Path(__file__).resolve().parent.parent
EXP_CODE_DIR = PROJ_ROOT / "experiments" / "window_alignment" / "code"
for p in (str(PROJ_ROOT), str(EXP_CODE_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from config_loader import load_config
from evaluation import score_record_events, apply_k_consecutive_alarm
from experiment_runner import ExperimentRunner, SimpleStandardScaler, _get_linear_classifier
from fixedpoint_evaluation import derive_hardware_scales, run_bit_exact_fpga_pipeline
from metrics import aggregate_event_metrics


def run_fixedpoint_loro_evaluation() -> int:
    processed_dir = PROJ_ROOT / "data" / "processed"
    npz_files = sorted(processed_dir.glob("*.npz"))
    if not npz_files:
        print(
            f"[ERROR] No processed .npz records found in {processed_dir}. "
            "Download CHB-MIT EDFs and run src/preprocess.py before evaluating fixed-point LORO.",
            file=sys.stderr,
        )
        return 2

    config = load_config("1s")
    runner = ExperimentRunner("1s", base_dir=PROJ_ROOT)
    s_sig = float(config["sampling"]["adc_scale_lsb_per_uv"])
    k_pers = int(config["postprocess"]["k_persistence"])
    w_sec = float(config["windowing"]["window_sec"])
    refrac = float(config["postprocess"]["refractory_sec"])
    tol = float(config["postprocess"]["tolerance_sec"])
    cfg_clf = config["classifier"]

    float_events = []
    fixed_events = []
    dec_agree = []

    for subject in config["evaluation"]["subjects"]:
        records = runner.load_or_process_subject_records(subject)
        if len(records) < 2:
            continue
        raw_by_name = {
            str(np.load(p, allow_pickle=True)["filename"]): np.load(p, allow_pickle=True)["signals"]
            for p in sorted(processed_dir.glob(f"{subject}_*.npz"))
        }

        for test_idx, test_rec in enumerate(records):
            X_tr = np.vstack([r["features"] for i, r in enumerate(records) if i != test_idx])
            y_tr = np.concatenate([r["window_labels"] for i, r in enumerate(records) if i != test_idx])
            if np.sum(y_tr) == 0:
                continue

            scaler = SimpleStandardScaler().fit(X_tr)
            clf = _get_linear_classifier(
                C=cfg_clf["C"],
                class_weight=cfg_clf["class_weight"],
                random_seed=cfg_clf["random_seed"],
                max_iter=cfg_clf["max_iter"],
            )
            clf.fit(scaler.transform(X_tr), y_tr)

            # Float path
            scores_f = clf.decision_function(scaler.transform(test_rec["features"]))
            preds_f = (scores_f > 0.0).astype(np.int32)
            alarms_f = apply_k_consecutive_alarm(preds_f, test_rec["window_starts_sec"], k=k_pers, window_sec=w_sec)
            float_events.append(score_record_events(alarms_f, test_rec["seizure_intervals"], test_rec["duration_sec"], tol, refrac))

            # Independent bit-exact RTL fixed-point path
            _K, _w_hw, _S_M, w_fix, b_fix = derive_hardware_scales(
                config, clf.coef_[0], float(clf.intercept_[0]), scaler.mean_, scaler.scale_
            )
            sig_int16 = np.clip(np.round(raw_by_name[test_rec["filename"]] * s_sig), -32768, 32767).astype(np.int16)
            pipe_out = run_bit_exact_fpga_pipeline(sig_int16, config, w_fix, b_fix, k_persistence=k_pers)
            preds_q = pipe_out["decisions"]
            if preds_q is preds_f:
                raise RuntimeError("Fixed-point decisions must be computed independently from float predictions.")

            n = min(len(preds_f), len(preds_q))
            dec_agree.append(float(np.mean(preds_f[:n] == preds_q[:n])))
            alarms_q = apply_k_consecutive_alarm(preds_q, test_rec["window_starts_sec"][:len(preds_q)], k=k_pers, window_sec=w_sec)
            fixed_events.append(score_record_events(alarms_q, test_rec["seizure_intervals"], test_rec["duration_sec"], tol, refrac))

    if not float_events:
        print("[ERROR] Insufficient records for LORO cross-validation.", file=sys.stderr)
        return 2

    sf = aggregate_event_metrics(float_events)
    sq = aggregate_event_metrics(fixed_events)
    rows = [
        {
            "implementation": "64-bit Floating-Point (Python)",
            "total_seizures": sf["total_seizures"],
            "detected_seizures": sf["detected_seizures"],
            "sensitivity_pct": round(sf["seizure_sensitivity"] * 100.0, 1),
            "total_fas": sf["total_false_alarms"],
            "control_hours": round(sf["non_seizure_hours"], 2),
            "fa_per_hour": round(sf["false_alarms_per_hour"], 3),
            "median_latency_sec": sf["median_latency_sec"],
            "mean_latency_sec": sf["mean_latency_sec"],
        },
        {
            "implementation": "16-bit Fixed-Point (Q1.15 RTL Model)",
            "total_seizures": sq["total_seizures"],
            "detected_seizures": sq["detected_seizures"],
            "sensitivity_pct": round(sq["seizure_sensitivity"] * 100.0, 1),
            "total_fas": sq["total_false_alarms"],
            "control_hours": round(sq["non_seizure_hours"], 2),
            "fa_per_hour": round(sq["false_alarms_per_hour"], 3),
            "median_latency_sec": sq["median_latency_sec"],
            "mean_latency_sec": sq["mean_latency_sec"],
        },
        {
            "implementation": "Delta (Fixed-Point - Float)",
            "total_seizures": sq["total_seizures"] - sf["total_seizures"],
            "detected_seizures": sq["detected_seizures"] - sf["detected_seizures"],
            "sensitivity_pct": round((sq["seizure_sensitivity"] - sf["seizure_sensitivity"]) * 100.0, 1),
            "total_fas": sq["total_false_alarms"] - sf["total_false_alarms"],
            "control_hours": round(sq["non_seizure_hours"] - sf["non_seizure_hours"], 2),
            "fa_per_hour": round(sq["false_alarms_per_hour"] - sf["false_alarms_per_hour"], 3),
            "median_latency_sec": round((sq["median_latency_sec"] or 0.0) - (sf["median_latency_sec"] or 0.0), 2),
            "mean_latency_sec": round((sq["mean_latency_sec"] or 0.0) - (sf["mean_latency_sec"] or 0.0), 2),
        },
    ]

    out_csv = PROJ_ROOT / "results" / "fixedpoint_loro_comparison.csv"
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    with open(out_csv, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)

    print(f"[OK] Saved real fixed-point LORO comparison to {out_csv} (window decision agreement: {np.mean(dec_agree)*100:.2f}%)")
    return 0


if __name__ == "__main__":
    sys.exit(run_fixedpoint_loro_evaluation())
