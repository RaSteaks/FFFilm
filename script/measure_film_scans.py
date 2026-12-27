#!/usr/bin/env python3
"""Read explicit scene patches from an exposure bracket. See docs/gold200-negative.md."""

import argparse
import json
import math
from pathlib import Path

import colour
import numpy as np
import OpenImageIO as oiio


# Well below the resolution of an exposure record. Equivalent t/N² values
# can differ by several ulps after taking the two logarithms independently.
EV_TOLERANCE = 1e-9


def exposure_offsets(frames):
    """Increasing EV means more light on the film. Scanner EXIF is never used."""
    if not isinstance(frames, list) or not frames or not all(isinstance(f, dict) for f in frames):
        raise ValueError("Provide one or more frames")
    if all("ev" in f and "seconds" not in f and "aperture" not in f for f in frames):
        offsets = np.array([f["ev"] for f in frames], dtype=float)
    elif all("seconds" in f and "aperture" in f and "ev" not in f for f in frames):
        settings = np.array([[f["seconds"], f["aperture"]] for f in frames], dtype=float)
        if settings.shape != (len(frames), 2) or np.any(settings <= 0):
            raise ValueError("Use positive shutter times in seconds and positive f-numbers")
        log_settings = np.log2(settings)
        stops = log_settings[:, 0] - 2 * log_settings[:, 1]
        offsets = stops - stops[0]
    else:
        raise ValueError("Use ev for every frame or seconds and aperture for every frame")
    if offsets.shape != (len(frames),) or not np.isfinite(offsets).all():
        raise ValueError("Exposure records must be finite numbers")
    return offsets


def pixel_bounds(rect, spec):
    """Map normalized top-left display rectangles back to the encoded raster."""
    values = np.asarray(rect, dtype=float)
    if values.shape != (4,) or not np.isfinite(values).all():
        raise ValueError("Each region needs [left, top, width, height]")
    x, y, width, height = values
    right, bottom = x + width, y + height
    if min(x, y) < 0 or min(width, height) <= 0 or max(right, bottom) > 1:
        raise ValueError("Region is empty or outside the oriented image")
    orientation = spec.get_int_attribute("Orientation", 1)
    if not 1 <= orientation <= 8:
        raise ValueError("Invalid orientation metadata")
    if orientation >= 5:
        x, y, right, bottom = y, x, bottom, right
    if orientation in (2, 3, 7, 8):
        x, right = 1 - right, 1 - x
    if orientation in (3, 4, 6, 7):
        y, bottom = 1 - bottom, 1 - y
    # Round edges to the nearest pixel boundary. Reject sub-pixel selections.
    x0, x1 = (spec.x + round(v * spec.width) for v in (x, right))
    y0, y1 = (spec.y + round(v * spec.height) for v in (y, bottom))
    if x0 >= x1 or y0 >= y1:
        raise ValueError("Region contains no pixels at this resolution")
    return x0, y0, x1, y1


def measure_region(image, spec, rect, space):
    x0, y0, x1, y1 = pixel_bounds(rect, spec)
    count = (x1 - x0) * (y1 - y0)
    totals = np.zeros((5, 3))
    # Read only the chosen patches. A 16-bit roll scan may be hundreds of MB.
    for y in range(y0, y1, 64):
        roi = oiio.ROI(x0, x1, y, min(y + 64, y1), spec.z, spec.z + 1, 0, spec.nchannels)
        pixels = image.get_pixels(oiio.FLOAT, roi)
        if pixels is None or image.has_error:
            raise ValueError(image.geterror() or "Cannot decode the selected pixels")
        if spec.nchannels == 4 and not np.all(pixels[..., 3] == 1):
            raise ValueError("Choose an opaque patch")
        rgb = pixels[..., :3].reshape(-1, 3).astype(float)
        if not np.isfinite(rgb).all():
            raise ValueError("Patch contains non-finite values")
        totals[0] += rgb.sum(axis=0)
        totals[1] += np.square(rgb).sum(axis=0)
        totals[2] += np.count_nonzero(rgb <= 0, axis=0)
        totals[3] += np.count_nonzero(rgb >= 1, axis=0)
        if space is not None:
            totals[4] += space.cctf_decoding(rgb).sum(axis=0)

    mean, second, low, high, linear = totals / count
    result = dict(rect=rect, count=count, mean_rgb=mean.tolist(),
                  std_rgb=np.sqrt(np.maximum(second - mean**2, 0)).tolist(),
                  at_or_below_zero=low.tolist(), at_or_above_one=high.tolist())
    if space is not None:
        xyz = colour.RGB_to_XYZ(linear, space)
        result["output_lab_d65"] = colour.XYZ_to_Lab(xyz, space.whitepoint).tolist()
    return result


def add_scanner_density(regions, dark):
    # Average transmission over the patch before taking the logarithm. Each
    # reference belongs to this scan. The ratio cancels a fixed per-channel gain.
    base = regions["base"]
    denominator = np.asarray(base["mean_rgb"]) - dark
    if np.all(denominator <= 0):
        raise ValueError("Film base is not above the scanner dark level")
    for name, patch in regions.items():
        if name in ("base", "dark"):
            continue
        signal = np.asarray(patch["mean_rgb"]) - dark
        densities = []
        for channel, value in enumerate(signal):
            clipped = any(p[key][channel] > 0 for p in (patch, base)
                          for key in ("at_or_below_zero", "at_or_above_one"))
            if clipped or value <= 0 or denominator[channel] <= 0:
                densities.append(None)
            else:
                densities.append(-math.log10(value / denominator[channel]))
        patch["scanner_relative_density"] = densities


def exposure_changes(readings, regions, metric):
    """Keep repeat frames intact and compare the mean of valid values at each stop."""
    changes = []
    previous = None
    groups = []
    for reading in sorted(readings, key=lambda r: r["relative_ev"]):
        ev = reading["relative_ev"]
        # Compare to the first stop in each group to prevent chains of
        # near-equal records from merging genuinely separate exposures.
        if not groups or ev - groups[-1][0] > EV_TOLERANCE:
            groups.append((ev, []))
        groups[-1][1].append(reading)
    for ev, frames in groups:
        ids = [r["frame"] for r in frames]
        means = {}
        for name in regions:
            if name in ("base", "dark"):
                continue
            rows = [r["regions"][name][metric] for r in frames]
            means[name] = []
            for channel in zip(*rows):
                valid = [v for v in channel if v is not None]
                means[name].append(math.fsum(valid) / len(valid) if valid else None)
        if previous is not None:
            last_ev, last_ids, last_means = previous
            change = {}
            for name, row in means.items():
                change[name] = [(y - x) / (ev - last_ev) if x is not None and y is not None else None
                                for x, y in zip(last_means[name], row)]
            changes.append(dict(frames=[last_ids, ids], metric=metric, per_ev=change))
        previous = ev, ids, means
    return changes


def measure(manifest, folder):
    kind = manifest.get("kind")
    processing = manifest.get("processing", "unknown")
    if kind not in ("rendered", "negative", "linear-negative") or processing not in ("fixed", "auto", "unknown"):
        raise ValueError("Specify scan kind and whether processing is fixed, auto or unknown")
    space_name = manifest.get("output_space")
    if space_name is not None and (kind != "rendered" or space_name not in ("sRGB", "Display P3")):
        raise ValueError("Output colour spaces are only for confirmed sRGB or Display P3 positives")
    space = colour.RGB_COLOURSPACES[space_name] if space_name else None
    frames = manifest.get("frames")
    offsets = exposure_offsets(frames)
    regions = manifest.get("regions")
    if not isinstance(regions, dict) or not regions.keys() - {"base", "dark"}:
        raise ValueError("Provide named subject regions")
    dark_rgb = manifest.get("dark_rgb")
    if kind == "linear-negative":
        if processing != "fixed" or "base" not in regions or ("dark" in regions) == (dark_rgb is not None):
            raise ValueError("For linear negatives use fixed processing, base and exactly one of dark or dark_rgb")
        if dark_rgb is not None:
            dark_rgb = np.asarray(dark_rgb, dtype=float)
            if dark_rgb.shape != (3,) or not np.isfinite(dark_rgb).all() or np.any((dark_rgb < 0) | (dark_rgb >= 1)):
                raise ValueError("dark_rgb needs three normalized scanner levels in [0, 1)")
    elif dark_rgb is not None:
        raise ValueError("Only calibrated linear negatives accept a scanner dark level")

    readings = []
    for index, (frame, ev) in enumerate(zip(frames, offsets), start=1):
        overrides = frame.get("regions", {})
        if not isinstance(overrides, dict) or overrides.keys() - regions.keys():
            raise ValueError(f"Frame {index} can only reposition named regions")
        source = frame.get("path")
        if not isinstance(source, str) or not (folder / source).is_file():
            raise ValueError(f"Frame {index} needs a local image file")
        image = oiio.ImageBuf(str(folder / source))
        spec = image.nativespec()
        if image.has_error or not spec.width or not spec.height:
            raise ValueError(image.geterror() or f"Cannot open frame {index}")
        if tuple(spec.channelnames) not in (("R", "G", "B"), ("R", "G", "B", "A")):
            raise ValueError(f"Frame {index} needs an RGB image")
        if kind == "linear-negative" and image.file_format_name.lower() in ("jpeg", "heif"):
            raise ValueError("Use the original linear scan or change kind to negative for code values")
        samples = {name: measure_region(image, spec, rect, space) for name, rect in (regions | overrides).items()}
        if kind == "linear-negative":
            dark = dark_rgb if dark_rgb is not None else np.asarray(samples["dark"]["mean_rgb"])
            add_scanner_density(samples, dark)
        readings.append(dict(frame=index, relative_ev=float(ev), regions=samples,
                             channel_format=str(spec.format), color_tag=spec.get_string_attribute("oiio:ColorSpace"),
                             icc_description=spec.get_string_attribute("ICCProfile:description")))

    # Never compare different scan treatments as a sensitometric curve.
    differences = []
    if processing == "fixed":
        tags = {(r["color_tag"], r["icc_description"], r["channel_format"]) for r in readings}
        if len(tags) > 1:
            raise ValueError("Split different scan encodings into separate brackets")
        metric = "output_lab_d65" if space else "mean_rgb"
        if kind == "linear-negative":
            metric = "scanner_relative_density"
        differences = exposure_changes(readings, regions, metric)
    return dict(kind=kind, processing=processing, output_space=space_name,
                dark_rgb=dark_rgb.tolist() if dark_rgb is not None else None, frames=readings,
                adjacent_exposures=differences)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("manifest", type=Path, help="one JSON file per fixed scene and scan treatment")
    parser.add_argument("output", type=Path, help="new JSON report, without image data or paths")
    args = parser.parse_args()
    manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    if not isinstance(manifest, dict):
        parser.error("The manifest must be an object")
    report = measure(manifest, args.manifest.parent)
    encoded = json.dumps(report, indent=2, ensure_ascii=False, allow_nan=False)
    with args.output.open("x", encoding="utf-8") as output:
        output.write(encoded + "\n")


if __name__ == "__main__":
    main()
