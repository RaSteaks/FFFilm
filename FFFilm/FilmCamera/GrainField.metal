#include <CoreImage/CoreImage.h>

using namespace metal;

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

// Each slice of the RGB16 cube occupies n consecutive rows, red varying
// fastest. Two bilinear reads and one interpolation preserve the 16-bit
// nodes without materializing two RGBA-float cubes on every lookup.
extern "C" float4 filmLookup(coreimage::sampler input, coreimage::sampler table) {
    float n = table.size().x;
    float3 p = saturate(input.sample(input.coord()).rgb) * (n - 1.0f);
    float z = min(floor(p.z), n - 2.0f);
    float2 xy = float2(p.x + 0.5f, table.size().y - (p.y + n * z + 0.5f));
    float4 a = table.sample(table.transform(xy));
    float4 b = table.sample(table.transform(xy - float2(0, n)));
    return mix(a, b, p.z - z);
}
