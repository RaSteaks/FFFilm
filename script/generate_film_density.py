#!/usr/bin/env python3
"""Split development from printing/scanning and bake density-noise curves.

Use the pinned environment from generate_camera_stocks.py. The historical
combined tables and the GOLD 200 optical/chemical model are left untouched.
"""

import argparse
from pathlib import Path
import plistlib

import colour
import numpy as np
from colour.models import log_decoding_AppleLogProfile, log_encoding_AppleLogProfile
from scipy.interpolate import interpn
from scipy.ndimage import gaussian_filter1d
from spektrafilm.model.density_curves import interp_density_cmy_layers
from spektrafilm.runtime.params_builder import digest_params
from spektrafilm.runtime.params_schema import GrainParams
from spektrafilm.runtime.pipeline import SimulationPipeline
from spektrafilm.runtime.topology import Tap

from generate_camera_stocks import (APPLE_TO_2020, APPROXIMATIONS, BT2020, N, P3, PROFILES, REVISION,
                                    color_checker, exposure_grid, parameters, sample, silver_density)


OUTPUT = Path(__file__).resolve().parents[1] / "FFFilm/FilmCamera/FilmDensity.plist"
PRINT_SIZE = 33
SAMPLES = 4096
PITCH = 24000 / 2688  # µm per sample at the reference resolution


def deviation(film):
    """Analytic second moment of the upstream Poisson/binomial model.

    If the mean site count is n/s and development probability is p,
    thinning leaves a Poisson(np/s) count. Each developed site contributes
    Dmax*s/n, giving Dmax²*p*s/n. Sum the independent sublayer variances
    before taking the square root. Common particle parameters are priors.
    """
    grain = GrainParams()
    axis = np.linspace(0, 1, SAMPLES)
    if film is None:
        # A single silver record, without colour-specific sublayer data.
        variance = (axis * (1 - axis) * grain.particle_area_um2)[:, None]
        variance = np.repeat(variance, 3, axis=1)
    else:
        data = film.data
        curves = data.density_curves - np.nanmin(data.density_curves, axis=0)
        maximum = np.nanmax(curves, axis=0)
        layers = data.density_curves_layers
        peak = np.nanmax(layers, axis=0)
        fraction = peak / peak.sum(axis=0)
        fog = fraction * grain.density_min
        dyes = interp_density_cmy_layers(axis[None, :, None] * maximum, curves, layers,
                                         positive_film=film.is_positive)[0]
        p = np.clip((dyes + fog) / (peak + fog), 0, 1)
        area = grain.particle_area_um2 * np.outer(grain.particle_scale_layers, grain.particle_scale)
        variance = np.sum(((peak + fog) / maximum)**2 * area / fraction
                          * p * (1 - p * grain.uniformity), axis=1)

    # The reference blur is separable. Its 2D RMS gain equals the squared
    # norm of the 1D kernel. The app integrates other pixel footprints once.
    impulse = (np.arange(9) == 4).astype(float)
    gain = np.sum(gaussian_filter1d(impulse, grain.blur)**2)
    sigma = np.sqrt(variance) * gain / PITCH
    if not np.isfinite(sigma).all() or np.any(sigma.max(axis=0) <= 0):
        raise ValueError("Invalid density deviations")
    return sigma.astype("<f4").tobytes()


def rgb16(values):
    if not np.isfinite(values).all() or values.min() < -1e-6 or values.max() > 1.000001:
        raise ValueError("Unexpected normalized density or print gamut")
    return np.rint(np.clip(values, 0, 1) * 65535).astype("<u2").tobytes()


def generate():
    light = exposure_grid() @ APPLE_TO_2020.T
    z, y, x = np.indices((PRINT_SIZE,) * 3, dtype=float) / (PRINT_SIZE - 1)
    dyes = np.stack((x, y, z), axis=-1).reshape(-1, PRINT_SIZE, 3)
    stocks = {}
    sigma = {}
    for name, profile in PROFILES.items():
        pipe = SimulationPipeline(digest_params(parameters(*profile)))
        sigma[name] = deviation(pipe.film)
        if name == "gold200":
            continue  # Uses the existing layer exposures and spatial DIR.
        curves = pipe.film.data.density_curves
        maximum = np.nanmax(curves, axis=0) - np.nanmin(curves, axis=0)
        developed = pipe.process(light, collect=Tap.CMY_FILM)
        # The very same CMY normalization must be used on both sides of
        # the grain stage. Reversal film goes directly to transmission scan.
        printed = pipe.process(dyes * maximum, inject=Tap.CMY_FILM)
        stocks[name] = {"develop": rgb16(developed / maximum),
                        "print": rgb16(colour.RGB_to_RGB(printed, P3, BT2020))}

    # Equal silver exposure drives one density. Keep the existing TRI-X
    # print approximation, taking luminance before applying the display curve.
    axis = np.linspace(0, 1, SAMPLES)
    silver = silver_density(np.maximum(0, log_decoding_AppleLogProfile(axis))) / 1.75
    pipe = SimulationPipeline(digest_params(parameters(*PROFILES["portra400"])))
    print_rgb = pipe.process(np.repeat(axis[None, :, None] * 1.75, 3, axis=2), inject=Tap.CMY_FILM)
    gray = P3.cctf_encoding(print_rgb[0] @ P3.matrix_RGB_to_XYZ[1])
    stocks["triX400"] = {key: np.repeat(values[:, None], 3, axis=1).astype("<f4").tobytes()
                         for key, values in (("develop", silver), ("print", gray))}
    sigma["triX400"] = deviation(None)
    return {"version": 1, "revision": REVISION, "dimension": N, "printDimension": PRINT_SIZE,
            "input": "Apple Log 2 / Apple Gamut", "output": "Linear BT.2020 / Display P3 gamut",
            "stocks": stocks, "deviation": sigma, "approximations": APPROXIMATIONS}


def check_interpolation(result):
    # Compare the split response without grain to a direct run. This
    # checks axis order, paper/slide selection and normalization together.
    scene = color_checker()
    codes = log_encoding_AppleLogProfile(scene @ np.linalg.inv(APPLE_TO_2020).T)
    references = sample(scene)

    def lab(rgb):
        return colour.XYZ_to_Lab(colour.RGB_to_XYZ(rgb, BT2020), BT2020.whitepoint)

    def cube(data, size):
        return np.frombuffer(data, "<u2").reshape(size, size, size, 3) / 65535

    for name, pair in result["stocks"].items():
        if name == "triX400":
            light = log_encoding_AppleLogProfile(scene @ BT2020.matrix_RGB_to_XYZ[1])
            axis = np.linspace(0, 1, SAMPLES)
            density = np.interp(light, axis, np.frombuffer(pair["develop"], "<f4")[::3])
            encoded = np.interp(density, axis, np.frombuffer(pair["print"], "<f4")[::3])
            encoded = np.repeat(encoded[..., None], 3, axis=2)
        else:
            density = interpn([np.linspace(0, 1, N)] * 3, cube(pair["develop"], N), codes[..., ::-1])
            paper = P3.cctf_encoding(cube(pair["print"], PRINT_SIZE))
            encoded = interpn([np.linspace(0, 1, PRINT_SIZE)] * 3, paper, density[..., ::-1])
        direct = np.frombuffer(references[name], "<u2").reshape(scene.shape) / 65535
        delta = colour.delta_E(lab(direct), lab(P3.cctf_decoding(encoded)), method="CIE 2000")
        if not np.isfinite(delta).all() or delta.max() >= 1:
            raise ValueError(f"Invalid split interpolation for {name}")
        print(f"{name:16} ΔE00 mean {delta.mean():.4f}, max {delta.max():.4f}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="validate the packaged response and colour accuracy")
    args = parser.parse_args()
    result = generate()
    packed = plistlib.dumps(result, fmt=plistlib.FMT_BINARY)
    if args.check:
        if packed != OUTPUT.read_bytes():
            raise SystemExit(f"{OUTPUT.name} is stale or the generator environment differs.")
        check_interpolation(result)
    else:
        OUTPUT.write_bytes(packed)
