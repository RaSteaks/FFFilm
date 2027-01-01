"""Small offline invariants for the film reference tools. No user photography required."""

from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import numpy as np
import OpenImageIO as oiio

from film_spectra import OBSERVER, SOURCES, WHITE, camera_observer, candidates, moments, observer
from film_lighting import emitters, estimate, lamp_families
from film_sensitometry import CHARACTERISTIC, fuji400_material, measured_curves
from generate_camera_stocks import PROFILES, parameters
from gold200_negative import project_status_m
from measure_film_scans import exposure_offsets, measure


class FilmReferenceTests(unittest.TestCase):
    def test_sensor_conditioning_preserves_white_and_requires_measured_support(self):
        # A deliberately non-CIE sensor. The actual lens response and RGB →
        # XYZ transforms are inputs, never inferred from the model name.
        nm = np.arange(380, 781, 5)
        spec = dict(nm=nm, sensitivity=np.exp(-0.5 * ((nm[:, None] - [610, 535, 450]) / 40)**2),
                    xyzAD65=[np.diag(WHITE), np.diag(WHITE)])
        sensor = camera_observer(spec)
        for name in ('A', 'D65', 'FL11', 'LED-RGB1'):
            spd, cie = observer(name)
            matrix = sensor(spd)
            np.testing.assert_allclose(matrix.sum(0), WHITE, atol=1e-7)
            self.assertGreater(np.max(abs(matrix - cie)), 0.001)
        for invalid in (dict(nm=nm[:-1]), dict(sensitivity=np.ones((81, 3))),
                        dict(xyzAD65=[np.eye(3), np.zeros((3, 3))])):
            with self.assertRaises(ValueError):
                camera_observer(spec | invalid)

    def test_negative_characteristics_and_dye_support(self):
        for name in CHARACTERISTIC:
            settings = parameters(*PROFILES[name])
            if name == 'fuji400':
                fuji400_material(settings)
            data = settings.film.data
            curves = measured_curves(data, name)
            self.assertTrue(np.all(np.diff(curves, axis=0) >= 0), name)
            np.testing.assert_allclose(np.ptp(curves, axis=0), np.ptp(data.density_curves, axis=0))
            if name == 'fuji400':
                peaks = data.wavelengths[data.log_sensitivity.argmax(0)]
                np.testing.assert_array_equal(peaks, [655, 555, 475])
                lowest = data.base_density + np.minimum(0, data.channel_density) @ curves[-1]
                self.assertGreaterEqual(np.nanmin(lowest), -1e-8)
            if name == 'gold200':
                # Additional E-7022 points between the generator's knots.
                # Compare changes in Status M, not nominal CMY coefficients.
                cmy = np.stack([np.interp([-.9, .3], data.log_exposure, c) for c in curves.T], axis=1)
                density = cmy @ data.channel_density.T + data.base_density
                status = project_status_m(10**-density, data.wavelengths)
                np.testing.assert_allclose(status[1] - status[0], [.642, .674, .738], atol=.012)

    def test_led_families_and_unbounded_emission_conserve_colour(self):
        for sources in SOURCES:
            families = list(lamp_families(sources))
            self.assertEqual(len(families), 5)
            white = families[0][0] @ OBSERVER
            for family in families[2:]:
                self.assertGreaterEqual(len(family), 2)
                for spd in family:
                    self.assertGreaterEqual(spd.min(), 0)
                    np.testing.assert_allclose(spd @ OBSERVER, white, atol=1e-8)
            self.assertGreater(np.linalg.norm(families[2][0] - families[4][0]), 0.01)

        target = np.array([[0.22, 0.20, 0.12], [22., 20., 12.]])
        accepted = 0
        for radiance, weight in emitters(target):
            if weight.all():
                accepted += 1
                self.assertGreaterEqual(radiance.min(), 0)
                np.testing.assert_allclose(radiance @ OBSERVER, target, atol=1e-6)
                np.testing.assert_allclose(radiance[1], radiance[0] * 100)
        self.assertGreater(accepted, 1)

    def test_ev_uncertainty_and_print_response_are_record_specific(self):
        # Two equal centres in the green/blue records. Only red is ambiguous.
        base = np.full((1, 1, 3), 0.1)
        inputs = [(np.array([[r, 0.2, 0.2]]), np.ones(1), 1) for r in (0.04, 1.)]
        metric = np.diag([1., 100., 0.01])[None, None]
        change, second = estimate(inputs, base, metric)
        variance = second - change**2
        self.assertGreater(variance[0, 0, 0], 0.1)
        np.testing.assert_allclose(variance[..., 1:], 0, atol=1e-10)
        self.assertGreater(change[0, 0, 1], 0.35)
        self.assertGreater(change[0, 0, 1], change[0, 0, 2])
        self.assertGreater(change[0, 0, 2], change[0, 0, 0])

        # Two equally likely gains with the same relative spread in each
        # layer. A change of scale must multiply variance by its square.
        samples = [(np.array([[0.05, 0.1, 0.2]]) * factor, np.ones(1), 1)
                   for factor in (0.9, 1.1)]
        change, second = estimate(samples, base, np.eye(3)[None, None])
        variance = second - change**2
        np.testing.assert_allclose(variance, (1 + change)**2 * 0.1**2, rtol=5e-4)
        self.assertGreater(variance[0, 0, 2], 12 * variance[0, 0, 0])

        missing = [(np.ones((1, 3)), np.zeros(1), 1)]
        for moment in estimate(missing, base, metric):
            np.testing.assert_array_equal(moment, np.zeros_like(base))

    def test_metamers_obey_colour_and_energy_constraints(self):
        # The second target cannot be produced by any bounded surface.
        # A receptor peaked in the red can distinguish the first target's
        # metameric alternatives even with identical D65-adapted XYZ.
        target = np.array([[0.23, 0.19, 0.11], [2., 2., 2.]])
        for light in ('A', 'D65', 'LED-B3'):
            spd, view = observer(light)
            valid = []
            for reflectance, weight, _ in candidates(target, view):
                self.assertTrue(np.all((reflectance >= 0) & (reflectance <= 1)))
                self.assertEqual(weight[1], 0)
                if weight[0] > 0:
                    np.testing.assert_allclose(reflectance[0] @ view, target[0], atol=1e-6)
                    valid.append(reflectance[0])
            self.assertGreater(len(valid), 1)
            red = np.exp(-0.5 * ((np.linspace(380, 780, len(spd)) - 635) / 12)**2)
            self.assertGreater(np.ptp(valid @ (spd * red)), 1e-4)
            first, second, mass = moments(target, light, red[:, None])
            self.assertGreater(second[0, 0] * mass[0, 0], first[0, 0]**2)
            self.assertEqual(mass[1, 0], 0)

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
        np.testing.assert_allclose(project_status_m(transmission[:, 1:], nm[1:]), result, atol=1e-12)
        for missing in (410, 690, 700):
            keep = nm != missing
            with self.subTest(missing=missing), self.assertRaisesRegex(ValueError, "spectral support"):
                project_status_m(transmission[:, keep], nm[keep])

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
