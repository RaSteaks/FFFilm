#!/usr/bin/env python3
"""Bake GOLD 200 layer exposure, DIR development and Supra Endura printing.

Use the same pinned spektrafilm environment as generate_camera_stocks.py.
Importing its colour definitions does not run its generator.
"""

import argparse
import hashlib
from importlib.resources import files
from pathlib import Path
import plistlib

import colour
import numpy as np
from spektrafilm.model.couplers import compute_density_curves_before_dir_couplers, compute_dir_couplers_matrix
from spektrafilm.runtime.params_builder import digest_params
from spektrafilm.runtime.pipeline import SimulationPipeline
from spektrafilm.runtime.topology import Tap

from generate_camera_stocks import APPLE_TO_2020, BT2020, N, P3, PROFILES, REVISION, parameters


OUTPUT = Path(__file__).resolve().parents[1] / "FFFilm/FilmCamera/Gold200Response.plist"
STOCK, DEFAULT_PAPER = PROFILES["gold200"]
PROFILE_SHA256 = "aa8a0c1c7851fface3752f968cdf6c6d74a26fc9756a4460d3155d2382506b7c"
LIGHT_MAX = 12.0
SHAPER_SCALE = 4000.0


def gold_pipeline(paper):
    # A different basis changes the meaning of archived CMY even when
    # the stock name did not change. Share this guard with offline replay.
    profile = files("spektrafilm.data.profiles").joinpath(STOCK + ".json")
    if hashlib.sha256(profile.read_bytes()).hexdigest() != PROFILE_SHA256:
        raise ValueError("Unexpected GOLD 200 profile. Use the pinned spektrafilm revision")
    return SimulationPipeline(digest_params(parameters(STOCK, paper)))


def rgb16(values):
    if values.shape != (N * N, N, 3) or not np.isfinite(values).all():
        raise ValueError("Invalid GOLD 200 cube shape or non-finite response")
    return np.rint(np.clip(values, 0, 1) * 65535).astype("<u2").tobytes()


def normalized_curve(values, d_max):
    samples = values / d_max
    if samples.shape != (256, 3) or not np.isfinite(samples).all() or np.any((samples < 0) | (samples > 1)):
        raise ValueError("Invalid GOLD 200 normalized development curve")
    return samples.astype("<f4").tobytes()


def generate():
    pipeline = gold_pipeline(DEFAULT_PAPER)
    data = pipeline.film.data
    # The runtime samples these two curves on the same uniform log10 exposure
    # axis. Inhibition operates on physical donor density before normalization.
    couplers = pipeline.film_render.dir_couplers
    if not pipeline.film.is_negative or not couplers.active or pipeline.film_render.density_curve_gamma != 1:
        raise ValueError("GOLD 200 requires active negative DIR development at unit gamma")
    if not np.allclose(data.log_exposure, np.linspace(-3, 4, 256), atol=1e-12, rtol=0):
        raise ValueError("Unexpected GOLD 200 log exposure axis")
    curves = data.density_curves
    donor = curves - np.nanmin(curves, axis=0)
    d_max = np.nanmax(donor, axis=0)
    if d_max.shape != (3,) or not np.isfinite(d_max).all() or np.any(d_max <= 0):
        raise ValueError("Invalid CMY density ranges")
    inhibition = compute_dir_couplers_matrix(couplers) * couplers.amount
    if inhibition.shape != (3, 3) or not np.isfinite(inhibition).all() or np.any(inhibition < 0):
        raise ValueError("Invalid GOLD 200 DIR inhibition matrix")
    receiver = compute_density_curves_before_dir_couplers(donor, data.log_exposure, inhibition, positive=False)

    # CIColorCube changes the first input fastest (red or cyan). Both
    # tables include the endpoints, with an independent uniform CMY grid.
    z, y, x = np.indices((N, N, N), dtype=float) / (N - 1)
    grid = np.stack((x, y, z), axis=-1).reshape(N * N, N, 3)
    # Undo log1p(4000 * normalizedLight) / log1p(4000). Preserve signed
    # components after projection into BT.2020 for spectral upsampling.
    light = (LIGHT_MAX / SHAPER_SCALE) * np.expm1(grid * np.log1p(SHAPER_SCALE))
    # Remove the log floor added by FilmingStage.expose. The square root
    # retains shadow precision. Decode by squaring before spatial filtering.
    log_e = pipeline.process(light @ APPLE_TO_2020.T, collect=Tap.LOG_E_FILM)
    raw = np.maximum(10.0 ** log_e - 1e-10, 0)
    layer_ceiling = raw.max(axis=(0, 1))
    if not np.isfinite(layer_ceiling).all() or np.any(layer_ceiling <= 0):
        raise ValueError("Invalid GOLD 200 layer exposure ceilings")
    exposure = rgb16(np.sqrt(raw / layer_ceiling))
    # The final grid node is neutral light at 12 times diffuse white.
    diffuse_white = raw[-1, -1, :] / layer_ceiling / LIGHT_MAX
    if not np.isfinite(diffuse_white).all() or np.any((diffuse_white <= 0) | (diffuse_white > 1)):
        raise ValueError("Invalid GOLD 200 diffuse white exposure")

    # Re-enter just before printing. No input transfer curve or second
    # negative development belongs in the print cube.
    p3 = pipeline.process(grid * d_max, inject=Tap.CMY_FILM)
    printed = rgb16(colour.RGB_to_RGB(p3, P3, BT2020))

    # Restrict the archive to the common support of C, M, Y and the film base.
    # Coefficients stay unscaled: actual CMY = normalized CMY * dMax.
    basis = np.column_stack((data.channel_density, data.base_density))
    valid = np.isfinite(basis).all(axis=1)
    wavelengths = data.wavelengths[valid]
    if not np.array_equal(wavelengths, np.arange(400, 701, 5)):
        raise ValueError("Unexpected GOLD 200 spectral coverage")
    spectral = basis[valid].astype("<f4")
    if spectral.shape != (len(wavelengths), 4) or not np.isfinite(spectral).all():
        raise ValueError("Invalid GOLD 200 spectral basis")

    return plistlib.dumps({
        "version": 2, "revision": REVISION, "stock": "gold200", "film": STOCK, "paper": DEFAULT_PAPER,
        "dimension": N, "input": "Linear Apple Gamut", "shaper": "log1p",
        "shaperScale": SHAPER_SCALE, "lightMax": LIGHT_MAX,
        "output": "Linear BT.2020 / Display P3 gamut", "dMax": d_max.tolist(),
        "exposure": exposure, "layerCeiling": layer_ceiling.tolist(), "diffuseWhite": diffuse_white.tolist(),
        "donor": normalized_curve(donor, d_max), "receiver": normalized_curve(receiver, d_max),
        "inhibition": inhibition.ravel().tolist(), "print": printed,
        "wavelengthStart": int(wavelengths[0]), "wavelengthStep": int(wavelengths[1] - wavelengths[0]),
        "wavelengthCount": len(wavelengths), "spectral": spectral.tobytes(),
    }, fmt=plistlib.FMT_BINARY)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="compare bytes without replacing the resource")
    args = parser.parse_args()
    result = generate()
    if args.check:
        if result != OUTPUT.read_bytes():
            raise SystemExit(f"{OUTPUT.name} is stale or the generator environment differs.")
    else:
        OUTPUT.write_bytes(result)
