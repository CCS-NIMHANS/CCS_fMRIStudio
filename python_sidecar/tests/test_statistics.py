"""Checks of the group statistics, lesion summary and template lookup."""

import numpy as np
import pandas as pd
import pytest
from scipy import stats

from ccs_fmri_sidecar import tf_templates
from ccs_fmri_sidecar.group_lmm import run_group_lmm
from ccs_fmri_sidecar.lesion_segment import _remove_small_islands, _summarize_lesion
from ccs_fmri_sidecar.nilearn_stats import _extract_subject_key, _fast_edgewise_t, _nbs_max_component_edges
from ccs_fmri_sidecar.pub_figures import _match_pairs


@pytest.mark.parametrize("paired", [True, False])
def test_edgewise_t_matches_scipy_with_missing_regions(paired):
    rng = np.random.default_rng(0)
    a = rng.normal(size=(8, 30))
    b = rng.normal(0.4, 1.0, size=(8 if paired else 11, 30))
    a[2, 5] = b[6, 9] = np.nan  # lesion-excluded edges

    t, p = _fast_edgewise_t(a, b, paired)

    test = stats.ttest_rel if paired else stats.ttest_ind
    expected = test(b, a, axis=0, nan_policy="omit")  # positive t means group B is larger
    np.testing.assert_allclose(t, np.asarray(expected.statistic), rtol=1e-9)
    np.testing.assert_allclose(p, np.asarray(expected.pvalue), rtol=1e-9)


def test_nbs_counts_edges_of_the_largest_component():
    iu, ju = np.triu_indices(6, k=1)
    strong = {(0, 1), (1, 2), (0, 2), (4, 5)}
    t = np.array([-5.0 if (i, j) in strong else 0.1 for i, j in zip(iu, ju)])
    assert _nbs_max_component_edges(t, iu, ju, 6, 2.5) == 3
    assert _nbs_max_component_edges(t, iu, ju, 6, 10.0) == 0


@pytest.mark.parametrize(
    "path, subject",
    [
        ("/study/Patient_01/pre", "Patient_01"),
        (r"C:\study\Patient_01\post", "Patient_01"),
        ("sub-07_ses-02", "sub-07"),
    ],
)
def test_subject_is_recognised_across_sessions(path, subject):
    assert _extract_subject_key(pd.Series({"id": path})) == subject


def test_paired_groups_are_matched_by_subject_not_row_order():
    pre = pd.DataFrame({"subject": ["s1", "s2", "s3"], "value": [1, 2, 3]})
    post = pd.DataFrame({"subject": ["s3", "s1"], "value": [30, 10]})
    a, b, unmatched = _match_pairs(pre, post)
    assert a["value"].tolist() == [1, 3]
    assert b["value"].tolist() == [10, 30]
    assert unmatched == ["s2"]

    with pytest.raises(SystemExit, match="duplicates"):
        _match_pairs(pd.concat([pre, pre]), post)


def test_mixed_model_recovers_a_known_effect_and_drops_excluded_regions(tmp_path):
    rng = np.random.default_rng(1)
    rows = [
        {"subject_id": s, "session": x, "fc": 0.2 + offset + 0.5 * x + rng.normal(0, 0.05)}
        for s, offset in enumerate(rng.normal(0, 0.3, 20))
        for x in (0, 1)
        for _ in range(4)
    ]
    df = pd.DataFrame(rows)
    df.loc[[0, 50], "fc"] = np.nan
    path = tmp_path / "data.csv"
    df.to_csv(path, index=False)

    summary = run_group_lmm(path, "fc ~ session")

    assert summary["n_rows_dropped_nan"] == 2 and summary["n_groups"] == 20
    effect = {r["term"]: r["estimate"] for r in summary["fixed_effects"]}["session"]
    assert effect == pytest.approx(0.5, abs=0.03)


def test_lesion_volume_and_side():
    mask = np.zeros((10, 10, 10), dtype=np.uint8)
    mask[1:3, 4:6, 4:6] = 1  # 8 voxels of 2 x 2 x 2 mm
    affine = np.diag([2.0, 2.0, 2.0, 1.0])
    affine[0, 3] = -9.0  # x < 0 is the left hemisphere (RAS)
    summary = _summarize_lesion(mask, affine, (2.0, 2.0, 2.0))
    assert summary["volume_ml"] == pytest.approx(0.064)
    assert summary["dominant_hemisphere"] == "Left"

    affine[0] = [-2.0, 0.0, 0.0, 9.0]  # same voxels in an image stored right-to-left
    assert _summarize_lesion(mask, affine, (2.0, 2.0, 2.0))["dominant_hemisphere"] == "Right"


def test_small_islands_are_removed():
    mask = np.zeros((12, 12, 12), dtype=np.uint8)
    mask[1:4, 1:4, 1:4] = 1
    mask[9, 9, 9] = 1
    cleaned = _remove_small_islands(mask, min_voxels=10)
    assert cleaned.sum() == 27 and cleaned[9, 9, 9] == 0


def test_bundled_template_works_offline(monkeypatch):
    def no_network(*args, **kwargs):
        raise AssertionError("the bundled template must not be downloaded")

    monkeypatch.setattr(tf_templates.urllib.request, "urlopen", no_network)
    files = tf_templates.standard_space_files(tf_templates.BUNDLED_SPACE)
    assert all(p.is_file() for p in files.values())
    atlas, labels = tf_templates.bundled_schaefer400()
    assert atlas.is_file() and len(labels) == 401
