import Foundation

/// BX-41 stage 3: Metal source of the photographic lens, compiled on its own. Every kernel mirrors a CPU routine in
/// single precision and in a fixed summation order, so a frame is the same in every process:
/// - `lensBoost`: the highlight gain `CameraBokehPupil.boosted` of each source pixel;
/// - `lensBlockReach`: the widest pupil in each row block, which bounds a pixel's gather;
/// - `lensScatter`: `CameraLensRender.scatter` (and its preview pupil) as a gather over the same kernel tables:
///   each output pixel sums every source whose pupil covers it, near and far kept apart, then composites them;
/// - `lensRowSpread` / `lensColumnSpread`: the two separable box spreads of `approximateBokeh`.
enum PhotoGPULensShader {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant int INVALID_RADIUS = -128;
constant int MAX_RADIUS = 40;
constant int REACH_BLOCK = 32;

struct LensFrame {
    uint4 size;      // width, height, halo, banded preview kernel (1) or one kernel row per pixel row (0)
    float4 params;   // highlight gain, minimum coverage
};

/// `CameraBokehPupil.boosted` on straight colour, before the contribution is weighted by coverage.
kernel void lensBoost(constant LensFrame& f [[buffer(0)]],
                      device const float4* source [[buffer(1)]],
                      device half4* boosted [[buffer(2)]],
                      uint gid [[thread_position_in_grid]]) {
    if (gid >= f.size.x * f.size.y) return;
    float4 pixel = source[gid];
    float amount = f.params.x;
    if (amount > 0 && pixel.w > 0) {
        float3 rgb = pixel.xyz / pixel.w;
        float luminance = 0.2126f * rgb.x + 0.7152f * rgb.y + 0.0722f * rgb.z;
        float excess = max(0.0f, luminance - 0.72f);
        float strength = min(4.0f, max(0.0f, amount));
        float gain = 1 + strength * (excess / (0.75f + excess));
        pixel = float4(rgb * gain * pixel.w, pixel.w);
    }
    // The gather reads half precision: the frame's own storage precision, and half the memory traffic.
    boosted[gid] = half4(clamp(pixel, -65504.0f, 65504.0f));
}

/// The largest |radius| in each row's blocks of 32 columns.
kernel void lensBlockReach(constant LensFrame& f [[buffer(0)]],
                           device const char* radii [[buffer(1)]],
                           device uchar* reach [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    uint blocks = (f.size.x + REACH_BLOCK - 1) / REACH_BLOCK;
    if (gid.x >= blocks || gid.y >= f.size.y) return;
    int widest = 0;
    uint start = gid.x * REACH_BLOCK, end = min(f.size.x, start + REACH_BLOCK);
    for (uint x = start; x < end; x++) {
        int r = radii[gid.y * f.size.x + x];
        if (r != INVALID_RADIUS) widest = max(widest, abs(r));
    }
    reach[gid.y * blocks + gid.x] = uchar(widest);
}

/// Each source's kernel for the gather in one load: the table offset, and |radius| · 2 + near, or -1 where the
/// source spreads nothing (in focus, invalid, or no table).
kernel void lensSourceKeys(constant LensFrame& f [[buffer(0)]],
                           device const char* radii [[buffer(1)]],
                           device const int* keys [[buffer(2)]],
                           device const char* fieldX [[buffer(3)]],
                           device const char* fieldY [[buffer(4)]],
                           device int2* packed [[buffer(5)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= f.size.x || gid.y >= f.size.y) return;
    uint index = gid.y * f.size.x + gid.x;
    int r = radii[index];
    int2 value = int2(0, -1);
    if (r != 0 && r != INVALID_RADIUS) {
        int key = keys[((r + MAX_RADIUS) * 9 + int(fieldX[gid.x]) + 4) * 9 + int(fieldY[gid.y]) + 4];
        if (key >= 0) value = int2(key, abs(r) * 2 + (r > 0 ? 1 : 0));
    }
    packed[index] = value;
}

/// `CameraLensRender.sharpBackdrop`: the nearest ring of sharp pixels around a near edge, averaged.
inline bool sharpBackdrop(int x, int y, int radius, int width, int height, device const char* radii,
                          device const float4* source, thread float4& result) {
    const int2 directions[8] = {int2(-1, 0), int2(1, 0), int2(0, -1), int2(0, 1),
                                int2(-1, -1), int2(1, -1), int2(-1, 1), int2(1, 1)};
    for (int step = 1; step <= radius; step++) {
        float4 sum = float4(0);
        float count = 0;
        for (int k = 0; k < 8; k++) {
            int xx = x + directions[k].x * step, yy = y + directions[k].y * step;
            if (xx < 0 || xx >= width || yy < 0 || yy >= height) continue;
            int i = yy * width + xx;
            if (radii[i] == 0) {
                sum += source[i];
                count += 1;
            }
        }
        if (count > 0) {
            result = sum / count;
            return true;
        }
    }
    return false;
}

/// One output pixel of `CameraLensRender.scatter`. The CPU spreads each source's kernel rows into near or far
/// difference rows; here each pixel gathers the same kernel weights from every source within the halo, in a
/// fixed order. `tables` holds each used kernel (radius, field) densely, (2R + 1) rows by (2R + 1) columns.
kernel void lensScatter(constant LensFrame& f [[buffer(0)]],
                        device const float4* source [[buffer(1)]],
                        device const half4* boosted [[buffer(2)]],
                        device const char* radii [[buffer(3)]],
                        device const int2* packed [[buffer(4)]],
                        device const float* tables [[buffer(5)]],
                        device const uchar* reach [[buffer(8)]],
                        device float4* output [[buffer(9)]],
                        uint2 gid [[thread_position_in_grid]]) {
    int width = int(f.size.x), height = int(f.size.y), halo = int(f.size.z);
    int x = int(gid.x), y = int(gid.y);
    if (x >= width || y >= height) return;
    int index = y * width + x;
    int own = radii[index];
    if (own == INVALID_RADIUS) {
        output[index] = source[index];
        return;
    }
    int blocks = (width + REACH_BLOCK - 1) / REACH_BLOCK;
    int firstBlock = max(0, x - halo) / REACH_BLOCK, lastBlock = min(width - 1, x + halo) / REACH_BLOCK;
    float4 nearColor = float4(0), farColor = float4(0);
    float nearWeight = 0, farWeight = 0;
    for (int dy = -halo; dy <= halo; dy++) {
        // Row offset of this output pixel in the kernel of a source `dy` rows above it.
        int iy = clamp(y - dy, 0, height - 1);
        int rowReach = 0;
        for (int b = firstBlock; b <= lastBlock; b++) rowReach = max(rowReach, int(reach[iy * blocks + b]));
        if (rowReach < abs(dy)) continue;
        int span = min(halo, rowReach);
        if (f.size.w == 0) {
            // Every pupil lies inside its circle of radius R + 0.5 (squeeze, cat's eye and blades only cut it), so
            // this row's weights sit within |dx| < sqrt((R + 0.5)^2 - dy^2). A banded preview row uses its band's centre.
            float extent = float(rowReach) + 0.5f;
            span = min(span, int(sqrt(max(0.0f, extent * extent - float(dy * dy)))) + 1);
        }
        for (int dx = -span; dx <= span; dx++) {
            int ix = clamp(x - dx, 0, width - 1);
            int2 source = packed[iy * width + ix];
            if (source.y < 0) continue;
            int R = source.y >> 1;
            if (abs(dy) > R || abs(dx) > R) continue;
            float w = tables[source.x + (dy + R) * (2 * R + 1) + dx + R];
            if (w == 0) continue;
            float4 color = float4(boosted[iy * width + ix]);
            if ((source.y & 1) != 0) {
                nearColor += color * w;
                nearWeight += w;
            } else {
                farColor += color * w;
                farWeight += w;
            }
        }
    }
    float4 base = source[index];
    if (own != 0 && farWeight > 1e-8f) base = farColor / farWeight;
    if (nearWeight > 1e-8f) {
        float4 foreground = nearColor / nearWeight;
        if (own > 0 && farWeight <= 1e-8f && nearWeight < 0.999999f) {
            // A single depth layer has no hidden background: the nearest visible sharp surface behind this edge.
            float4 backdrop;
            base = sharpBackdrop(x, y, own, width, height, radii, source, backdrop) ? backdrop : foreground;
        }
        float coverage = min(1.0f, nearWeight);
        base = foreground * coverage + base * (1 - coverage);
    }
    output[index] = base;
}

/// The horizontal box spread of `approximateBokeh` at one source row: near and far colour, weight and weighted
/// vertical radius. `pupils` holds each (field, radius) box extent; `profiles` each axis profile, densely.
struct SpreadSample {
    float4 color;
    float weight;
    float weightedRadius;
    float2 pad;
};

kernel void lensRowSpread(constant LensFrame& f [[buffer(0)]],
                          device const half4* boosted [[buffer(1)]],
                          device const char* radii [[buffer(2)]],
                          device const int2* pupils [[buffer(3)]],
                          device const int* horizontalField [[buffer(4)]],
                          device const int* verticalField [[buffer(5)]],
                          device const float* profiles [[buffer(6)]],
                          device SpreadSample* near [[buffer(7)]],
                          device SpreadSample* far [[buffer(8)]],
                          uint2 gid [[thread_position_in_grid]]) {
    int width = int(f.size.x), height = int(f.size.y), halo = int(f.size.z);
    int x = int(gid.x), row = int(gid.y);
    if (x >= width || row >= height) return;
    int columns = 2 * halo + 1;
    SpreadSample n, fa;
    n.color = float4(0); n.weight = 0; n.weightedRadius = 0; n.pad = float2(0);
    fa = n;
    int rowField = verticalField[row];
    for (int o = -halo; o <= halo; o++) {
        int ix = clamp(x - o, 0, width - 1);
        int r = radii[row * width + ix];
        if (r == 0 || r == INVALID_RADIUS) continue;
        int2 pupil = pupils[rowField + horizontalField[ix] + abs(r)];
        if (abs(o) > pupil.x) continue;
        float w = profiles[pupil.x * columns + o + halo];
        if (w == 0) continue;
        float4 pixel = float4(boosted[row * width + ix]);
        if (r > 0) {
            n.color += pixel * w;
            n.weight += w;
            n.weightedRadius += w * float(pupil.y);
        } else {
            fa.color += pixel * w;
            fa.weight += w;
            fa.weightedRadius += w * float(pupil.y);
        }
    }
    near[row * width + x] = n;
    far[row * width + x] = fa;
}

/// The vertical spread of each row mixture with its coverage-weighted radius, then the near-over-far composite.
kernel void lensColumnSpread(constant LensFrame& f [[buffer(0)]],
                             device const float4* source [[buffer(1)]],
                             device const char* radii [[buffer(2)]],
                             device const float* profiles [[buffer(3)]],
                             device const SpreadSample* nearRows [[buffer(4)]],
                             device const SpreadSample* farRows [[buffer(5)]],
                             device float4* output [[buffer(6)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int width = int(f.size.x), height = int(f.size.y), halo = int(f.size.z);
    int x = int(gid.x), y = int(gid.y);
    if (x >= width || y >= height) return;
    float minimum = f.params.y;
    int columns = 2 * halo + 1;
    float4 nearColor = float4(0), farColor = float4(0);
    float nearWeight = 0, farWeight = 0;
    for (int o = -halo; o <= halo; o++) {
        int iy = clamp(y - o, 0, height - 1);
        SpreadSample n = nearRows[iy * width + x];
        if (n.weight > minimum) {
            int radius = min(halo, max(0, int(round(n.weightedRadius / n.weight))));
            if (abs(o) <= radius) {
                float w = profiles[radius * columns + o + halo];
                nearColor += n.color * w;
                nearWeight += n.weight * w;
            }
        }
        SpreadSample fa = farRows[iy * width + x];
        if (fa.weight > minimum) {
            int radius = min(halo, max(0, int(round(fa.weightedRadius / fa.weight))));
            if (abs(o) <= radius) {
                float w = profiles[radius * columns + o + halo];
                farColor += fa.color * w;
                farWeight += fa.weight * w;
            }
        }
    }
    int index = y * width + x;
    int radius = radii[index];
    // A sharp surface can still be covered by a blurred foreground.
    if (radius == INVALID_RADIUS || (radius == 0 && !(nearWeight > minimum))) {
        output[index] = source[index];
        return;
    }
    bool hasBackground = radius != 0 && farWeight > minimum;
    float4 base = hasBackground ? farColor / farWeight : source[index];
    if (nearWeight > minimum) {
        float4 nearValue = nearColor / nearWeight;
        if (radius > 0 && !hasBackground && nearWeight < 1 - minimum) {
            float4 backdrop;
            base = sharpBackdrop(x, y, radius, width, height, radii, source, backdrop) ? backdrop : nearValue;
        }
        float coverage = min(1.0f, nearWeight);
        output[index] = nearValue * coverage + base * (1 - coverage);
    } else {
        output[index] = base;
    }
}
"""#
}
