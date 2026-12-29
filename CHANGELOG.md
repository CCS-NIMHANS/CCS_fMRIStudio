# Changelog

All notable changes to **CCS_fMRIStudio** are documented in this file.

## [Unreleased]

## [0.5.6] - 2026-12-29

Licensing release: third-party notices, an FSL licence warning for the default template, and a bundled alternative template that is not yet validated.

### Added
- **Bundled MNI152NLin2009cAsym template (not yet validated)**: new `mni152_2009c_adult` option with its matching Schaefer-400 atlas. It is permissively licensed and works offline. `MNI152NLin6Asym` stays the default.
- **FSL licence warning**: the app, the sidecar log, the preprocessing report and the README now say that the default template is licensed for non-commercial use only.
- **Third-party notices**: `THIRD_PARTY_NOTICES.md`, generated Rust crate licences, and an in-app Licences page.

### Fixed
- macOS and Windows file details now show the MIT copyright line instead of "com.ccs. All rights reserved."

## [0.5.5] - 2026-12-29

Windows 4D motion-correction hang fix, lower memory IPC, live volume progress, and cancel control.

### Fixed
- **Permanent fix for the Windows `4D Motion Estimation` freeze (`python/cpython#119402`)**: in `v0.5.4`, setting `max_tasks_per_child=4` with `ProcessPoolExecutor.map()` triggered a CPython 3.12 deadlock on 2-worker (4-core) Windows laptops once both workers exited after their 4th chunk (256/450 volumes done, 0 workers respawned, parent permanently idle at 0% CPU). Removed finite `max_tasks_per_child` (always `None`) and switched to `submit()` + `as_completed()`, verified with a 2-worker / 20-chunk regression test and full 450-volume Windows run.
- **Fixed frozen `Est. left: ~00:00` ETA display**: when elapsed time exceeds the initial estimate, the banner now shows `Est. left: updating…` and recalibrates smoothly from live sub-stage volume progress.

### Added
- **Live per-chunk volume progress**: `preprocess.py` now emits flushed `[preproc] bold_motion_progress: done/total (pct%)` and `[preproc] resample_progress: done/total (pct%)` lines; the UI updates both the top progress bar and active stage tile with exact `done/total vols`.
- **Clean `Cancel` button during sidecar runs**: added `SidecarManager.cancelActiveProcess()` (`taskkill /F /T /PID` on Windows, `SIGTERM` on macOS/Linux) so users can safely abort long preprocessing or conversion runs without leaving orphan Python processes.

### Changed
- **Zero-copy `mmap_mode="r"` worker IPC & faster pre-mask N4**: motion estimation and resampling now write the slice-timed 4D array once to a temporary `.npy` file read via `mmap_mode="r"` by workers (avoiding multi-MB pipe pickling and lowering peak RAM on 8 GB laptops), and Pass-1 pre-mask N4 uses `shrink_factor=4` (Pass-2 brain-masked N4 remains full precision). Full 450-vol macOS runtime improved `96.44s -> 71.66s` (vs `v0.5.3`) with `FD r = 0.99990` (MAE `0.00306 mm`) and `brain_mask_mni` Dice `0.9885`.

## [0.5.4] - 2026-12-27

UX streamline, preprocessing speedup, lesion safety, dynamics transparency, and companion modality support.

### Added
- **Auto-prompted first-time Python setup & live feedback**: `SidecarSetupDialog` now opens once automatically when setup is required, transitions immediately into the spinning progress state before probing, and increases the cold-probe timeout to `120 s`.
- **Live ETA & cited preprocessing tooltips**: added weighted self-calibrating `Elapsed / Est. left` countdowns to both DICOM conversion (with `[dicom] stage=...` markers) and ANTsPy preprocessing, plus hover tooltips with peer-reviewed citations on all 10 stage cards (Tustison 2010, Avants 2008/2011, Brett 2001, Sladky 2011, Andersson 2003, Power 2012/2014, Behzadi 2007, Schaefer 2018).
- **Dynamics & scrubbing transparency (Step 5)**: exposed the continuous interpolated `clean_hp_z` trace on the ROI Timeseries plot (`Dynamics (Interpolated)` toggle), warned on contiguous censored blocks (`>= 10` frames), and added a `Longest clean segment only` mode in the Dynamics tab (auto-selected when a `>= 15`-frame block is censored and `>= 60` clean frames remain).
- **Companion modalities (FLAIR, T2w, Reverse-PE SDC)**: Step 1 auto-detects and converts `FLAIR`, `T2w`, and short opposite-PE (`AP`/`PA`) series; Step 2 adds a collapsible **Optional Companion Modalities** section running rigid `FLAIR`/`T2w` coregistration (`{mod}_to_t1.nii.gz`, `{mod}_mni.nii.gz`) and symmetric blip-up/blip-down SyN midpoint SDC unwarping composed into the single-interpolation resampling transform.

### Changed
- **Cleaner single-bar navigation**: removed the redundant yellow setup banner and left `NavigationRail`, moving `6. Batch` into the top pipeline bar; fixed the stale `MNI152NLin2009cAsym` label to `MNI152NLin6Asym (2mm, Schaefer-native)`.
- **Faster preprocessing (`2.42×` faster brain extraction on macOS)**: switched `_brain_extract` to register against the 2 mm MNI template (`t1_n4_and_brain_extraction: 18.63s -> 7.70s` on macOS, `t1w_brain_mask` Dice `0.975`, `brain_mask_mni` Dice `0.988`) and enabled bounded worker reuse in `_run_parallel` (`max_tasks_per_child=4` for motion estimation, `None` for resampling).

### Fixed
- **Brain-masked lesion asymmetry pre-masking (Step 3)**: both Rust (`auto_segment_lesion_asymmetry`) and Python (`lesion_segment.py`) now strictly mask and erode inside the brain mask before scoring left–right intensity asymmetry (eliminating the whole-head scalp/dura false positive previously seen at `863 mL` on `Patient_01/pre`; brain-masked `lesion_segment.py` yields `34.51 mL`), renamed `Auto-Segment` to `Asymmetry Pre-Mask`, and added explicit warnings for implausible volumes (`> 250 mL`) and T1-only runs.

## [0.5.3] - 2026-12-25

Clinical motion-outlier resilience release.

### Fixed
- **Graceful censoring for isolated extreme-motion spikes in `preprocess.py`**: previously a single volume with `≥ 20 mm` shift or `≥ 15°` rotation aborted the entire scan at motion QC. Now, when fewer than 10% of volumes fail rigid QC after all retry attempts (e.g. a momentary jerk in DOC/TBI/stroke scans), the pipeline substitutes the nearest valid transform for resampling, flags `framewise_displacement = 99.0 mm` in `confounds.tsv` so Step 4 always censors the frame, and records the flagged indices in `preprocess_report.json` warnings and `qc_report.html`. Widespread failure (`≥ 10%` of volumes) or corrupt intensity volumes still hard-abort.
- Verified end-to-end on the full 450-volume clinical `Patient_01/pre` scan (volume 78 jerk of 21.4 mm flagged `FD = 99.0 mm`, `120/450` scrubbed frames, `400/400` intact ROIs, `global_efficiency = 0.2236`, `mean_homotopic_fc = 0.1790`, `mean_abs_fc = 0.1725`).

## [0.5.2] - 2026-12-25

Windows stability & installer release.

### Fixed
- **Windows crash after opening a file (`flutter_windows.dll` `0xc0000005` / `0xc000041d`)**: mitigated upstream Flutter Windows `AccessibilityBridge::CreateRemoveReparentedNodesUpdate` null-parent dereference (`flutter/flutter#175041`) triggered when native file dialogs load `UIAutomationCore.DLL` and send `WM_GETOBJECT`. Guarded `WM_GETOBJECT` on both the top-level window and subclassed Flutter child view window (`windows/runner/flutter_window.cpp`), wrapped the workspace in `ExcludeSemantics` on Windows (opt back in with `CCS_ENABLE_WINDOWS_A11Y=1`), and added re-entrancy guards plus `lockParentWindow: !Platform.isMacOS` to `FilePicker` calls.

### Added
- **Windows Inno Setup installer (`CCSfMRIStudio-Installer.exe`)**: added `windows/installer.iss` and updated CI + `UpdateChecker` to prefer, download, SHA-256 verify, and launch `CCSfMRIStudio-Installer.exe` on Windows (falling back to portable `CCSfMRIStudio-windows-x64.zip`).
- **Microsoft Store `.msix` distribution alignment** (matching CCS EEG Studio): unsigned `.msix` packages are no longer attached to public GitHub Releases (where Windows App Installer rejects untrusted certificates); instead, `CCSfMRIStudio-windows-msix-store` is uploaded as a 90-day GitHub Actions artifact for Microsoft Partner Center upload/signing, and `UpdateChecker` detects `\WindowsApps\` Store installations.

## [0.5.1] - 2026-12-25

Cross-platform Windows out-of-the-box reliability release, plus template, benchmark, and paired group-figure fixes.

### Added
- **Self-contained isolated Python 3.12 sidecar setup** (`SidecarManager`, `SidecarSetupDialog`): automatically provisions standalone `uv`, managed CPython 3.12, locked scientific dependencies (`uv.lock`), and `dcm2niix` inside `%LOCALAPPDATA%\CCS_fMRIStudio` / Application Support without touching system Python or Conda. Includes SHA-256 verification and environment stamp validation.

### Fixed
- **Windows out-of-the-box compatibility**:
  - Replaced POSIX-only `resource` usage with `psutil` peak RSS in `preprocess.py` and `benchmark_vs_nilearn.py`.
  - Fixed `uv sync` flag conflict (`--managed-python` alongside `UV_PYTHON_PREFERENCE=only-managed`) and PowerShell `Expand-Archive` fallback argument binding in `SidecarManager`.
  - Forced UTF-8 text reads in `pub_figures.py`, added `CCS_FMRI_DCM2NIIX_BIN` / `CCS_FMRI_TEMPLATES_DIR` environment overrides, and enabled `longPathAware` in `windows/runner/runner.exe.manifest`.
  - Verified end-to-end on Windows 10 x64 vs. macOS Apple M4 Pro (brain-mask Dice `0.996`, WM Dice `0.962`, CSF Dice `0.948`, `t1w_mni` `r = 0.998`, FD `r = 0.9999`, 400-ROI time-series median `r = 0.956`).
- **`lesion_segment.py`**: switched from unbundled `resolve_template("mni152_adult")` to `tf_templates.standard_space_files("MNI152NLin6Asym")` 2 mm files so lesion asymmetry segmentation works out of the box on both macOS and Windows.
- **`benchmark_vs_nilearn.py`**: made `.nii.gz` trials optional when `bold_mni.nii.gz` is absent (default `write_gz=False`), guarded empty correlation arrays in 0-DOF runs, and handled missing `peak_rss_mb` cleanly on Windows.
- Paired group publication figures now match rows by subject; previously they matched by row order, so after a run was
  excluded (e.g. low DOF) lines could join different subjects. Unmatched subjects are dropped and listed in
  `group_inclusion.json`; duplicate runs per subject in one group are an error. (The paired statistics in
  `nilearn_stats.py` already matched by subject.)

### Corrected (documentation)
- v0.5.0 validation report, README, wiki and code comments: see the correction notice in
  `docs/validation/v0.5.0/REPORT.md`. Some statements in the 0.5.0 entry below were not established; they are amended in place.

## [0.5.0] - 2026-11-28

Validity release following an external code review and benchmark against fMRIPrep 24.1.1 + nilearn
(report: [`docs/validation/v0.5.0/REPORT.md`](https://github.com/CCS-NIMHANS/CCS_fMRIStudio/blob/v0.5.0/docs/validation/v0.5.0/REPORT.md) · [PDF](https://github.com/CCS-NIMHANS/CCS_fMRIStudio/blob/v0.5.0/docs/validation/v0.5.0/REPORT.pdf)). Results from v0.4.1 preprocessing should be regenerated.

### Fixed (preprocessing, `python_sidecar/src/ccs_fmri_sidecar/preprocess.py`)
- **Brain extraction added.** v0.4.1 registered the whole-head T1w to a skull-stripped template, compressing the
  head into the template brain (T1w-template r ≈ 0.02–0.10). The T1w is now skull-stripped by head-to-head SyN to
  MNI152NLin6Asym and back-warping the template brain mask; normalisation is brain-to-brain (r ≈ 0.74–0.80,
  brain-mask Dice vs fMRIPrep ≈ 0.99, near-circular since both derive from the template).
- **Tissue masks for aCompCor.** Atropos now runs on the skull-stripped, intensity-winsorised brain; WM (P>0.9, eroded)
  and ventricular CSF (P>0.9, ≥5 mm from the brain edge) masks replace the v0.4.1 masks that were mostly grey matter
  ("CSF") and scalp ("WM"), so aCompCor components included grey-matter and scalp signal.
- **Template/atlas space.** Default space is MNI152NLin6Asym (TemplateFlow), the native space of the nilearn
  Schaefer-2018 atlas, so the atlas is no longer applied to a different template (v0.4.1 used nilearn's 2009a
  symmetric template while labelling it MNI152NLin2009cAsym).
- **Slice-timing correction** (Fourier phase shift to mid-TR) when `SliceTiming` is present.
- **True single interpolation:** motion, coregistration and normalisation transforms are composed per volume.
- **Motion estimation rewritten:** per-volume rigid registration to the mean BOLD with quality control (registered
  volume must match the reference at least as well as the unregistered one, displacement must be plausible), up to 8
  attempts with alternative settings in fresh worker processes, and a hard error if any volume still fails. *(Corrected: the
  claim that ANTs `motion_correction` diverged was not established, and v0.5.0 FD agreed worse with fMRIPrep than v0.4.1 on one run.)*
- **Precaution:** BOLD data are passed between steps as Python-owned arrays. *(Corrected: buffer corruption was suspected
  but not reproduced.)* A volume-intensity sanity check aborts the run if
  this ever recurs.
- **Speed:** motion estimation and resampling run in parallel worker processes (`CCS_PREPROC_WORKERS` to override);
  the gzipped `bold_mni.nii.gz` copy is now optional (`--write-gz`).
- **Robustness:** disk-space pre-check; implausible motion, failed brain extraction or segmentation abort the run with a
  clear error instead of writing corrupt confounds; fixed ANTs random seed (`--seed`, `--deterministic`).
- **Per-run `qc_report.html`** (fMRIPrep-style): alignment overlays, tissue masks, motion/FD/DVARS, carpet plot, parcel
  coverage and an auto-generated methods paragraph.
- **QC block** in `preprocess_report.json` (template correlation, brain-mask Dice, tissue volumes, mask sizes, per-parcel
  EPI coverage in `parcel_coverage.csv`, warnings).

### Fixed (Rust core)
- FD-censored frames are now **excluded** from FC, partial correlation, GCMI, TE and graph metrics.
- Default censoring model is now `spike`: nuisance + DCT band-pass + one regressor per censored frame fitted
  simultaneously, i.e. the model is fitted on retained frames only (equivalent to AFNI `3dTproject -cenmode KILL`).
  `interpolate` (Power et al. 2014) remains available; both drop censored frames from statistics.
- Residual DOF = retained frames − rank(design on retained frames); DOF warnings in the report.
- aCompCor voxel series are high-passed (DCT) before PCA.
- **Modularity Q formula** fixed in `graph_theory.rs` and `connectivity.rs` (null term over all same-community pairs);
  v0.4.1 over-estimated Q by ~50–60 %. Graph thresholding uses positive correlations only (no |r|).
- Time-series dynamics (ACW, LZC, SampEn, PLE) always use a continuous (censored-frame-interpolated), nuisance-cleaned, high-pass-only series, including when the default `spike` censoring is selected.
- `bench_denoise`: `--censor-mode` (default `spike`, matching the GUI) and `--no-zscore`.
- Exports `censor_mask.csv` and `confounds_used.csv`.
- aCompCor falls back to a Gram-matrix decomposition if the thin SVD returns non-finite values; non-finite
  confound matrices are rejected with an error.
- Inputs are verified against nibabel (ITK silently zero-filled volumes from cloud-synced files still downloading).

### Added
- **Publication figures (`pub_figures.py`; buttons in *Summary & Export* and *Stats → Group*):** report-style 300-dpi PNG + SVG
  figures. Per subject: anatomy and tissue masks, head motion, before/after denoising (carpets, FC distributions),
  connectome (ROI and network level), timescales by network, seed map. Per group/session/condition: network FC per group
  and their difference, within/between-network FC per subject, edge-wise FC, summary metrics, timescales by network.
  Runs below 30 residual DOF are excluded from group figures and listed in `group_inclusion.json`.
- `raw_timeseries.csv` (pre-denoising ROI series) is exported with the results.
- Validation report: [`docs/validation/v0.5.0/REPORT.md`](https://github.com/CCS-NIMHANS/CCS_fMRIStudio/blob/v0.5.0/docs/validation/v0.5.0/REPORT.md) ([PDF](https://github.com/CCS-NIMHANS/CCS_fMRIStudio/blob/v0.5.0/docs/validation/v0.5.0/REPORT.pdf)).

### Fixed (statistics, `nilearn_stats.py`)
- Seed maps: voxels are cleaned with exactly the same model as the seed (same confounds, censoring, DCT band) and
  z = atanh(r)·√(DOF−3) instead of √(T−3) (v0.4.1 inflated z ~2–3×, yielding 38–70 k "significant" voxels per seed).
  Seed maps refuse to run when residual DOF < 10. The anatomical brain mask from preprocessing is used as the voxel mask.

## [0.4.1] - 2026-11-22

### Improved
- **Nilearn Seed-to-Voxel GLM Voxelwise Denoising (`python_sidecar/src/ccs_fmri_sidecar/nilearn_stats.py`, `lib/widgets/results_dashboard.dart`)**:
  - Updated `--mode seed-glm` to accept `--confounds-tsv`, `--low-hz`, `--high-hz`, and `--tr`, regressing motion confounds and applying matching resting-state bandpass filtering inside `NiftiMasker` before whole-brain Fisher-$z$ correlation so cortical and visual seeds achieve much higher spatial sensitivity.
  - Added `/validation_data/` to `.gitignore`.

## [0.4.0] - 2026-11-22

### Added
- **Pure-Rust Graph Theory Engine (`rust/src/graph_theory.rs`, `compute_graph_theory`, `5. Results → Graph Theory`)**:
  - Computes NaN-safe Weighted & Binary network topology across Pearson, Partial, GCMI, or Transfer Entropy matrices with proportional density thresholding (`5%–50%`): **Global Efficiency**, **Local Efficiency**, **Onnela Clustering Coefficient ($C$)**, **Characteristic Path Length ($L$)**, **Maslov-Sneppen Small-Worldness ($\sigma$)**, **Newman Modularity ($Q$)**, **Assortativity ($r$)**, **Brandes Betweenness Centrality**, **Guimerà-Amaral Participation Coefficient ($P_i$)**, and **Within-Module Degree $z$-score ($z_i$)**.
  - Interactive **Density Sweep (5%–40%)** curve, **Hub Classification Scatter Plot ($P_i$ vs $z_i$)**, ranked Top-15 Nodal Hubs table, and automatic `graph_metrics_nodal.csv` + `graph_metrics_global.json` export.
- **Advanced Nilearn Statistical Inference (`python_sidecar/src/ccs_fmri_sidecar/nilearn_stats.py`, `5. Results → Stats (Nilearn)`)**:
  - **Single-Subject Seed-to-Voxel GLM (`--mode seed-glm`)**: Regresses any atlas ROI onto 4D MNI BOLD voxels, computes Fisher-$z$ statistical maps, applies Nilearn BH-FDR / Bonferroni thresholding, extracts MNI cluster tables, and renders dark-theme `plot_glass_brain` and `plot_stat_map` figures inline in Flutter.
  - **Group / Batch Connectivity Statistics (`--mode group`)**: Runs mass-univariate edgewise two-sample/paired $t$-tests with BH-FDR, **Network-Based Statistic (NBS)** permutation cluster tests, Log-Euclidean Tangent-Space cross-validated decoding, and `statsmodels.MixedLM` linear mixed-effects modeling directly on `batch_summary.csv`.
- **Net Directed Transfer Entropy Flow (`compute_te_net_asymmetry_matrix`)**:
  - Added **Net Flow (`TE i→j − TE j→i`)** toggle, non-overlapping mid-arc directional chevron arrowheads at `t = 0.60` in the Circular Connectome, and a diverging **Net Information Flow (`Out-TE − In-TE`)** bar chart separating Net Senders vs Net Receivers.
- **Inter-Network Dynamics One-Way ANOVA (`one_way_anova_by_group`)**:
  - Added exact $F$-statistics and $p$-values across Yeo-7 networks alongside zoomed Y-axis scaling and bar value labels so unimodal-to-transmodal gradients are clearly visible.

### Fixed
- **CONN-Style Linear-Interpolation Motion Censoring (`rust/src/denoise.rs`)**:
  - Replaced default simultaneous spike zero-out with Power et al. (2014) **intact-frame nuisance regression + linear interpolation across scrubbed frames** prior to DCT bandpass filtering (`CensorMode::Interpolate`), eliminating flat-zero censored plateaus, passband ringing, and low-DOF blow-up on high-motion scans while exposing explicit **Effective DOF remaining** and **Motion/DOF QC warnings**.
  - Switched Raw BOLD trace visualization in ROI Explorer to **robust median/MAD scaling** so large single-volume motion spikes no longer squash the visual scale of surviving neural oscillations.
  - Eliminated redundant full-band DCT double-filtering in `compute_sliding_dynamics_opt` when analyzing the primary resting-state band.

## [0.3.0] - 2026-11-22

### Added
- **Interactive Batch Analysis & Multi-Subject Queue (`6. Batch`, `lib/src/batch_runner.dart`, `lib/widgets/batch_panel.dart`)**:
  - **Study Discovery (`BatchDiscovery.discoverStudyFolder`)**: Scans a study root folder (e.g., BIDS `sub-*/ses-*` or `Patient_*/pre|post`) to auto-discover raw DICOM, raw NIfTI, and preprocessed MNI subjects without duplicating subfolders.
  - **Interactive Multi-File & Folder Selection**: Supports **Scan Study Folder**, **Add Subject Folder**, multi-select **Add NIfTI Files**, queue filtering/search, Select All/None checkboxes, per-subject **Edit Files** dialog, and 1-click **Load in Single-Subject Workflow**.
  - **Configurable End-to-End Batch Runner (`BatchRunner`)**: Sequentially runs DICOM conversion (`dcm2niix`), `ANTsPy` preprocessing (`Skip Existing Preproc` option), lesion-aware Rust denoising/FC/Partial/GCMI/TE, and `fMRIAnalysis.py`-inspired dynamics with live elapsed timer, `Stop After Current` cancellation, and incremental `batch_summary.csv` + `batch_summary.json` export.

## [0.2.0] - 2026-11-22

### Added
- **CONN-Style Denoising Quality Control (`rust/src/api.rs`, `lib/widgets/results_dashboard.dart`)**:
  - Added before-vs-after Functional Connectivity value distribution histograms (`rawFcHist` vs `cleanFcHist` + mean/SD summary), Framewise Displacement motion trace (`fdTrace`) with threshold & shaded scrubbed frames, and Raw vs Clean BOLD Carpet Plot comparison.
- **Interactive ROI Timeseries & Spectral Explorer (`get_roi_timeseries_detail`)**:
  - Searchable Schaefer/atlas ROI list with Network (`Vis`, `SomMot`, `DorsAttn`, `SalVentAttn`, `Limbic`, `Cont`, `Default`) and Hemisphere (`LH`/`RH`) filters supporting multi-ROI selection.
  - Overlays z-scored Raw vs Clean BOLD timeseries, Welch Power Spectral Density before vs after bandpass filtering, per-ROI nuisance variance removed `%`, and pairwise Pearson / Partial / GCMI / Transfer Entropy coupling readouts.
- **Advanced Connectivity, GCMI & Directed Transfer Entropy (`rust/src/info_theory.rs`)**:
  - Implemented `nilearn`-style analytical **Ledoit-Wolf Shrinkage Partial Correlation** (`faer` LLT precision matrix inversion), `CCS_EEGStudio`-inspired undirected **Gaussian-Copula Mutual Information (GCMI, bits)**, and directed **Gaussian-Copula Transfer Entropy (`TE i -> j`, bits)**.
  - Added interactive ROI × ROI heatmap explorer (click any cell to jump directly to those ROIs' traces), a multi-community **Circular Connectome** with density slider and directional arrowheads, and a **Top-10 Hub ROIs** chart (`get_top_hubs`).
  - Exported `partial_fc_matrix.csv`, `gcmi_matrix.csv`, and `te_matrix.csv` automatically alongside `fc_matrix.csv`.
- **fMRI Timeseries Dynamics (`rust/src/dynamics.rs`, `compute_cached_dynamics`)**:
  - Ported all 9 sliding-window complexity & intrinsic timescale metrics inspired by `fMRIAnalysis.py` to Rayon-parallel pure Rust: **ACW-0**, **ACW-50**, **ACF AUC (rect & trap)**, **Lempel-Ziv Complexity (LZC)**, **Sample Entropy (`m=2`)**, **Welch Median Frequency**, **Normalized Spectral Entropy**, and **1/f Power-Law Exponent (PLE)**.
  - Added sub-band selector (`Slow-5`, `Slow-4`, `Full Band`), configurable window/step sliders, Yeo-7 network profile chart (`Mean ± SD`), and `roi_dynamics.csv` export.

## [0.1.3] - 2026-11-21

### Added
- **Persistent Whole-Pipeline Progress Header & Live Elapsed Timer (`lib/main.dart`)**:
  - Added a 5-stage top pipeline progress bar (`1. Import` → `2. Preprocess` → `3. Lesion (Opt)` → `4. Denoise` → `5. Results`) showing overall percentage (`0%–100%`) and green checkmarks on completed stages.
  - Added a live Activity Banner during sidecar/Rust execution showing the active stage description, determinate/indeterminate `LinearProgressIndicator`, and a live `MM:SS` elapsed timer.
- **Visual 8-Stage ANTsPy Preprocessing Tracker (Step 2)**:
  - Parses `[preproc]` stage milestones in real time (`load_inputs`, `t1_n4_bias_correction`, `t1_atropos_segmentation`, `t1_to_mni`, `bold_motion_correction`, `mean_bold_to_t1_rigid`, `warp_4d_and_masks_to_mni`, `align_schaefer400_atlas`), displaying per-stage completion tiles with elapsed seconds, overall bar progress, a green completion CTA to Step 4, and a collapsible Technical Log.
- **New Step 5 (`5. Results & Export`) with Rust-Rendered Brain Visualizations (`rust/src/api.rs`, `lib/main.dart`)**:
  - Extended `LesionPipelineSummary` with Rust-rendered RGBA buffers for the **400×400 Functional Connectivity Matrix** (`fcPreviewRgba`, blue–white–crimson diverging scale) and **Denoised ROI Timeseries Carpet Plot** (`carpetRgba`).
  - Automatically exports `fc_matrix.csv`, `denoised_timeseries.csv`, `biomarkers_summary.json`, and `clinical_report.md` into `<preproc>/results/`, surfaced with 4 KPI cards, native **Open Results Folder**, **Save Clinical Report As…**, and **Analyze Another Patient** actions.

### Fixed
- **Step 4 UI Cleanup & Scaled Brain Slice Viewport**:
  - Replaced the 7 stacked raw path inputs with clean short basename chips, an explicit **Apply Lesion Mask** toggle (with large-mask warning + 1-click re-run without mask), collapsible manual path overrides, properly labeled individual sliders, and a full-size `FittedBox` dark-framed slice viewport.
  - Excluded derived `_n4` / `mask` files when auto-detecting `rawT1Path` in `FmriSessionState.scanFolder`.

## [0.1.2] - 2026-11-21

### Added
- **Smart 1-Click Patient Folder Auto-Detection (`lib/src/session_state.dart`)**:
  - `FmriSessionState.scanFolder` recursively inspects up to depth 2 to automatically recognize **raw scanner DICOM series** (`.IMA`, `.dcm`, `.dicom` subfolders such as `HEAD_EP2D_RS_FMRI...` and `HEAD_T1_MPRAGE_SAG_P2_ISO...`), **raw NIfTI / BIDS scans**, or **preprocessed MNI derivatives** (`preproc/bold_mni.nii`, atlases, WM/CSF masks, `confounds.tsv`).
  - Automatically picks the best 3D isotropic T1w series (`SAG`/`ISO` preferred over `COR`/`TRA`) and highest-volume 4D BOLD series for one-click `dcm2niix` conversion.
  - `handlePickedFile` intercepts single `.IMA`/`.dcm` picks and automatically promotes to the owning patient folder's DICOM series list instead of throwing a NIfTI header error.
- **Zero-Jargon Guided Step 1 Onboarding (`lib/main.dart`)**:
  - Replaced cryptic NIfTI filename instructions with a clear **"Open Your MRI Scan"** landing card (`Open Patient Folder` / `Open Single NIfTI File`), dynamic **"Detected Scan"** card with interactive DICOM series dropdowns and a single **"Convert DICOMs to NIfTI & Continue →"** CTA, completion badges in the 4-step sidebar, and a collapsed **"Advanced: Manual DICOM Folders & NIfTI Header Inspector"** section.
- **Self-Contained Bundled Python Sidecar & Templates**:
  - Declared `python_sidecar/` and `assets/templates/` in `pubspec.yaml` and added automatic runtime extraction into Application Support (`ensureSidecarProjectDir`) so DICOM conversion, `ANTsPy` preprocessing, and lesion segmentation work inside standalone packaged desktop apps without a local repo checkout.

## [0.1.1] - 2026-11-21

### Added
- **Interactive Native File & Folder Pickers (`file_picker`)**:
  - Replaced manual text-only fields with clickable `Browse` buttons (`PathPickerField`) supporting native OS file dialogs (macOS/Windows/Linux) for `.nii` / `.nii.gz`, `.json`, `.tsv` inputs, output directories, and save paths.
  - Added 1-click **Open Folder** in the header and Step 1 (**Browse Subject Folder**) with automatic NIfTI/BIDS discovery (`FmriSessionState.autoPopulateFromFolder`) covering `T1w`, `FLAIR`, `BOLD`, `confounds.tsv`, preprocessed `preproc/` derivatives, WM/CSF masks, Schaefer atlas files, and lesion masks.
- **Guided 4-Step Clinical Workflow (`NavigationRail`)**:
  - Replaced the confusing two-tab raw path form with an intuitive step-by-step sidebar: **1. Import** → **2. Preprocess** → **3. Lesion** → **4. Denoise**, passing resolved paths cleanly between steps via shared `FmriSessionState` (no failing developer-machine default relative paths inside packaged `.app` bundles).
  - Added interactive Slice (`Z`/`Y`/`X`) and 4D Timepoint (`T`) sliders to Step 4's Zero-Copy RGBA Slice Viewport.
  - Exposed Python sidecar actions (`dicom_convert`, `preprocess`, `lesion_segment`) directly inside Steps 1–3 via `uv` auto-discovery.
- **In-App GitHub Releases Updater (`lib/src/update_checker.dart`)**:
  - Added **Updates** button in the top bar (plus background release check) with SHA-256 checksum verification (`SHA256SUMS.txt`), macOS `.app` zip download/extract/relaunch flow, and Windows/Linux portable bundle reveal, matching `CCS_EEGStudio`.

### Fixed
- Upgraded `macos/Podfile` deployment target to macOS `12.0` (`platform :osx, '12.0'`) and added `FilePicker.skipEntitlementsChecks()` on macOS so native file dialogs work cleanly in non-sandboxed desktop bundles.

## [0.1.0] - 2026-11-21

### Added
- **Hybrid Architecture Scaffold**: Cross-platform Flutter desktop UI (`macos`, `linux`, `windows`) bridged to a native Rust core (`ccs_fmri_core`) via `flutter_rust_bridge` v2.13.0 alongside a `uv`-managed Python scientific sidecar (`ccs_fmri_sidecar`).
- **Rust NIfTI & Zero-Copy Imaging Core**:
  - `inspect_nifti_header` with BIDS `.json` sidecar `RepetitionTime` auto-detection and `sform`/`qform` affine extraction.
  - Zero-copy `memmap2` `BoldVolume::MmapF32` loader for uncompressed native-endian `f32` `.nii` files and `nifti`-crate `.nii.gz` fallback.
  - Orthogonal slice renderer (`render_ortho_slice_rgba`) producing 2nd–98th percentile normalized RGBA buffers for `RawImage` display.
- **Rust Parcellation, Denoising & Connectivity**:
  - Rayon-parallel Schaefer ROI timeseries extraction (`extract_roi_timeseries`).
  - CONN-style WM/CSF aCompCor PCA via `faer` `thin_svd` (`compute_acompcor`).
  - Simultaneous orthogonalized nuisance regression + DCT-II stopband bandpass + FD scrubbing projection via `faer` SVD (`simultaneous_denoise`).
  - Static Pearson FC (`static_fc_pearson`) and sliding-window dynamic FC (`sliding_window_fc`), plus `bench_denoise` benchmark CLI.
- **Python Scientific Sidecar (`python_sidecar/`)**:
  - `dicom_convert.py`: Siemens mosaic `.IMA` / DICOM to BIDS NIfTI + `.json` sidecar conversion using `dcm2niix`.
  - `preprocess.py`: ANTsPy preprocessing pipeline (N4 bias correction, Atropos 3-class WM/CSF segmentation, `SyNQuick` MNI152 2mm registration, 4D rigid motion correction + Power FD `confounds.tsv`, mean BOLD→T1w rigid coregistration, single-interpolation 4D MNI warp, and Schaefer-400 alignment).
  - `benchmark_vs_nilearn.py`: Multi-trial performance, peak-RAM, and 400-ROI numerical parity validation suite against `nilearn`.
- **Cross-Platform Desktop Releases & Documentation**:
  - Bundled FFI library loader (`lib/src/rust_loader.dart`) for macOS `.app`, Windows `.exe`, and Linux bundles.
  - GitHub Actions 3-OS release pipeline (`.github/workflows/build.yml`), comprehensive `README.md`, and 6-page visual wiki in `docs/wiki/`.
- **TBI & Stroke Clinical Lesion Workflows**:
  - Rust 3D lesion processor (`rust/src/lesion.rs`): hemispheric asymmetry auto-segmentation, 3D Magic Wand flood-fill, spherical brush/eraser, `fill_holes_3d`, `remove_small_islands_3d`, `dilate_mask_3d`, tissue mask lesion subtraction, and 40% red RGBA overlay rendering.
  - Interactive Flutter Lesion Editor (`lib/widgets/lesion_editor_panel.dart`) with synchronized Axial/Coronal/Sagittal viewports and tap-to-segment/paint/erase controls.
  - Lesion-safe `ANTsPy` registration (`cfm` Cost Function Masking & `enantiomorphic` contralesional healing) and 4 clinical cohort templates (`assets/templates/registry.json`, `templates.py`).
  - Lesion-aware Rust parcellation (`>50%` damaged ROIs flagged `NaN`), lesion-excluded WM/CSF aCompCor, NaN-safe denoising, NaN-safe graph efficiency/modularity, lesion-network mapping, homotopic/laterality indices, and `statsmodels` group LMM (`group_lmm.py`) with `total_lesion_volume_ml` and `roi_percent_damage` covariates.
