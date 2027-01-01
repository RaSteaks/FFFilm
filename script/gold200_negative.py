#!/usr/bin/env python3
"""Offline GOLD 200 negative model and separate print replay. See docs/gold200-negative.md."""

import argparse
import csv
from pathlib import Path

import colour
import numpy as np
from spektrafilm.model.develop import compute_density_spectral

from generate_camera_stocks import BT2020, FUJI, REVISION
from generate_gold200_response import DEFAULT_PAPER, PROFILE_SHA256, STOCK, gold_pipeline


PAPERS = (DEFAULT_PAPER, "kodak_portra_endura", FUJI)
STATUS_TABLE = Path(__file__).with_name("data") / "status-m-400-700.csv"
SAMPLES = ("gray18", "dark_skin_chip", "light_skin_chip", "metamer_a", "metamer_b")
LIGHTS = ("D55", "D65")
METHODS = ("spectrum", "rgb_fixed_d55", "rgb_white_balanced")
KEYS = ("method", "light", "sample", "relative_ev")


def project_status_m(transmission, wavelengths):
    """Estimate broad-band D from linear transmittance on the 10 nm product grid."""
    # Jan Lohse, MIT. Source, omitted red tail and scope are in docs/gold200-negative.md.
    table = np.loadtxt(STATUS_TABLE, delimiter=",", skiprows=1)
    weights = table[:, 1:]
    if (table.shape != (31, 4) or not np.array_equal(table[:, 0], np.arange(400, 701, 10))
            or not np.isfinite(weights).all() or np.any(weights < 0) or np.any(weights.sum(axis=0) <= 0)):
        raise ValueError("Invalid research Status M products")
    # Some dye profiles start at 405 nm. Only a wavelength with zero
    # response in *every* channel may be absent (400 nm in this table).
    # Never renormalize around an unmeasured, non-zero red tail.
    active = np.any(weights > 0, axis=1)
    grid = table[active, 0]
    weights = weights[active]
    indices = np.searchsorted(wavelengths, grid)
    if np.any(indices >= len(wavelengths)) or not np.array_equal(wavelengths[indices], grid):
        raise ValueError("Missing spectral support for the Status M estimate")
    # Products already include the measurement illuminant. Never apply the scene SPD again.
    return -np.log10(transmission[..., indices] @ (weights / weights.sum(axis=0)))


def metamer_pair(nm, observer, sensitivity):
    """Construct a smooth pair with equal tristimulus values under one illuminant."""
    # Remove everything the observer can see from the green layer's response
    # in a smooth basis. This is a stress case, not a measured reflectance.
    basis = np.exp(-0.5 * ((nm[:, None] - np.arange(400, 711, 20)) / 22.0) ** 2)
    visible = basis.T @ observer
    green = basis.T @ sensitivity[:, 1]
    residual = green - visible @ np.linalg.lstsq(visible, green, rcond=None)[0]
    delta = basis @ residual
    amplitude = np.max(np.abs(delta))
    if not np.isfinite(amplitude) or amplitude < 1e-12:
        raise ValueError("No independent green response in the chosen basis")
    delta *= 0.16 / amplitude
    pair = np.stack([0.18 + delta, 0.18 - delta])
    if np.max(np.abs((pair[0] - pair[1]) @ observer)) > 1e-9:
        raise ValueError("The synthetic D55 pair does not match in XYZ")
    return pair


def tap(pipeline, values, start, end):
    # LUT mode disables spatial and stochastic operations, so rows are independent.
    flat = np.array(values, dtype=float, copy=True).reshape(1, -1, 3)
    result = pipeline.process(flat, inject=start, collect=end)
    if not np.isfinite(result).all():
        raise ValueError(f"Non-finite response at {end}")
    return result.reshape(values.shape)


def negative_samples():
    """Return indexed, unprinted layer exposures and spectral densities for neutral and colour patches."""
    # The upstream API requires a paper at construction, even for pre-print taps.
    pipeline = gold_pipeline(DEFAULT_PAPER)
    film = pipeline.film
    data = film.data
    nm = data.wavelengths
    shape = colour.SpectralShape(380, 780, 5)
    if (film.info.reference_illuminant != "D55" or not np.array_equal(nm, shape.wavelengths)
            or not np.isfinite(data.log_sensitivity).all()
            or pipeline.camera.filter_uv[0] or pipeline.camera.filter_ir[0]):
        raise ValueError("Check the spectral grid, film reference and camera filters before changing profiles")
    observer = colour.MSDS_CMFS["CIE 1931 2 Degree Standard Observer"].copy().align(shape).values
    spd = np.stack([colour.SDS_ILLUMINANTS[k].copy().align(shape).values for k in LIGHTS])
    # Equal photometric exposure of a perfect diffuser. The uniform wavelength
    # step cancels. No per-illuminant layer balancing in the spectral path.
    spd /= (spd @ observer[:, 1])[:, None]
    sensitivity = np.power(10.0, data.log_sensitivity)
    d55 = spd[0, :, None]
    pair = metamer_pair(nm, d55 * observer, d55 * sensitivity)
    chart = colour.SDS_COLOURCHECKERS["ColorChecker N Ohta"]
    chips = [chart[name].copy().align(shape).values for name in ("dark skin", "light skin")]
    reflectance = np.vstack([np.full(len(nm), 0.18), *chips, pair])
    radiance = spd[:, None, :] * reflectance
    xyz = radiance @ observer
    whites = colour.XYZ_to_xy(spd @ observer)
    ev = np.arange(-24, 21) / 4.0
    exposure = np.exp2(ev[:, None])

    # Match the reference D55 18% neutral to this exact upstream RGB front end
    # once. These gains define relative log E and cannot recover lux seconds.
    neutral = tap(pipeline, np.full(3, 0.18), "rgb_in", "log_e_film")
    layer_light = radiance @ sensitivity
    if np.any(layer_light <= 0):
        raise ValueError("Layer exposures must be positive")
    direct = neutral + np.log10(layer_light / layer_light[0, 0])
    direct = direct[:, :, None, :] + ev[:, None] * np.log10(2.0)
    methods = [direct]
    for white in (np.broadcast_to(whites[0], whites.shape), whites):
        rgb = np.stack([colour.XYZ_to_RGB(patches, BT2020, illuminant=w,
                                         chromatic_adaptation_transform="Bradford")
                        for patches, w in zip(xyz, white)])
        methods.append(tap(pipeline, rgb[:, :, None, :] * exposure, "rgb_in", "log_e_film"))

    log_e = np.stack(methods)
    cmy = tap(pipeline, log_e, "log_e_film", "cmy_film")
    valid = np.isfinite(data.channel_density).all(axis=1) & np.isfinite(data.base_density)
    wavelengths = nm[valid]
    if not np.array_equal(wavelengths, np.arange(400, 701, 5)):
        raise ValueError("The common dye and base support has changed")
    # Keep the signed differential absorbances. The film base is added once.
    base = data.base_density[valid]
    density = compute_density_spectral(data.channel_density[valid], cmy.reshape(1, -1, 3),
                                       base_density=base).reshape(*cmy.shape[:-1], len(base))
    if not np.isfinite(density).all():
        raise ValueError("Non-finite film spectrum")
    transmission = 10.0 ** -density
    status = project_status_m(transmission, wavelengths)
    base_status = project_status_m(10.0 ** -base, wavelengths)
    return dict(stock=STOCK, revision=REVISION, profile_sha256=PROFILE_SHA256,
                methods=METHODS, lights=LIGHTS, samples=SAMPLES, ev=ev,
                scene_nm=nm, illuminants=spd, reflectances=reflectance, xyz=xyz, log_e=log_e, cmy=cmy,
                film_nm=wavelengths, base_density=base, density=density, transmission=transmission,
                status_m_estimate=status, base_status_m_estimate=base_status,
                net_status_m_estimate=status - base_status)


def write_table(path, data, columns, values):
    axes = [data[k] for k in ("methods", "lights", "samples", "ev")]
    with path.open("x", newline="", encoding="utf-8") as output:
        writer = csv.writer(output)
        writer.writerow((*KEYS, *columns))
        for index in np.ndindex(*(len(axis) for axis in axes)):
            labels = [axis[i] for axis, i in zip(axes, index)]
            writer.writerow((*labels, *values[index]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    expose = commands.add_parser("expose", help="create a new negative reference directory")
    expose.add_argument("directory", type=Path)
    replay = commands.add_parser("print", help="replay a saved negative through a selected paper")
    replay.add_argument("negative", type=Path)
    replay.add_argument("paper", choices=PAPERS)
    replay.add_argument("output", type=Path, help="new linear Display P3 CSV")
    args = parser.parse_args()
    if args.command == "expose":
        data = negative_samples()
        args.directory.mkdir(parents=True, exist_ok=False)
        np.savez_compressed(args.directory / "negative.npz", **data)
        columns = ("logE_r", "logE_g", "logE_b", "C", "M", "Y",
                   "M_est_r", "M_est_g", "M_est_b", "net_M_est_r", "net_M_est_g", "net_M_est_b")
        rows = [data[key] for key in ("log_e", "cmy", "status_m_estimate", "net_status_m_estimate")]
        write_table(args.directory / "negative.csv", data, columns, np.concatenate(rows, axis=-1))
        write_table(args.directory / "spectral-density.csv", data,
                    [f"D_{int(n)}nm" for n in data["film_nm"]], data["density"])
        return

    with np.load(args.negative, allow_pickle=False) as saved:
        if (saved["stock"].item() != STOCK or saved["revision"].item() != REVISION
                or saved["profile_sha256"].item() != PROFILE_SHA256):
            parser.error("Expected a GOLD 200 negative from this model revision")
        cmy = saved["cmy"]
        axes = tuple(len(saved[k]) for k in ("methods", "lights", "samples", "ev"))
        if cmy.shape != (*axes, 3) or not np.isfinite(cmy).all():
            parser.error("Invalid CMY or sample axes")
        pipeline = gold_pipeline(args.paper)
        rgb = tap(pipeline, cmy, "cmy_film", "rgb_out")
        write_table(args.output, saved, ("linear_p3_r", "linear_p3_g", "linear_p3_b"), rgb)


if __name__ == "__main__":
    main()
