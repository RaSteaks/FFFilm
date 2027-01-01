"""Manufacturer constraints for the V4 layer generator, not a display transform.

Characteristic curves are sampled at 0.2 log10 H intervals. Values are
Status M (or CN-16 equivalent) readings in R,G,B order, not dye amounts.
Sources and the limits of this calibration are in docs/film-camera.md.
"""
import numpy as np
from scipy.interpolate import PchipInterpolator
from scipy.optimize import least_squares
from spektrafilm.model.illuminants import standard_illuminant

from gold200_negative import project_status_m


# x = 0 is a *relative* working exposure. Use Kodak's log H reference
# (-1.14 / -1.44). For Fuji, register the charts by the same speed ratio,
# without assigning an absolute photometric exposure to a digital pixel.
CHARACTERISTIC = {
    # Kodak E-7022 (June 2023), p.4 and E-4050 (Jan 2025), p.4.
    'gold200': (-1.8, [
        [0.251, 0.657, 0.991],[0.260, 0.668, 0.963],[0.281, 0.695, 0.973],[0.325, 0.751, 1.025],[0.395, 0.832, 1.107],
        [0.489, 0.929, 1.220],[0.595, 1.040, 1.341],[0.702, 1.154, 1.463],[0.809, 1.268, 1.596],
        [0.917, 1.382, 1.739],[1.026, 1.496, 1.842],[1.136, 1.610, 1.958],[1.247, 1.723, 2.083],
        [1.359, 1.835, 2.210],[1.472, 1.946, 2.335],[1.570, 2.046, 2.448],[1.646, 2.122, 2.535],
        [1.709, 2.182, 2.604],[1.768, 2.241, 2.672],[1.829, 2.300, 2.741]]),
    'portra400': (-2.0, [
        [0.222, 0.649, 0.870],[0.227, 0.653, 0.876],[0.235, 0.661, 0.887],[0.247, 0.675, 0.930],[0.289, 0.724, 1.020],
        [0.372, 0.812, 1.138],[0.476, 0.922, 1.263],[0.578, 1.035, 1.388],[0.681, 1.146, 1.514],
        [0.787, 1.258, 1.640],[0.892, 1.367, 1.767],[1.001, 1.479, 1.894],[1.109, 1.589, 2.022],
        [1.219, 1.700, 2.150],[1.331, 1.809, 2.278],[1.443, 1.920, 2.405],[1.557, 2.028, 2.534],
        [1.671, 2.137, 2.664],[1.785, 2.246, 2.793],[1.901, 2.355, 2.923]]),
    # Fujifilm 163AR0131A (2024), p.4, AF3-0249E / AF3-0217E, p.6.
    'fuji400': (-2.16, [
        [0.161, 0.402, 0.884],[0.171, 0.404, 0.905],[0.185, 0.415, 0.942],[0.214, 0.450, 0.993],[0.254, 0.509, 1.058],
        [0.321, 0.616, 1.135],[0.426, 0.742, 1.218],[0.533, 0.865, 1.309],[0.651, 0.999, 1.411],
        [0.758, 1.116, 1.529],[0.870, 1.245, 1.647],[0.985, 1.368, 1.770],[1.095, 1.497, 1.893],
        [1.213, 1.625, 2.027],[1.320, 1.743, 2.142],[1.432, 1.871, 2.268],[1.545, 1.995, 2.391],
        [1.657, 2.120, 2.517],[1.775, 2.254, 2.653],[1.882, 2.369, 2.771]]),
    'c200': (-2.46, [
        [0.163, 0.448, 0.747],[0.168, 0.451, 0.752],[0.180, 0.455, 0.761],[0.200, 0.467, 0.784],[0.230, 0.492, 0.811],
        [0.283, 0.549, 0.871],[0.370, 0.650, 0.965],[0.458, 0.758, 1.078],[0.561, 0.883, 1.206],
        [0.648, 0.993, 1.326],[0.756, 1.108, 1.466],[0.869, 1.239, 1.604],[0.990, 1.360, 1.737],
        [1.126, 1.500, 1.873],[1.245, 1.620, 1.992],[1.370, 1.751, 2.118],[1.494, 1.880, 2.247],
        [1.608, 2.013, 2.385],[1.739, 2.160, 2.532],[1.845, 2.284, 2.656]]),
    'xtra400': (-2.16, [
        [0.135, 0.451, 0.724],[0.144, 0.456, 0.729],[0.172, 0.470, 0.741],[0.216, 0.498, 0.761],[0.269, 0.546, 0.796],
        [0.336, 0.627, 0.872],[0.414, 0.743, 0.990],[0.525, 0.872, 1.129],[0.650, 1.014, 1.282],
        [0.761, 1.136, 1.416],[0.886, 1.268, 1.562],[1.007, 1.400, 1.703],[1.132, 1.534, 1.844],
        [1.263, 1.680, 1.992],[1.377, 1.802, 2.119],[1.502, 1.939, 2.258],[1.622, 2.075, 2.395],
        [1.747, 2.212, 2.533],[1.886, 2.365, 2.688],[1.999, 2.489, 2.816]])
}

CN16 = ('fuji400', 'c200', 'xtra400')


def fuji400_material(settings):
    """FUJIFILM 400, 163AR0131A p.4 figs. 16–17. CN-16, Dmin + 1.0."""
    d = settings.film.data
    nm = d.wavelengths
    # Relative log sensitivity. Normalize integrated D55 response so the
    # arbitrary ordinate origin cannot change the print's exposure scale.
    # Only the low-sensitivity tails outside the traces use the proxy, tapering
    # back to it over 20 nm. No second window from ULTRAMAX is applied.
    records = [
        (560, [-1.41, -1.31, -1.20, -1.10, -0.99, -0.89, -0.79, -0.69, -0.59, -0.51, -0.44, -0.40, -0.36,
               -0.32, -0.28, -0.21, -0.14, -0.07, -0.02, 0, -0.04, -0.17, -0.42, -0.66, -0.88, -1.10, -1.27, -1.38]),
        (465, [-1.47, -1.28, -1.12, -0.97, -0.84, -0.73, -0.66, -0.60, -0.56, -0.51, -0.46, -0.41, -0.35,
               -0.26, -0.18, -0.10, -0.05, -0.01, 0, -0.03, -0.12, -0.26, -0.42, -0.60, -0.88, -1.32, -1.63]),
        (400, [-.30, -0.25, -0.21, -0.20, -0.20, -0.21, -0.22, -0.21, -0.18, -0.18, -0.20, -0.19, -0.15, -0.11,
               -0.03, 0, -0.12, -0.58, -1.09, -1.51])
    ]
    day = standard_illuminant('D55')
    for c, (start, log_s) in enumerate(records):
        old = d.log_sensitivity[:, c].copy()
        x = start + np.arange(len(log_s)) * 5
        # Match both joins with a short taper to the previous spectral tails.
        weight = np.clip(1 - np.maximum(x[0] - nm, nm - x[-1]) / 20, 0, 1)
        new = old + weight * (np.interp(nm, x, log_s) + old.max() - old)
        d.log_sensitivity[:, c] = new + np.log10((day @ (10**old)) / (day @ (10**new)))
    settings.settings.apply_hanatos2025_adaptation_window = False

    # The two published spectra constrain the base and ONE mixture. Retain
    # the prior's dye separation, with the minimum change along that mixture.
    x = np.arange(400, 701, 10)
    b = [0.758, 0.871, 0.964, 1.015, 1.045, 1.036, 0.983, 0.907, 0.828, 0.753, 0.690, 0.653, 0.629, 0.615,
         0.602, 0.587, 0.570, 0.537, 0.459, 0.370, 0.272, 0.201, 0.133, 0.098, 0.091, 0.100, 0.114, 0.134, 0.158, 0.174, 0.194]
    m = [1.192, 1.395, 1.584, 1.711, 1.779, 1.786, 1.733, 1.619, 1.459, 1.294, 1.187, 1.187, 1.255,
         1.318, 1.340, 1.299, 1.176, 0.978, 0.771, 0.619, 0.496, 0.431, 0.411, 0.456, 0.529, 0.617, 0.713, 0.816, 0.910, 0.975, 1.008]
    valid = np.isfinite(d.channel_density).all(axis=1) & np.isfinite(d.base_density)
    dyes = d.channel_density[valid]
    base = PchipInterpolator(x, b)(nm[valid])
    neutral = PchipInterpolator(x, m)(nm[valid])
    mix = np.linalg.lstsq(dyes, neutral - base, rcond=None)[0]
    if np.min(mix) <= 0:
        raise ValueError("Invalid neutral dye mixture")
    d.base_density[valid] = base
    d.midscale_neutral_density[valid] = neutral
    dyes += np.outer(neutral - base - dyes @ mix, mix / (mix @ mix))
    # Keep signed masking terms where physically possible. The lowest
    # attainable density is at the vertex with all negative terms at Dmax.
    maximum = np.ptp(d.density_curves, axis=0)
    mask = np.minimum(dyes, 0)
    mask *= np.minimum(1, base / np.maximum(1e-10, -mask @ maximum))[:, None]
    positive = np.maximum(dyes, 0)
    dyes = mask + positive * ((neutral - base - mask @ mix) / (positive @ mix))[:, None]
    if np.min(base + np.minimum(dyes, 0) @ maximum) < -1e-9 or not np.allclose(base + dyes @ mix, neutral):
        raise ValueError('Invalid FUJIFILM 400 transmission')
    d.channel_density[valid] = dyes
    settings.film.info.log_sensitivity_density_over_min = 1.0


def measured_curves(data, stock):
    """Fit changes of broad-band density in the neutral strip, before DIR."""
    start, chart = CHARACTERISTIC[stock]
    axis = data.log_exposure
    source = data.density_curves - np.min(data.density_curves, axis=0)
    valid = np.isfinite(data.channel_density).all(axis=1) & np.isfinite(data.base_density)
    wavelengths = data.wavelengths[valid]
    dyes, base = data.channel_density[valid], data.base_density[valid]

    def density(cmy):
        return project_status_m(10**-(cmy @ dyes.T + base), wavelengths)

    # Kodak supplies a reference log H. Keep its existing grey registration.
    # The CN-16 plots have no such mark. Use net density above the toe so
    # that the prior's blue density at grey cannot truncate the shadow range.
    x = start + 0.2 * np.arange(len(chart))
    target = PchipInterpolator(x, np.maximum.accumulate(chart, axis=0))
    original = PchipInterpolator(axis, source)
    if stock in CN16:
        origin = density(np.zeros(3)) - np.min(chart, axis=0)
    else:
        origin = density(original(0)) - target(0)
    desired = origin + target(np.clip(axis, x[0], x[-1]))
    cmy = source.copy()
    # Invert the three overlapping integral responses jointly. The derivatives
    # are in density per dye coefficient, not RGB code value per exposure.
    for _ in range(5):
        d = density(cmy)
        jac = np.stack([(density(cmy + v) - d) / 0.001 for v in np.eye(3) * 0.001], axis=-1)
        step = np.linalg.solve(jac, (desired - d)[..., None])[..., 0]
        cmy = np.clip(cmy + step, 0, source[-1])
    # Continue from the measured endpoints using the prior's remaining
    # fractional dye range. Never flatten the last measured half-decade.
    maximum = np.ptp(data.density_curves, axis=0)
    dark, bright = axis < x[0], axis > x[-1]
    cmy[dark] *= np.minimum(1, source[dark] / np.maximum(original(x[0]), 1e-9))
    high = original(x[-1])
    reserve = (source[bright] - high) / np.maximum(maximum - high, 1e-9)
    cmy[bright] += (maximum - cmy[bright]) * np.clip(reserve, 0, 1)
    adjusted = np.maximum.accumulate(cmy, axis=0)
    adjusted[0] = 0
    adjusted[-1] = maximum
    return adjusted


def balance_cn16(pipeline):
    """Set two enlarger filters on one neutral patch, before baking the paper."""
    def residual(filters):
        pipeline.soft_update(m_filter_neutral=filters[0], y_filter_neutral=filters[1])
        rgb = pipeline.process(np.full((1, 1, 3), 0.184))[0, 0]
        return np.log(rgb[[0, 2]] / rgb[1])

    enlarger = pipeline.enlarger
    initial = [enlarger.m_filter_neutral, enlarger.y_filter_neutral]
    # Register the new negative's midscale mixture on the same paper.
    # Solve in printer CC units, leaving exposure and DRT alone.
    fit = least_squares(residual, initial, bounds=(0, 180), diff_step=1e-4)
    if not fit.success or np.max(abs(residual(fit.x))) > 1e-4:
        raise ValueError("Could not balance the CN-16 negative on Crystal Archive Type II")
