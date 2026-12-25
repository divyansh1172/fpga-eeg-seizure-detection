"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Team: 15
Purpose: Full-cohort Leave-One-Record-Out (LORO) comparison of 64-bit floating-point
         vs bit-exact 16-bit Q1.15 fixed-point RTL pipeline across processed .npz records,
         both using continuous causal streaming DWT (apples-to-apples).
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
from experiment_runner import SimpleStandardScaler, _get_linear_classifier
from feature_pipeline import (
    create_causal_bandpass_filter,
    apply_causal_bandpass,
    compute_dwt_5levels_causal_stream,
    generate_window_slices,
)
from fixedpoint_evaluation import derive_hardware_scales, run_bit_exact_fpga_pipeline
from metrics import aggregate_event_metrics


def _delta_or_none(a, b):
    if a is None or b is None:
        return None
    return round(a - b, 2)


def run_fixedpoint_loro_evaluation() -> int:
    processed_dir = PROJ_ROOT / "data" / "processed"
    if not list(processed_dir.glob("*.npz")):
        print(
            f"[ERROR] No processed .npz records found in {processed_dir}. "
            "Download CHB-MIT EDFs and run src/preprocess.py before evaluating fixed-point LORO.",
            file=sys.stderr,
        )
        return 2

    config = load_config("1s")
    s_sig = float(config["sampling"]["adc_scale_lsb_per_uv"])
    fs = int(config["sampling"]["frequency_hz"])
    w_samples = int(config["windowing"]["window_samples"])
    h_samples = int(config["windowing"]["hop_samples"])
    w_sec = float(config["windowing"]["window_sec"])
    label_thresh = float(config["windowing"]["label_overlap_threshold"])
    k_pers = int(config["postprocess"]["k_persistence"])
    refrac = float(config["postprocess"]["refractory_sec"])
    tol = float(config["postprocess"]["tolerance_sec"])
    cfg_clf = config["classifier"]
    sos = create_causal_bandpass_filter(
        fs=fs,
        low_hz=config["preprocessing"]["bandpass_low_hz"],
        high_hz=config["preprocessing"]["bandpass_high_hz"],
        order=config["preprocessing"]["iir_order"],
    )

    float_events = []
    fixed_events = []
    dec_agree = []

    for subject in config["evaluation"]["subjects"]:
        records = []
        for npz_path in sorted(processed_dir.glob(f"{subject}_*.npz")):
            with np.load(npz_path, allow_pickle=True) as data:
                raw_sig = data["signals"]
                sz_intervals = [tuple(x) for x in data["seizure_intervals"]]
                filename = str(data.get("filename", npz_path.stem))
                duration_sec = float(data.get("duration_sec", raw_sig.shape[1] / fs))

            filt_sig = apply_causal_bandpass(raw_sig, sos)
            _starts_samp, starts_sec, labels = generate_window_slices(
                num_samples=raw_sig.shape[1],
                window_samples=w_samples,
                hop_samples=h_samples,
                fs=fs,
                seizure_intervals=sz_intervals,
                label_overlap_thresh=label_thresh,
            )
            # Same continuous causal streaming DWT as FixedChannelDWT (apples-to-apples)
            feats = compute_dwt_5levels_causal_stream(
                filt_sig,
                window_samples=w_samples,
                hop_samples=h_samples,
                retained_bands=config["wavelet"]["retained_subbands"],
            )
            records.append({
                "filename": filename,
                "raw_signals": raw_sig,
                "features": feats,
                "window_starts_sec": starts_sec,
                "window_labels": labels,
                "seizure_intervals": sz_intervals,
                "duration_sec": duration_sec,
            })

        if len(records) < 2:
            continue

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

            # Float path (causal streaming DWT)
            scores_f = clf.decision_function(scaler.transform(test_rec["features"]))
            preds_f = (scores_f > 0.0).astype(np.int32)
            alarms_f = apply_k_consecutive_alarm(preds_f, test_rec["window_starts_sec"], k=k_pers, window_sec=w_sec)
            float_events.append(score_record_events(alarms_f, test_rec["seizure_intervals"], test_rec["duration_sec"], tol, refrac))

            # Independent bit-exact RTL fixed-point path (causal streaming DWT)
            _K, _w_hw, _S_M, w_fix, b_fix = derive_hardware_scales(
                config, clf.coef_[0], float(clf.intercept_[0]), scaler.mean_, scaler.scale_
            )
            sig_int16 = np.clip(np.round(test_rec["raw_signals"] * s_sig), -32768, 32767).astype(np.int16)
            pipe_out = run_bit_exact_fpga_pipeline(sig_int16, config, w_fix, b_fix, k_persistence=k_pers)
            preds_q = pipe_out["decisions"]
            if preds_q is preds_f:
                raise RuntimeError("Fixed-point decisions must be computed independently from float predictions.")

            n = min(len(preds_f), len(preds_q))
            if n > 0:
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
            "median_latency_sec": _delta_or_none(sq["median_latency_sec"], sf["median_latency_sec"]),
            "mean_latency_sec": _delta_or_none(sq["mean_latency_sec"], sf["mean_latency_sec"]),
        },
    ]

    out_csv = PROJ_ROOT / "results" / "fixedpoint_loro_comparison.csv"
    out_csv.parent.mkdir(parents=True, exist_ok=True)
    with open(out_csv, "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)

    agree_str = f"{np.mean(dec_agree)*100:.2f}%" if dec_agree else "N/A"
    print(f"[OK] Saved real fixed-point LORO comparison to {out_csv} (window decision agreement: {agree_str})")
    return 0


if __name__ == "__main__":
    sys.exit(run_fixedpoint_loro_evaluation())
