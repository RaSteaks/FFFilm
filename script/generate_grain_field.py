#!/usr/bin/env python3
"""Build the common two-scale grain, integrated over increasing pixel areas.

The grid is in film coordinates. At the GOLD 200 reference scale one cell
is 6 µm. These are shared texture assumptions, not measured crystal sizes.
"""

import argparse
from pathlib import Path
import plistlib

import numpy as np
from scipy.signal import resample


OUTPUT = Path(__file__).resolve().parents[1] / "FFFilm/FilmCamera/GrainField.plist"
SIDE = 512
FREQUENCY = np.fft.fftfreq(SIDE)
# The common model's 0.65 pixel blur at 8.93 µm/pixel includes a pixel
# footprint. Remove the reference box variance before integrating it again.
SIGMA = (24000 / 2688 / 6) * np.sqrt(0.65**2 - 1/12)
CLUSTER_VARIANCE = 0.15


def master_spectrum():
    rng = np.random.default_rng(0x464646)
    radius2 = FREQUENCY[:, None]**2 + FREQUENCY[None, :]**2

    def clouds(sigma):
        # A symmetric difference of counts gives zero-mean shot noise.
        counts = rng.poisson(1, (SIDE, SIDE, 3)) - rng.poisson(1, (SIDE, SIDE, 3))
        kernel = np.exp(-2 * np.pi**2 * sigma**2 * radius2)
        spectrum = np.fft.fft2(counts, axes=(0, 1)) * kernel[..., None]
        spectrum[0, 0] = 0
        return spectrum / np.sqrt(np.mean(abs(spectrum)**2, axis=(0, 1))) * SIDE

    fine = clouds(SIGMA)
    clusters = clouds(2.5 * SIGMA)
    return np.sqrt(1 - CLUSTER_VARIANCE) * fine + np.sqrt(CLUSTER_VARIANCE) * clusters


def level(spectrum, footprint):
    # One square pixel has a separable sinc transfer. Work from the same
    # continuous pattern at every size, never blur an already blurred mip.
    size = min(SIDE, 2 * round(1.5 * SIDE / max(1, footprint)))
    transfer = np.sinc(FREQUENCY * footprint)
    # Retain the first sidelobe. Compensate the bilinear reconstruction
    # tent inside the passband so coarse previews do not blur grain twice.
    freq = FREQUENCY * SIDE / size
    transfer[abs(freq) >= 0.5] = 0
    transfer /= np.maximum(np.sinc(freq)**2, 0.4)
    pixels = np.fft.ifft2(spectrum * np.outer(transfer, transfer)[..., None], axes=(0, 1)).real
    if size != SIDE:
        pixels = resample(resample(pixels, size, axis=0), size, axis=1)

    # Encode each mip separately to retain fluctuations even in thumbnails.
    # One periodic guard texel on every side lets the GPU interpolate across
    # a wrap. Sample location zero is the centre of the first inner texel.
    scale = 32 / pixels.std()
    packed = np.empty((size, size, 4), dtype=np.uint8)
    packed[..., :3] = np.clip(np.rint(128 + pixels * scale), 0, 255)
    packed[..., 3] = 255
    data = np.pad(packed, ((1, 1), (1, 1), (0, 0)), mode="wrap")

    # Mean squared bilinear sample over all phases. In one dimension the
    # integral of an interpolated pair squared is (a² + ab + b²) / 3.
    values = (packed[..., :3].astype(float) - 128) / scale
    energy = values
    for axis in (0, 1):
        energy = (4 * energy + np.roll(energy, 1, axis) + np.roll(energy, -1, axis)) / 6
    return {"side": size, "footprint": footprint, "amplitude": 1 / scale,
            "rms": float(np.sqrt(np.mean(values * energy))), "rgba": data.tobytes()}


def generate():
    spectrum = master_spectrum()
    widths = [0, *(1.5**i for i in range(1, 14))]
    return plistlib.dumps({"version": 1, "levels": [level(spectrum, w) for w in widths]},
                          fmt=plistlib.FMT_BINARY)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="verify the packed area averages")
    args = parser.parse_args()
    data = generate()
    if args.check:
        if data != OUTPUT.read_bytes():
            raise SystemExit(f"{OUTPUT.name} is stale or the generator environment differs.")
    else:
        OUTPUT.write_bytes(data)
