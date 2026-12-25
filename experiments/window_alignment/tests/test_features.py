"""
Course: EE2000 Signal Processing, Fall 2026, IIT Hyderabad
Unit Test: DWT decomposition, subband extraction, 176-feature dimension and ordering.
"""

import unittest
import numpy as np
from pathlib import Path
import sys

TESTS_DIR = Path(__file__).resolve().parent
EXP_DIR = TESTS_DIR.parent
CODE_DIR = EXP_DIR / "code"
PROJ_ROOT = EXP_DIR.parent.parent
for p in [str(CODE_DIR), str(EXP_DIR), str(PROJ_ROOT)]:
    if p not in sys.path:
        sys.path.insert(0, p)

from feature_pipeline import (
    compute_dwt_5levels_1d,
    extract_subband_features,
    extract_window_features_176
)

class TestFeatures(unittest.TestCase):
    def test_dwt_dyadic_lengths_256(self):
        """Checks dyadic subband lengths for 256-sample (1.0s) window."""
        x = np.random.randn(256)
        subbands = compute_dwt_5levels_1d(x)
        
        self.assertIn("D3", subbands)
        self.assertIn("D4", subbands)
        self.assertIn("D5", subbands)
        self.assertIn("A5", subbands)
        
        # Expected lengths for 1.0s window:
        self.assertEqual(len(subbands["D3"]), 32)
        self.assertEqual(len(subbands["D4"]), 16)
        self.assertEqual(len(subbands["D5"]), 8)
        self.assertEqual(len(subbands["A5"]), 8)

    def test_dwt_dyadic_lengths_512(self):
        """Checks dyadic subband lengths for 512-sample (2.0s) window."""
        x = np.random.randn(512)
        subbands = compute_dwt_5levels_1d(x)
        
        # Expected lengths for 2.0s window:
        self.assertEqual(len(subbands["D3"]), 64)
        self.assertEqual(len(subbands["D4"]), 32)
        self.assertEqual(len(subbands["D5"]), 16)
        self.assertEqual(len(subbands["A5"]), 16)

    def test_energy_and_linelength_math(self):
        """Verifies deterministic math for Energy and Line-Length."""
        # Simple test vector: [1, 3, 5, 7]
        # Energy = (1^2 + 3^2 + 5^2 + 7^2) / 4 = (1 + 9 + 25 + 49) / 4 = 84 / 4 = 21.0
        # Line-Length = (|3-1| + |5-3| + |7-5|) / 3 = (2 + 2 + 2) / 3 = 2.0
        vec = np.array([1.0, 3.0, 5.0, 7.0])
        e, ll = extract_subband_features(vec)
        self.assertAlmostEqual(e, 21.0, places=5)
        self.assertAlmostEqual(ll, 2.0, places=5)

    def test_feature_vector_dimension_176(self):
        """Verifies multi-channel window produces exactly 176 features."""
        # 22 channels, 256 samples
        w_sig = np.random.randn(22, 256).astype(np.float32)
        feats = extract_window_features_176(w_sig)
        
        self.assertEqual(feats.shape, (176,))
        self.assertTrue(np.all(np.isfinite(feats)))
        # Non-negative energy and line-length
        self.assertTrue(np.all(feats >= 0.0))

    def test_causal_stream_dwt_continuity_across_windows(self):
        """Causal streaming DWT must carry filter state across window boundaries (matching RTL)."""
        from feature_pipeline import compute_dwt_5levels_causal_stream, DB4_DEC_LO, DB4_DEC_HI
        rng = np.random.default_rng(7)
        sig = rng.normal(0.0, 50.0, size=(22, 512)).astype(np.float64)
        feats_stream = compute_dwt_5levels_causal_stream(sig, window_samples=256, hop_samples=256)
        self.assertEqual(feats_stream.shape, (2, 176))

        # Verify Window 1 ch0 D5/A5 energy matches continuous causal filter bank (no wrap-around)
        regs = [np.zeros(8, dtype=np.float64) for _ in range(5)]
        phases = [0] * 5
        w1 = {"D3": [], "D4": [], "D5": [], "A5": []}
        for n in range(512):
            inp = float(sig[0, n])
            for lvl in range(5):
                regs[lvl][1:] = regs[lvl][:-1]
                regs[lvl][0] = inp
                if phases[lvl] == 1:
                    a = float(np.sum(regs[lvl] * DB4_DEC_LO))
                    d = float(np.sum(regs[lvl] * DB4_DEC_HI))
                    phases[lvl] = 0
                    if n >= 256:
                        if f"D{lvl+1}" in w1:
                            w1[f"D{lvl+1}"].append(d)
                        if lvl == 4:
                            w1["A5"].append(a)
                    inp = a
                else:
                    phases[lvl] = 1
                    break
        # ch0: D3(E,LL)=[0,1], D4=[2,3], D5=[4,5], A5=[6,7]
        self.assertAlmostEqual(float(feats_stream[1, 4]), float(np.mean(np.square(w1["D5"]))), places=3)
        self.assertAlmostEqual(float(feats_stream[1, 6]), float(np.mean(np.square(w1["A5"]))), places=3)

    def test_causal_stream_rejects_overlap_even_on_short_signal(self):
        """Invalid hop_samples must raise ValueError even when num_samples < window_samples."""
        from feature_pipeline import compute_dwt_5levels_causal_stream
        short_sig = np.zeros((22, 100), dtype=np.float32)
        with self.assertRaises(ValueError):
            compute_dwt_5levels_causal_stream(short_sig, window_samples=256, hop_samples=128)

if __name__ == "__main__":
    unittest.main()
