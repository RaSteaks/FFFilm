#!/usr/bin/env python3
"""Bake V4 emulsion responses and the separate SDR viewing transform.

Use the pinned environment documented in docs/film-camera.md. All tables
are data, with no ICC conversion, transfer curve or alpha premultiplication.
"""
import argparse
from dataclasses import replace
import hashlib
import json
from pathlib import Path
import plistlib
from uuid import UUID

import colour
import numpy as np
from scipy.interpolate import interpn
from spektrafilm.model.couplers import compute_density_curves_before_dir_couplers, compute_dir_couplers_matrix
from spektrafilm.runtime.params_builder import digest_params
from spektrafilm.runtime.pipeline import SimulationPipeline
from spektrafilm.runtime.topology import Tap
from spektrafilm.utils.gamut_compression import OutputGamutCompressSpec, compress_rgb
from spektrafilm.utils.spectral_upsampling import _illuminant_to_xy, _rgb_to_tc_b, apply_lut_cubic_2d

from generate_camera_stocks import BT2020, N, P3, PROFILES, REVISION, color_checker, parameters, silver_density
from generate_film_density import SAMPLES, deviation
from film_spectra import response_atlases, camera_observer
from film_lighting import lighting_atlases, view_lab, viewed_light
from film_sensitometry import CHARACTERISTIC, CN16, balance_cn16, fuji400_material, measured_curves

OUTPUT = Path(__file__).resolve().parents[1] / 'FFFilm/FilmCamera'
SIDE = 192
VIEW = 65


def grid(n):
    b, g, r = np.indices((n, n, n), dtype=float) / (n - 1)
    return np.stack((r, g, b), axis=-1)


def rgba_half(rgb):
    rgba = np.ones((*rgb.shape[:-1], 4), dtype='<f2')
    rgba[..., :3] = rgb
    if not np.isfinite(rgba).all():
        raise ValueError('Invalid half-float nodes')
    return rgba.tobytes()


def floats(data):
    if not np.isfinite(data).all():
        raise ValueError('Non-finite development curve')
    return data.astype('<f4').tobytes()


def viewing_transform(rgb):
    # Apply the pinned CAM16-UCS lightness and chroma knees only at output.
    # Return linear BT.2020 values for the colour-managed Core Image destination.
    p3 = colour.RGB_to_RGB(rgb, BT2020, P3)
    view = compress_rgb(p3, OutputGamutCompressSpec(), output_color_space=P3.name)
    return colour.RGB_to_RGB(np.clip(view, 0, 1), P3, BT2020)


def viewing_table():
    # Inverse of the Metal *address* shaper. 48 intervals cover [0, 1],
    # eight cover negative primaries and eight the +2 EV scan gain headroom.
    t = (8 * grid(VIEW) - 1) / 6
    rgb = np.where(t > 1, np.exp2((t - 1) * 12), np.where(t >= 0, t**3, -2 * t**2))
    # The signed cube also addresses impossible negative tristimulus values.
    # Only extend the display transform there. The emulsion stays unbounded.
    xyz = colour.RGB_to_XYZ(rgb, BT2020)
    xyz = np.clip(xyz, 0, np.maximum(0, xyz[..., 1:2]) * [7, 1, 20])
    return viewing_transform(colour.XYZ_to_RGB(xyz, BT2020))


def silver_sensitivity(nm):
    # Approximate relative log sensitivity digitised from the lower
    # D = 1.0 above gross fog trace on Kodak F-4017 (Feb 2016), p. 7.
    # Do not extend the falling red tail past the published curve.
    wavelengths = [380, 400, 420, 440, 460, 480, 500, 520, 540, 560, 580, 600, 610, 620, 630, 640, 650, 660, 670]
    log_s = [2.36, 2.37, 2.37, 2.36, 2.34, 2.30, 2.24, 2.14, 1.98, 1.91,
             2.02, 2.14, 2.13, 2.04, 1.88, 1.61, 1.20, 0.62, 0.0]
    s = 10 ** np.interp(nm, wavelengths, log_s, left=-np.inf, right=-np.inf)
    return np.repeat(s[:, None], 3, axis=1)


def emulsion(name, *, calibrated=False):
    silver = name == 'triX400'
    # Silver borrows neutral paper calibration only. Its own spectral
    # sensitivity, density curve and stochastic record are single-channel.
    settings = parameters(*PROFILES['portra400' if silver else name])
    settings.io.output_color_space = BT2020.name
    settings.io.output_gamut_compress = replace(settings.io.output_gamut_compress, algorithm='off')
    if silver:
        settings.settings.apply_hanatos2025_adaptation_window = False
    if calibrated:
        if name == 'fuji400':
            fuji400_material(settings)
        settings.film.data.density_curves = measured_curves(settings.film.data, name)
    pipe = SimulationPipeline(digest_params(settings))
    if calibrated and name in CN16:
        balance_cn16(pipe)
    data = pipe.film.data
    illuminant = pipe.film.info.reference_illuminant
    # D65 working light -> film reference XYZ. Keep colour and total
    # radiant scale separate, including signed wide-gamut primaries.
    xyz = colour.RGB_to_XYZ(np.eye(3), BT2020, illuminant=_illuminant_to_xy(illuminant),
                            chromatic_adaptation_transform='CAT16').T
    sensitivity = silver_sensitivity(data.wavelengths) if silver else 10**data.log_sensitivity
    tc = pipe._lut_service.get_filming_tc_lut(sensitivity)
    uv, scale = _rgb_to_tc_b(np.ones((1, 1, 3)), reference_illuminant=illuminant)
    white = apply_lut_cubic_2d(tc, uv)[0, 0] * scale.item()
    if tc.shape != (SIDE, SIDE, 3) or not np.all(white > 0):
        raise ValueError('Unexpected spectral grid or white point')
    # One unit of incident white yields 1/12 in each layer for halation.
    # Recover each record's absolute log exposure in the developer.
    profile = dict(stock=name, xyz=xyz.ravel().tolist(), exposure=rgba_half((tc / white).swapaxes(0, 1)))
    # Grain is indexed by developed density. Its particle prior and dye
    # range are shared across the two registrations of the neutral strip.
    if not calibrated:
        profile['deviation'] = deviation(None if silver else pipe.film)
    if silver:
        axis = np.linspace(0, 1, SAMPLES)
        gray = pipe.process(np.repeat(axis[None, :, None] * 1.75, 3, axis=2), inject=Tap.CMY_FILM)
        density = silver_density(10**(axis * 7 - 3)) / 1.75
        profile.update(logWhite=[0.] * 3, receiver=floats(np.repeat(density[:, None], 3, axis=1)),
                       print=floats(np.repeat((gray[0] @ BT2020.matrix_RGB_to_XYZ[1])[:, None], 3, axis=1)))
        return profile, pipe, sensitivity

    couplers = pipe.film_render.dir_couplers
    if (not couplers.active or pipe.film_render.density_curve_gamma != 1
            or not np.allclose(data.log_exposure, np.linspace(-3, 4, 256))):
        raise ValueError('Unsupported characteristic curve or DIR configuration')
    curves = data.density_curves - np.nanmin(data.density_curves, axis=0)
    maximum = np.nanmax(curves, axis=0)
    matrix = compute_dir_couplers_matrix(couplers) * couplers.amount
    if calibrated and np.min(np.diff(data.log_exposure[:, None] - curves @ matrix, axis=0)) <= 0:
        raise ValueError(f'{name}: non-monotonic receiving layer exposure')
    receiver = compute_density_curves_before_dir_couplers(curves, data.log_exposure, matrix,
                                                           positive=pipe.film.is_positive)
    # In reversal film the inhibitor donor is the first-developed silver.
    # Store the complement here so all colour stocks use the same GPU pass.
    donor = maximum - curves if pipe.film.is_positive else curves
    print_rgb = pipe.process(grid(N).reshape(-1, N, 3) * maximum, inject=Tap.CMY_FILM)
    profile.update(logWhite=np.log10(white).tolist(), donor=floats(donor / maximum),
                   receiver=floats(receiver / maximum), inhibition=(matrix * maximum[:, None] / 7).ravel().tolist(),
                   print=rgba_half(print_rgb))
    return profile, pipe, sensitivity


def verify(profile, pipe, view):
    scene = color_checker()
    coords, scale = _rgb_to_tc_b(scene, reference_illuminant=pipe.film.info.reference_illuminant)
    table = np.frombuffer(profile['exposure'], '<f2').reshape(SIDE, SIDE, 4)
    tc = table[..., :3].swapaxes(0, 1).astype(float)
    raw = interpn([np.linspace(0, 1, SIDE)] * 2, tc, coords) * scale[..., None]
    if 'donor' not in profile:
        log = (np.log10(np.maximum(1e-10, raw)) + 3) / 7
        nodes = np.frombuffer(profile['receiver'], '<f4').reshape(-1, 3)
        axis = np.linspace(0, 1, len(nodes))
        silver = np.stack([np.interp(log[..., i], axis, nodes[:, i]) for i in range(3)], -1)
        paper = np.frombuffer(profile['print'], '<f4').reshape(-1, 3)
        if not np.allclose(silver, silver[..., :1]) or not np.isfinite(silver).all():
            raise ValueError('Silver must stay neutral')
        if not np.all(paper == paper[:, :1]) or not (0 <= paper.min() <= paper.max() <= 1):
            raise ValueError('Silver print must fit the neutral display axis')
        return
    reference = viewing_transform(pipe.process(scene))
    lab = colour.XYZ_to_Lab(colour.RGB_to_XYZ(reference, BT2020), BT2020.whitepoint)
    delta = colour.delta_E(view_lab(profile, raw, view), lab, method='CIE 2000')
    print(f"{profile['stock']:15} ΔE00 mean {delta.mean():.4f} max {delta.max():.4f}")
    if not np.isfinite(delta).all() or delta.max() >= 1:
        raise ValueError('V4 colour interpolation outside tolerance')


def lighting_delta(reference, adjusted):
    """Keep 64² resolution. Store the changes in mean and standard deviation
    with one signed byte per record and independent scales per plane.
    Quantizing the second moment directly can create negative variances.
    """
    def terms(packed):
        atlas = packed.reshape(21, 2, 64, 64, 4)[..., :3].astype(np.float32)
        mean = atlas[:, 0]
        sigma = np.sqrt(np.maximum(atlas[:, 1] - mean**2, 0))
        return np.stack((mean, sigma), axis=1)

    basis = terms(reference)
    change = terms(adjusted) - basis
    scale = np.max(abs(change), axis=(2, 3), keepdims=True) / 127
    codes = np.rint(change / np.where(scale > 0, scale, 1)).clip(-127, 127).astype('i1')
    decoded = basis + scale * codes
    if not np.isfinite(decoded).all() or np.min(decoded[:, 0]) <= -1:
        raise ValueError('Invalid calibrated lighting table')
    return dict(steps=floats(scale), delta=codes.tobytes())


def emit_observers(paths, profiles, sensitivities, revised, mixed, view, emit):
    """Build opt-in sensor data. Never select by a marketing name alone.
    The index contains only validated capture contexts, not the raw spectra.
    """
    index = []
    names = [p['stock'] for p in profiles]
    for path in paths:
        spec = json.loads(path.read_text(encoding='utf-8'))
        key = spec['capture']
        stocks = spec['stocks']
        if (set(key) != {'model', 'lens', 'front', 'signal', 'speed', 'system', 'decoder', 'width', 'height'} or
                key['signal'] not in ('proRAW', 'bayerRAW') or type(key['front']) is not bool or
                type(key['speed']) is not bool or type(key['height']) is not int or type(key['width']) is not int or
                not 0 < key['height'] <= key['width'] or
                not all(isinstance(key[k], str) and key[k] for k in ('model', 'lens', 'system', 'decoder')) or
                not isinstance(stocks, list) or not stocks or any(n not in names for n in stocks) or
                len(set(stocks)) != len(stocks) or spec['validated'] is not True or
                any(entry['capture'] == key for entry in index)):
            raise ValueError(f'Invalid or duplicate camera context: {path.name}')
        ids = [names.index(stock) for stock in stocks]
        selected = [revised[i][1] if i in revised else profiles[i] for i in ids]
        sensitivity = [revised[i][2] if i in revised else sensitivities[i] for i in ids]
        lights, _ = lighting_atlases(selected, sensitivity, view, camera=camera_observer(spec))
        # Each variant is relative to the original half-float table. No
        # double quantization or extra per-pixel step for registered films.
        tables = {profiles[i]['stock']: lighting_delta(mixed[i], light)
                  for i, light in zip(ids, lights, strict=True)}
        digest = hashlib.sha256(plistlib.dumps(dict(capture=key, tables=tables), fmt=plistlib.FMT_BINARY))
        identifier = str(UUID(bytes=digest.digest()[:16])).upper()
        index.append(dict(capture=key, id=identifier, stocks=stocks))
        for stock, fields in tables.items():
            emit(f'camera_{identifier}_{stock}', dict(id=identifier, stock=stock, **fields))
    if index:
        emit('observers', dict(entries=index))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='verify shipped data and colour accuracy')
    parser.add_argument('--observer', type=Path, action='append', default=[],
                        help='validated lens and RAW decoder characterization, repeat for each capture mode')
    args = parser.parse_args()
    if not args.observer and (OUTPUT / 'FilmLayers_observers.plist').exists():
        parser.error('Supply the active --observer measurements to rebuild or verify the installed camera profiles.')

    def emit(name, fields):
        path = OUTPUT / f'FilmLayers_{name}.plist'
        blob = plistlib.dumps(dict(version=4, revision=REVISION, **fields), fmt=plistlib.FMT_BINARY)
        if args.check:
            if path.read_bytes() != blob:
                raise SystemExit(f'{path.name} does not match the pinned environment.')
        else:
            path.write_bytes(blob)

    # Sample the shipped half-precision cube on its neutral axis. Silver
    # paper produces only equal RGB values in [0, 1]. Keep this display
    # curve separate from the linear print used by exposure metering.
    view = viewing_table().astype('<f2').astype(float)
    gray = np.repeat(np.linspace(0, 1, SAMPLES)[:, None], 3, axis=1)
    y = viewed_light(gray, view) @ BT2020.matrix_RGB_to_XYZ[1]
    emit('view', dict(displayP3=rgba_half(view), silver=floats(np.repeat(y[:, None], 3, axis=1))))
    profiles = []
    sensitivities = []
    for name in [*PROFILES, 'triX400']:
        profile, pipe, sensitivity = emulsion(name)
        if args.check:
            verify(profile, pipe, view)
        profiles.append(profile)
        sensitivities.append(sensitivity)
    archived = response_atlases(profiles, sensitivities)
    # Reuse the old exposure and paper when only the neutral characteristic
    # changes. The local print metric must nevertheless use the new developer.
    revised = {}
    for i, original in enumerate(profiles):
        name = original['stock']
        if name not in CHARACTERISTIC:
            continue
        calibrated, pipe, sensitivity = emulsion(name, calibrated=True)
        if not np.allclose(original['inhibition'], calibrated['inhibition']):
            raise ValueError(f'{name}: the registered strip changed the physical dye range')
        fields = ['donor', 'receiver']
        if name in CN16:
            fields.append('print')
        if name == 'fuji400':
            fields += ['exposure', 'logWhite']
        changed = {key: calibrated[key] for key in fields}
        effective = dict(original, **changed)
        if args.check:
            verify(effective, pipe, view)
        revised[i] = (changed, effective, sensitivity)

    mixed, whites = lighting_atlases(profiles + [v[1] for v in revised.values()],
                                     sensitivities + [v[2] for v in revised.values()], view)
    for j, (i, (overlay, _, _)) in enumerate(revised.items(), start=len(profiles)):
        overlay['lighting'] = lighting_delta(mixed[i], mixed[j])
        if profiles[i]['stock'] == 'fuji400':
            overlay['sourceWhite'] = whites[j].ravel().tolist()
        profiles[i]['registration'] = dict(version=1, **overlay)
    emit_observers(args.observer, profiles, sensitivities, revised, mixed, view, emit)
    for i, profile in enumerate(profiles):
        emit(profile['stock'], dict(profile, metamers=archived[i].tobytes(), lighting=mixed[i].tobytes(),
                                    sourceWhite=whites[i].ravel().tolist()))


if __name__ == '__main__':
    main()
