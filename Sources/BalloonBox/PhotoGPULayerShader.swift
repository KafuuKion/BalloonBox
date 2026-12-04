import Foundation

/// BX-41 layer capture (PSD layers and object export, BX-37) on the GPU. Each pixel's per-object contributions are
/// accumulated in a fixed order in thread memory and recorded as `PhotoLayerPixels` records: a code per pixel
/// (an owner covering the pixel completely, the plate, or a mixture) and, for mixtures, the contributions in a shared
/// pool. Where a pixel's entries land in the pool depends on scheduling, but each pixel's entries and their order do
/// not, so the captured layers are the same in every process.
enum PhotoGPULayerShader {
    /// Shared by the preview and the tracer: the per-pixel list (`[PhotoLayerContribution]` with `add`) and its record.
    static let common = #"""

// MARK: - BX-41 layer capture: per-pixel contributions

/// A `PhotoLayerContribution` in the pool: the owner's premultiplied linear Display P3 share of the pixel.
struct LayerEntry {
    float4 value;
    int owner;
    int pad0;
    int pad1;
    int pad2;
};

#define LAYER_MAX_OWNERS 8
constant int LAYER_PLATE = -1;

/// `[PhotoLayerContribution]` in first-added order. More owners than fit marks the frame for the CPU.
struct LayerList {
    int owners[LAYER_MAX_OWNERS];
    float4 values[LAYER_MAX_OWNERS];
    uint count;
    bool overflow;
};

inline void layerClear(thread LayerList& list) {
    list.count = 0;
    list.overflow = false;
}

/// `Array<PhotoLayerContribution>.add`: contributions without coverage are dropped.
inline void layerAdd(thread LayerList& list, int owner, float4 value) {
    if (!(value.w > 0)) return;
    for (uint i = 0; i < list.count; i++) {
        if (list.owners[i] == owner) {
            list.values[i] += value;
            return;
        }
    }
    if (list.count >= LAYER_MAX_OWNERS) {
        list.overflow = true;
        return;
    }
    list.owners[list.count] = owner;
    list.values[list.count] = value;
    list.count += 1;
}

/// `PhotoLayerPixels.record`. Codes: an owner index covering the pixel, -1 the plate, and -2 - (start * 16 + count)
/// a mixture of `count` pool entries from `start`. `status[0]` counts pool entries (past `capacity` the frame is
/// captured again with room for all), `status[1]` flags a pixel with more owners than a list holds.
/// `pooled` keeps a single covering owner's value too, for the matte's unoccluded samples.
inline void layerRecord(thread const LayerList& list, uint pixel, device int* codes, device LayerEntry* entries,
                        device atomic_uint* status, uint capacity, bool pooled = false) {
    if (list.overflow) {
        atomic_store_explicit(&status[1], 1u, memory_order_relaxed);
        codes[pixel] = LAYER_PLATE;
        return;
    }
    if (list.count == 0) {
        codes[pixel] = LAYER_PLATE;
        return;
    }
    if (!pooled && list.count == 1 && list.values[0].w == 1) {
        codes[pixel] = list.owners[0];
        return;
    }
    uint start = atomic_fetch_add_explicit(&status[0], list.count, memory_order_relaxed);
    if (start + list.count > capacity) {
        codes[pixel] = LAYER_PLATE;
        return;
    }
    for (uint i = 0; i < list.count; i++) {
        LayerEntry entry;
        entry.value = list.values[i];
        entry.owner = list.owners[i];
        entry.pad0 = 0;
        entry.pad1 = 0;
        entry.pad2 = 0;
        entries[start + i] = entry;
    }
    codes[pixel] = -2 - int(start * 16 + list.count);
}
"""#

    /// The layer tracer, compiled after `PhotoGPUShader.source` into its own library on the first photoreal capture.
    /// `photoTrace` with `LayerTrace` hooks: each camera sample's layers fold as `LayerSample.accumulate` does, in
    /// sample order, and each pixel's list is recorded when the pixel finishes.
    static let trace = #"""

// MARK: - BX-41 layer capture: photoreal tracer

/// Starts the pixel's next traced sample with its layer weight and plate change (`accumulate`'s `weight` and
/// `referencePlate - plate`): a guided sample's near or far input, else the pixel's own plate.
inline bool layerNextTrace(thread const Scene& s, thread PixelState& p, thread TraceState& t, thread LayerTrace& layer,
                           device const PixelRequest* requests, device const GuideRecord* guides) {
    if (!nextTrace(s, p, t, requests, guides)) return false;
    float count = float(s.frame->options.x);
    PixelRequest request = requests[p.index];
    layer.remaining = 1;
    layer.taken = float4(0);
    layer.terminal = LAYER_PLATE;
    layer.receiver = false;
    if (request.guide < 0) {
        layer.weight = 1 / count;
        layer.offset = float4(0);
    } else {
        GuideRecord g = guides[request.guide];
        bool near = p.phase == 0;
        float4 input = near ? g.nearInput : g.farInput;
        layer.weight = (near ? g.coverage.x : g.coverage.y) / count;
        layer.offset = float4(p.base.xyz - input.xyz, 0);
    }
    return true;
}

/// The rest of the sample goes to the surface that ended the camera's own path, or to the receiver shadow on an
/// opaque plate; a transparent plate keeps its unchanged transmittance where the sample allows it.
inline void layerFinishSample(thread LayerTrace& layer, float4 color, float4 plate, int shadowOwner) {
    int owner = layer.terminal >= 0 ? layer.terminal : (layer.receiver && plate.w == 1 ? shadowOwner : LAYER_PLATE);
    if (owner < 0) return;
    float4 residual = color - layer.taken;
    float remaining = layer.remaining;
    float coverage = plate.w == 1 ? remaining : min(remaining, max(0.0f, (residual.w - remaining * plate.w) / (1 - plate.w)));
    if (!(coverage > 0)) return;
    residual -= plate * (remaining - coverage);
    residual.w = coverage;
    layerAdd(layer.list, owner, layerP3((residual + layer.offset * coverage) * layer.weight));
}

/// `photoTrace` that also records each pixel's layers (`renderPhotoTransmission` with a layer capture).
kernel void photoTraceLayers(instance_acceleration_structure accel [[buffer(0)]],
                             constant FrameUniforms& frame [[buffer(1)]],
                             device const ObjectRecord* objects [[buffer(2)]],
                             device const SurfaceRecord* surfaces [[buffer(3)]],
                             device const MaterialRecord* materials [[buffer(4)]],
                             device const OpticsRecord* optics [[buffer(5)]],
                             device const EmitterRecord* emitters [[buffer(6)]],
                             device const float4* keyDisk [[buffer(7)]],
                             device const float2* pattern [[buffer(8)]],
                             device const TextureEntry* textures [[buffer(9)]],
                             device const PixelRequest* requests [[buffer(10)]],
                             device const GuideRecord* guides [[buffer(11)]],
                             device const half4* plate [[buffer(12)]],
                             device float4* outColor [[buffer(13)]],
                             device float* outDepth [[buffer(14)]],
                             device atomic_uint* cancelled [[buffer(15)]],
                             device atomic_uint* work [[buffer(16)]],
                             device const int* subjects [[buffer(17)]],
                             device int* codes [[buffer(18)]],
                             device LayerEntry* entries [[buffer(19)]],
                             device atomic_uint* layerStatus [[buffer(20)]],
                             constant uint4& layerOptions [[buffer(21)]]) {   // pool capacity, shadow owner, pooled
    Scene s;
    s.frame = &frame;
    s.objects = objects;
    s.surfaces = surfaces;
    s.materials = materials;
    s.optics = optics;
    s.emitters = emitters;
    s.keyDisk = keyDisk;
    s.pattern = pattern;
    s.textures = textures;

    PixelState p;
    TraceState t;
    LayerTrace layer;
    layer.subjects = subjects;
    int shadowOwner = int(layerOptions.y);
    bool tracing = false;
    while (true) {
        if (tracing) {
            TraceResult r;
            if (stepTrace(accel, s, t, r, layer)) {
                layerFinishSample(layer, r.color, t.base, shadowOwner);
                foldTrace(p, r, requests, guides);
                tracing = layerNextTrace(s, p, t, layer, requests, guides);
                if (!tracing) {
                    finishPixel(frame, p, requests, outColor, outDepth);
                    layerRecord(layer.list, p.index, codes, entries, layerStatus, layerOptions.x, layerOptions.z != 0);
                }
            }
        }
        uint want = tracing ? 0u : 1u;
        uint wanted = simd_sum(want);
        if (wanted < min(FETCH_TOGETHER, simd_sum(1u))) continue;
        uint offset = simd_prefix_exclusive_sum(want);
        uint first = 0;
        if (simd_is_first()) first = atomic_fetch_add_explicit(work, wanted, memory_order_relaxed);
        first = simd_broadcast_first(first);
        if (tracing) continue;
        uint item = first + offset;
        if (item >= frame.request.x || atomic_load_explicit(cancelled, memory_order_relaxed) != 0) break;
        beginPixel(frame, p, frame.request.y + item, requests, plate);
        layerClear(layer.list);
        tracing = layerNextTrace(s, p, t, layer, requests, guides);
        if (!tracing) {
            finishPixel(frame, p, requests, outColor, outDepth);
            layerRecord(layer.list, p.index, codes, entries, layerStatus, layerOptions.x, layerOptions.z != 0);
        }
    }
}
"""#

    /// Appended to the preview library (`PhotoGPUShader.source`, which includes `common`, then the preview's source).
    static let preview = #"""

// MARK: - BX-41 layer capture: lightweight preview

struct PreviewLayerTargets {
    half4 color [[color(0)]];
    float depth [[color(1)]];
    int owner [[color(2)]];
};

/// `previewFragment` that also writes the draw's layer owner (`rasterizePhotoObjects` with `ownersByID`). The
/// owner follows the colour through the depth test, as `writeOpaque` stores both.
fragment PreviewLayerTargets previewLayerFragment(PreviewVertexOut in [[stage_in]],
                                                  constant PreviewFrame& f [[buffer(0)]],
                                                  constant PreviewDraw& d [[buffer(1)]],
                                                  device const ObjectRecord& o [[buffer(2)]],
                                                  device const MaterialRecord* materials [[buffer(3)]],
                                                  device const TextureEntry* textures [[buffer(4)]],
                                                  device const EmitterRecord* emitters [[buffer(5)]],
                                                  constant int& owner [[buffer(7)]]) {
    PreviewLayerTargets out;
    float depth = NEAR_DEPTH / in.position.z;
    if (!isfinite(depth) || !(depth > 0)) discard_fragment();
    out.depth = depth;
    out.owner = owner;
    if (in.mode != 2) {
        float4 value = in.mode == 1 ? float4(in.color.xyz, 1) : in.flatColor;
        out.color = half4(clamp(value, -65504.0f, 65504.0f));
        return out;
    }
    float4 linearSRGB;
    if (!previewMaterialSample(in, f, d, o, materials, textures, emitters, linearSRGB)) discard_fragment();
    out.color = half4(clamp(float4(fromLinearSRGB(linearSRGB.xyz), linearSRGB.w), -65504.0f, 65504.0f));
    return out;
}

/// `addVisible`: the pixel's blended fragments before `limit`, nearest first (the reverse of the composite's order,
/// with the same fragment kept where one draw meets a pixel twice at one depth), then the opaque owner behind them.
/// Fragments of objects that are not captured still attenuate what lies behind them.
inline void layerVisible(thread LayerList& list, uint head, device const FragmentNode* nodes, device const int* keyOwner,
                         float limit, int opaqueOwner, float4 opaqueColor) {
    float remaining = 1;
    bool started = false;
    float lastDepth = 0;
    uint lastKey = 0;
    while (head != LIST_END) {
        bool found = false;
        FragmentNode best;
        for (uint i = head; i != LIST_END; i = nodes[i].next) {
            FragmentNode n = nodes[i];
            if (!(n.depth > 0 && n.depth < limit)) continue;
            if (started && !(n.depth > lastDepth || (n.depth == lastDepth && n.key < lastKey))) continue;
            if (!found) {
                best = n;
                found = true;
            } else if (n.depth != best.depth) {
                if (n.depth < best.depth) best = n;
            } else if (n.key != best.key) {
                if (n.key > best.key) best = n;
            } else if (fragmentColorPrecedes(n.color, best.color)) {
                best = n;
            }
        }
        if (!found) break;
        int owner = keyOwner[best.key];
        float3 rgb = fromLinearSRGB(best.color.xyz);
        float4 source = float4(rgb * best.color.w, best.color.w);
        if (owner >= 0) layerAdd(list, owner, source * remaining);
        remaining *= 1 - best.color.w;
        started = true;
        lastDepth = best.depth;
        lastKey = best.key;
        if (remaining <= 0) return;
    }
    if (opaqueOwner >= 0) layerAdd(list, opaqueOwner, opaqueColor * remaining);
}

/// `PhotoLayerPixels.blend`: `keep` of the recorded contributions (an owner covering the pixel contributes the
/// observed colour) plus `1 - keep` of `toward`, without the contributions left with no coverage.
inline void layerBlend(thread LayerList& list, float4 observed, float keep, thread const LayerList& toward, bool hasToward) {
    if (list.count == 1 && list.values[0].w == 1) list.values[0] = observed;
    for (uint i = 0; i < list.count; i++) list.values[i] *= keep;
    if (hasToward) {
        for (uint j = 0; j < toward.count; j++) {
            float4 share = toward.values[j] * (1 - keep);
            bool merged = false;
            for (uint i = 0; i < list.count; i++) {
                if (list.owners[i] == toward.owners[j]) {
                    list.values[i] += share;
                    merged = true;
                    break;
                }
            }
            if (merged) continue;
            if (list.count >= LAYER_MAX_OWNERS) {
                list.overflow = true;
                continue;
            }
            list.owners[list.count] = toward.owners[j];
            list.values[list.count] = share;
            list.count += 1;
        }
        list.overflow = list.overflow || toward.overflow;
    }
    uint kept = 0;
    for (uint i = 0; i < list.count; i++) {
        if (!(list.values[i].w > 0)) continue;
        list.owners[kept] = list.owners[i];
        list.values[kept] = list.values[i];
        kept += 1;
    }
    list.count = kept;
}

/// Layer records of the preview composite (`compositeLinear` with `layerCapture`, hard per-pixel depth test), moved
/// to the BX-39 matte where it changes the occlusion (`PhotoOcclusionMatte.apply` with layers). Runs before
/// `matteApply`, on the composite's own colour. Where `matteApply` decontaminates an edge pixel (BB-D30), the
/// background layer's colour behind the layers goes to `plates` (`PhotoLayerPixels.plates`); every other pixel of the
/// matte region gets NaN there.
kernel void previewLayers(constant CompositeFrame& c [[buffer(0)]],
                          constant MatteFrame& m [[buffer(1)]],
                          constant uint4& options [[buffer(2)]],      // has matte, pool capacity, has fragments
                          device const half4* plate [[buffer(3)]],
                          device const float* map [[buffer(4)]],
                          device const half4* output [[buffer(5)]],
                          device const float* virtualDepth [[buffer(6)]],
                          device const uint* heads [[buffer(7)]],
                          device const FragmentNode* nodes [[buffer(8)]],
                          device const int* keyOwner [[buffer(9)]],
                          device const float* hard [[buffer(10)]],
                          device const float* soft [[buffer(11)]],
                          device int* codes [[buffer(12)]],
                          device LayerEntry* entries [[buffer(13)]],
                          device atomic_uint* status [[buffer(14)]],
                          device const float* alpha [[buffer(15)]],
                          device const float* foregroundLanes [[buffer(16)]],
                          device float4* plates [[buffer(17)]],
                          texture2d<half, access::read> color [[texture(0)]],
                          texture2d<float, access::read> depth [[texture(1)]],
                          texture2d<int, access::read> owners [[texture(2)]],
                          uint2 gid [[thread_position_in_grid]]) {
    uint width = c.size.x, height = c.size.y;
    if (gid.x >= width || gid.y >= height) return;
    uint pixel = gid.y * width + gid.x;
    float photo = compositeMapDepth(c, map, int(gid.x), int(gid.y));
    float nearest = isfinite(photo) ? photo * c.scale.x : INFINITY;
    float4 objectColor = float4(color.read(gid));
    float objectDepth = depth.read(gid).x;
    int objectOwner = owners.read(gid).x;
    float4 opaqueColor = float4(plate[pixel]);
    int opaqueOwner = LAYER_PLATE;
    if (objectColor.w == 1 && objectDepth > 0 && objectDepth < nearest) {
        opaqueColor = objectColor;
        nearest = objectDepth;
        opaqueOwner = objectOwner;
    }
    uint head = options.z != 0 ? heads[pixel] : LIST_END;
    LayerList list;
    layerClear(list);
    if (head == LIST_END) {
        if (opaqueOwner >= 0) layerAdd(list, opaqueOwner, opaqueColor);
    } else {
        layerVisible(list, head, nodes, keyOwner, nearest, opaqueOwner, opaqueColor);
    }
    int x = int(gid.x) - m.region.y, y = int(gid.y) - m.region.x;
    int rw = matteWidth(m), rh = matteHeight(m);
    bool inMatte = options.x != 0 && x >= 0 && y >= 0 && x < rw && y < rh;
    float4 replacement = float4(NAN);
    if (inMatte && isfinite(virtualDepth[pixel])) {
        int local = y * rw + x;
        float target = soft[local];
        if (fabs(target - hard[local]) > 1e-4f) {
            float4 background = float4(plate[pixel]);
            float4 open = background;
            float openNearest = INFINITY;
            int openOwner = LAYER_PLATE;
            if (objectColor.w == 1 && objectDepth > 0 && objectDepth < INFINITY) {
                open = objectColor;
                openNearest = objectDepth;
                openOwner = objectOwner;
            }
            float4 openOpaque = open;
            if (head != LIST_END) open = compositeFragments(open, openNearest, head, nodes);
            float4 observed = float4(output[pixel]);
            float4 axis = open - background;
            float length = dot(axis, axis);
            if (length > 1e-10f) {
                float occlusion = min(1.0f, max(0.0f, dot(observed - open, background - open) / length));
                LayerList toward;
                layerClear(toward);
                bool moves = true;
                if (target >= occlusion) {
                    moves = occlusion < 1;
                    if (moves) layerBlend(list, observed, (1 - target) / (1 - occlusion), toward, false);
                } else {
                    if (head == LIST_END) {
                        if (openOwner >= 0) layerAdd(toward, openOwner, openOpaque);
                    } else {
                        layerVisible(toward, head, nodes, keyOwner, openNearest, openOwner, openOpaque);
                    }
                    layerBlend(list, observed, target / occlusion, toward, true);
                }
                // BB-D30: `blend` with `foreground` — the plate's own share behind the layers takes c·F.
                float4 cleaned = moves ? matteDecontaminate(m, alpha, foregroundLanes, local, gid, target, background.xyz)
                                       : float4(0);
                float4 foreground = cleaned.w > 0 ? cleaned.w * float4(cleaned.xyz, background.w) : float4(0);
                if (foreground.w > 0) {
                    float covered = 0;
                    for (uint i = 0; i < list.count; i++) covered += list.values[i].w;
                    float rest = 1 - covered;
                    if (rest > 1e-6f) replacement = background + (foreground - foreground.w * background) / rest;
                }
            }
        }
    }
    if (inMatte) plates[y * rw + x] = replacement;
    layerRecord(list, pixel, codes, entries, status, options.y);
}

/// One object rendered alone over transparency (`projectedLayerSources`): its opaque raster, then its blended
/// fragments in front of it, farther first. Full precision, over the source region only.
kernel void previewLayerSource(constant int4& region [[buffer(0)]],        // top, left, bottom, right
                               constant uint4& options [[buffer(1)]],      // has fragments, frame width
                               device const uint* heads [[buffer(2)]],
                               device const FragmentNode* nodes [[buffer(3)]],
                               device float4* source [[buffer(4)]],
                               texture2d<half, access::read> color [[texture(0)]],
                               texture2d<float, access::read> depth [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
    int rw = region.w - region.y, rh = region.z - region.x;
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    uint2 frame = uint2(uint(region.y) + gid.x, uint(region.x) + gid.y);
    float4 value = float4(color.read(frame));
    float limit = depth.read(frame).x;
    if (options.x != 0) {
        uint head = heads[frame.y * options.y + frame.x];
        if (head != LIST_END) value = compositeFragments(value, limit, head, nodes);
    }
    source[gid.y * uint(rw) + gid.x] = value;
}
"""#
}
