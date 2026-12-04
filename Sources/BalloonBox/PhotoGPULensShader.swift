import Foundation

/// BX-41 stage 3: Metal source of the photographic lens, compiled on its own. Every kernel mirrors a CPU routine in
/// single precision and in a fixed summation order, so a frame is the same in every process:
/// - `lensBoost`: the highlight gain `CameraBokehPupil.boosted` of each source pixel;
/// - `lensPackKeys` / `lensRuns`: each source's kernel as one word, and where its run of equal kernels ends in its row;
/// - `lensGather`: `CameraLensRender.scatter` (and its preview pupil) as a gather over the same kernels: each output
///   pixel sums every source whose pupil covers it, near and far kept apart, then composites them. A threadgroup
///   shares each source row's prefix sums; a run of equal kernels adds a kernel row as one term per constant span;
/// - `lensRowSpread` / `lensColumnSpread`: the two separable box spreads of `approximateBokeh`.
enum PhotoGPULensShader {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

constant int INVALID_RADIUS = -128;
constant int MAX_RADIUS = 40;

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

constant uint NO_KERNEL = 0xffffffffu;
// The gather's threadgroup: one simdgroup per output row, and each simdgroup loads one source row of a batch.
#define TILE_WIDTH 32
#define TILE_HEIGHT 8
#define BATCH_ROWS TILE_HEIGHT
#define SEGMENT_MAX (TILE_WIDTH + 2 * 40)
#define SEGMENT_CHUNKS ((SEGMENT_MAX + 31) / 32)

/// One row of a kernel (`CameraLensRender.GatherKernels.Row`): its nonzero columns lo...hi (lo > hi when empty) as
/// `count` contiguous constant spans from `steps`, the first and last span weights, the row's total weight and the
/// cursor entry of its column 0.
struct KernelRow {
    short lo;
    short hi;
    uint steps;
    uint count;
    uint cursor;
    float first;
    float last;
    float total;
    float pad;
};

/// A constant span of a kernel row and the change from the previous span's weight.
struct KernelStep {
    short first;
    short last;
    float weight;
    float delta;
};

/// Each source's kernel as one word: its first kernel row << 7 | |radius| << 1 | near, or NO_KERNEL where the source
/// spreads nothing (in focus, invalid, or no kernel).
kernel void lensPackKeys(constant LensFrame& f [[buffer(0)]],
                         device const char* radii [[buffer(1)]],
                         device const int* keys [[buffer(2)]],
                         device const char* fieldX [[buffer(3)]],
                         device const char* fieldY [[buffer(4)]],
                         device uint* packed [[buffer(5)]],
                         uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= f.size.x || gid.y >= f.size.y) return;
    uint index = gid.y * f.size.x + gid.x;
    int r = radii[index];
    uint value = NO_KERNEL;
    if (r != 0 && r != INVALID_RADIUS) {
        int key = keys[((r + MAX_RADIUS) * 9 + int(fieldX[gid.x]) + 4) * 9 + int(fieldY[gid.y]) + 4];
        if (key >= 0) value = (uint(key) << 7) | (uint(abs(r)) << 1) | (r > 0 ? 1u : 0u);
    }
    packed[index] = value;
}

/// The last column of each source's run of equal kernels in its row.
kernel void lensRuns(constant LensFrame& f [[buffer(0)]],
                     device const uint* packed [[buffer(1)]],
                     device ushort* runEnd [[buffer(2)]],
                     uint row [[thread_position_in_grid]]) {
    if (row >= f.size.y) return;
    int width = int(f.size.x);
    device const uint* keys = packed + row * width;
    device ushort* ends = runEnd + row * width;
    int end = width - 1;
    uint next = keys[width - 1];
    ends[width - 1] = ushort(end);
    for (int x = width - 2; x >= 0; x--) {
        uint key = keys[x];
        if (key != next) end = x;
        next = key;
        ends[x] = ushort(end);
    }
}

/// The source row segment of one threadgroup, prefetched by one simdgroup.
struct SegmentLoad {
    uint key[SEGMENT_CHUNKS];
    ushort end[SEGMENT_CHUNKS];
    half4 color[SEGMENT_CHUNKS];
};

inline void loadSegment(thread SegmentLoad& load, int sourceRow, int segmentStart, int width, int height, uint lane,
                        device const uint* packed, device const ushort* runEnd, device const half4* boosted) {
    int iy = clamp(sourceRow, 0, height - 1);
    for (int k = 0; k < SEGMENT_CHUNKS; k++) {
        int i = iy * width + clamp(segmentStart + k * 32 + int(lane), 0, width - 1);
        load.key[k] = packed[i];
        load.end[k] = runEnd[i];
        load.color[k] = boosted[i];
    }
}

/// One output pixel of `CameraLensRender.scatter`. A 32 × 8 threadgroup reads each source row once for the tile's
/// columns ± halo (the border repeated, as on the CPU), with inclusive prefix sums of the boosted colour and where
/// each run of equal kernels ends. A simdgroup is one output row; for each source row it walks the runs in its window
/// together, and every lane adds the run's kernel row as one term per constant span: the sources dx = a...b sum to
/// q[-a] - q[-b - 1], and contiguous spans share their ends, so a row is its first weight at lo, a weight step at each
/// inner span start and its last weight past hi. Rows are summed in a fixed order, with no atomics.
kernel void lensGather(constant LensFrame& f [[buffer(0)]],
                       device const float4* source [[buffer(1)]],
                       device const half4* boosted [[buffer(2)]],
                       device const char* radii [[buffer(3)]],
                       device const uint* packed [[buffer(4)]],
                       device const ushort* runEnd [[buffer(5)]],
                       device const KernelRow* rows [[buffer(6)]],
                       device const KernelStep* steps [[buffer(7)]],
                       device const uchar2* cursor [[buffer(8)]],
                       device float4* output [[buffer(9)]],
                       device atomic_uint* cancelled [[buffer(10)]],
                       uint2 group [[threadgroup_position_in_grid]],
                       uint2 local [[thread_position_in_threadgroup]],
                       uint lane [[thread_index_in_simdgroup]],
                       uint simd [[simdgroup_index_in_threadgroup]]) {
    threadgroup uint segmentKey[BATCH_ROWS][SEGMENT_MAX];
    threadgroup uchar segmentEnd[BATCH_ROWS][SEGMENT_MAX];
    threadgroup float4 segmentPrefix[BATCH_ROWS][SEGMENT_MAX + 1];
    threadgroup int segmentReach[BATCH_ROWS];
    threadgroup uint stopped;

    // A cancelled frame's tiles not yet started are dropped; its output is never read. One read per tile keeps
    // the whole threadgroup on the same side of its barriers.
    if (local.x == 0 && local.y == 0) stopped = atomic_load_explicit(cancelled, memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (stopped != 0) return;

    int width = int(f.size.x), height = int(f.size.y), halo = int(f.size.z);
    bool banded = f.size.w != 0;
    int segment = TILE_WIDTH + 2 * halo;
    int x0 = int(group.x) * TILE_WIDTH, y0 = int(group.y) * TILE_HEIGHT;
    int x = x0 + int(local.x), y = y0 + int(local.y);
    int segmentStart = x0 - halo, lastRow = y0 + TILE_HEIGHT - 1 + halo;
    float4 nearColor = float4(0), farColor = float4(0);
    float nearWeight = 0, farWeight = 0;

    // Each simdgroup prefetches one source row of the next batch while the current batch is summed.
    SegmentLoad load;
    int batch = y0 - halo;
    loadSegment(load, batch + int(simd), segmentStart, width, height, lane, packed, runEnd, boosted);
    for (; batch <= lastRow; batch += BATCH_ROWS) {
        threadgroup_barrier(mem_flags::mem_threadgroup);
        int sourceRow = batch + int(simd);
        float4 carry = float4(0);
        int widest = -1;
        if (sourceRow <= lastRow) {
            widest = 0;
            for (int k = 0; k < SEGMENT_CHUNKS; k++) {
                if (k * 32 >= segment) break;
                int e = k * 32 + int(lane);
                bool inside = e < segment;
                float4 inclusive = simd_prefix_inclusive_sum(inside ? float4(load.color[k]) : float4(0));
                if (inside) {
                    int last = int(load.end[k]);
                    // A run reaching the right border continues into the repeated border.
                    int end = last == width - 1 ? segment - 1 : min(segment - 1, last - segmentStart);
                    segmentEnd[simd][e] = uchar(end);
                    segmentKey[simd][e] = load.key[k];
                    segmentPrefix[simd][e + 1] = carry + inclusive;
                    if (load.key[k] != NO_KERNEL) widest = max(widest, int((load.key[k] >> 1) & 63u));
                }
                carry += simd_broadcast(inclusive, 31);
            }
            widest = simd_max(widest);
        }
        if (lane == 0) {
            segmentPrefix[simd][0] = float4(0);
            segmentReach[simd] = widest;
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (batch + BATCH_ROWS <= lastRow) {
            int next = batch + BATCH_ROWS + int(simd);
            loadSegment(load, next, segmentStart, width, height, lane, packed, runEnd, boosted);
        }
        for (int j = 0; j < BATCH_ROWS; j++) {
            int reach = segmentReach[j];
            int dy = y - (batch + j);
            if (abs(dy) > reach) continue;
            int span = reach;
            if (!banded) {
                // Every pupil lies inside its circle of radius R + 0.5 (squeeze, cat's eye and blades only cut it).
                float extent = float(reach) + 0.5f;
                span = min(span, int(sqrt(max(0.0f, extent * extent - float(dy * dy)))) + 1);
            }
            int centre = int(local.x) + halo;
            threadgroup const float4* q = &segmentPrefix[j][centre + 1];
            int e = halo - span, windowEnd = TILE_WIDTH - 1 + halo + span;
            while (e <= windowEnd) {
                uint key = segmentKey[j][e];
                int last = min(int(segmentEnd[j][e]), windowEnd);
                int R = int((key >> 1) & 63u);
                if (key != NO_KERNEL && abs(dy) <= R) {
                    KernelRow row = rows[(key >> 7) + uint(dy + R)];
                    int dxHi = min(int(row.hi), centre - e), dxLo = max(int(row.lo), centre - last);
                    if (dxLo <= dxHi) {
                        float4 color;
                        float weight;
                        if (dxLo == int(row.lo) && dxHi == int(row.hi)) {
                            // The run covers the whole kernel row.
                            color = q[-dxLo] * row.first - q[-dxHi - 1] * row.last;
                            weight = row.total;
                            for (uint s = row.steps + 1; s < row.steps + row.count; s++) {
                                KernelStep step = steps[s];
                                color += q[-int(step.first)] * step.delta;
                            }
                        } else {
                            uint first = row.steps + cursor[row.cursor + dxLo].x;
                            uint stop = row.steps + cursor[row.cursor + dxHi].y;
                            KernelStep head = steps[first], tail = steps[stop - 1];
                            color = q[-dxLo] * head.weight - q[-dxHi - 1] * tail.weight;
                            weight = float(dxHi + 1) * tail.weight - float(dxLo) * head.weight;
                            for (uint s = first + 1; s < stop; s++) {
                                KernelStep step = steps[s];
                                color += q[-int(step.first)] * step.delta;
                                weight -= float(step.first) * step.delta;
                            }
                        }
                        if ((key & 1u) != 0) {
                            nearColor += color;
                            nearWeight += weight;
                        } else {
                            farColor += color;
                            farWeight += weight;
                        }
                    }
                }
                e = last + 1;
            }
        }
    }
    if (x >= width || y >= height) return;
    int index = y * width + x;
    int own = radii[index];
    if (own == INVALID_RADIUS) {
        output[index] = source[index];
        return;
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
