#!/usr/bin/env python3
"""Bake the shared Apple Log 2 / Apple Gamut film database. See docs/film-camera.md.

Run from an isolated environment with spektrafilm at the revision below on PYTHONPATH.
No photo, library access or network request is required by this generator.
"""

import argparse
from pathlib import Path
import plistlib

import numpy as np
import colour
from colour.models import log_decoding_AppleLogProfile
from spektrafilm import init_params, simulate

REVISION = "3bb2c2d2801ff68b92019cf1dbcbb133d60832bc"
OUTPUT = Path(__file__).resolve().parents[1] / "FFFilm/FilmCamera/CameraStocksLog2.plist"
N = 49
BT2020 = colour.RGB_COLOURSPACES["ITU-R BT.2020"]
# Apple Log 2 white paper chromaticities, also published by OpenColorIO
# in src/OpenColorIO/transforms/builtins/AppleCameras.cpp. Both use D65.
APPLE_TO_XYZ = colour.normalised_primary_matrix(
    np.array([[0.725, 0.301], [0.221, 0.814], [0.068, -0.076]]), BT2020.whitepoint
)
APPLE_TO_2020 = BT2020.matrix_XYZ_to_RGB @ APPLE_TO_XYZ
P3 = colour.RGB_COLOURSPACES["Display P3"]
FUJI = "fujifilm_crystal_archive_typeii"
SLIDE = None
# These stocks have no matching measured profile at this upstream revision.
APPROXIMATIONS = ("fuji400", "cine50d", "cine400d", "cine800t", "triX400")
PROFILES = {
    "gold200": ("kodak_gold_200", "kodak_supra_endura"),
    "ultramax400": ("kodak_ultramax_400", "kodak_portra_endura"),
    "e100": ("kodak_ektachrome_100", SLIDE),
    "portra400": ("kodak_portra_400", "kodak_portra_endura"),
    "ektar100": ("kodak_ektar_100", "kodak_supra_endura"),
    "c200": ("fujifilm_c200", FUJI),
    # A representative US-made negative and Fuji paper. A shared DX marking
    # alone cannot establish that two products have identical sensitometry.
    "fuji400": ("kodak_ultramax_400", FUJI),
    "xtra400": ("fujifilm_xtra_400", FUJI),
    "provia100f": ("fujifilm_provia_100f", SLIDE),
    "cine50d": ("kodak_vision3_50d", "kodak_2383"),
    "cine400d": ("kodak_vision3_250d", "kodak_2383"),
    "cine800t": ("kodak_vision3_500t", "kodak_2383"),
}


def exposure_grid():
    # CIColorCube expects red to change fastest, followed by green and then blue.
    b, g, r = np.indices((N, N, N), dtype=float) / (N - 1)
    codes = np.stack((r, g, b), axis=-1).reshape(N * N, N, 3)
    # The black pedestal is not scene light. Preserve super-white reflections
    # up to the full Apple Log domain (about 12x diffuse white).
    return np.maximum(0, log_decoding_AppleLogProfile(codes))


def parameters(negative, paper):
    # The runtime requires a paper even for reversal film. scan_film bypasses it.
    params = init_params(negative, paper or "kodak_portra_endura")
    params.io.scan_film = paper is SLIDE
    params.io.input_color_space = BT2020.name
    params.io.input_cctf_decoding = False
    params.io.output_color_space = P3.name
    params.io.output_cctf_encoding = False
    params.debug.lut_mode = True
    return params


def silver_density(light):
    # Kodak F-4017 p.8, 400TX, D-76 large tank, 20 °C, 8 min.
    # The previous tool's sampled density data, without its RGB tone curves.
    samples = [.30, .31, .36, .45, .57, .71, .86, 1.01, 1.17, 1.34, 1.50, 1.65, 1.80, 1.93, 2.05]
    log_h = -1.44 + np.log10(np.maximum(light, 1e-10) / .18)
    return np.interp(log_h, -3.25 + .25 * np.arange(len(samples)), samples) - samples[0]


def grain_responses():
    """Estimate each layer's variance from the developed neutral exposure ramp."""
    # Collect film density before the paper and scanner affect the tones.
    light = np.maximum(0, log_decoding_AppleLogProfile(np.linspace(0, 1, 4096)))
    ramp = np.repeat(light[None, :, None], 3, axis=2)
    responses = {}
    for key, profile in PROFILES.items():
        params = parameters(*profile)
        params.taps.collect = "cmy_film"
        density = simulate(ramp, params)[0]
        curves = params.film.data.density_curves
        low = np.nanmin(curves, axis=0)
        high = np.nanmax(curves, axis=0)
        p = np.clip((density - low) / (high - low), 0, 1)
        # Binomial development noise peaks at half density. The three film
        # layers can reach that point at different exposures, including slides.
        envelope = 2 * np.sqrt(p * (1 - p))
        if not np.isfinite(envelope).all() or np.any(np.ptp(envelope, axis=0) == 0):
            raise ValueError(f"Invalid density response for {key}")
        responses[key] = envelope.astype("<f4").tobytes()
    p = silver_density(light) / 1.75
    silver = 2 * np.sqrt(p * (1 - p))
    responses["triX400"] = np.repeat(silver[:, None], 3, axis=1).astype("<f4").tobytes()
    return responses


def sample(grid):
    tables = {}
    for key, (stock, paper) in PROFILES.items():
        # Preserve the print or transparency scan. Both spaces use D65, so
        # only the linear RGB basis changes before 16-bit table quantization.
        rgb = simulate(grid, parameters(stock, paper))
        linear = colour.RGB_to_RGB(rgb, P3, BT2020)
        if not np.isfinite(linear).all():
            raise ValueError(f"Non-finite colour response for {key}")
        tables[key] = np.rint(np.clip(linear, 0, 1) * 65535).astype("<u2").tobytes()
    # Use the same spektrafilm print/scan stages with an achromatic
    # negative. The donor supplies print calibration, not film sensitometry.
    params = parameters("kodak_portra_400", "kodak_portra_endura")
    params.taps.inject = "cmy_film"
    density = silver_density(grid @ BT2020.matrix_RGB_to_XYZ[1])
    rgb = simulate(np.repeat(density[..., None], 3, axis=-1), params)
    gray = rgb @ P3.matrix_RGB_to_XYZ[1]
    if not np.isfinite(gray).all():
        raise ValueError("Invalid 400TX print response")
    values = np.rint(np.clip(gray, 0, 1) * 65535).astype("<u2")
    tables["triX400"] = np.repeat(values[..., None], 3, axis=-1).tobytes()
    return tables


def color_checker():
    chart = colour.CCS_COLOURCHECKERS["ColorChecker24 - After November 2014"]
    xyz = colour.xyY_to_XYZ(list(chart.data.values()))
    rgb = colour.XYZ_to_RGB(xyz, BT2020, illuminant=chart.illuminant, chromatic_adaptation_transform="Bradford")
    return np.maximum(rgb[None, :, :] * np.array([0.25, 1, 4])[:, None, None], 0)


def check_interpolation(tables):
    """Compare intermediate colours against the model, independent of any device."""
    from colour.models import log_encoding_AppleLogProfile
    from scipy.interpolate import interpn

    scene = color_checker()
    native = scene @ np.linalg.inv(APPLE_TO_2020).T
    codes = log_encoding_AppleLogProfile(native)
    axes = [np.linspace(0, 1, N)] * 3

    def lab(values):
        return colour.XYZ_to_Lab(colour.RGB_to_XYZ(values, BT2020), BT2020.whitepoint)

    for key, reference in sample(scene).items():
        table = np.frombuffer(tables[key], "<u2").reshape(N, N, N, 3) / 65535
        direct = np.frombuffer(reference, "<u2").reshape(scene.shape) / 65535
        # The app interpolates on the display curve, as FilmPhotoRenderer does.
        interpolated = P3.cctf_decoding(interpn(axes, P3.cctf_encoding(table), codes[..., ::-1]))
        delta = colour.delta_E(lab(direct), lab(interpolated), method="CIE 2000")
        if not np.isfinite(delta).all() or delta.max() >= 1:
            raise ValueError(f"Invalid interpolation for {key}")
        print(f"{key:16} ΔE00 mean {delta.mean():.4f}, p95 {np.percentile(delta, 95):.4f}, max {delta.max():.4f}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the packaged data and report interpolation error")
    args = parser.parse_args()
    # Preserve signed, out-of-BT.2020 channels through spectral projection.
    # Every source is normalized to Apple Gamut before this lookup at runtime.
    tables = sample(exposure_grid() @ APPLE_TO_2020.T)
    source = "Apple Log 2 / Apple Gamut"
    result = plistlib.dumps({"dimension": N, "revision": REVISION, "tables": tables,
                             "grain": grain_responses(),
                             "approximations": APPROXIMATIONS, "response": "print-or-slide-v1",
                             "input": source, "output": "Linear BT.2020 / Display P3 gamut"},
                            fmt=plistlib.FMT_BINARY)
    if args.check:
        if result != OUTPUT.read_bytes():
            raise SystemExit(f"{OUTPUT.name} is stale or the generator environment differs.")
        check_interpolation(tables)
    else:
        OUTPUT.write_bytes(result)


if __name__ == "__main__":
    main()
