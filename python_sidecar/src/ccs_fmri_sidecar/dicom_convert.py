"""DICOM to BIDS-style NIfTI conversion wrapper using dcm2niix."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path

import nibabel as nib


def _run_dcm2niix(dicom_dir: Path, out_dir: Path, prefix: str) -> list[Path]:
    env_bin = os.environ.get("CCS_FMRI_DCM2NIIX_BIN")
    dcm2niix_bin = env_bin if (env_bin and Path(env_bin).is_file()) else shutil.which("dcm2niix")
    if not dcm2niix_bin:
        raise RuntimeError(
            "dcm2niix executable not found. Use the app's automatic sidecar setup "
            "or install dcm2niix on your system PATH."
        )
    cmd = [
        dcm2niix_bin,
        "-z",
        "y",
        "-b",
        "y",
        "-f",
        prefix,
        "-o",
        str(out_dir),
        str(dicom_dir),
    ]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        raise RuntimeError(
            f"dcm2niix failed (exit {proc.returncode}) on {dicom_dir}:\n"
            f"{proc.stdout}\n{proc.stderr}"
        )
    niftis = sorted(out_dir.glob(f"{prefix}*.nii.gz"))
    if not niftis:
        raise RuntimeError(
            f"dcm2niix produced no .nii.gz output for {dicom_dir}:\n{proc.stdout}"
        )
    return niftis


def _pick_best_nifti(candidates: list[Path], expected_ndim: int | None) -> Path:
    best_path = None
    best_score = -1
    for path in candidates:
        img = nib.load(str(path))
        ndim = len(img.shape)
        if expected_ndim is None:
            if ndim == 4:
                score = int(img.shape[3]) * 100000 + int(img.shape[0] * img.shape[1] * img.shape[2])
            elif ndim == 3:
                score = int(img.shape[0] * img.shape[1] * img.shape[2])
            else:
                score = 0
        elif expected_ndim == 4 and ndim == 4:
            score = int(img.shape[3]) * 100000 + int(img.shape[0] * img.shape[1] * img.shape[2])
        elif expected_ndim == 3 and ndim == 3:
            score = int(img.shape[0] * img.shape[1] * img.shape[2])
        else:
            score = 0
        if score > best_score:
            best_score = score
            best_path = path
    if best_path is None or best_score <= 0:
        shapes = [(p.name, nib.load(str(p)).shape) for p in candidates]
        label = f"{expected_ndim}D" if expected_ndim is not None else "3D/4D"
        raise RuntimeError(
            f"No {label} NIfTI found among candidates: {shapes}"
        )
    return best_path


def _move_with_sidecar(src_nii: Path, dst_nii: Path) -> dict:
    dst_nii.parent.mkdir(parents=True, exist_ok=True)
    shutil.move(str(src_nii), str(dst_nii))

    src_json = Path(str(src_nii).replace(".nii.gz", ".json"))
    dst_json = Path(str(dst_nii).replace(".nii.gz", ".json"))
    meta: dict = {}
    if src_json.exists():
        meta = json.loads(src_json.read_text(encoding="utf-8"))
        shutil.move(str(src_json), str(dst_json))

    img = nib.load(str(dst_nii))
    zooms = [float(z) for z in img.header.get_zooms()]
    tr_sec = meta.get("RepetitionTime")
    if tr_sec is None and len(zooms) >= 4 and zooms[3] > 0:
        tr_sec = zooms[3]
    return {
        "nifti": str(dst_nii),
        "json": str(dst_json) if dst_json.exists() else None,
        "shape": [int(s) for s in img.shape],
        "zooms": zooms,
        "tr_sec": float(tr_sec) if tr_sec is not None else None,
        "slice_timing_len": len(meta.get("SliceTiming", [])) if "SliceTiming" in meta else 0,
    }


def convert_subject_dicoms(
    t1_dir: Path,
    bold_dir: Path,
    out_dir: Path,
    flair_dir: Path | None = None,
    t2w_dir: Path | None = None,
    revpe_dir: Path | None = None,
) -> dict:
    out_dir.mkdir(parents=True, exist_ok=True)
    summary: dict[str, dict] = {}
    with tempfile.TemporaryDirectory(prefix="ccs_dcm2niix_") as tmp:
        tmp_path = Path(tmp)
        t1_tmp = tmp_path / "t1"
        bold_tmp = tmp_path / "bold"
        t1_tmp.mkdir()
        bold_tmp.mkdir()

        print("[dicom] stage=t1w_start", flush=True)
        t1_cands = _run_dcm2niix(t1_dir, t1_tmp, "t1w")
        t1_best = _pick_best_nifti(t1_cands, expected_ndim=3)
        summary["t1w"] = _move_with_sidecar(t1_best, out_dir / "t1w.nii.gz")
        print("[dicom] stage=t1w_done", flush=True)

        print("[dicom] stage=bold_start", flush=True)
        bold_cands = _run_dcm2niix(bold_dir, bold_tmp, "bold")
        bold_best = _pick_best_nifti(bold_cands, expected_ndim=4)
        summary["bold"] = _move_with_sidecar(bold_best, out_dir / "bold.nii.gz")
        print("[dicom] stage=bold_done", flush=True)

        companions = [
            ("flair", flair_dir, 3, "flair.nii.gz"),
            ("t2w", t2w_dir, 3, "t2w.nii.gz"),
            ("bold_revpe", revpe_dir, None, "bold_revpe.nii.gz"),
        ]
        active_companions = [(k, d, nd, fn) for (k, d, nd, fn) in companions if d is not None]
        if active_companions:
            print("[dicom] stage=companions_start", flush=True)
            for key, comp_dir, expected_ndim, out_name in active_companions:
                comp_tmp = tmp_path / key
                comp_tmp.mkdir()
                cands = _run_dcm2niix(comp_dir, comp_tmp, key)
                best = _pick_best_nifti(cands, expected_ndim=expected_ndim)
                summary[key] = _move_with_sidecar(best, out_dir / out_name)
            print("[dicom] stage=companions_done", flush=True)

    (out_dir / "conversion_summary.json").write_text(
        json.dumps(summary, indent=2), encoding="utf-8"
    )
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description="Convert T1w, BOLD, and companion DICOM folders to NIfTI.")
    parser.add_argument("--t1-dicom", required=True, type=Path)
    parser.add_argument("--bold-dicom", required=True, type=Path)
    parser.add_argument("--flair-dicom", type=Path, default=None)
    parser.add_argument("--t2w-dicom", type=Path, default=None)
    parser.add_argument("--revpe-dicom", type=Path, default=None)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()

    summary = convert_subject_dicoms(
        args.t1_dicom,
        args.bold_dicom,
        args.out,
        flair_dir=args.flair_dicom,
        t2w_dir=args.t2w_dicom,
        revpe_dir=args.revpe_dicom,
    )
    print(json.dumps(summary, indent=2))


if __name__ == "__main__":
    main()
