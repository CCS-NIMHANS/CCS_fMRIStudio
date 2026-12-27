mod frb_generated; /* AUTO INJECTED BY flutter_rust_bridge. This line may not be accurate, and you can change it according to your needs. */
pub mod api;
pub mod connectivity;
pub mod denoise;
pub mod dynamics;
pub mod graph_theory;
pub mod info_theory;
pub mod lesion;
pub mod nifti_io;
pub mod parcellation;

#[cfg(test)]
mod tests {
    use crate::connectivity::{
        compute_homotopic_and_laterality, compute_nan_safe_graph_metrics,
        detect_schaefer_hemispheres, lesion_network_mapping, sliding_window_fc, static_fc_pearson,
    };
    use crate::denoise::{build_dct_stopband_basis, compute_acompcor, simultaneous_denoise};
    use crate::lesion::{
        apply_spherical_brush, compute_hemispheric_asymmetry, dilate_mask_3d, fill_holes_3d,
        magic_wand_3d, remove_small_islands_3d, render_ortho_slice_with_lesion_rgba,
        save_mask_u8_nifti, subtract_lesion_from_mask,
    };
    use crate::nifti_io::{load_mask_u8, render_ortho_slice_rgba, OrthoPlane};
    use crate::parcellation::{extract_roi_timeseries, extract_roi_timeseries_lesion_aware};
    use ndarray::{Array2, Array3, Array4, Axis};
    use nifti::writer::WriterOptions;
    use std::f64::consts::PI;

    #[test]
    fn test_roi_timeseries_extraction() {
        let mut bold = Array4::<f32>::zeros((4, 4, 4, 10));
        let mut atlas = Array3::<i32>::zeros((4, 4, 4));
        atlas[[0, 0, 0]] = 1;
        atlas[[1, 0, 0]] = 1;
        atlas[[2, 2, 2]] = 2;

        for t in 0..10 {
            bold[[0, 0, 0, t]] = (t as f32) * 2.0;
            bold[[1, 0, 0, t]] = (t as f32) * 4.0;
            bold[[2, 2, 2, t]] = 10.0 + (t as f32);
        }

        let (ids, ts) = extract_roi_timeseries(bold.view(), atlas.view()).unwrap();
        assert_eq!(ids, vec![1, 2]);
        assert_eq!(ts.dim(), (10, 2));
        for t in 0..10 {
            assert!((ts[[t, 0]] - (t as f64) * 3.0).abs() < 1e-6);
            assert!((ts[[t, 1]] - (10.0 + t as f64)).abs() < 1e-6);
        }
    }

    #[test]
    fn test_simultaneous_denoise_orthogonalizes_confounds_and_stopband() {
        let nt = 200;
        let tr = 2.0;
        let mut conf = Array2::<f64>::zeros((nt, 2));
        let mut sig = Array2::<f64>::zeros((nt, 2));

        for t in 0..nt {
            let sec = (t as f64) * tr;
            let motion = (2.0 * PI * 0.03 * sec).sin();
            let drift = (2.0 * PI * 0.002 * sec).cos();
            let fast = (2.0 * PI * 0.18 * sec).sin();
            let passband = (2.0 * PI * 0.04 * sec).sin();

            conf[[t, 0]] = motion;
            conf[[t, 1]] = 0.5 * motion + 0.3 * (t as f64 / nt as f64);

            sig[[t, 0]] = 5.0 * motion + 4.0 * drift + 3.0 * fast + passband;
            sig[[t, 1]] = -2.0 * motion + 2.5 * drift + passband;
        }

        let clean = simultaneous_denoise(
            sig.view(),
            Some(conf.view()),
            tr,
            Some(0.008),
            Some(0.09),
            &[],
            false,
        )
        .unwrap();

        for c in 0..2 {
            let mut dot = 0.0;
            let mut n1 = 0.0;
            let mut n2 = 0.0;
            for t in 0..nt {
                dot += clean[[t, 0]] * conf[[t, c]];
                n1 += clean[[t, 0]] * clean[[t, 0]];
                n2 += conf[[t, c]] * conf[[t, c]];
            }
            let r = dot / (n1.sqrt() * n2.sqrt());
            assert!(r.abs() < 1e-10, "residual confound correlation too high: {r}");
        }

        let dct = build_dct_stopband_basis(nt, tr, Some(0.008), Some(0.09));
        assert!(dct.ncols() > 5);
        for d in 0..dct.ncols() {
            let dot: f64 = (0..nt).map(|t| clean[[t, 0]] * dct[[t, d]]).sum();
            assert!(dot.abs() < 1e-9, "stopband leakage on mode {d}: {dot}");
        }

        let mut dot_p = 0.0;
        let mut n_clean = 0.0;
        let mut n_pass = 0.0;
        for t in 0..nt {
            let pass = (2.0 * PI * 0.04 * (t as f64) * tr).sin();
            dot_p += clean[[t, 0]] * pass;
            n_clean += clean[[t, 0]] * clean[[t, 0]];
            n_pass += pass * pass;
        }
        let r_pass = (dot_p / (n_clean.sqrt() * n_pass.sqrt())).abs();
        assert!(r_pass > 0.85, "passband signal attenuated too much: r={r_pass}");
    }

    #[test]
    fn test_acompcor_and_connectivity_and_rgba() {
        let mut bold = Array4::<f32>::zeros((6, 6, 4, 30));
        let mut mask = Array3::<u8>::zeros((6, 6, 4));
        for x in 1..4 {
            for y in 1..4 {
                mask[[x, y, 2]] = 1;
                for t in 0..30 {
                    bold[[x, y, 2, t]] =
                        ((t as f32) * 0.3 + (x as f32) * 0.1).sin() + (y as f32) * 0.05;
                }
            }
        }
        let comps = compute_acompcor(bold.view(), mask.view(), 3).unwrap();
        assert_eq!(comps.dim(), (30, 3));

        let fc = static_fc_pearson(comps.view()).unwrap();
        assert_eq!(fc.dim(), (3, 3));
        assert!((fc[[0, 0]] - 1.0).abs() < 1e-9);
        assert!(fc[[0, 1]].abs() < 1e-9);

        let sw = sliding_window_fc(comps.view(), 10, 5).unwrap();
        assert_eq!(sw.len(), 5);

        let slice = render_ortho_slice_rgba(bold.view(), OrthoPlane::Axial, 2, 5).unwrap();
        assert_eq!(slice.width, 6);
        assert_eq!(slice.height, 6);
        assert_eq!(slice.rgba.len(), 6 * 6 * 4);
    }

    #[test]
    fn test_lesion_asymmetry_magic_wand_brush_and_morphology() {
        let mut t1 = Array3::<f32>::from_elem((16, 16, 16), 100.0);
        // Add bright scalp-like outer shell rim that must be excluded by brain mask erosion.
        for z in 0..16 {
            for y in 0..16 {
                for x in 0..16 {
                    if x == 0 || x == 15 || y == 0 || y == 15 || z == 0 || z == 15 {
                        t1[[x, y, z]] = 200.0;
                    }
                }
            }
        }
        t1[[0, 7, 7]] = 10.0; // asymmetric outer rim artifact (must be ignored)
        let mut brain_mask = Array3::<u8>::zeros((16, 16, 16));
        for z in 1..15 {
            for y in 1..15 {
                for x in 1..15 {
                    brain_mask[[x, y, z]] = 1;
                }
            }
        }
        // Create hypointense left-side focal lesion cavity (x in 3..7, y in 5..9, z in 5..9).
        for z in 5..9 {
            for y in 5..9 {
                for x in 3..7 {
                    t1[[x, y, z]] = 20.0;
                }
            }
        }

        let (_zmap, auto_mask, summary) = compute_hemispheric_asymmetry(
            t1.view(),
            None,
            Some(brain_mask.view()),
            [2.0, 2.0, 2.0],
            None,
            2.0,
        )
        .unwrap();
        assert!(summary.voxel_count >= 50);
        assert_eq!(summary.dominant_hemisphere, "Left");
        assert_eq!(auto_mask[[4, 6, 6]], 1);
        assert_eq!(auto_mask[[0, 7, 7]], 0);
        assert_eq!(auto_mask[[1, 7, 7]], 0);

        // Fallback path (brain_mask = None) must also ignore the outer rim artifact.
        let (_zmap2, auto_mask_fb, summary_fb) =
            compute_hemispheric_asymmetry(t1.view(), None, None, [2.0, 2.0, 2.0], None, 2.0)
                .unwrap();
        assert!(summary_fb.voxel_count >= 40);
        assert_eq!(auto_mask_fb[[0, 7, 7]], 0);
        assert_eq!(auto_mask_fb[[1, 7, 7]], 0);

        // Magic wand on blank mask should fill the 4x4x4 = 64 voxel lesion cavity.
        let mut wand_mask = Array3::<u8>::zeros((16, 16, 16));
        let added = magic_wand_3d(t1.view(), &mut wand_mask, [4, 6, 6], 5.0).unwrap();
        assert_eq!(added, 64);

        // Create an interior hole & a small 2-voxel island, then test fill_holes + remove_small_islands.
        wand_mask[[4, 6, 6]] = 0;
        let filled = fill_holes_3d(wand_mask.view());
        assert_eq!(filled[[4, 6, 6]], 1);

        let mut with_island = filled.clone();
        with_island[[14, 14, 14]] = 1;
        with_island[[14, 14, 13]] = 1;
        let cleaned = remove_small_islands_3d(with_island.view(), 10);
        assert_eq!(cleaned[[14, 14, 14]], 0);
        assert_eq!(cleaned[[4, 6, 6]], 1);

        // Brush paint/erase + dilation + tissue subtraction.
        let mut brush_mask = cleaned.clone();
        apply_spherical_brush(&mut brush_mask, [4, 6, 6], 1.0, true, Some(OrthoPlane::Axial)).unwrap();
        assert_eq!(brush_mask[[4, 6, 6]], 0);

        let dilated = dilate_mask_3d(cleaned.view(), 1);
        assert_eq!(dilated[[7, 6, 6]], 1); // 1 voxel rim outside x=3..7

        let wm = Array3::<u8>::from_elem((16, 16, 16), 1);
        let wm_safe = subtract_lesion_from_mask(wm.view(), cleaned.view(), 1).unwrap();
        assert_eq!(wm_safe[[4, 6, 6]], 0);
        assert_eq!(wm_safe[[7, 6, 6]], 0);
        assert_eq!(wm_safe[[12, 12, 12]], 1);

        // Render slice with lesion overlay and verify red dominance on masked pixels.
        let t1_4d = t1.clone().insert_axis(Axis(3));
        let rgba = render_ortho_slice_with_lesion_rgba(
            t1_4d.view(),
            Some(cleaned.view()),
            OrthoPlane::Axial,
            6,
            0,
            0.4,
        )
        .unwrap();
        // Axial flips Y: row = ny - 1 - y = 15 - 6 = 9, col = x = 4.
        let p_idx = (9 * 16 + 4) * 4;
        assert!(rgba.rgba[p_idx] > rgba.rgba[p_idx + 1]);

        // Round-trip save_mask_u8_nifti -> load_mask_u8 preserves exact voxel coordinates.
        let tmp_dir = std::env::temp_dir().join("ccs_fmri_mask_test");
        std::fs::create_dir_all(&tmp_dir).unwrap();
        let ref_path = tmp_dir.join("ref_t1.nii");
        let mask_path = tmp_dir.join("lesion_out.nii");
        WriterOptions::new(&ref_path).write_nifti(&t1).unwrap();
        save_mask_u8_nifti(cleaned.view(), &ref_path, &mask_path).unwrap();
        let reloaded = load_mask_u8(&mask_path).unwrap();
        assert_eq!(reloaded[[4, 6, 6]], 1);
        assert_eq!(reloaded[[14, 14, 14]], 0);
        let _ = std::fs::remove_dir_all(&tmp_dir);
    }

    #[test]
    fn test_scrub_segment_helpers() {
        let scrubbed = vec![0, 1, 2, 10, 11, 12, 13, 14, 30];
        assert_eq!(crate::api::max_contiguous_scrubbed(50, &scrubbed), 5);
        assert_eq!(crate::api::longest_clean_segment(50, &scrubbed), (31, 19));
        assert_eq!(crate::api::max_contiguous_scrubbed(20, &[]), 0);
        assert_eq!(crate::api::longest_clean_segment(20, &[]), (0, 20));
        assert_eq!(crate::api::longest_clean_segment(0, &scrubbed), (0, 0));
        assert_eq!(crate::api::max_contiguous_scrubbed(5, &[0, 1, 2, 3, 4]), 5);
        assert_eq!(crate::api::longest_clean_segment(5, &[0, 1, 2, 3, 4]), (0, 0));
    }

    #[test]
    fn test_lesion_aware_parcellation_nan_safe_denoise_graph_and_homotopic() {
        let nt = 40;
        let mut bold = Array4::<f32>::zeros((6, 4, 4, nt));
        let mut atlas = Array3::<i32>::zeros((6, 4, 4));
        let mut lesion = Array3::<u8>::zeros((6, 4, 4));

        // Parcel 1 (LH_Vis_1): 4 voxels, 3 damaged (75% > 50%) -> excluded as NaN.
        atlas[[0, 0, 0]] = 1;
        atlas[[0, 1, 0]] = 1;
        atlas[[0, 2, 0]] = 1;
        atlas[[0, 3, 0]] = 1;
        lesion[[0, 0, 0]] = 1;
        lesion[[0, 1, 0]] = 1;
        lesion[[0, 2, 0]] = 1;

        // Parcel 2 (LH_Motor_1): 4 voxels, 0% damaged.
        atlas[[1, 0, 0]] = 2;
        atlas[[1, 1, 0]] = 2;
        atlas[[1, 2, 0]] = 2;
        atlas[[1, 3, 0]] = 2;

        // Parcel 3 (RH_Vis_1): 2 voxels, 0% damaged.
        atlas[[4, 0, 0]] = 3;
        atlas[[4, 1, 0]] = 3;

        // Parcel 4 (RH_Motor_1): 2 voxels, 0% damaged.
        atlas[[5, 0, 0]] = 4;
        atlas[[5, 1, 0]] = 4;

        for t in 0..nt {
            let s1 = (2.0 * PI * 0.04 * (t as f64) * 2.0).sin() as f32;
            let s2 = (2.0 * PI * 0.05 * (t as f64) * 2.0).cos() as f32;
            for y in 0..4 {
                bold[[0, y, 0, t]] = 100.0;
                bold[[1, y, 0, t]] = s1 + 0.1 * s2;
            }
            for y in 0..2 {
                bold[[4, y, 0, t]] = s2;
                bold[[5, y, 0, t]] = s1 + 0.15 * s2;
            }
        }

        let parc = extract_roi_timeseries_lesion_aware(
            bold.view(),
            atlas.view(),
            Some(lesion.view()),
            [2.0, 2.0, 2.0],
            50.0,
        )
        .unwrap();
        assert_eq!(parc.roi_ids, vec![1, 2, 3, 4]);
        assert!(parc.excluded_mask[0]);
        assert!(!parc.excluded_mask[1]);
        assert!((parc.percent_damage[0] - 75.0).abs() < 1e-6);
        assert!(parc.timeseries[[0, 0]].is_nan());

        let clean = simultaneous_denoise(
            parc.timeseries.view(),
            None,
            2.0,
            Some(0.008),
            Some(0.09),
            &[],
            true,
        )
        .unwrap();
        assert!(clean[[0, 0]].is_nan());
        assert!(clean[[0, 1]].is_finite());

        let fc = static_fc_pearson(clean.view()).unwrap();
        assert!(fc[[0, 1]].is_nan());
        assert!(fc[[1, 3]].is_finite() && fc[[1, 3]] > 0.9);

        let graph = compute_nan_safe_graph_metrics(fc.view(), 0.0, Some(&[0, 0, 1, 1])).unwrap();
        assert_eq!(graph.n_excluded_nodes, 1);
        assert_eq!(graph.n_intact_nodes, 3);
        assert!(graph.global_efficiency > 0.0 && graph.global_efficiency.is_finite());

        let labels = vec![
            "7Networks_LH_Vis_1".to_string(),
            "7Networks_LH_Motor_1".to_string(),
            "7Networks_RH_Vis_1".to_string(),
            "7Networks_RH_Motor_1".to_string(),
        ];
        let (lh, rh) = detect_schaefer_hemispheres(&labels);
        assert_eq!(lh, vec![0, 1]);
        assert_eq!(rh, vec![2, 3]);
        let hl = compute_homotopic_and_laterality(fc.view(), &lh, &rh, "Left");
        assert_eq!(hl.n_homotopic_pairs, 1); // Only Motor pair is intact on both sides
        assert!(hl.mean_homotopic_fc > 0.9);

        let seed_r = lesion_network_mapping(bold.view(), lesion.view(), clean.view()).unwrap();
        assert!(seed_r[0].is_nan());
    }

    #[test]
    fn test_fc_carpet_rgba_and_csv_export() {
        use crate::api::{
            export_lesion_pipeline_outputs, render_carpet_rgba, render_fc_matrix_rgba,
        };

        let mut fc = Array2::<f64>::zeros((3, 3));
        fc[[0, 0]] = f64::NAN;
        fc[[1, 1]] = 1.0;
        fc[[1, 2]] = -0.8;
        fc[[2, 1]] = -0.8;
        fc[[2, 2]] = 1.0;
        let (sz, fc_rgba) = render_fc_matrix_rgba(fc.view());
        assert_eq!(sz, 3);
        assert_eq!(fc_rgba.len(), 3 * 3 * 4);
        assert_eq!(&fc_rgba[0..4], &[30, 41, 59, 255]); // NaN pixel

        let mut ts = Array2::<f64>::zeros((12, 3));
        for t in 0..12 {
            ts[[t, 0]] = f64::NAN;
            ts[[t, 1]] = (t as f64) * 0.5;
            ts[[t, 2]] = -(t as f64) * 0.5;
        }
        let (w, h, carpet_rgba) = render_carpet_rgba(ts.view());
        assert_eq!((w, h), (12, 3));
        assert_eq!(carpet_rgba.len(), 12 * 3 * 4);

        let out_dir = std::env::temp_dir().join("ccs_fmri_export_unit_test");
        let _ = std::fs::remove_dir_all(&out_dir);
        let summary_json = serde_json::json!({"n_rois": 3, "n_intact_rois": 2});
        export_lesion_pipeline_outputs(
            &out_dir,
            fc.view(),
            Some(fc.view()),
            None,
            None,
            ts.view(),
            &summary_json,
            "# Test Report\n",
        )
        .unwrap();
        assert!(out_dir.join("fc_matrix.csv").exists());
        assert!(out_dir.join("partial_fc_matrix.csv").exists());
        assert!(out_dir.join("denoised_timeseries.csv").exists());
        assert!(out_dir.join("biomarkers_summary.json").exists());
        assert!(out_dir.join("clinical_report.md").exists());
        let _ = std::fs::remove_dir_all(&out_dir);
    }

    #[test]
    fn test_gcmi_transfer_entropy_ledoit_wolf_and_dynamics() {
        use crate::dynamics::compute_sliding_dynamics;
        use crate::info_theory::{
            compute_fc_histogram, compute_gcmi_matrix, compute_partial_correlation_ledoit_wolf,
            compute_transfer_entropy_matrix, copnorm,
        };

        // Coupled nonlinear/lagged timeseries (nt = 240, 3 ROIs: 0 -> 1 causal lag 1, 2 = NaN)
        let nt = 240;
        let mut ts = Array2::<f64>::zeros((nt, 3));
        let mut x_prev = 0.0_f64;
        for t in 0..nt {
            let driver = (0.37 * (t as f64)).sin() + 0.5 * (0.91 * (t as f64)).cos();
            let y_val = 0.85 * x_prev + 0.1 * ((1.7 * t as f64).sin());
            ts[[t, 0]] = driver;
            ts[[t, 1]] = y_val;
            ts[[t, 2]] = f64::NAN;
            x_prev = driver;
        }

        let cn = copnorm(&ts.column(0).to_vec());
        let cn_mean = cn.iter().sum::<f64>() / (nt as f64);
        assert!(cn_mean.abs() < 1e-9);

        let gcmi = compute_gcmi_matrix(ts.view());
        assert_eq!(gcmi[[0, 0]], 0.0);
        assert!(gcmi[[0, 1]].is_finite() && gcmi[[0, 1]] > 0.0);
        assert!(gcmi[[0, 2]].is_nan());

        let te = compute_transfer_entropy_matrix(ts.view(), 1);
        assert!(te[[0, 1]] > te[[1, 0]], "Expected TE(0->1) > TE(1->0): {} vs {}", te[[0, 1]], te[[1, 0]]);
        assert!(te[[0, 2]].is_nan());

        let partial = compute_partial_correlation_ledoit_wolf(ts.view()).unwrap();
        assert!((partial[[0, 0]] - 1.0).abs() < 1e-6);
        assert!(partial[[0, 1]].is_finite());
        assert!(partial[[0, 2]].is_nan());

        let (hist, mean, sd) = compute_fc_histogram(partial.view(), 41);
        assert_eq!(hist.len(), 41);
        assert!(mean.is_finite() && sd.is_finite());

        // fMRIAnalysis.py 9 dynamics metrics
        let mut slow = Array2::<f64>::zeros((180, 2));
        let tr = 2.0_f64;
        for t in 0..180 {
            let sec = (t as f64) * tr;
            slow[[t, 0]] = (2.0 * PI * 0.03 * sec).sin() + 0.35 * (2.0 * PI * 0.06 * sec).cos();
            slow[[t, 1]] = f64::NAN;
        }
        let dyn_rows = compute_sliding_dynamics(slow.view(), tr, 60, 5, 0.01, 0.09).unwrap();
        assert_eq!(dyn_rows.len(), 2);
        assert!(dyn_rows[0].is_intact);
        assert!(!dyn_rows[1].is_intact);
        assert!(dyn_rows[0].acw0_mean > 0.0 && dyn_rows[0].acw0_mean.is_finite());
        assert!(dyn_rows[0].acw50_mean > 0.0 && dyn_rows[0].acw50_mean.is_finite());
        assert!(dyn_rows[0].auc_rect_mean.is_finite() && dyn_rows[0].auc_trap_mean.is_finite());
        assert!(dyn_rows[0].lzc_mean > 0.0 && dyn_rows[0].lzc_mean.is_finite());
        assert!(dyn_rows[0].med_f_mean >= 0.01 && dyn_rows[0].med_f_mean <= 0.09);
        assert!(dyn_rows[0].se_mean > 0.0 && dyn_rows[0].se_mean <= 1.0);
        assert!(dyn_rows[0].ple_mean.is_finite());
    }

    #[test]
    fn test_linear_interpolation_censoring_avoids_zero_plateaus() {
        use crate::denoise::{simultaneous_denoise_with_mode, CensorMode};

        let nt = 200;
        let tr = 2.0_f64;
        let mut ts = Array2::<f64>::zeros((nt, 2));
        for t in 0..nt {
            let sec = (t as f64) * tr;
            let sig = (2.0 * PI * 0.03 * sec).sin() + 0.4 * (2.0 * PI * 0.05 * sec).cos();
            ts[[t, 0]] = sig;
            ts[[t, 1]] = 0.8 * sig;
        }
        // Inject massive motion spikes across 20..50
        let scrub: Vec<usize> = (20..50).collect();
        for &idx in &scrub {
            ts[[idx, 0]] += 50.0;
            ts[[idx, 1]] += 50.0;
        }

        let res_spike = simultaneous_denoise_with_mode(
            ts.view(),
            None,
            tr,
            Some(0.008),
            Some(0.09),
            &scrub,
            CensorMode::Spike,
            false,
        )
        .unwrap();
        let res_interp = simultaneous_denoise_with_mode(
            ts.view(),
            None,
            tr,
            Some(0.008),
            Some(0.09),
            &scrub,
            CensorMode::Interpolate,
            true,
        )
        .unwrap();

        // Interpolation only keeps the *display* series continuous; censored frames carry no
        // information, so both modes must report the same residual DOF.
        assert_eq!(res_interp.dof_remaining, res_spike.dof_remaining);
        let interp_block_energy: f64 = scrub.iter().map(|&t| res_interp.clean_ts[[t, 0]].abs()).sum();
        assert!(interp_block_energy > 1.0, "Interpolate should keep continuous variation across censored spans");
    }

    #[test]
    fn test_graph_theory_ring_and_hub_metrics() {
        use crate::dynamics::one_way_anova_by_group;
        use crate::graph_theory::compute_full_graph_theory;

        // Star + connector graph (6 nodes: node 0 hub of module 0, node 5 excluded NaN)
        let mut mat = Array2::<f64>::zeros((6, 6));
        for i in 0..5 {
            mat[[i, i]] = 1.0;
        }
        let edges = [(0, 1, 0.9), (0, 2, 0.9), (0, 3, 0.9), (0, 4, 0.9), (1, 2, 0.5)];
        for &(u, v, w) in &edges {
            mat[[u, v]] = w;
            mat[[v, u]] = w;
        }
        for k in 0..6 {
            mat[[5, k]] = f64::NAN;
            mat[[k, 5]] = f64::NAN;
        }

        let communities = vec![0, 0, 0, 1, 1, 0];
        let gt = compute_full_graph_theory(mat.view(), &communities, 1.0, false).unwrap();
        assert_eq!(gt.n_intact_nodes, 5);
        assert_eq!(gt.n_excluded_nodes, 1);
        assert!(gt.global_efficiency > 0.0 && gt.global_efficiency <= 1.0);
        assert!(gt.assortativity < 0.0, "Star hub graph should be disassortative: {}", gt.assortativity);
        // Node 0 is bridge connecting module 0 and module 1
        assert!(gt.nodal[0].betweenness > gt.nodal[3].betweenness);
        assert!(gt.nodal[0].participation_coeff > 0.4);
        assert!(!gt.sweep.is_empty());

        let (f, p) = one_way_anova_by_group(&[10.0, 10.2, 10.1, 20.0, 20.2, 19.9], &[0, 0, 0, 1, 1, 1]);
        assert!(f > 100.0 && p < 0.001, "Expected strongly significant ANOVA: F={f}, p={p}");
    }

    #[test]
    fn test_te_net_asymmetry_sign() {
        use crate::api::{compute_net_te_out_minus_in, compute_te_net_asymmetry_matrix};

        let mut te = Array2::<f64>::zeros((3, 3));
        te[[0, 1]] = 0.25;
        te[[1, 0]] = 0.05;
        te[[2, 0]] = f64::NAN;
        te[[0, 2]] = f64::NAN;
        te[[2, 2]] = f64::NAN;

        let asym = compute_te_net_asymmetry_matrix(te.view());
        assert!((asym[[0, 1]] - 0.20).abs() < 1e-12);
        assert!((asym[[1, 0]] + 0.20).abs() < 1e-12);
        assert!(asym[[0, 2]].is_nan());

        let net_flow = compute_net_te_out_minus_in(&[0.0, 0.25, 0.05, 0.0], 2);
        assert!((net_flow[0] - 0.20_f32).abs() < 1e-6);
        assert!((net_flow[1] + 0.20_f32).abs() < 1e-6);
    }
}

#[cfg(test)]
mod validity_tests {
    //! Regression tests for the v0.5.0 validity fixes (external review, Nov 2026).
    use crate::connectivity::compute_nan_safe_graph_metrics;
    use crate::denoise::{simultaneous_denoise_with_mode, CensorMode};
    use crate::graph_theory::compute_full_graph_theory;
    use crate::info_theory::{compute_transfer_entropy_matrix, compute_transfer_entropy_matrix_masked};
    use ndarray::Array2;

    fn lcg(seed: &mut u64) -> f64 {
        *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((*seed >> 11) as f64) / ((1u64 << 53) as f64) - 0.5
    }

    /// Brute-force Newman Q over all node pairs for a dense weighted adjacency.
    fn brute_q(a: &Array2<f64>, comm: &[usize]) -> f64 {
        let n = a.nrows();
        let k: Vec<f64> = (0..n).map(|i| a.row(i).sum()).collect();
        let m2: f64 = k.iter().sum();
        let mut q = 0.0;
        for i in 0..n {
            for j in 0..n {
                if comm[i] == comm[j] {
                    q += a[[i, j]] - k[i] * k[j] / m2;
                }
            }
        }
        q / m2
    }

    #[test]
    fn modularity_matches_brute_force_definition() {
        let n = 12;
        let comm: Vec<usize> = (0..n).map(|i| i / 4).collect();
        let mut seed = 7_u64;
        let mut fc = Array2::<f64>::eye(n);
        for i in 0..n {
            for j in (i + 1)..n {
                let base = if comm[i] == comm[j] { 0.5 } else { 0.05 };
                let v = (base + 0.3 * lcg(&mut seed)).clamp(-0.9, 0.95);
                fc[[i, j]] = v;
                fc[[j, i]] = v;
            }
        }
        // full density, weighted, positive edges only
        let mut a = fc.mapv(|v| if v > 1e-12 { v } else { 0.0 });
        for i in 0..n {
            a[[i, i]] = 0.0;
        }
        let expected = brute_q(&a, &comm);
        let res = compute_full_graph_theory(fc.view(), &comm, 1.0, true).unwrap();
        assert!((res.modularity_q - expected).abs() < 1e-9, "{} vs {}", res.modularity_q, expected);
        let g = compute_nan_safe_graph_metrics(fc.view(), 0.0, Some(&comm)).unwrap();
        assert!((g.modularity_q.unwrap() - expected).abs() < 1e-9);
    }

    #[test]
    fn negative_correlations_are_not_edges() {
        let mut fc = Array2::<f64>::eye(4);
        for (i, j, v) in [(0, 1, -0.9), (2, 3, 0.4), (0, 2, 0.2)] {
            fc[[i, j]] = v;
            fc[[j, i]] = v;
        }
        let res = compute_full_graph_theory(fc.view(), &[0, 0, 1, 1], 1.0, false).unwrap();
        assert!(res.density <= 1.0);
        // only the two positive edges may survive
        assert!(res.n_edges <= 2, "n_edges={}", res.n_edges);
    }

    #[test]
    fn censored_frames_are_excluded_and_dof_counts_them() {
        let nt = 200;
        let mut seed = 3_u64;
        let ts = Array2::from_shape_fn((nt, 3), |_| lcg(&mut seed));
        let spikes = vec![10, 11, 12, 50, 150];
        let none = simultaneous_denoise_with_mode(ts.view(), None, 2.0, Some(0.01), None, &spikes, CensorMode::None, true).unwrap();
        let interp = simultaneous_denoise_with_mode(ts.view(), None, 2.0, Some(0.01), None, &spikes, CensorMode::Interpolate, true).unwrap();
        let spike = simultaneous_denoise_with_mode(ts.view(), None, 2.0, Some(0.01), None, &spikes, CensorMode::Spike, true).unwrap();
        assert_eq!(none.kept_rows.len(), nt);
        assert_eq!(interp.kept_rows.len(), nt - spikes.len());
        assert_eq!(spike.kept_rows.len(), nt - spikes.len());
        assert!(interp.kept_rows.iter().all(|r| !spikes.contains(r)));
        // censoring costs (at least) one DOF per censored frame, and interpolate/spike agree
        assert!(none.dof_remaining - interp.dof_remaining >= spikes.len());
        assert_eq!(interp.dof_remaining, spike.dof_remaining);
        assert_eq!(interp.kept_ts().nrows(), nt - spikes.len());
    }

    #[test]
    fn masked_te_equals_unmasked_when_all_valid_and_ignores_invalid_pairs() {
        let nt = 300;
        let mut seed = 11_u64;
        let mut ts = Array2::<f64>::zeros((nt, 2));
        for t in 1..nt {
            ts[[t, 0]] = lcg(&mut seed);
            ts[[t, 1]] = 0.8 * ts[[t - 1, 0]] + 0.3 * lcg(&mut seed);
        }
        let te = compute_transfer_entropy_matrix(ts.view(), 1);
        let all = vec![true; nt];
        let te_m = compute_transfer_entropy_matrix_masked(ts.view(), 1, Some(&all));
        assert!((te[[0, 1]] - te_m[[0, 1]]).abs() < 1e-12);
        assert!(te[[0, 1]] > te[[1, 0]]);
        // corrupt frames 100..120 and mask them: result must be close to the clean estimate
        let mut bad = ts.clone();
        let mut valid = vec![true; nt];
        for t in 100..120 {
            bad[[t, 1]] = 50.0;
            valid[t] = false;
        }
        let te_bad = compute_transfer_entropy_matrix_masked(bad.view(), 1, Some(&valid));
        assert!((te_bad[[0, 1]] - te[[0, 1]]).abs() < 0.15);
    }
}
