"""Narrow-source response data for V4. All spectral and print solves run offline."""
import colour
import numpy as np
from scipy.interpolate import interpn
from spektrafilm.config import SPECTRAL_SHAPE

from film_spectra import OBSERVER, SIZE, SOURCES, baseline, bounded_projection, candidates, grid, observer
from generate_camera_stocks import BT2020, N

# Centre wavelength and FWHM in nm. These deliberately span several emitter
# designs. No measured spectrum from a particular phone or test lamp is used.
RGB_PEAKS = (
    ((615, 20), (525, 35), (450, 20)),
    ((625, 18), (530, 32), (455, 22)),
    ((630, 22), (535, 35), (465, 24)),
    ((640, 22), (520, 28), (460, 18)),
)
EXTRA_PEAKS = ((490, 25), (560, 42), (590, 20))


def primaries(peaks):
    centre, width = np.asarray(peaks).T
    distance = (SPECTRAL_SHAPE.wavelengths[None, :] - centre[:, None]) / width[:, None]
    spectrum = np.exp(-4 * np.log(2) * distance**2)
    return spectrum / (spectrum @ OBSERVER[:, 1])[:, None]


def lamp_families(sources):
    """Five families per temperature. Fit the white with nonnegative drives.

    Add optical powers *before* solving for a single common surface. The
    fourth channel and cyan/lime/amber channels use fractions of white Y.
    """
    smooth, phosphor, fluorescent = sources
    daylight = observer(smooth)[0]
    white = observer(phosphor)[0]
    lines = observer(fluorescent)[0]
    yield [daylight]
    yield [white, lines, 0.5 * (daylight + lines)]
    extra = primaries(EXTRA_PEAKS)
    target = daylight @ OBSERVER
    # The order is shared with the continuous family axis in Metal.
    for fill in (0.44 * white, 0.12 * extra.sum(axis=0), np.zeros_like(white)):
        group = []
        for peaks in RGB_PEAKS:
            basis = primaries(peaks)
            drives = np.linalg.solve((basis @ OBSERVER).T, target - fill @ OBSERVER)
            if np.min(drives) >= 0:
                group.append(drives @ basis + fill)
        if not group:
            raise ValueError(f'No valid LED mixture for {smooth}')
        yield group


def emitter_designs():
    # Orthogonal combinations cover every pair of peak choices once in
    # each bank. The extended bank includes deeper red, cyan and violet.
    extended = (((610, 15), (625, 20), (640, 14), (655, 12)),
                ((505, 18), (520, 32), (535, 24), (550, 15)),
                ((435, 16), (452, 18), (467, 20), (480, 16)))
    for (reds, greens, blues), prior in ((zip(*RGB_PEAKS), 2), (extended, 1)):
        for i, red in enumerate(reds):
            for j, green in enumerate(greens):
                yield (red, green, blues[(i + j) % len(blues)]), prior
    for peaks in (((660, 16), (530, 18), (440, 15)), ((632, 16), (495, 19), (455, 18)),
                  ((630, 19), (588, 17), (466, 22)), ((593, 20), (535, 22), (450, 17))):
        yield peaks, 1


def emitters(xyz):
    """Match emitted radiance directly. Only the drives must be nonnegative."""
    for peaks, prior in emitter_designs():
        basis = primaries(peaks)
        drives = xyz @ np.linalg.inv(basis @ OBSERVER)
        radiance = np.maximum(drives, 0) @ basis
        valid = np.max(np.abs(radiance @ OBSERVER - xyz), axis=1) < 1e-6
        yield radiance, valid * prior
    # Near the spectral locus a single line can lie outside every RGB
    # triangle. Nonnegative projections let the spectrum narrow there,
    # without imposing a reflectance ceiling on emission.
    for source in ('D65', 'A', 'LED-B3'):
        seed = observer(source)[0] * xyz[:, 1:2]
        radiance = bounded_projection(seed, xyz, OBSERVER, upper=np.inf)
        valid = np.max(np.abs(radiance @ OBSERVER - xyz), axis=1) < 1e-6
        yield radiance, valid.astype(float)


def surface_inputs(xyz, spectra, sensitivity, camera=None):
    for spectrum in spectra:
        spd, response = observer(spectrum)
        if camera is not None:
            # Constrain the reflectance by what this lens and decoder
            # actually report. Film integration still uses the original SPD.
            response = camera(spd)
        film = spd[:, None] * sensitivity
        film /= film.sum(axis=0)
        for reflectance, weight, prior in candidates(xyz, response):
            yield reflectance @ film, weight / len(spectra), prior / len(spectra)


def emission_inputs(xyz, sensitivity):
    # Reference unit energy to a D65 diffuser, independent of the lamp's hue.
    white = observer('D65')[0] @ sensitivity
    for radiance, weight in emitters(xyz):
        yield (radiance @ sensitivity) / white, weight, 1


def _lookup(table, values):
    return interpn([np.linspace(0, 1, len(table))] * 3, table, np.clip(values[..., ::-1], 0, 1))


def viewed_light(rgb, view):
    """Use the same signed address shaper and trilinear lookup as filmView."""
    q = np.where(rgb > 1, 1 + np.log2(np.maximum(1, rgb)) / 12,
                 np.where(rgb >= 0, np.cbrt(rgb), -np.sqrt(np.maximum(-rgb / 2, 0))))
    return _lookup(view, (6 * q + 1) / 8)


def view_lab(profile, relative, view):
    """Uniform exposure to viewed Lab via actual DIR, print and DRT nodes."""
    def curve(key, values):
        table = np.frombuffer(profile[key], '<f4').reshape(-1, 3)
        axis = np.linspace(0, 1, len(table))
        return np.stack([np.interp(values[..., i], axis, table[:, i]) for i in range(3)], axis=-1)

    log = (np.log10(np.maximum(relative, 1e-10)) + profile['logWhite'] + 3) / 7
    if 'donor' in profile:
        donor = curve('donor', log)
        dyes = curve('receiver', log - donor @ np.reshape(profile['inhibition'], (3, 3)))
        paper = np.frombuffer(profile['print'], '<f2').reshape(N, N, N, 4)[..., :3]
        rgb = _lookup(paper, dyes)
    else:
        rgb = curve('print', curve('receiver', log))
    display = viewed_light(rgb, view)
    return colour.XYZ_to_Lab(display @ BT2020.matrix_RGB_to_XYZ.T, BT2020.whitepoint)


def print_metric(profile, relative, view):
    """Local squared perceptual cost per EV, averaged over three exposures."""
    step = 0.125
    shifts = np.eye(3) if 'donor' in profile else np.ones((1, 3))
    powers = np.exp2(np.arange(-2., 3., 2)[:, None, None] +
                     np.array([-step, step])[:, None, None, None] * shifts)
    low, high = view_lab(profile, relative[:, None, None, :] * powers[:, None, ...], view)
    d = high - low
    # Retain the Lab derivative's direction and scale its length by the
    # central CIEDE2000 difference. J^T J also models cross-layer coupling.
    derivative = colour.delta_E(low, high, method='CIE 2000') / (2 * step)
    jac = d * (derivative / np.maximum(1e-8, np.linalg.norm(d, axis=-1)))[..., None]
    metric = (jac @ jac.swapaxes(-1, -2)).mean(axis=1)
    if 'donor' not in profile:
        metric = metric * np.eye(3)
    return metric


def estimate(inputs, base, metric, *, emission=False):
    """Robust EV mean, full covariance and layer-specific bounded update."""
    # Each stock has three adjacent records. Do not interpret a numerical
    # zero in a weak record as an infinite number of stops.
    ratios, weights = [], []
    possible = 0
    floor = 1e-5
    for exposure, weight, prior in inputs:
        ratios.append(np.log2((exposure.reshape(base.shape) + floor) / (base + floor)))
        weights.append(weight[:, None, None])
        possible += prior
    x = np.stack(ratios)
    w = np.stack(weights)
    mass = w.sum(axis=0)
    if emission:
        # An RGB fixture has one set of dies. Out-of-triangle designs
        # are inapplicable. Require four effective independent fits for
        # full weight so one exotic solution cannot dominate a weak layer.
        count = mass**2 / np.maximum((w**2).sum(axis=0), 1e-12)
        support = np.minimum(count / 4, 1)
    else:
        support = np.minimum(mass / possible, 1)
    probability = w / np.maximum(mass, 1e-12)
    mu = (probability * x).sum(axis=0)
    # Two Huber steps bound the influence of extreme dark-channel outliers.
    for _ in range(2):
        robust = w / np.maximum(1, abs(x - mu) / 0.5)
        mu = (robust * x).sum(axis=0) / np.maximum(robust.sum(axis=0), 1e-12)
    # Keep the tails in the uncertainty even when they lost weight in the
    # location estimate. This covariance is positive semidefinite.
    centred = (x - mu) * np.sqrt(probability)
    cov = np.einsum('knsi,knsj->nsij', centred, centred)
    var = np.diagonal(cov, axis1=-2, axis2=-1)
    trace = np.trace(metric, axis1=-2, axis2=-1)[..., None]
    colour_risk = (metric * cov).sum(axis=(-2, -1))[..., None] / (trace + 1)
    # Minimise viewed error locally, with an exposure-domain floor at the
    # toe/shoulder and an uncertainty penalty toward the base emulsion.
    gram = metric / (trace[..., None] / 3 + 1) + np.eye(3) * 0.6
    penalty = 0.04 + 1.2 * var + 0.25 * colour_risk + 0.4 * (1 - support)
    estimate_ev = np.linalg.solve(gram + penalty[..., None] * np.eye(3), gram @ mu[..., None])[..., 0]
    # Don't reverse a measured shift or invent a correction in another
    # record just because the local print Jacobian is ill-conditioned.
    bound = (0.25 + 1.55 * support / (1 + 2 * var)) * support
    shift = np.clip(estimate_ev, np.maximum(-bound, np.minimum(mu, 0)), np.minimum(bound, np.maximum(mu, 0)))
    # Move the linear candidates to the bounded gain by a common scale.
    # This preserves their relative spread without counting regularisation
    # as noise. EV variance alone misses the square of the layer gain.
    gain = np.exp2(shift)
    samples = np.exp2(x)
    average = (probability * samples).sum(axis=0)
    relative = samples / np.maximum(average, 1e-12) - 1
    spread = (probability * relative**2).sum(axis=0)
    # Limit the coefficient of variation to one for near-zero records.
    # The shader interpolates moments of the increment, including disagreement
    # between illuminants. An unsupported cell still has both moments zero.
    delta = gain - 1
    second = delta**2 + gain**2 * np.minimum(1, spread)
    return delta, second


def lighting_atlases(profiles, sensitivities, view, camera=None):
    """Rows: four temperatures × five surface families, then direct emission."""
    xyz = grid()
    ix = np.flatnonzero((xyz > 0).all(axis=1))
    target = xyz[ix]
    base = np.stack([baseline(target, p) for p in profiles], axis=1)
    metric = np.stack([print_metric(p, base[:, i], view) for i, p in enumerate(profiles)], axis=1)
    sensitivity = np.hstack(sensitivities)
    # The surface solutions use a per-source reference white. A mixed
    # exposure instead needs one common white. Keep the response of each
    # stock to the unadapted unit-Y illuminants for this reconstruction.
    whites = np.empty((len(profiles), 20, 3), dtype='<f4')
    atlas = np.zeros((len(profiles), 21, 2, len(xyz), 4), dtype='<f2')
    atlas[..., 3] = 1

    def put(plane, inputs, *, emission=False):
        mean, second = estimate(inputs, base, metric, emission=emission)
        atlas[:, plane, 0, :, :3][:, ix] = mean.swapaxes(0, 1)
        atlas[:, plane, 1, :, :3][:, ix] = second.swapaxes(0, 1)

    for i, sources in enumerate(SOURCES):
        for j, group in enumerate(lamp_families(sources)):
            whites[:, i * 5 + j] = (np.mean(group, axis=0) @ sensitivity).reshape(-1, 3)
            put(i * 5 + j, surface_inputs(target, group, sensitivity, camera))
    put(20, emission_inputs(target, sensitivity), emission=True)
    if not np.isfinite(atlas).all() or not np.isfinite(whites).all() or np.any(whites <= 0):
        raise ValueError('Non-finite mixed-light response')
    return atlas.reshape(len(profiles), -1, SIZE, 4), whites
