"""Small offline invariants for the film reference tools. No user photography required."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
import OpenImageIO as oiio

from gold200_negative import project_status_m
from measure_film_scans import exposure_offsets, measure


class FilmReferenceTests(unittest.TestCase):
    def test_transmission_precedes_log_and_missing_wavelengths_are_rejected(self):
        nm = np.arange(400, 701, 5)
        transmission = np.ones((3, len(nm)))
        transmission[0] = 0.1
        transmission[1, nm >= 620] = 0.01
        transmission[2, nm == 640] = 0.01
        result = project_status_m(transmission, nm)
        np.testing.assert_allclose(result[0], [1, 1, 1], atol=1e-12)
        np.testing.assert_allclose(result[1], [2, 0, 0], atol=1e-12)
        # One opaque notch at the red peak leaves most of the passband open.
        # Averaging densities instead would give more than 0.7 D.
        self.assertTrue(0.18 < result[2, 0] < 0.21)
        with self.assertRaisesRegex(ValueError, "spectral support"):
            project_status_m(transmission[:, :-1], nm[:-1])

    def test_exposure_sign_and_incomplete_records(self):
        frames = [dict(seconds=1/250, aperture=4), dict(seconds=1/125, aperture=4),
                  dict(seconds=1/125, aperture=8)]
        np.testing.assert_allclose(exposure_offsets(frames), [0, 1, -1], atol=1e-12)
        with self.assertRaises(ValueError):
            exposure_offsets([frames[0], dict(ev=1)])

    def test_oriented_negative_averages_linear_signal_and_excludes_clipped_channels(self):
        pixels = np.full((4, 12, 3), 1000, dtype=np.uint16)
        pixels[:, 4:8] = 51000
        pixels[:, 8:, 0] = 65535
        pixels[::2, 8:, 1] = 11000
        # The right strip is displayed at the bottom after rotation.
        regions = dict(dark=[0, 0, 1, 1/3], base=[0, 1/3, 1, 1/3], gray=[0, 2/3, 1, 1/3])
        with TemporaryDirectory() as directory:
            path = Path(directory) / "rotated.tif"
            image = oiio.ImageBuf(pixels)
            image.specmod().attribute("Orientation", 6)
            self.assertTrue(image.write(str(path)), image.geterror())
            manifest = dict(kind="linear-negative", processing="fixed", regions=regions,
                            frames=[dict(path=path.name, ev=0)])
            result = measure(manifest, path.parent)
            red, green, blue = result["frames"][0]["regions"]["gray"]["scanner_relative_density"]
            self.assertIsNone(red)
            self.assertAlmostEqual(green, 1.0, places=5)
            self.assertIsNone(blue)
            with self.assertRaisesRegex(ValueError, "fixed processing"):
                measure(dict(manifest, processing="auto"), path.parent)

    def test_repeated_negatives_use_only_valid_densities_in_each_channel(self):
        # The repeats provide one valid red value, two green densities
        # (2 and 0) and no usable blue. A clipped channel cannot stand in for 0 D.
        samples = [(0, [5000, 500, 65535]), (1e-9, [65535, 50000, 0]), (1, [500, 500, 5000])]
        with TemporaryDirectory() as directory:
            frames = []
            for index, (ev, patch) in enumerate(samples):
                pixels = np.full((4, 8, 3), 50000, dtype=np.uint16)
                pixels[:, 4:] = patch
                image = oiio.ImageBuf(pixels)
                path = Path(directory) / f"negative-{index}.tif"
                self.assertTrue(image.write(str(path)), image.geterror())
                frames.append(dict(path=path.name, ev=ev))
            manifest = dict(kind="linear-negative", processing="fixed", dark_rgb=[0, 0, 0], frames=frames,
                            regions=dict(base=[0, 0, 0.5, 1], chip=[0.5, 0, 0.5, 1]))
            result = measure(manifest, Path(directory))
            change, = result["adjacent_exposures"]
            self.assertEqual(change["frames"], [[1, 2], [3]])
            self.assertEqual(change["metric"], "scanner_relative_density")
            red, green, blue = change["per_ev"]["chip"]
            self.assertAlmostEqual(red, 1.0, places=5)
            self.assertAlmostEqual(green, 1.0, places=5)
            self.assertIsNone(blue)

    def test_processed_photos_keep_repeats_and_do_not_infer_density(self):
        with TemporaryDirectory() as directory:
            frames = []
            for i, (ev, code) in enumerate([(1, 204), (0, 51), (0, 102)]):
                path = Path(directory) / f"frame-{i}.tif"
                image = oiio.ImageBuf(np.full((4, 4, 3), code, dtype=np.uint8))
                self.assertTrue(image.write(str(path)), image.geterror())
                frames.append(dict(path=path.name, ev=ev))
            data = dict(kind="rendered", regions=dict(chip=[0, 0, 1, 1]), frames=frames)
            report = measure(data, Path(directory))
            self.assertEqual(report["adjacent_exposures"], [])
            self.assertNotIn("scanner_relative_density", report["frames"][0]["regions"]["chip"])
            fixed = measure(dict(data, processing="fixed"), Path(directory))
            change, = fixed["adjacent_exposures"]
            self.assertEqual(change["frames"], [[2, 3], [1]])
            np.testing.assert_allclose(change["per_ev"]["chip"], [0.5] * 3, atol=1e-6)

            # The latter two records have identical t/N² but their log
            # offsets can be separated by ~1.8e-15 EV on a float64 path.
            for frame, t, f in zip(frames, (1/500, 1/1000, 1/250), (2.8, 2.8, 5.6)):
                del frame["ev"]
                frame.update(seconds=t, aperture=f)
            measured = measure(dict(data, processing="fixed"), Path(directory))
            change, = measured["adjacent_exposures"]
            self.assertCountEqual(change["frames"][0], [2, 3])
            self.assertEqual(change["frames"][1], [1])
            np.testing.assert_allclose(change["per_ev"]["chip"], [0.5] * 3, atol=1e-6)
            self.assertEqual(len(measured["frames"]), 3)


if __name__ == "__main__":
    unittest.main()
