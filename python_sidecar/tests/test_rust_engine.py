"""Runs the Rust command-line engine on synthetic data and compares it with nilearn.

Needs `cargo build --release --manifest-path rust/Cargo.toml`. Without the program these tests are
skipped, unless CCS_REQUIRE_RUST_ENGINE=1 (set in continuous integration).
"""

import os
import subprocess
import sys
from pathlib import Path

import nibabel as nib
import numpy as np
import pandas as pd
import pytest
from nilearn import signal
from nilearn.maskers import NiftiLabelsMasker

from ccs_fmri_sidecar.nilearn_stats import _dct_stopband

EXE = "bench_denoise.exe" if sys.platform == "win32" else "bench_denoise"
ENGINE = Path(__file__).resolve().parents[2] / "rust" / "target" / "release" / EXE
TR, NT, N_ROIS = 2.0, 200, 6
CENSORED = [40, 41, 120]


@pytest.fixture(scope="module")
def scan(tmp_path_factory):
    if not ENGINE.is_file():
        if os.environ.get("CCS_REQUIRE_RUST_ENGINE") == "1":
            pytest.fail(f"Rust engine not built: {ENGINE}")
        pytest.skip("Rust engine not built")

    folder = tmp_path_factory.mktemp("scan")
    rng = np.random.default_rng(7)
    affine = np.diag([2.0, 2.0, 2.0, 1.0])
    atlas = np.repeat(np.arange(N_ROIS + 1), 4)[:, None, None] * np.ones((1, 5, 5), dtype=int)

    motion = np.cumsum(rng.normal(0, 0.02, (NT, 6)), axis=0)
    drift = np.linspace(0, 10, NT)
    bold = 1000 + rng.normal(0, 5, atlas.shape + (NT,)) + drift + motion @ rng.normal(0, 30, 6)
    bold[..., CENSORED] += 200  # motion spikes
    fd = np.full(NT, 0.1)
    fd[CENSORED] = 2.0
    confounds = pd.DataFrame(motion, columns=["trans_x", "trans_y", "trans_z", "rot_x", "rot_y", "rot_z"])
    confounds["framewise_displacement"] = fd

    bold_img = nib.Nifti1Image(bold.astype(np.float32), affine)
    bold_img.header.set_zooms((2.0, 2.0, 2.0, TR))
    nib.save(bold_img, folder / "bold.nii")
    nib.save(nib.Nifti1Image(atlas.astype(np.int16), affine), folder / "atlas.nii")
    confounds.to_csv(folder / "confounds.tsv", sep="\t", index=False)
    return folder


def run_engine(folder, low_hz, high_hz):
    out_ts, out_conf = folder / "clean.csv", folder / "used.csv"
    subprocess.run(
        [str(ENGINE), "--bold", str(folder / "bold.nii"), "--atlas", str(folder / "atlas.nii"),
         "--confounds", str(folder / "confounds.tsv"), "--tr", str(TR), "--low-hz", str(low_hz),
         "--high-hz", str(high_hz), "--no-zscore", "--out-ts-csv", str(out_ts),
         "--out-confounds-csv", str(out_conf)],
        check=True, capture_output=True, text=True, timeout=120,
    )
    return pd.read_csv(out_ts).to_numpy(), pd.read_csv(out_conf).to_numpy()


@pytest.mark.parametrize("low_hz, high_hz", [(0.008, 0.09), (0.008, 0.0)])
def test_region_signals_and_denoising_match_nilearn(scan, low_hz, high_hz):
    rust, confounds = run_engine(scan, low_hz, high_hz)
    assert rust.shape == (NT, N_ROIS)
    kept = np.setdiff1d(np.arange(NT), CENSORED)

    regions = NiftiLabelsMasker(scan / "atlas.nii", standardize=None).fit_transform(scan / "bold.nii")
    design = np.column_stack([
        np.linspace(-1, 1, NT), confounds, _dct_stopband(NT, TR, low_hz, high_hz or None),
    ])
    # The same model in nilearn: every regressor plus an intercept, fitted on retained frames only.
    expected = signal.clean(
        regions.astype(np.float64), confounds=np.column_stack([np.ones(NT), design]), sample_mask=kept,
        detrend=False, standardize=None, standardize_confounds=False, filter=False,
    )

    assert expected.std() > 0.1  # some signal is left to compare
    np.testing.assert_allclose(rust[kept], expected, atol=1e-3)
    np.testing.assert_allclose(np.corrcoef(rust[kept].T), np.corrcoef(expected.T), atol=1e-4)
