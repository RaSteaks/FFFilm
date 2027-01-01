"""Offline conditional reflectance estimates for FFFilm V4.

A unit-sum XYZ chromaticity carries no absolute illuminance. Choose a common
scale for all candidates and restore the camera's light level after lookup.
The 2D grid uses D65 *before* glass, exposure and stock white adaptation.
"""
from functools import cache

import colour
import numpy as np
from colour.quality.cfi2017 import load_TCS_CIE2017
from scipy.interpolate import interpn
from spektrafilm.config import SPECTRAL_SHAPE, STANDARD_OBSERVER_CMFS
from spektrafilm.model.illuminants import standard_illuminant
from spektrafilm.utils.spectral_upsampling import _quad2tri, _tri2quad

from generate_camera_stocks import BT2020

SIZE = 64
# Brackets in reciprocal temperature. Each smooth source is paired with
# two different line/band spectra, not a diagnosis of the scene's lamp.
SOURCES = (('A', 'LED-B1', 'FL4'), ('BB4000', 'LED-B3', 'FL11'),
           ('D55', 'LED-B4', 'FL10'), ('D75', 'LED-B5', 'FL7'))
OBSERVER = STANDARD_OBSERVER_CMFS.values
WHITE = colour.xy_to_XYZ(BT2020.whitepoint)


def observer(light):
    """Linear observation of a diffuse reflector under the given source."""
    spd = np.maximum(standard_illuminant(light) if isinstance(light, str) else light, 0)
    spd /= spd @ OBSERVER[:, 1]
    xyz = spd[:, None] * OBSERVER
    adaptation = colour.adaptation.matrix_chromatic_adaptation_VonKries(
        xyz.sum(axis=0), WHITE, transform='CAT16')
    return spd, xyz @ adaptation.T


def camera_observer(calibration):
    """Effective linear RGB sensitivities and two white-balanced RGB → XYZ
    transforms, both measured for the same lens and RAW decoder. Row vectors.
    The matrices describe the decoder, they are not applied to its output.
    """
    q = np.asarray(calibration['sensitivity'], dtype=float)
    matrices = np.asarray(calibration['xyzAD65'], dtype=float)
    if (not np.array_equal(calibration['nm'], SPECTRAL_SHAPE.wavelengths) or
            q.shape != OBSERVER.shape or not np.isfinite(q).all() or np.min(q) < 0 or
            np.linalg.matrix_rank(q) != 3 or matrices.shape != (2, 3, 3) or
            not np.isfinite(matrices).all() or np.max(np.linalg.cond(matrices)) > 100 or
            not np.allclose(matrices.sum(axis=1), WHITE, atol=1e-4)):
        raise ValueError("Camera data must cover the working grid and preserve D65")

    def at_source(spd):
        xy = colour.XYZ_to_xy(spd @ OBSERVER)
        uv = xy * [4, 6] / (3 - 2 * xy[0] + 12 * xy[1])
        kelvin = colour.temperature.uv_to_CCT(uv, method='Robertson 1968')[0]
        warm = np.clip((1 / kelvin - 1 / 6504) / (1 / 2856 - 1 / 6504), 0, 1)
        matrix = warm * matrices[0] + (1 - warm) * matrices[1]
        projected = spd[:, None] * q
        if np.min(projected.sum(axis=0)) <= 0:
            raise ValueError("Camera calibration cannot observe this illuminant")
        return (projected / projected.sum(axis=0)) @ matrix

    return at_source


@cache
def priors():
    # The measured basis is regularised by smooth Gaussian processes. It
    # need not contain an example of the particular surface in the image.
    samples = load_TCS_CIE2017(SPECTRAL_SHAPE).values
    wavelengths = SPECTRAL_SHAPE.wavelengths
    distance = wavelengths[:, None] - wavelengths[None, :]
    smooth = [np.exp(-0.5 * (distance / width)**2) for width in (22., 45., 90.)]
    measured = (samples @ samples.T) / samples.shape[1]
    return samples.T, [measured + 0.001 * smooth[0], *smooth]


def bounded_projection(seed, target, observer, upper=1.):
    """Project onto the intersection of the XYZ plane and physical bounds.

    Solve r = clip(seed + A lambda, 0, upper). Only wavelengths still free
    contribute to the 3x3 Jacobian. Out-of-locus inputs can have no feasible
    reflector. Such cells receive zero weight, never a clipped approximation.
    """
    outer = np.einsum('ni,nj->nij', observer, observer).reshape(-1, 9)
    raw = seed.copy()
    values = np.clip(raw, 0, upper)
    for _ in range(10):
        residual = target - values @ observer
        active = np.max(abs(residual), axis=1) > 1e-8
        if not active.any():
            break
        x = raw[active]
        free = (x > 0) & (x < upper)
        jac = (free @ outer).reshape(-1, 3, 3)
        shift = np.linalg.solve(jac + 1e-8 * np.eye(3), residual[active, :, None])
        raw[active] += shift[..., 0] @ observer.T
        values[active] = np.clip(raw[active], 0, upper)
    return values


def candidates(target, a):
    """Distinct surface priors, all conditioned on the same tristimulus.

    The correction is a covariance-weighted right inverse of the observer.
    Paired modes of the conditional second moment represent metameric
    variation invisible to this observer even for a very smooth stimulus.
    """
    # Estimate the centre of the measured family from similar chromaticities.
    # Match power before averaging so dark samples are not downweighted.
    samples, kernels = priors()
    xyz = samples @ a

    def uv(t):
        # CIE 1976 u'v' for surface similarity, distinct from CIE 1960 Duv.
        return t[:, :2] * [4, 9] / (t @ np.array([1, 15, 3]))[:, None]

    dist2 = np.sum((uv(target)[:, None] - uv(xyz)[None, :])**2, axis=-1)
    weight = np.exp(-0.5 * (dist2 - dist2.min(axis=1, keepdims=True)) / 0.04**2)
    weight /= weight.sum(axis=1, keepdims=True)
    centre = (weight @ (samples / xyz.sum(axis=1, keepdims=True))) * target.sum(axis=1, keepdims=True)
    for i, cov in enumerate(kernels):
        project = np.linalg.solve(a.T @ cov @ a, a.T @ cov)
        if i == 0:
            mean = centre + (target - centre @ a) @ project
            proposals = [(mean, 2)]
            conditional = cov - cov @ a @ project
            variance, modes = np.linalg.eigh(conditional)
            for j in [-1, -2, -3]:
                offset = modes[:, j] * np.sqrt(3 * max(variance[j], 0))
                proposals.extend([(mean + offset, 1), (mean - offset, 1)])
        else:
            y = target[:, 1:2]
            proposals = [(y + (target - y * WHITE) @ project, 1)]
        for proposal, prior_weight in proposals:
            r = bounded_projection(proposal, target, a)
            valid = np.max(abs(r @ a - target), axis=1) < 1e-6
            # Large boundary corrections make a prior less plausible.
            distance = np.mean((r - proposal)**2, axis=1)
            yield r, valid * prior_weight / (1 + distance / 0.04**2), prior_weight


def grid():
    t = np.linspace(0, 1, SIZE)
    xy = _quad2tri(np.stack(np.meshgrid(t, t), axis=-1))
    # Choose one diffuse scale per chromaticity. At D65 the neutral is 18%.
    return np.dstack((xy, 1 - xy.sum(axis=-1))).reshape(-1, 3) * (0.18 / BT2020.whitepoint[1])


def moments(xyz, light, sensitivity):
    spd, a = observer(light)
    projection = spd[:, None] * sensitivity
    projection /= projection.sum(axis=0)
    first = np.zeros((len(xyz), projection.shape[1]))
    second = np.zeros_like(first)
    mass = np.zeros((len(xyz), 1))
    possible = 0
    for r, weight, prior_weight in candidates(xyz, a):
        possible += prior_weight
        exposure = r @ projection
        mass += weight[:, None]
        first += weight[:, None] * exposure
        second += weight[:, None] * exposure**2
    return first / possible, second / possible, mass / possible


def baseline(xyz, profile):
    """Replay V4's unfiltered white-balanced response at the same nodes."""
    matrix = np.array(profile['xyz']).reshape(3, 3)
    native = xyz @ BT2020.matrix_XYZ_to_RGB.T @ matrix.T
    power = native.sum(axis=1, keepdims=True)
    tc = _tri2quad(native[:, :2] / np.maximum(power, 1e-10))
    table = np.frombuffer(profile['exposure'], '<f2').reshape(192, 192, 4)[..., :3]
    return interpn([np.linspace(0, 1, 192)] * 2, table.astype(float), tc[:, ::-1]) * power


def response_atlases(profiles, sensitivities):
    """Solve for each source once, then integrate all emulsions together."""
    xyz = grid()
    indexes = np.flatnonzero((xyz > 0).all(axis=1))
    focus = xyz[indexes]
    sensitivity = np.hstack(sensitivities)
    old = np.hstack([baseline(focus, p) for p in profiles])
    planes = []
    for smooth, led, fluorescent in SOURCES:
        for group in [(smooth,), (led, fluorescent)]:
            outputs = [moments(focus, light, sensitivity) for light in group]
            total, square, mass = [sum(parts) for parts in zip(*outputs)]
            mean = total / np.maximum(mass, 1e-12)
            variance = np.maximum(0, square / np.maximum(mass, 1e-12) - mean**2)
            relative = (mean - old) / np.maximum(old, 1e-6)
            cv2 = variance / np.maximum(mean**2, 1e-12)
            # Limit shifts to ±35%. Constraint violations reduce the mass,
            # and 16% relative dispersion halves an individual layer's shift.
            # An infeasible node retains the unmodified V4 response.
            trust = mass / len(group)
            adjustment = trust * np.clip(relative, -0.35, 0.35) / (1 + cv2 / 0.16**2)
            delta = adjustment.reshape(len(focus), len(profiles), 3)
            uncertainty = cv2.reshape(delta.shape).mean(axis=-1)
            data = np.zeros((len(xyz), len(profiles), 4))
            data[indexes, :, :3] = delta
            # The fourth lane carries the within-source spread plus the
            # squared correction. Interpolating this moment lets Metal also
            # account for disagreement between illuminants and nearby nodes.
            data[indexes, :, 3] = np.minimum(1, uncertainty) + (delta**2).mean(axis=-1)
            planes.append(data)
    atlas = np.stack(planes).reshape(-1, SIZE, len(profiles), 4)
    if not np.isfinite(atlas).all():
        raise ValueError('Invalid spectral moments')
    return atlas.transpose(2, 0, 1, 3).astype('<f2')
