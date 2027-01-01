#include <CoreImage/CoreImage.h>

using namespace metal;

// The preview is already colour managed into linear BT.2020. Undo only
// the measured ISP contrast and chroma residual. Preserve neutral and Y
// in the colour term so the sparse CPU meter sees exactly this exposure.
extern "C" float4 finderSceneLight(coreimage::sample_t pixel, float3 tone, float4 colour) {
    constexpr float3 weights(0.262700212f, 0.677998072f, 0.059301716f);
    float y = dot(pixel.rgb, weights);
    if (y <= 0.0f) return pixel;
    float2 c = pixel.rb - y;
    float r = dot(c, colour.xy);
    float b = dot(c, colour.zw);
    float g = -(weights.r * r + weights.b * b) / weights.g;
    float stops = clamp(log2(y / 0.18f), tone.x, tone.y);
    return float4((pixel.rgb + float3(r, g, b)) * exp2(stops * tone.z), pixel.a);
}

// Archived RAW recipes and processed PHOTO originals only.
// Unmirrored still in linear BT.2020. Match the measured range only.
// Above the finder's white, retain the RAW light increments at unit slope
// so a lifted interior doesn't multiply the lamp's halation by several stops.
extern "C" float4 matchExposure(coreimage::sample_t pixel, float4 match) {
    float y = dot(pixel.rgb, float3(0.262700212f, 0.677998072f, 0.059301716f));
    float stops = clamp(log2(max(y, 1e-6f)) - match.x, 0.0f, match.y);
    float gain = exp2(match.z + stops * match.w);
    if (gain > 1.0f && y * gain > 1.0f) {
        gain = (1.0f + y - 1.0f / gain) / y;
    }
    return float4(pixel.rgb * gain, pixel.a);
}

// The triangle vertices select patches of the same random field at every
// resolution. Neighbours share their two edge samples, including across tiles.
static inline float2 patchOffset(float2 corner) {
    uint2 p = as_type<uint2>(int2(corner));
    uint2 v = p.x * uint2(1664525u, 22695477u) + p.y * uint2(1013904223u, 747796405u);
    v = (v ^ (v >> 16)) * 2246822519u;
    v ^= v >> 13;
    return float2(v & 65535u) / 65536.0f;
}

static inline float3 patch(coreimage::sampler source, float2 uv) {
    // Texel 1 is the common origin. The last and first texels are duplicated
    // outside the period so the sampler can wrap without a seam.
    float2 xy = (source.size() - 2.0f) * uv + 1.5f;
    // CIImage(bitmapData:) stores the first row at the top. Reversing
    // the row order after wrapping would shift each mip by a different pixel.
    xy.y = source.size().y - xy.y;
    return source.sample(source.transform(xy)).rgb * 255.0f - 128.0f;
}

static inline float3 sampleGrain(coreimage::sampler source, float2 a, float2 b, float2 c, float3 weights) {
    return patch(source, a) * weights.x + patch(source, b) * weights.y + patch(source, c) * weights.z;
}

extern "C" float4 grainField(coreimage::sampler fine, coreimage::sampler coarse,
                            float4 gate, float4 gainsAndSeed, coreimage::destination dest) {
    float2 uv = dest.coord() * gate.xy + gate.zw;
    // A new exposure changes the patch placement as well as its phase.
    // Keep large integer offsets out of the subpixel sampling coordinates.
    float2 cell = floor(uv * 4.0f) + gainsAndSeed.zw;
    float2 f = fract(uv * 4.0f);
    float step = 1.0f;
    if (f.x + f.y > 1.0f) {
        cell += 1.0f;
        f = 1.0f - f;
        step = -1.0f;
    }
    float2 a = fract(uv + patchOffset(cell));
    float2 b = fract(uv + patchOffset(cell + float2(step, 0)));
    float2 c = fract(uv + patchOffset(cell + float2(0, step)));
    // Equal power, not equal amplitude: ordinary blending would leave a
    // visible grid of lower variance at the centre of every triangle.
    float3 weights = normalize(float3(1.0f - f.x - f.y, f));
    float3 value = sampleGrain(fine, a, b, c, weights) * gainsAndSeed.x
                 + sampleGrain(coarse, a, b, c, weights) * gainsAndSeed.y;
    return float4(value, 1.0f);
}

extern "C" float4 developGrain(coreimage::sample_t density, coreimage::sample_t field,
                              coreimage::sample_t deviation) {
    // Preserve the expected density near clear film and saturation. Clipping
    // only the final sum would introduce a one-sided bias at both ends.
    float3 room = max(min(density.rgb, 1.0f - density.rgb), 0.0f);
    float3 delta = clamp(field.rgb * deviation.rgb, -room, room);
    return float4(density.rgb + delta, 1.0f);
}

// V4 IDT output is signed, scene-linear BT.2020. The rows include the CAT16
// adaptation to the stock's reference illuminant. Only chromaticity addresses
// the spectral table. Scaling a light source must scale all records equally.
static inline float2 filmChroma(float3 xyz, float power) {
    float2 xy = xyz.xy / max(power, 1e-10f);
    float t = 1.0f - xy.x;
    return saturate(float2(t * t, xy.y / max(t, 1e-10f)));
}

static inline float3 filmRecords(float3 light, coreimage::sampler table,
                                 float4 rowX, float4 rowY, float4 rowZ) {
    float3 xyz = float3(dot(light, rowX.xyz), dot(light, rowY.xyz), dot(light, rowZ.xyz));
    float power = max(xyz.x + xyz.y + xyz.z, 0.0f);
    float2 uv = filmChroma(xyz, power);
    float2 pos = uv * (table.size() - 1.0f) + 0.5f;
    pos.y = table.size().y - pos.y;
    float3 exposure = table.sample(table.transform(pos)).rgb * (power / 12.0f);
    return max(exposure, 0.0f);
}

extern "C" float4 filmExpose(coreimage::sampler input, coreimage::sampler table,
                            float4 rowX, float4 rowY, float4 rowZ) {
    return float4(filmRecords(input.sample(input.coord()).rgb, table, rowX, rowY, rowZ), 1.0f);
}

// Each 64-square plane is a conditional response estimate. Interpolate
// moments in this pass so the finder needs no additional image or readback.
extern "C" float4 filmAdaptiveExposure(coreimage::sampler input, coreimage::sampler table,
                                      coreimage::sampler atlas, float4 rowX, float4 rowY,
                                      float4 rowZ, float4 blend) {
    float3 light = input.sample(input.coord()).rgb;
    float3 records = filmRecords(light, table, rowX, rowY, rowZ) * blend.w;
    // Estimate surface colour in D65 linear BT.2020 before the user tint
    // and simulated glass. An ND or a change in exposure cannot move it.
    float3 xyz = float3(dot(light, float3(0.636958048f, 0.144616904f, 0.168880975f)),
                        dot(light, float3(0.262700212f, 0.677998072f, 0.059301716f)),
                        dot(light, float3(0.0f, 0.028072693f, 1.060985058f)));
    float2 uv = filmChroma(xyz, xyz.x + xyz.y + xyz.z);
    float side = atlas.size().x;
    float2 p = uv * (side - 1.0f) + 0.5f;
    p.y = atlas.size().y - blend.x * side - p.y;
    float2 step = float2(0.0f, side);
    float4 a = atlas.sample(atlas.transform(p));
    float4 b = atlas.sample(atlas.transform(p - step));
    float4 c = atlas.sample(atlas.transform(p - 2.0f * step));
    float4 d = atlas.sample(atlas.transform(p - 3.0f * step));
    float4 estimate = mix(mix(a, b, blend.z), mix(c, d, blend.z), blend.y);
    // Total spread includes the within-source spread and disagreement
    // between sources. Halve the residual at 22% pooled relative spread.
    float variance = max(0.0f, estimate.a - dot(estimate.rgb, estimate.rgb) / 3.0f);
    float peak = max(light.r, max(light.g, light.b));
    float range = peak - min(light.r, min(light.g, light.b));
    float chroma = smoothstep(0.02f, 0.18f, range / max(peak, 1e-10f));
    float trust = chroma / (1.0f + variance / (0.22f * 0.22f));
    return float4(records * (1.0f + trust * estimate.rgb), 1.0f);
}

// Pull four guide/estimate pairs in upright, unmirrored gate coordinates.
// Rejection is relative to the *current* scene, so a displaced subject or a
// RAW highlight invisible to SDR cannot inherit a neighbouring source.
static inline float4 localLighting(coreimage::sampler field, float2 uv, float3 light, float guideEV) {
    float side = field.size().x;
    float2 p = clamp(float2(uv.x, 1.0f - uv.y) * side - 0.5f, 0.0f, side - 1.0f);
    float2 cell = min(floor(p), side - 2.0f);
    float2 f = p - cell;
    float3 positive = max(light, 0.0f);
    float peak = max(positive.r, max(positive.g, positive.b));
    float2 colour = positive.rb / max(1e-6f, positive.r + positive.g + positive.b);
    float value = max(-8.0f, log2(max(peak, 1e-10f)) - guideEV);
    float2 sum = 0.0f;
    float mass = 0.0f, emission = 0.0f, support = 0.0f;
    for (int i = 0; i < 4; ++i) {
        float2 offset = float2(i & 1, i >> 1);
        float2 bilinear = mix(1.0f - f, f, offset);
        float2 pos = cell + offset + 0.5f;
        pos.y = field.size().y - pos.y;
        float4 guide = field.sample(field.transform(pos - float2(0.0f, side)));
        float2 dc = guide.xy - colour;
        float dy = guide.z * 10.0f - 8.0f - value;
        // An SDR channel at its ceiling only bounds the incident light
        // from below. Accept extra RAW headroom for the same chromaticity.
        // A darker or differently coloured replacement still loses support.
        // Older guides stored 1 in alpha and retain symmetric rejection.
        dy = max(dy, 0.0f) + min(dy, 0.0f) * guide.a;
        float agreement = exp2(-55.0f * dot(dc, dc) - 0.65f * dy * dy);
        float4 estimate = field.sample(field.transform(pos));
        float w = bilinear.x * bilinear.y * agreement;
        sum += w * estimate.z * estimate.xy;
        mass += w * estimate.z;
        emission += w * estimate.w;
        support += w;
    }
    // Normalise within objects, then fade to the global estimate when even
    // the best local samples disagree. Never divide tiny weights up to unity.
    float fade = smoothstep(0.025f, 0.45f, support) / max(support, 0.025f);
    return float4(sum, mass, emission) * fade;
}

// Separate the colour of the local incident light from the surface using
// CAT16 in the signed working basis. The film sees the corresponding local
// power again below, through its own measured/modelled layer sensitivities.
static inline float3 surfaceLight(float3 light, float3 gain) {
    float3 cones = float3(dot(light, float3(0.42640421f, 0.49740442f, 0.05172693f)),
                          dot(light, float3(0.15698960f, 0.78168463f, 0.07780872f)),
                          dot(light, float3(0.01153546f, 0.05964554f, 1.01380534f)));
    cones /= max(gain, 0.20f);
    return float3(dot(cones, float3(3.06270283f, -1.94835656f, -0.006732145f)),
                  dot(cones, float3(-0.61523191f, 1.67820770f, -0.097410355f)),
                  dot(cones, float3(0.001347538f, -0.076565402f, 0.992190229f)));
}

struct ExposureMoments {
    float3 delta;
    float3 second;
};

static inline ExposureMoments recordMoments(coreimage::sampler atlas, float2 pos, float index) {
    float side = atlas.size().x;
    pos.y = atlas.size().y - pos.y - index * (2.0f * side);
    return {atlas.sample(atlas.transform(pos)).rgb,
            atlas.sample(atlas.transform(pos - float2(0.0f, side))).rgb};
}

static inline ExposureMoments blendMoments(ExposureMoments a, ExposureMoments b, float amount) {
    return {mix(a.delta, b.delta, amount), mix(a.second, b.second, amount)};
}

extern "C" float4 filmMixedExposure(coreimage::sampler input, coreimage::sampler table,
                                   coreimage::sampler atlas, coreimage::sampler field,
                                   float4 rowX, float4 rowY, float4 rowZ, float4 prior,
                                   float4 gate, float4 cones, float4 layers, float guideEV,
                                   coreimage::destination dest) {
    float3 light = input.sample(input.coord()).rgb;
    float peak = max(light.r, max(light.g, light.b));
    float range = peak - min(light.r, min(light.g, light.b));
    float chroma = smoothstep(0.02f, 0.18f, range / max(peak, 1e-10f));
    float3 source = float3(prior.xy, 0.0f);
    float3 gain = 1.0f;
    if (gate.x != 0.0f && chroma > 0.0f) {
        float4 local = localLighting(field, dest.coord() * gate.xy + gate.zw, light, guideEV);
        float2 position = float2(cones.w * local.z + layers.w * local.x, 4.0f * local.y);
        source.xy = clamp(prior.xy * (1.0f - local.z) + position, float2(0.0f), float2(3.0f, 4.0f));
        source.z = saturate(local.w);
        if (layers.w > 0.0f && local.z > 0.0f) {
            // Difference in cool-light fraction relative to global white,
            // faded by support. Directly emitted light has no surface tint.
            float change = (local.x - prior.w * local.z) * chroma * (1.0f - source.z);
            light = surfaceLight(light, 1.0f + change * cones.xyz);
            gain = max(0.0f, 1.0f + change * layers.xyz);
            // A neutral diffuser under coloured light already has its
            // complete per-record exposure in gain. A surface correction
            // here would count the lamp a second time.
            float high = max(light.r, max(light.g, light.b));
            float spread = high - min(light.r, min(light.g, light.b));
            chroma = min(chroma, smoothstep(0.02f, 0.18f, spread / max(high, 1e-10f)));
        }
    }
    float3 records = filmRecords(light, table, rowX, rowY, rowZ) * prior.z * gain;
    if (chroma == 0.0f) return float4(records, 1.0f);

    // The surface prior is addressed before glass and user trim. Changes
    // to ND or to the simulated aperture cannot move a spectrum in the atlas.
    float3 xyz = float3(dot(light, float3(0.636958048f, 0.144616904f, 0.168880975f)),
                        dot(light, float3(0.262700212f, 0.677998072f, 0.059301716f)),
                        dot(light, float3(0.0f, 0.028072693f, 1.060985058f)));
    float2 uv = filmChroma(xyz, xyz.x + xyz.y + xyz.z);
    float2 pos = uv * (atlas.size().x - 1.0f) + 0.5f;
    float2 lo = min(floor(source.xy), float2(2.0f, 3.0f));
    float2 f = source.xy - lo;
    float plane = lo.x * 5.0f + lo.y;
    ExposureMoments warm = blendMoments(recordMoments(atlas, pos, plane),
                                        recordMoments(atlas, pos, plane + 1.0f), f.y);
    ExposureMoments cool = blendMoments(recordMoments(atlas, pos, plane + 5.0f),
                                        recordMoments(atlas, pos, plane + 6.0f), f.y);
    ExposureMoments estimate = blendMoments(warm, cool, f.x);
    if (source.z > 0.0f) {
        estimate = blendMoments(estimate, recordMoments(atlas, pos, 20.0f), source.z);
    }
    // Mix in linear layer energy. Within- and between-source variance
    // reduce each record independently, including weak complementary records.
    float3 variance = max(estimate.second - estimate.delta * estimate.delta, 0.0f);
    // For broad white light the base projection already explains most
    // surfaces. The RMS discrepancy across the CIE 2017 reflectances is
    // about 14% there. Relax that prior continuously toward the warmest
    // bracket, multi-primary illumination and direct emission.
    float broad = smoothstep(0.0f, 1.0f, source.x) * (1.0f - smoothstep(1.0f, 2.0f, source.y));
    float precision = mix(1.0f, 1.0f / (0.14f * 0.14f), broad * (1.0f - source.z));
    float3 correction = estimate.delta * rsqrt(1.0f + precision * variance);
    return float4(records * (1.0f + chroma * correction), 1.0f);
}

extern "C" float4 filmLayerLog(coreimage::sample_t layers, float4 bias) {
    // The silver path reuses the red lane for the entire achromatic
    // exposure, including reflected light. No display curve participates.
    float3 h = bias.w > 0.5f ? layers.rrr : layers.rgb;
    return float4(saturate(log2(max(h, 1e-12f)) * (0.30102999566f / 7.0f) + bias.xyz), 1.0f);
}

// Each slice of the RGB16 cube occupies n consecutive rows, red varying
// fastest. Two bilinear reads and one interpolation preserve the 16-bit
// nodes without materializing two RGBA-float cubes on every lookup.
static inline float4 sampleCube(float3 value, coreimage::sampler table) {
    float n = table.size().x;
    float3 p = saturate(value) * (n - 1.0f);
    float z = min(floor(p.z), n - 2.0f);
    float2 xy = float2(p.x + 0.5f, table.size().y - (p.y + n * z + 0.5f));
    float4 a = table.sample(table.transform(xy));
    float4 b = table.sample(table.transform(xy - float2(0, n)));
    return mix(a, b, p.z - z);
}

extern "C" float4 filmLookup(coreimage::sampler input, coreimage::sampler table) {
    return sampleCube(input.sample(input.coord()).rgb, table);
}

// Hardware bilinear weights can be quantized to 1/256 on the R/G axes.
// On a small Log cube the subsequent inverse transfer visibly amplifies
// that error. Fetch texel centres and interpolate all three axes in float.
static inline float3 lookSlice(coreimage::sampler table, float2 origin, float2 fraction) {
    float3 a = table.sample(table.transform(origin)).rgb;
    float3 b = table.sample(table.transform(origin + float2(1, 0))).rgb;
    float3 c = table.sample(table.transform(origin + float2(0, -1))).rgb;
    float3 d = table.sample(table.transform(origin + float2(1, -1))).rgb;
    return mix(mix(a, b, fraction.x), mix(c, d, fraction.x), fraction.y);
}

static inline float3 sampleLook(float3 code, coreimage::sampler table, float4 minimum, float4 inverseSpan) {
    float n = table.size().x;
    float3 address = saturate((code - minimum.xyz) * inverseSpan.xyz) * (n - 1.0f);
    float3 cell = min(floor(address), n - 2.0f);
    float3 fraction = address - cell;
    float2 origin = float2(cell.x + 0.5f, table.size().y - (cell.y + n * cell.z + 0.5f));
    return mix(lookSlice(table, origin, fraction.xy),
               lookSlice(table, origin - float2(0, n), fraction.xy), fraction.z);
}

// Apple Log and Log 2 share CameraColor.encode. The caller supplies
// linear BT.2020 or Apple Gamut light before this transfer function.
static inline float3 appleLog(float3 light) {
    float3 toe = max(light + 0.05641088f, 0.0f);
    return select(47.28711236f * toe * toe,
                  0.08550479f * log2(max(light, 0.01f) + 0.00964052f) + 0.69336945f, light >= 0.01f);
}

// Replay only. The older creative filter returned Log-encoded print light.
extern "C" float4 filmAppleLogLook(coreimage::sampler input, coreimage::sampler table,
                                  float4 minimum, float4 inverseSpan) {
    // Apple Log codes 0 and 1 represent about -0.0564 and 12 linear.
    // A file with out-of-range nodes must not feed an unbounded exponent.
    float3 graded = saturate(sampleLook(appleLog(input.sample(input.coord()).rgb), table, minimum, inverseSpan));
    float3 result = select(sqrt(graded / 47.28711236f) - 0.05641088f,
                           exp2((graded - 0.69336945f) / 0.08550479f) - 0.00964052f, graded >= 0.20855532f);
    return float4(result, 1.0f);
}

// Both output kernels deliver SDR codes in the user-declared colour space.
extern "C" float4 filmLogOutput(coreimage::sampler input, coreimage::sampler table,
                               float4 minimum, float4 inverseSpan) {
    return float4(saturate(sampleLook(appleLog(input.sample(input.coord()).rgb), table, minimum, inverseSpan)), 1.0f);
}

extern "C" float4 filmRGBOutput(coreimage::sampler input, coreimage::sampler table,
                               float4 minimum, float4 inverseSpan) {
    return float4(saturate(sampleLook(input.sample(input.coord()).rgb, table, minimum, inverseSpan)), 1.0f);
}

extern "C" float4 filmView(coreimage::sampler input, coreimage::sampler table) {
    // Shaping is confined to this final address. The table contains the
    // CAM16-UCS SDR rendering in linear light, including the highlight rolloff.
    float3 rgb = input.sample(input.coord()).rgb;
    float3 q = select(pow(max(rgb, 0.0f), float3(1.0f / 3.0f)), -sqrt(max(-0.5f * rgb, 0.0f)), rgb < 0.0f);
    q = select(q, 1.0f + log2(max(rgb, 1.0f)) / 12.0f, rgb > 1.0f);
    return sampleCube((6.0f * q + 1.0f) / 8.0f, table);
}

// The two returning colour records fit twice in RGBAh. Taking pairs of
// radii through the horizontal pass lets the vertical pass retain the
// radial three-bounce PSF (4:2:1). Only sum after filtering both axes.
static inline float2 spill(float2 x) {
    // For a clipped SDR lamp, estimate up to eight times diffuse white
    // with a cubic falloff. The layer reference white W is 1/12 (8/W² = 1152).
    float2 lamp = x * saturate((12.0f * x - 0.4f) / 0.6f);
    return min(1152.0f * lamp * lamp * lamp, 1.0f);
}

// Integrate whole source pixels on a grid anchored to the full film gate.
// Clipping is nonlinear, so evaluate it at native resolution. For linear
// reductions a bilinear sample at a four-pixel junction is their exact mean.
extern "C" float4 filmBounceGrid(coreimage::sampler field, float scale, float packSpill,
                                 coreimage::destination dest) {
    int side = int(scale);
    int step = (packSpill > 0.0f || side == 1) ? 1 : 2;
    float2 first = (dest.coord() - 0.5f) * scale + 0.5f * float(step);
    // Extend only the partial edge blocks. Padding the entire input in
    // Core Image first would materialise another full-resolution texture.
    float2 low = field.origin() + 0.5f;
    float2 high = field.origin() + field.size() - 0.5f;
    float4 sum = 0.0f;
    for (int y = 0; y < side; y += step) {
        for (int x = 0; x < side; x += step) {
            float2 position = clamp(first + float2(x, y), low, high);
            float4 v = field.sample(field.transform(position));
            sum += packSpill > 0.0f ? float4(v.rg, spill(v.rg)) : v;
        }
    }
    float inverse = float(step) / scale;
    return sum * (inverse * inverse);
}

extern "C" float4 filmBounceX(coreimage::sampler field, float4 params, coreimage::destination dest) {
    float2 xy = dest.coord();
    float4 total = 0.0f, norm = 0.0f;
    for (int i = -int(params.z); i <= int(params.z); ++i) {
        float4 v = field.sample(field.transform(xy + float2(i, 0)));
        float4 weight = exp2(params.xxyy * float(i * i));
        total += weight * (params.w > 0.0f ? v : v.rgrg);
        norm += weight;
    }
    return total / norm;
}

extern "C" float4 filmBounceY(coreimage::sampler nearField, coreimage::sampler farField,
                              coreimage::sampler incident, float4 exponents, float radius,
                              coreimage::destination dest) {
    float2 xy = dest.coord();
    float4 nearSum = 0.0f, farSum = 0.0f, norm = 0.0f;
    for (int i = -int(radius); i <= int(radius); ++i) {
        float2 p = xy + float2(0, i);
        float4 w = exp2(exponents * float(i * i));
        nearSum += w.xxyy * nearField.sample(nearField.transform(p));
        farSum += w.zzww * farField.sample(farField.transform(p));
        norm += w;
    }
    nearSum /= norm.xxyy;
    farSum /= norm.zzww;
    float2 reflected = (4.0f * nearSum.xy + 2.0f * nearSum.zw + farSum.xy) / 7.0f;
    float2 extra = max(farSum.zw - incident.sample(incident.coord()).ba, 0.0f);
    return float4(reflected, extra);
}

extern "C" float4 filmReflectedLight(coreimage::sample_t direct, coreimage::sample_t returned,
                                    float4 weights) {
    float2 mask = saturate((12.0f * direct.rg - 0.4f) / 0.6f);
    float2 source = returned.rg + returned.ba * (1.0f - mask) * weights.z;
    return float4(direct.rg + weights.xy * (source - direct.rg), direct.b, 1.0f);
}
