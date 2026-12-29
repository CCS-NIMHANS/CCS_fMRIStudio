"""Checks of the preprocessing maths against known answers (no scans or downloads needed)."""

import ants
import numpy as np
import pytest
from scipy.spatial.transform import Rotation

from ccs_fmri_sidecar import preprocess as pp


@pytest.fixture
def rigid_transform(tmp_path):
    """Write a rigid transform (mm, radians) in the file format ANTs registration produces."""

    def write(name, trans=(0.0, 0.0, 0.0), rot=(0.0, 0.0, 0.0)):
        matrix = Rotation.from_euler("xyz", rot).as_matrix()
        tx = ants.create_ants_transform(
            transform_type="AffineTransform",
            dimension=3,
            parameters=np.concatenate([matrix.ravel(), trans]),
            fixed_parameters=np.zeros(3),
        )
        path = tmp_path / f"{name}.mat"
        ants.write_transform(tx, str(path))
        return [str(path)]

    return write


def test_framewise_displacement_follows_power_2012(rigid_transform):
    motion = [
        rigid_transform("t0"),
        rigid_transform("t1", trans=(0.1, -0.2, 0.3)),
        rigid_transform("t2", trans=(0.1, -0.2, 0.3), rot=(0.01, 0.0, -0.02)),
    ]
    conf = pp._confounds_from_motion(motion, None)

    # |0.1| + |-0.2| + |0.3| mm, then 50 mm * (0.01 + 0.02) rad; the first frame has no predecessor.
    np.testing.assert_allclose(conf["framewise_displacement"], [0.0, 0.6, 1.5], atol=1e-5)
    np.testing.assert_allclose(conf[["rot_x", "rot_y", "rot_z"]].iloc[2], [0.01, 0.0, -0.02], atol=1e-6)
    np.testing.assert_allclose(conf["trans_y_derivative1"], [0.0, -0.2, 0.0], atol=1e-6)


def test_failed_volumes_are_always_censored(rigid_transform):
    motion = [rigid_transform(f"t{i}") for i in range(4)]
    fd = pp._confounds_from_motion(motion, None, outlier_vols=[2])["framewise_displacement"]
    np.testing.assert_allclose(fd, [0.0, 0.0, 99.0, 0.0])


def test_implausible_motion_is_an_error(rigid_transform):
    with pytest.raises(pp.PreprocessingError, match="Implausible head motion"):
        pp._confounds_from_motion([rigid_transform("t0"), rigid_transform("t1", trans=(40.0, 0, 0))], None)


def test_slice_timing_correction_recovers_a_shifted_signal():
    tr, nt = 2.0, 120
    slice_times = [0.0, 0.5, 1.0, 1.5]
    t_ref = 0.75

    def signal(t):
        return 100.0 + 5.0 * np.sin(2 * np.pi * 0.03 * t) + 2.0 * np.cos(2 * np.pi * 0.05 * t)

    volumes = np.arange(nt) * tr
    data = np.zeros((3, 3, len(slice_times), nt), dtype=np.float32)
    for z, st in enumerate(slice_times):
        data[:, :, z, :] = signal(volumes + st)  # each slice samples the same signal at its own time

    out, info = pp._slice_timing_correct(ants.from_numpy(data), slice_times, tr)

    assert info["applied"] and info["reference_time_s"] == pytest.approx(t_ref)
    middle = slice(10, -10)  # the ends depend on padding
    expected = signal(volumes + t_ref)[middle]
    for z in range(len(slice_times)):
        before = np.abs(data[1, 1, z, middle] - expected).max()
        after = np.abs(out.numpy()[1, 1, z, middle] - expected).max()
        assert after < 0.1 < before


def test_slice_timing_is_skipped_when_it_does_not_match_the_scan():
    bold = ants.from_numpy(np.ones((3, 3, 4, 10), dtype=np.float32))
    out, info = pp._slice_timing_correct(bold, [0.0, 1.0], 2.0)
    assert not info["applied"]
    np.testing.assert_array_equal(out.numpy(), bold.numpy())


@pytest.mark.parametrize("bad_value", [0.0, 500.0, np.nan])
def test_corrupt_volumes_stop_the_run(bad_value):
    bold = np.full((4, 4, 4, 9), 100.0, dtype=np.float32)
    pp._check_volumes(bold)  # intact data pass
    bold[..., 5] = bad_value
    with pytest.raises(pp.PreprocessingError, match=r"first: \[5\]"):
        pp._check_volumes(bold)


@pytest.mark.parametrize("n, workers", [(1, 1), (24, 2), (25, 8), (450, 2)])
def test_every_volume_is_processed_once(n, workers):
    chunks = pp._chunks(n, workers)
    assert [k for chunk in chunks for k in chunk] == list(range(n))
    assert max(map(len, chunks)) <= 24
