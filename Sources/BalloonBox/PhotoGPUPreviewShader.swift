import Foundation

/// BX-41 stage 2: Metal source of the lightweight preview. It is compiled after `PhotoGPUShader.source`, in its
/// own library, and reuses that file's record layouts and helpers (`ObjectRecord`, `MaterialRecord`,
/// `EmitterRecord`, `texel`, `baseColor`, `incidence`, `castsOpaque`) without changing them.
/// Every function mirrors a CPU routine in single precision:
/// - `previewVertex` / `previewFragment`: `rasterizePhotoObjects` (PhotoProjection.swift), opaque and alpha-mask;
/// - `previewShadowNodes` / `previewShadowApply`: `previewShadowedSurface` (PhotoTransmission.swift);
/// - `previewComposite`: `compositeLinear` with the hard per-pixel depth test (FixedCameraPhoto.swift);
/// - `matte*`: `PhotoOcclusionRefinement.matte` and `PhotoOcclusionEdgeGuide.refine` (PhotoOcclusion*.swift);
/// - `matteApply`: `PhotoOcclusionMatte.apply`.
enum PhotoGPUPreviewShader {
    static let source = #"""

// MARK: - BX-41 stage 2: lightweight preview

constant uint DRAW_NORMALS = 1u << 0;
constant uint DRAW_REVERSED = 1u << 1;
constant uint DRAW_MATERIAL = 1u << 2;

struct PreviewFrame {
    float4 right;       // world camera basis
    float4 up;
    float4 forward;
    float4 eye;         // world eye
    float4 lens;        // width, height, focal x, focal y
    float4 center;      // principal point in pixels
    float4 toScreen;    // 2x2 by columns
    float4 toCamera;
    float4 keyView;     // view-space key direction, w: lighting enabled
    float4 keyWorld;    // world key direction, w: has key light
    float4 key;         // key radiance
    float4 fill;        // fill radiance
    float4 light;       // view-space preview light without photo lighting
    uint4 counts;       // emitters, width, height
};

struct PreviewDraw {
    float4 offset;       // object position minus eye
    float4 size;
    float4 orientation;  // quaternion: imaginary xyz, real w
    float4 swatch;       // sRGB swatch
    float4 albedo;       // linear sRGB swatch
    uint4 info;          // flags, material, face count, vertex count
};

inline float3 rotateQ(float4 q, float3 v) {
    float3 t = 2.0f * cross(q.xyz, v);
    return v + q.w * t + cross(q.xyz, t);
}

inline float3 toViewBasis(constant PreviewFrame& f, float3 offset) {
    return float3(dot(f.right.xyz, offset), dot(f.up.xyz, offset), dot(f.forward.xyz, offset));
}

inline float srgbToLinear(float value) {
    float x = fabs(value);
    float y = x <= 0.04045f ? x / 12.92f : pow((x + 0.055f) / 1.055f, 2.4f);
    return value < 0 ? -y : y;
}

inline float3 previewEmitters(constant PreviewFrame& f, device const EmitterRecord* emitters, float3 normal, float3 point) {
    float3 light = float3(0);
    for (uint i = 0; i < f.counts.x; i++) {
        Incidence inc = incidence(emitters[i], point, true);
        float cosine = max(0.0f, dot(normal, inc.direction));
        if (!(cosine > 0) || !(inc.scale > 0)) continue;
        light += emitters[i].radiance.xyz * (inc.scale * cosine);
    }
    return light;
}

/// `PhotoLighting.Shading.linearColor` for an unshadowed surface, in view space.
inline float3 previewLit(constant PreviewFrame& f, device const EmitterRecord* emitters, float3 albedo, float3 normal, float3 point) {
    float3 light = f.fill.xyz + f.key.xyz * max(0.0f, dot(normal, f.keyView.xyz));
    if (f.counts.x > 0) light += previewEmitters(f, emitters, normal, point);
    return albedo * light;
}

/// `previewColor` of `rasterizePhotoObjects`.
inline float4 previewColor(constant PreviewFrame& f, constant PreviewDraw& d, device const EmitterRecord* emitters,
                           float3 normal, float3 point) {
    float3 lit;
    if (f.keyView.w != 0) {
        lit = previewLit(f, emitters, d.albedo.xyz, normal, point);
    } else {
        float brightness = 0.58f + 0.42f * min(1.0f, max(0.0f, dot(normal, f.light.xyz)));
        float3 s = d.swatch.xyz * brightness;
        lit = float3(srgbToLinear(s.x), srgbToLinear(s.y), srgbToLinear(s.z));
    }
    return float4(fromLinearSRGB(lit), 1);
}

struct PreviewVertexOut {
    float4 position [[position]];
    float4 color;
    float3 bary;
    float3 view;
    float4 flatColor [[flat]];
    float3 faceNormal [[flat]];
    float3 facing [[flat]];
    uint face [[flat]];
    uint mode [[flat]];   // 0 flat colour, 1 vertex colours, 2 material
};

inline float3 previewViewPoint(constant PreviewFrame& f, constant PreviewDraw& d, float3 local) {
    return toViewBasis(f, d.offset.xyz + rotateQ(d.orientation, local * d.size.xyz));
}

inline float3 previewViewNormal(constant PreviewFrame& f, constant PreviewDraw& d, float3 local) {
    return toViewBasis(f, rotateQ(d.orientation, local / d.size.xyz));
}

/// A mesh tangent (handedness in w) in view space, unit as `PhotoObject.worldTangents` makes it. The camera basis may be
/// left-handed: the frame keeps its bitangent only with w multiplied by the basis's determinant sign, as
/// `rasterizePhotoObjects` does.
inline float4 previewViewTangent(constant PreviewFrame& f, constant PreviewDraw& d, float4 local) {
    float3 turned = rotateQ(d.orientation, local.xyz * d.size.xyz);
    float len = length(turned);
    if (!(len > 0) || !isfinite(len)) return float4(0);
    float handedness = dot(cross(f.right.xyz, f.up.xyz), f.forward.xyz) < 0 ? -1.0f : 1.0f;
    return float4(toViewBasis(f, turned / len), local.w * handedness);
}

vertex PreviewVertexOut previewVertex(uint vid [[vertex_id]],
                                      constant PreviewFrame& f [[buffer(0)]],
                                      constant PreviewDraw& d [[buffer(1)]],
                                      device const float4* positions [[buffer(2)]],
                                      device const uint* indices [[buffer(3)]],
                                      device const float4* normals [[buffer(4)]],
                                      device const EmitterRecord* emitters [[buffer(5)]],
                                      device const MaterialRecord* materials [[buffer(6)]]) {
    PreviewVertexOut out;
    out.position = float4(0, 0, 0, 1);
    out.color = float4(0);
    out.bary = float3(0);
    out.view = float3(0);
    out.flatColor = float4(0);
    out.faceNormal = float3(0);
    out.facing = float3(0);
    uint face = vid / 3, corner = vid - face * 3;
    out.face = face;
    out.mode = 0;
    uint3 idx = uint3(indices[3 * face], indices[3 * face + 1], indices[3 * face + 2]);
    uint vertexCount = d.info.w;
    if (idx.x >= vertexCount || idx.y >= vertexCount || idx.z >= vertexCount) return out;
    float3 a = previewViewPoint(f, d, positions[idx.x].xyz);
    float3 b = previewViewPoint(f, d, positions[idx.y].xyz);
    float3 c = previewViewPoint(f, d, positions[idx.z].xyz);
    if (!all(isfinite(a)) || !all(isfinite(b)) || !all(isfinite(c))) return out;
    float3 n = cross(b - a, c - a);
    float len = length(n);
    if (!(len > 0) || !isfinite(len)) return out;
    float3 p = corner == 0 ? a : (corner == 1 ? b : c);
    uint flags = d.info.x;
    bool reversed = (flags & DRAW_REVERSED) != 0;
    if ((flags & DRAW_MATERIAL) != 0) {
        device const MaterialRecord& m = materials[d.info.y];
        float3 oriented = reversed ? n : -n;
        float3 geometric = oriented / len;
        bool front = dot(oriented, a) <= 0;
        if ((m.modes.x & MAT_DOUBLE_SIDED) == 0 && !front) return out;
        out.faceNormal = geometric;
        out.facing = front ? geometric : -geometric;
        out.bary = corner == 0 ? float3(1, 0, 0) : (corner == 1 ? float3(0, 1, 0) : float3(0, 0, 1));
        out.mode = 2;
    } else {
        bool smooth = false;
        if ((flags & DRAW_NORMALS) != 0) {
            float3 na = previewViewNormal(f, d, normals[idx.x].xyz);
            float3 nb = previewViewNormal(f, d, normals[idx.y].xyz);
            float3 nc = previewViewNormal(f, d, normals[idx.z].xyz);
            float la = length(na), lb = length(nb), lc = length(nc);
            if (la > 0 && lb > 0 && lc > 0 && isfinite(la) && isfinite(lb) && isfinite(lc)) {
                float3 outward = reversed ? n : -n;
                float side = dot(outward, a) <= 0 ? 1.0f : -1.0f;
                float3 own = corner == 0 ? na / la : (corner == 1 ? nb / lb : nc / lc);
                out.color = previewColor(f, d, emitters, side * own, p);
                out.mode = 1;
                smooth = true;
            }
        }
        if (!smooth) {
            float3 facingNormal = (dot(n, a) <= 0 ? n : -n) / len;
            out.flatColor = previewColor(f, d, emitters, facingNormal, (a + b + c) / 3);
        }
    }
    out.view = p;
    // Screen pixels with reversed depth NEAR / z. Clipping keeps z >= NEAR, as the CPU clips at the near plane.
    float2 v = float2(p.x, -p.y);
    float4 tm = f.toScreen;
    float2 oriented = float2(tm.x * v.x + tm.z * v.y, tm.y * v.x + tm.w * v.y);
    float2 screen = f.center.xy * p.z + f.lens.zw * oriented;   // pixel coordinates times z
    float2 ndc = float2(screen.x / f.lens.x * 2 - p.z, p.z - screen.y / f.lens.y * 2);
    out.position = float4(ndc, NEAR_DEPTH, p.z);
    return out;
}

struct PreviewTargets {
    half4 color [[color(0)]];
    float depth [[color(1)]];
};

/// `rasterizeMaterial`'s colour of one material fragment: linear sRGB and opacity, or false where the CPU skips the
/// sample (alpha-mask cutoff, zero blend alpha, a non-finite value).
inline bool previewMaterialSample(thread const PreviewVertexOut& in, constant PreviewFrame& f, constant PreviewDraw& d,
                                  device const ObjectRecord& o, device const MaterialRecord* materials,
                                  device const TextureEntry* textures, device const EmitterRecord* emitters,
                                  thread float4& linearSRGB) {
    device const MaterialRecord& m = materials[d.info.y];
    Scene s;
    s.frame = nullptr;
    s.objects = nullptr;
    s.surfaces = nullptr;
    s.materials = materials;
    s.optics = nullptr;
    s.emitters = emitters;
    s.keyDisk = nullptr;
    s.pattern = nullptr;
    s.textures = textures;
    uint face = in.face;
    uint3 idx = uint3(o.indices[3 * face], o.indices[3 * face + 1], o.indices[3 * face + 2]);
    float3 w = in.bary;
    uint flags = m.modes.x;
    float3 localNormal = in.facing;
    if ((d.info.x & DRAW_NORMALS) != 0) {
        float3 interpolated = w.x * previewViewNormal(f, d, o.normals[idx.x].xyz) +
                              w.y * previewViewNormal(f, d, o.normals[idx.y].xyz) +
                              w.z * previewViewNormal(f, d, o.normals[idx.z].xyz);
        if (dot(interpolated, interpolated) > 0) {
            interpolated = normalize(interpolated);
            // As `rasterizeMaterial`: the smooth normal picks the side, then the normal map bends it.
            float side = 1;
            if (dot(interpolated, in.faceNormal) < 0) side = -side;
            if ((flags & MAT_DOUBLE_SIDED) != 0 && dot(side * interpolated, in.facing) < 0) side = -side;
            if (m.normalTextures.x >= 0 && o.tangents != nullptr) {
                interpolated = mappedNormalAlong(s, m, o, idx, w, interpolated,
                                                 w.x * previewViewTangent(f, d, o.tangents[idx.x]) +
                                                 w.y * previewViewTangent(f, d, o.tangents[idx.y]) +
                                                 w.z * previewViewTangent(f, d, o.tangents[idx.z]));
            }
            localNormal = side * interpolated;
        }
    }
    bool hull = (flags & MAT_OUTLINE_HULL) != 0;
    float3 normal = hull ? -normalize(localNormal) : normalize(localNormal);
    bool shaded = f.keyView.w != 0;
    float illumination = dot(normal, shaded ? f.keyView.xyz : f.light.xyz);
    float brightness = shaded ? 1.0f : 0.58f + 0.42f * max(0.0f, illumination);
    float4 baseTexel = texel(s, m, o, m.textures.x, m.sets.x, idx, w);
    float4 base = baseColor(m, baseTexel, o, idx, w);
    uint mode = m.modes.y;
    float opacity = 1;
    if (mode == 1 && !(base.w >= m.params.x)) return false;
    if (mode == 2) {
        if (!(base.w > 0)) return false;
        opacity = min(1.0f, base.w);
    }
    float3 litColor = base.xyz;
    float4 sampled;
    if ((flags & MAT_TOON) == 0) {
        sampled = float4(litColor * brightness, opacity);
    } else {
        float4 shadeSample = texel(s, m, o, m.textures.y, m.sets.y, idx, w);
        float3 shade = shadeSample.xyz * m.shade.xyz;
        float feather = 1 - m.shade.w;
        float shifted = toonIllumination(s, m, o, idx, w, illumination);
        float amount = feather > 0 ? min(1.0f, max(0.0f, (shifted + feather) / (2 * feather))) : (shifted >= 0 ? 1.0f : 0.0f);
        sampled = float4(mix(shade, litColor, amount), opacity);
    }
    if (!all(isfinite(sampled))) return false;
    float3 lit;
    float3 mtoonLight = float3(1);
    if (!shaded) {
        lit = sampled.xyz;
    } else if ((flags & MAT_TOON) == 0) {
        lit = previewLit(f, emitters, sampled.xyz, normal, in.view);
    } else {
        float3 added = f.counts.x > 0 ? unshadowedEmitters(emitters, f.counts.x, normal, in.view) : float3(0);
        lit = mtoonShade(sampled.xyz, litColor, normal, f.right.xyz, f.up.xyz, f.forward.xyz,
                         f.keyView.xyz, f.keyWorld.w, f.key.xyz, f.fill.xyz, added,
                         m.params.z, m.params.w, mtoonLight);
    }
    float3 rgb;
    if (hull && (flags & MAT_OUTLINE) != 0) {
        rgb = m.outline.xyz * mix(float3(1), lit, m.outline.w);
    } else {
        rgb = lit;
        if ((flags & MAT_EMISSION) != 0) {
            float3 emission = m.emission.xyz;
            if (m.textures.z >= 0) {
                float2 uv;
                if (uvAt(o, m.sets.z, idx, w, uv)) {
                    emission *= animatedTexture(s, m, o, m.textures.z, uv, idx, w).xyz;
                } else {
                    emission = float3(0);
                }
            }
            rgb += emission;
        }
    }
    if (m.textures.w >= 0 || (flags & MAT_RIM) != 0) {
        float2 relative = (in.position.xy - f.center.xy) / f.lens.zw;
        float4 t = f.toCamera;
        float2 offset = float2(t.x * relative.x + t.z * relative.y, t.y * relative.x + t.w * relative.y);
        float3 towardsEye = float3(-offset.x, offset.y, -1);
        // The rim lighting mix uses the light this pass multiplies into the surface colour.
        float3 light = ((flags & MAT_RIM) != 0 && shaded) ? ((flags & MAT_TOON) != 0 ? mtoonLight : previewLit(f, emitters, float3(1), normal, in.view)) : float3(1);
        rgb += mtoonRim(s, m, o, idx, w, normal, towardsEye, light);
    }
    linearSRGB = float4(rgb, sampled.w);
    return true;
}

fragment PreviewTargets previewFragment(PreviewVertexOut in [[stage_in]],
                                        constant PreviewFrame& f [[buffer(0)]],
                                        constant PreviewDraw& d [[buffer(1)]],
                                        device const ObjectRecord& o [[buffer(2)]],
                                        device const MaterialRecord* materials [[buffer(3)]],
                                        device const TextureEntry* textures [[buffer(4)]],
                                        device const EmitterRecord* emitters [[buffer(5)]]) {
    PreviewTargets out;
    float depth = NEAR_DEPTH / in.position.z;
    if (!isfinite(depth) || !(depth > 0)) discard_fragment();
    out.depth = depth;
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

// MARK: Blended transparent fragments

/// One blended fragment of `rasterizeMaterial` (a `ProjectedFragment`), in a per-pixel list.
struct FragmentNode {
    float4 color;    // linear sRGB, straight alpha
    float depth;
    uint key;        // `ProjectedFragment.fartherFirst`'s tie order: object ID string, then surface index
    uint next;
    uint pad;
};

struct TransparentDraw {
    uint key;
    uint flags;      // 1: hidden where an earlier author queue of the actor is nearer; 2: writes this queue's depth
    uint capacity;   // nodes
    uint width;
};

constant uint LIST_END = 0xffffffffu;
constant uint TRANSPARENT_LIMITED = 1u;
constant uint TRANSPARENT_RECORDS_DEPTH = 2u;

/// Appends each blended fragment to its pixel's list. A depth-writing draw has its own cleared depth attachment
/// with the test before this function, so a fragment arrives here only where it is nearest of the draw's earlier
/// triangles, as the CPU's per-draw `transparentDepth` rejects it, whatever its alpha.
[[early_fragment_tests]]
fragment void previewTransparentFragment(PreviewVertexOut in [[stage_in]],
                                         constant PreviewFrame& f [[buffer(0)]],
                                         constant PreviewDraw& d [[buffer(1)]],
                                         device const ObjectRecord& o [[buffer(2)]],
                                         device const MaterialRecord* materials [[buffer(3)]],
                                         device const TextureEntry* textures [[buffer(4)]],
                                         device const EmitterRecord* emitters [[buffer(5)]],
                                         constant TransparentDraw& t [[buffer(6)]],
                                         device atomic_uint* heads [[buffer(7)]],
                                         device FragmentNode* nodes [[buffer(8)]],
                                         device atomic_uint* counter [[buffer(9)]],
                                         device const float* limit [[buffer(10)]],
                                         device atomic_uint* written [[buffer(11)]]) {
    float depth = NEAR_DEPTH / in.position.z;
    if (!isfinite(depth) || !(depth > 0)) return;
    uint2 position = uint2(in.position.xy);
    uint pixel = position.y * t.width + position.x;
    // Positive floats order as their bits.
    if ((t.flags & TRANSPARENT_RECORDS_DEPTH) != 0) atomic_fetch_min_explicit(&written[pixel], as_type<uint>(depth), memory_order_relaxed);
    // A nearer draw of an earlier author queue of the same actor hides this fragment, even at zero alpha.
    if ((t.flags & TRANSPARENT_LIMITED) != 0 && limit[pixel] < depth) return;
    float4 linearSRGB;
    if (!previewMaterialSample(in, f, d, o, materials, textures, emitters, linearSRGB)) return;
    uint index = atomic_fetch_add_explicit(counter, 1u, memory_order_relaxed);
    if (index >= t.capacity) return;
    nodes[index].color = linearSRGB;
    nodes[index].depth = depth;
    nodes[index].key = t.key;
    nodes[index].next = atomic_exchange_explicit(&heads[pixel], index, memory_order_relaxed);
}

/// The CPU rasterizer's `precedes`: the half-precision colours in x, y, z order.
inline bool fragmentColorPrecedes(float4 a, float4 b) {
    half3 x = half3(a.xyz), y = half3(b.xyz);
    if (x.x != y.x) return x.x < y.x;
    if (x.y != y.y) return x.y < y.y;
    if (x.z != y.z) return x.z < y.z;
    // Equal at half precision: any fixed choice keeps frames deterministic.
    if (a.x != b.x) return a.x < b.x;
    if (a.y != b.y) return a.y < b.y;
    if (a.z != b.z) return a.z < b.z;
    return a.w < b.w;
}

/// Whether `a` composites before (behind) `b`: `ProjectedFragment.fartherFirst`. One draw's fragments at the same
/// pixel and depth are one fragment (`rasterizeMaterial` keeps the colour that precedes).
inline bool fragmentBefore(FragmentNode a, FragmentNode b) {
    if (a.depth != b.depth) return a.depth > b.depth;
    if (a.key != b.key) return a.key < b.key;
    return fragmentColorPrecedes(a.color, b.color);
}

/// The pixel's fragments nearer than `limit`, composited farther first over `destination` (`compositeLinear`).
inline float4 compositeFragments(float4 destination, float limit, uint head, device const FragmentNode* nodes) {
    bool started = false;
    float lastDepth = INFINITY;
    uint lastKey = 0;
    while (true) {
        bool found = false;
        FragmentNode best;
        for (uint i = head; i != LIST_END; i = nodes[i].next) {
            FragmentNode n = nodes[i];
            if (!(n.depth > 0 && n.depth < limit)) continue;
            // Only fragments after the last composited depth and tie key.
            if (started && !(n.depth < lastDepth || (n.depth == lastDepth && n.key > lastKey))) continue;
            if (!found || fragmentBefore(n, best)) {
                best = n;
                found = true;
            }
        }
        if (!found) break;
        float3 rgb = fromLinearSRGB(best.color.xyz);
        float4 source = float4(rgb * best.color.w, best.color.w);
        destination = source + destination * (1 - source.w);
        started = true;
        lastDepth = best.depth;
        lastKey = best.key;
    }
    return destination;
}

/// The nearest blended fragment with coverage (all listed fragments have some), or infinity.
inline float nearestFragment(uint head, device const FragmentNode* nodes) {
    float nearest = INFINITY;
    for (uint i = head; i != LIST_END; i = nodes[i].next) {
        float depth = nodes[i].depth;
        if (nodes[i].color.w > 0 && depth > 0) nearest = min(nearest, depth);
    }
    return nearest;
}

/// A painted object's own nearest surface also counts its blended fragments (`nearestVirtualDepth`).
kernel void previewMaskFragments(constant uint4& size [[buffer(0)]],      // width, height, mask index
                                 device const uint* heads [[buffer(1)]],
                                 device const FragmentNode* nodes [[buffer(2)]],
                                 device const int* maskOfKey [[buffer(3)]],
                                 texture2d<float, access::read_write> depth [[texture(0)]],
                                 uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= size.x || gid.y >= size.y) return;
    uint head = heads[gid.y * size.x + gid.x];
    if (head == LIST_END) return;
    float nearest = depth.read(gid).x;
    if (!(isfinite(nearest) && nearest > 0)) nearest = INFINITY;
    bool changed = false;
    for (uint i = head; i != LIST_END; i = nodes[i].next) {
        if (maskOfKey[nodes[i].key] != int(size.z)) continue;
        float d = nodes[i].depth;
        if (nodes[i].color.w > 0 && d > 0 && d < nearest) {
            nearest = d;
            changed = true;
        }
    }
    if (changed) depth.write(float4(nearest, 0, 0, 0), gid);
}

// MARK: Preview shadows

struct ShadowScene {
    device const ObjectRecord* objects;
    device const SurfaceRecord* surfaces;
    device const MaterialRecord* materials;
    device const TextureEntry* textures;
};

inline float previewDepthAt(texture2d<float, access::read> depth, int x, int y, uint width, uint height) {
    if (x < 0 || y < 0 || x >= int(width) || y >= int(height)) return 0;
    float value = depth.read(uint2(x, y)).x;
    return isfinite(value) && value > 0 ? value : 0;
}

inline float3 previewPixelDirection(constant PreviewFrame& f, float2 sample) {
    float2 relative = (sample - f.center.xy) / f.lens.zw;
    float4 m = f.toCamera;
    float2 offset = float2(m.x * relative.x + m.z * relative.y, m.y * relative.x + m.w * relative.y);
    return normalize(f.forward.xyz + offset.x * f.right.xyz - offset.y * f.up.xyz);
}

inline float3 previewPixelPosition(constant PreviewFrame& f, int x, int y, float z) {
    float3 direction = previewPixelDirection(f, float2(x, y) + 0.5f);
    return f.eye.xyz + z / dot(direction, f.forward.xyz) * direction;
}

inline bool previewOccluded(instance_acceleration_structure accel, thread const Scene& s, float3 origin, float3 direction,
                            float minimum, float maximum) {
    if (!(minimum < maximum)) return false;
    ray r(origin, direction, minimum, maximum);
    intersection_params params;
    params.accept_any_intersection(true);
    intersection_query<triangle_data, instancing> query(r, accel, params);
    while (query.next()) {
        if (query.get_candidate_intersection_type() == intersection_type::triangle) {
            if (castsOpaque(s, query.get_candidate_instance_id(), query.get_candidate_primitive_id(),
                            query.get_candidate_triangle_barycentric_coord(), direction)) {
                query.commit_triangle_intersection();
                // Any blocker hides the light; stop searching.
                query.abort();
            }
        }
    }
    return query.get_committed_intersection_type() == intersection_type::triangle;
}

/// `factor(x, y)` of `previewShadowedSurface`: the ratio of shadowed to open light, or w = 0 without a surface.
inline float4 previewShadowFactor(instance_acceleration_structure accel, thread const Scene& s, constant PreviewFrame& f,
                                  device const EmitterRecord* emitters, texture2d<float, access::read> depth, int x, int y) {
    uint width = f.counts.y, height = f.counts.z;
    float z = previewDepthAt(depth, x, y, width, height);
    if (z == 0) return float4(1, 1, 1, 0);
    float3 point = previewPixelPosition(f, x, y, z);
    float3 du = float3(0), dv = float3(0);
    bool hasU = false, hasV = false;
    for (int sign = 1; sign >= -1; sign -= 2) {
        if (hasU) break;
        float other = previewDepthAt(depth, x + sign, y, width, height);
        if (other > 0 && fabs(other - z) < 0.05f * z) {
            du = float(sign) * (previewPixelPosition(f, x + sign, y, other) - point);
            hasU = true;
        }
    }
    for (int sign = 1; sign >= -1; sign -= 2) {
        if (hasV) break;
        float other = previewDepthAt(depth, x, y + sign, width, height);
        if (other > 0 && fabs(other - z) < 0.05f * z) {
            dv = float(sign) * (previewPixelPosition(f, x, y + sign, other) - point);
            hasV = true;
        }
    }
    float3 towardEye = normalize(f.eye.xyz - point);
    float3 normal = towardEye;
    if (hasU && hasV) {
        float3 c = cross(du, dv);
        if (dot(c, c) > 0) {
            normal = normalize(c);
            if (dot(normal, towardEye) < 0) normal = -normal;
        }
    }
    float3 viewNormal = toViewBasis(f, normal);
    float3 open = previewLit(f, emitters, float3(1), viewNormal, toViewBasis(f, point - f.eye.xyz));
    float roundoff = 2e-3f * z;
    float3 origin = point + roundoff * normal + 0.5f * roundoff * towardEye;
    float3 blocked = float3(0);
    if (f.keyWorld.w != 0) {
        float cosine = dot(normal, f.keyWorld.xyz);
        if (cosine > 0 && previewOccluded(accel, s, origin, f.keyWorld.xyz, roundoff, INFINITY)) blocked += f.key.xyz * cosine;
    }
    for (uint i = 0; i < f.counts.x; i++) {
        device const EmitterRecord& e = emitters[i];
        if (e.worldDirection.w == 0) continue;
        Incidence inc = incidence(e, origin, false);
        float cosine = dot(normal, inc.direction);
        if (!(cosine > 0) || !(inc.scale > 0)) continue;
        if (previewOccluded(accel, s, origin, inc.direction, roundoff, inc.distance - roundoff)) {
            blocked += e.radiance.xyz * inc.scale * cosine;
        }
    }
    if (all(blocked == float3(0))) return float4(1, 1, 1, 1);
    return float4(open.x > 0 ? max(0.0f, open.x - blocked.x) / open.x : 1,
                  open.y > 0 ? max(0.0f, open.y - blocked.y) / open.y : 1,
                  open.z > 0 ? max(0.0f, open.z - blocked.z) / open.z : 1, 1);
}

inline Scene shadowScene(device const ObjectRecord* objects, device const SurfaceRecord* surfaces,
                         device const MaterialRecord* materials, device const TextureEntry* textures) {
    Scene s;
    s.frame = nullptr;
    s.objects = objects;
    s.surfaces = surfaces;
    s.materials = materials;
    s.optics = nullptr;
    s.emitters = nullptr;
    s.keyDisk = nullptr;
    s.pattern = nullptr;
    s.textures = textures;
    return s;
}

kernel void previewShadowNodes(instance_acceleration_structure accel [[buffer(0)]],
                               constant PreviewFrame& f [[buffer(1)]],
                               device const ObjectRecord* objects [[buffer(2)]],
                               device const SurfaceRecord* surfaces [[buffer(3)]],
                               device const MaterialRecord* materials [[buffer(4)]],
                               device const TextureEntry* textures [[buffer(5)]],
                               device const EmitterRecord* emitters [[buffer(6)]],
                               device float4* nodes [[buffer(7)]],
                               constant uint4& grid [[buffer(8)]],   // columns, rows, step
                               texture2d<float, access::read> depth [[texture(0)]],
                               uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= grid.x || gid.y >= grid.y) return;
    Scene s = shadowScene(objects, surfaces, materials, textures);
    int x = min(int(gid.x * grid.z), int(f.counts.y) - 1), y = min(int(gid.y * grid.z), int(f.counts.z) - 1);
    nodes[gid.y * grid.x + gid.x] = previewShadowFactor(accel, s, f, emitters, depth, x, y);
}

kernel void previewShadowApply(instance_acceleration_structure accel [[buffer(0)]],
                               constant PreviewFrame& f [[buffer(1)]],
                               device const ObjectRecord* objects [[buffer(2)]],
                               device const SurfaceRecord* surfaces [[buffer(3)]],
                               device const MaterialRecord* materials [[buffer(4)]],
                               device const TextureEntry* textures [[buffer(5)]],
                               device const EmitterRecord* emitters [[buffer(6)]],
                               device const float4* nodes [[buffer(7)]],
                               constant uint4& grid [[buffer(8)]],
                               texture2d<float, access::read> depth [[texture(0)]],
                               texture2d<half, access::read_write> color [[texture(1)]],
                               uint2 gid [[thread_position_in_grid]]) {
    uint width = f.counts.y, height = f.counts.z;
    if (gid.x >= width || gid.y >= height) return;
    int x = int(gid.x), y = int(gid.y);
    float z = previewDepthAt(depth, x, y, width, height);
    if (z == 0) return;
    int step = int(grid.z);
    int column = x / step, row = y / step;
    float fx = float(x - column * step) / float(step), fy = float(y - row * step) / float(step);
    float3 sum = float3(0);
    float weight = 0;
    float3 corners[4];
    int found = 0;
    bool complete = true;
    for (int k = 0; k < 4; k++) {
        int dc = k & 1, dr = k >> 1;
        float wk = (dc == 0 ? 1 - fx : fx) * (dr == 0 ? 1 - fy : fy);
        int nodeX = min((column + dc) * step, int(width) - 1), nodeY = min((row + dr) * step, int(height) - 1);
        float4 value = nodes[(row + dr) * int(grid.x) + column + dc];
        float nodeDepth = previewDepthAt(depth, nodeX, nodeY, width, height);
        if (value.w == 0 || nodeDepth == 0 || !(fabs(nodeDepth - z) < 0.03f * z)) {
            complete = false;
            continue;
        }
        corners[found++] = value.xyz;
        sum += wk * value.xyz;
        weight += wk;
    }
    bool uniform = complete;
    for (int k = 1; k < found && uniform; k++) {
        float3 d = fabs(corners[k] - corners[0]);
        if (!(max(d.x, max(d.y, d.z)) < 0.02f)) uniform = false;
    }
    float3 shadow;
    if (uniform && weight > 0) {
        shadow = sum / weight;
    } else {
        Scene s = shadowScene(objects, surfaces, materials, textures);
        float4 traced = previewShadowFactor(accel, s, f, emitters, depth, x, y);
        shadow = traced.w == 0 ? float3(1) : traced.xyz;
    }
    if (all(shadow == float3(1))) return;
    float4 pixel = float4(color.read(gid));
    float3 rgb = fromLinearSRGB(toLinearSRGB(pixel.xyz) * shadow);
    color.write(half4(clamp(float4(rgb, pixel.w), -65504.0f, 65504.0f)), gid);
}

// MARK: Composite

struct CompositeFrame {
    uint4 size;          // width, height, map width, map height
    float4 scale;        // depth scale, has photo depth (aligned), records depth, has blended fragments
};

/// The photo's camera depth at a pixel by `ScreenDepth.value`: the nearest map sample, or infinity.
inline float compositeMapDepth(constant CompositeFrame& c, device const float* map, int x, int y) {
    if (c.scale.y == 0) return INFINITY;
    uint column = uint((2 * x + 1) * int(c.size.z) / (2 * int(c.size.x)));
    uint row = uint((2 * y + 1) * int(c.size.w) / (2 * int(c.size.y)));
    float sample = map[row * c.size.z + column];
    return isfinite(sample) && sample > 0 ? sample : INFINITY;
}

kernel void previewComposite(constant CompositeFrame& c [[buffer(0)]],
                             device const half4* plate [[buffer(1)]],
                             device const float* map [[buffer(2)]],
                             device half4* output [[buffer(3)]],
                             device float* visibleDepth [[buffer(4)]],
                             device float* virtualDepth [[buffer(5)]],
                             device atomic_int* bounds [[buffer(6)]],
                             device const uint* heads [[buffer(7)]],
                             device const FragmentNode* nodes [[buffer(8)]],
                             texture2d<half, access::read> color [[texture(0)]],
                             texture2d<float, access::read> depth [[texture(1)]],
                             uint2 gid [[thread_position_in_grid]]) {
    uint width = c.size.x, height = c.size.y;
    if (gid.x >= width || gid.y >= height) return;
    uint pixel = gid.y * width + gid.x;
    float photo = compositeMapDepth(c, map, int(gid.x), int(gid.y));
    float nearest = isfinite(photo) ? photo * c.scale.x : INFINITY;
    float4 objectColor = float4(color.read(gid));
    float objectDepth = depth.read(gid).x;
    float4 destination = float4(plate[pixel]);
    bool present = isfinite(objectDepth) && objectDepth > 0;
    float virtualValue = present ? objectDepth : INFINITY;
    uint head = c.scale.w != 0 ? heads[pixel] : LIST_END;
    // The z-buffer's surface, then blended fragments with coverage, in front of opaque faces too.
    if (head != LIST_END) virtualValue = min(virtualValue, nearestFragment(head, nodes));
    if (objectColor.w == 1 && objectDepth > 0 && objectDepth < nearest) {
        destination = objectColor;
        nearest = objectDepth;
    }
    if (head != LIST_END) destination = compositeFragments(destination, nearest, head, nodes);
    output[pixel] = half4(clamp(destination, -65504.0f, 65504.0f));
    if (c.scale.z != 0) {
        float visible = virtualValue;
        float photoNearest = isfinite(photo) ? photo * c.scale.x : INFINITY;
        if (isfinite(photoNearest) && photoNearest > 0) visible = min(visible, photoNearest);
        visibleDepth[pixel] = visible;
    }
    virtualDepth[pixel] = virtualValue;
    present = isfinite(virtualValue);
    if (present) {
        atomic_fetch_min_explicit(&bounds[0], int(gid.y), memory_order_relaxed);
        atomic_fetch_min_explicit(&bounds[1], int(gid.x), memory_order_relaxed);
        atomic_fetch_max_explicit(&bounds[2], int(gid.y) + 1, memory_order_relaxed);
        atomic_fetch_max_explicit(&bounds[3], int(gid.x) + 1, memory_order_relaxed);
    }
}

// MARK: Occlusion matte (over the region, local coordinates)

struct MatteFrame {
    int4 region;         // top, left, bottom, right
    uint4 size;          // frame width, frame height, map width, map height
    float4 depth;        // depth scale, reach, cap, blur strength
    float4 model;        // focus, gain, sharpness, analysis long edge
    float4 proximity;    // lower, upper, render long edge, has model
    int4 guide;          // has guide, step, block radius, unused
    int4 blocks;         // top, left, bottom, right
    int4 jump;           // step of this jump flood pass; box pass: direction, block radius
    int4 foreground;     // decontaminates (BB-D30), unused
};

inline int matteWidth(constant MatteFrame& m) { return m.region.w - m.region.y; }
inline int matteHeight(constant MatteFrame& m) { return m.region.z - m.region.x; }

/// Seeds of the nearest-site flood: each site's own local index, else -1.
kernel void matteSeedVirtual(constant MatteFrame& m [[buffer(0)]],
                             device const float* virtualDepth [[buffer(1)]],
                             device int* sites [[buffer(2)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    uint pixel = uint(m.region.x + int(gid.y)) * m.size.x + uint(m.region.y + int(gid.x));
    sites[local] = isfinite(virtualDepth[pixel]) ? local : -1;
}

/// One jump-flood pass (Rong and Tan 2006) toward the nearest site.
kernel void matteJumpFlood(constant MatteFrame& m [[buffer(0)]],
                           device const int* input [[buffer(1)]],
                           device int* output [[buffer(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid.x), y = int(gid.y);
    if (x >= rw || y >= rh) return;
    int step = m.jump.x;
    int best = input[y * rw + x];
    int bestDistance = 0x7fffffff;
    if (best >= 0) {
        int dx = x - best % rw, dy = y - best / rw;
        bestDistance = dx * dx + dy * dy;
    }
    for (int j = -1; j <= 1; j++) {
        for (int i = -1; i <= 1; i++) {
            if (i == 0 && j == 0) continue;
            int nx = x + i * step, ny = y + j * step;
            if (nx < 0 || ny < 0 || nx >= rw || ny >= rh) continue;
            int candidate = input[ny * rw + nx];
            if (candidate < 0) continue;
            int dx = x - candidate % rw, dy = y - candidate / rw;
            int distance = dx * dx + dy * dy;
            if (distance < bestDistance || (distance == bestDistance && candidate < best)) {
                best = candidate;
                bestDistance = distance;
            }
        }
    }
    output[y * rw + x] = best;
}

/// The hard occlusion at pixel centres, and the map depth each pixel's photo sample has.
kernel void matteHard(constant MatteFrame& m [[buffer(0)]],
                      constant CompositeFrame& c [[buffer(1)]],
                      device const float* map [[buffer(2)]],
                      device const float* virtualDepth [[buffer(3)]],
                      device const int* sites [[buffer(4)]],
                      device float* hard [[buffer(5)]],
                      device float* mapDepth [[buffer(6)]],
                      uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid.x), y = int(gid.y);
    if (x >= rw || y >= rh) return;
    int local = y * rw + x;
    int fx = m.region.y + x, fy = m.region.x + y;
    float sample = compositeMapDepth(c, map, fx, fy);
    mapDepth[local] = sample;
    float photo = isfinite(sample) ? sample * m.depth.x : INFINITY;
    int site = sites[local];
    float limit = m.depth.y;
    float value = 0;
    if (site >= 0) {
        int dx = x - site % rw, dy = y - site / rw;
        if (dx * dx + dy * dy <= int(ceil(limit * limit))) {
            float virtualValue = virtualDepth[uint(m.region.x + site / rw) * m.size.x + uint(m.region.y + site % rw)];
            if (isfinite(photo) && !(virtualValue < photo)) value = 1;
        }
    }
    hard[local] = value;
}

inline float3 matteGuideValue(half4 pixel) {
    return sqrt(clamp(float3(pixel.xyz), 0.0f, 1.0f));
}

/// Block averages of the guide, the hard matte and their products (`PhotoOcclusionEdgeGuide.refine`).
kernel void matteGuideBlocks(constant MatteFrame& m [[buffer(0)]],
                             device const half4* plate [[buffer(1)]],
                             device const float* hard [[buffer(2)]],
                             device float* channels [[buffer(3)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x;
    if (int(gid.x) >= bw || int(gid.y) >= bh) return;
    int s = m.guide.y;
    int rw = matteWidth(m);
    int by = m.blocks.x + int(gid.y), bx = m.blocks.y + int(gid.x);
    int top = max(m.region.x, by * s), bottom = min(m.region.z, by * s + s);
    int left = max(m.region.y, bx * s), right = min(m.region.w, bx * s + s);
    float3 guide = float3(0);
    float p = 0;
    for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
            guide += matteGuideValue(plate[uint(y) * m.size.x + uint(x)]);
            p += hard[(y - m.region.x) * rw + x - m.region.y];
        }
    }
    float n = float((bottom - top) * (right - left));
    guide /= n;
    p /= n;
    int count = bw * bh, i = int(gid.y) * bw + int(gid.x);
    channels[i] = guide.x; channels[count + i] = guide.y; channels[2 * count + i] = guide.z; channels[3 * count + i] = p;
    channels[4 * count + i] = guide.x * guide.x; channels[5 * count + i] = guide.x * guide.y;
    channels[6 * count + i] = guide.x * guide.z; channels[7 * count + i] = guide.y * guide.y;
    channels[8 * count + i] = guide.y * guide.z; channels[9 * count + i] = guide.z * guide.z;
    channels[10 * count + i] = guide.x * p; channels[11 * count + i] = guide.y * p; channels[12 * count + i] = guide.z * p;
}

/// One separable pass of the clamped box mean over `lanes` channel-major lanes. jump.x: 0 rows, 1 columns;
/// jump.y: the radius in blocks.
kernel void matteBlockBox(constant MatteFrame& m [[buffer(0)]],
                          device const float* input [[buffer(1)]],
                          device float* output [[buffer(2)]],
                          constant uint& lanes [[buffer(3)]],
                          uint3 gid [[thread_position_in_grid]]) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x;
    int x = int(gid.x), y = int(gid.y), lane = int(gid.z);
    if (x >= bw || y >= bh || lane >= int(lanes)) return;
    int radius = m.jump.y;
    int base = lane * bw * bh;
    float sum = 0;
    int count;
    if (m.jump.x == 0) {
        int lo = max(0, x - radius), hi = min(bw - 1, x + radius);
        for (int k = lo; k <= hi; k++) sum += input[base + y * bw + k];
        count = hi - lo + 1;
    } else {
        int lo = max(0, y - radius), hi = min(bh - 1, y + radius);
        for (int k = lo; k <= hi; k++) sum += input[base + k * bw + x];
        count = hi - lo + 1;
    }
    output[base + y * bw + x] = sum / float(count);
}

kernel void matteGuideCoefficients(constant MatteFrame& m [[buffer(0)]],
                                   device const float* c [[buffer(1)]],
                                   device float* ab [[buffer(2)]],
                                   constant float& epsilon [[buffer(3)]],
                                   uint2 gid [[thread_position_in_grid]]) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x;
    if (int(gid.x) >= bw || int(gid.y) >= bh) return;
    int count = bw * bh, i = int(gid.y) * bw + int(gid.x);
    float3 mean = float3(c[i], c[count + i], c[2 * count + i]);
    float meanP = c[3 * count + i];
    float rr = c[4 * count + i] - mean.x * mean.x + epsilon, rg = c[5 * count + i] - mean.x * mean.y;
    float rb = c[6 * count + i] - mean.x * mean.z, gg = c[7 * count + i] - mean.y * mean.y + epsilon;
    float gb = c[8 * count + i] - mean.y * mean.z, bb = c[9 * count + i] - mean.z * mean.z + epsilon;
    float3 cov = float3(c[10 * count + i], c[11 * count + i], c[12 * count + i]) - mean * meanP;
    float c00 = gg * bb - gb * gb, c01 = gb * rb - rg * bb, c02 = rg * gb - gg * rb;
    float c11 = rr * bb - rb * rb, c12 = rg * rb - rr * gb, c22 = rr * gg - rg * rg;
    float determinant = rr * c00 + rg * c01 + rb * c02;
    float4 result = float4(0, 0, 0, meanP);
    if (determinant > 0 && isfinite(determinant)) {
        float3 a = float3(c00 * cov.x + c01 * cov.y + c02 * cov.z,
                          c01 * cov.x + c11 * cov.y + c12 * cov.z,
                          c02 * cov.x + c12 * cov.y + c22 * cov.z) / determinant;
        result = float4(a, meanP - dot(a, mean));
    }
    ab[i] = result.x; ab[count + i] = result.y; ab[2 * count + i] = result.z; ab[3 * count + i] = result.w;
}

/// q = mean(a) · I + mean(b) at full resolution, bilinear between block centres.
kernel void matteGuideFilter(constant MatteFrame& m [[buffer(0)]],
                             device const half4* plate [[buffer(1)]],
                             device const float* ab [[buffer(2)]],
                             device float* filtered [[buffer(3)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x, count = bw * bh;
    int x = m.region.y + int(gid.x), y = m.region.x + int(gid.y);
    float step = float(m.guide.y);
    float u = (float(x) + 0.5f) / step - 0.5f - float(m.blocks.y);
    float v = (float(y) + 0.5f) / step - 0.5f - float(m.blocks.x);
    float fu = floor(u), fv = floor(v);
    int x0 = min(bw - 1, max(0, int(fu))), x1 = min(bw - 1, max(0, int(fu) + 1));
    int y0 = min(bh - 1, max(0, int(fv))), y1 = min(bh - 1, max(0, int(fv) + 1));
    float tx = u - fu, ty = v - fv;
    float4 lanes;
    for (int k = 0; k < 4; k++) {
        int base = k * count;
        float top = ab[base + y0 * bw + x0] * (1 - tx) + ab[base + y0 * bw + x1] * tx;
        float bottom = ab[base + y1 * bw + x0] * (1 - tx) + ab[base + y1 * bw + x1] * tx;
        lanes[k] = top * (1 - ty) + bottom * ty;
    }
    float3 guide = matteGuideValue(plate[uint(y) * m.size.x + uint(x)]);
    float q = lanes.x * guide.x + lanes.y * guide.y + lanes.z * guide.z + lanes.w;
    filtered[int(gid.y) * rw + int(gid.x)] = min(1.0f, max(0.0f, q));
}

/// The local contrast stretch of `PhotoOcclusionEdgeGuide.sharpen`.
kernel void matteGuideSharpen(constant MatteFrame& m [[buffer(0)]],
                              device const float* q [[buffer(1)]],
                              device float* edge [[buffer(2)]],
                              constant float& ramp [[buffer(3)]],
                              uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int column = int(gid.x), row = int(gid.y);
    if (column >= rw || row >= rh) return;
    int i = row * rw + column;
    float value = q[i];
    float result = value;
    if (value > 0 && value < 1) {
        float left = column > 0 ? q[i - 1] : value, right = column + 1 < rw ? q[i + 1] : value;
        float up = row > 0 ? q[i - rw] : value, down = row + 1 < rh ? q[i + rw] : value;
        float gx = (right - left) * 0.5f, gy = (down - up) * 0.5f;
        float gradient = sqrt(gx * gx + gy * gy);
        if (gradient * ramp < 1) {
            if (gradient > 0) {
                result = min(1.0f, max(0.0f, 0.5f + (value - 0.5f) / (ramp * gradient)));
            } else {
                result = value < 0.5f ? 0.0f : (value > 0.5f ? 1.0f : 0.5f);
            }
        }
    }
    edge[i] = result;
}

// MARK: Foreground colour (BB-D30)

constant float FOREGROUND_MINIMUM_WEIGHT = 1e-6f;

/// `PhotoOcclusionEdgeGuide.upsample8` (and `upsample` from lane `first`): `n` lanes bilinear between block centres.
inline void matteUpsampleLanes(constant MatteFrame& m, device const float* lanes, int first, int n, int x, int y,
                               thread float* out) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x, count = bw * bh;
    float step = float(m.guide.y);
    float u = (float(x) + 0.5f) / step - 0.5f - float(m.blocks.y);
    float v = (float(y) + 0.5f) / step - 0.5f - float(m.blocks.x);
    float fu = floor(u), fv = floor(v);
    int x0 = min(bw - 1, max(0, int(fu))), x1 = min(bw - 1, max(0, int(fu) + 1));
    int y0 = min(bh - 1, max(0, int(fv))), y1 = min(bh - 1, max(0, int(fv) + 1));
    float tx = u - fu, ty = v - fv;
    for (int k = 0; k < n; k++) {
        int base = (first + k) * count;
        float top = lanes[base + y0 * bw + x0] * (1 - tx) + lanes[base + y0 * bw + x1] * tx;
        float bottom = lanes[base + y1 * bw + x0] * (1 - tx) + lanes[base + y1 * bw + x1] * tx;
        out[k] = top * (1 - ty) + bottom * ty;
    }
}

inline void matteUpsample8(constant MatteFrame& m, device const float* lanes, int x, int y, thread float* out) {
    matteUpsampleLanes(m, lanes, 0, 8, x, y, out);
}

/// `PhotoOcclusionForeground.estimate`: the blur-fusion foreground (Forte and Pitié 2021), kept between the pixel and
/// its window's foreground mean, and the window background.
inline float3 matteForegroundEstimate(thread const float* l, float a, float3 pixel, thread float3& background) {
    float3 mean = l[0] > FOREGROUND_MINIMUM_WEIGHT ? float3(l[1], l[2], l[3]) / l[0] : pixel;
    background = l[4] > FOREGROUND_MINIMUM_WEIGHT ? float3(l[5], l[6], l[7]) / l[4] : pixel;
    float3 residual = pixel - a * mean - (1 - a) * background;
    float3 foreground = mean + a * residual;
    return clamp(foreground, min(pixel, mean), max(pixel, mean));
}

/// `PhotoOcclusionEdgeGuide.upsample1`.
inline float matteUpsample1(constant MatteFrame& m, device const float* lane, int x, int y) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x;
    float step = float(m.guide.y);
    float u = (float(x) + 0.5f) / step - 0.5f - float(m.blocks.y);
    float v = (float(y) + 0.5f) / step - 0.5f - float(m.blocks.x);
    float fu = floor(u), fv = floor(v);
    int x0 = min(bw - 1, max(0, int(fu))), x1 = min(bw - 1, max(0, int(fu) + 1));
    int y0 = min(bh - 1, max(0, int(fv))), y1 = min(bh - 1, max(0, int(fv) + 1));
    float tx = u - fu, ty = v - fv;
    float top = lane[y0 * bw + x0] * (1 - tx) + lane[y0 * bw + x1] * tx;
    float bottom = lane[y1 * bw + x0] * (1 - tx) + lane[y1 * bw + x1] * tx;
    return top * (1 - ty) + bottom * ty;
}

constant float COVERAGE_SEPARATION = 0.01f;

/// `PhotoOcclusionForeground.coverage`: near the edge, the pixel's position between the window's background and
/// foreground colours, weighted by nearness, separation, fit and range.
inline float matteCoverageEstimate(thread const float* l, float m, float q, float3 pixel) {
    float fa = l[0], ba = l[4];
    if (!(fa > FOREGROUND_MINIMUM_WEIGHT && ba > FOREGROUND_MINIMUM_WEIGHT)) return q;
    float3 foreground = float3(l[1], l[2], l[3]) / fa, background = float3(l[5], l[6], l[7]) / ba;
    float3 axis = foreground - background;
    float spread = dot(axis, axis);
    if (!(spread > 0)) return q;
    float3 offset = pixel - background;
    float along = dot(offset, axis) / spread;
    float3 across = offset - along * axis;
    float distortion = dot(across, across);
    float outside = max(0.0f, max(-along, along - 1));
    float closeness = min(1.0f, max(0.0f, 2 - 2 * fabs(2 * m - 1)));
    float weight = closeness * (spread / (spread + COVERAGE_SEPARATION)) * (spread / (spread + 4 * distortion)) *
        min(1.0f, max(0.0f, 1 - 2 * outside)) * min(1.0f, max(0.0f, 20 * min(fa, ba)));
    return q + weight * (min(1.0f, max(0.0f, along)) - q);
}

/// `PhotoOcclusionEdgeGuide.cover`: the refined edge with colour coverage in the band, where the occluder is in focus.
kernel void matteCoverage(constant MatteFrame& m [[buffer(0)]],
                          device const half4* plate [[buffer(1)]],
                          device const float* edge [[buffer(2)]],
                          device const float* wide [[buffer(3)]],
                          device const float* band [[buffer(4)]],
                          device const float* sigma [[buffer(5)]],
                          device float* covered [[buffer(6)]],
                          uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    int x = m.region.y + int(gid.x), y = m.region.x + int(gid.y);
    float q = edge[local];
    float result = q;
    if (m.proximity.w == 0 || fabs(sigma[local]) < 0.5f) {
        float mb = matteUpsample1(m, band, x, y);
        if (mb > 0 && mb < 1) {
            float l[8];
            matteUpsample8(m, wide, x, y, l);
            result = matteCoverageEstimate(l, mb, q, float3(plate[uint(y) * m.size.x + uint(x)].xyz));
        }
    }
    covered[local] = result;
}

/// Block means of α, α·F, 1 − α and (1 − α)·B (`PhotoOcclusionEdgeGuide.blockMeans`). The wide pass (narrow = 0)
/// takes the photo itself for F and B and also keeps the block mean of α for the band; the narrow pass takes the
/// wide pass's estimate and window background.
kernel void matteForegroundBlocks(constant MatteFrame& m [[buffer(0)]],
                                  device const half4* plate [[buffer(1)]],
                                  device const float* alpha [[buffer(2)]],
                                  device const float* wide [[buffer(3)]],
                                  device float* lanes [[buffer(4)]],
                                  constant uint& narrow [[buffer(5)]],
                                  device float* band [[buffer(6)]],
                                  uint2 gid [[thread_position_in_grid]]) {
    int bw = m.blocks.w - m.blocks.y, bh = m.blocks.z - m.blocks.x;
    if (int(gid.x) >= bw || int(gid.y) >= bh) return;
    int s = m.guide.y;
    int rw = matteWidth(m);
    int by = m.blocks.x + int(gid.y), bx = m.blocks.y + int(gid.x);
    int top = max(m.region.x, by * s), bottom = min(m.region.z, by * s + s);
    int left = max(m.region.y, bx * s), right = min(m.region.w, bx * s + s);
    float fa = 0, ba = 0;
    float3 f = float3(0), b = float3(0);
    for (int y = top; y < bottom; y++) {
        for (int x = left; x < right; x++) {
            float a = alpha[(y - m.region.x) * rw + x - m.region.y];
            float3 pixel = float3(plate[uint(y) * m.size.x + uint(x)].xyz);
            float3 foreground = pixel, background = pixel;
            if (narrow != 0) {
                // A fully covered pixel is its own foreground; an uncovered one needs only the window background.
                if (a <= 0) {
                    float l[4];
                    matteUpsampleLanes(m, wide, 4, 4, x, y, l);
                    background = l[0] > FOREGROUND_MINIMUM_WEIGHT ? float3(l[1], l[2], l[3]) / l[0] : pixel;
                } else if (a < 1) {
                    float l[8];
                    matteUpsample8(m, wide, x, y, l);
                    foreground = matteForegroundEstimate(l, a, pixel, background);
                }
            }
            fa += a;
            f += a * foreground;
            ba += 1 - a;
            b += (1 - a) * background;
        }
    }
    float n = float((bottom - top) * (right - left));
    int count = bw * bh, i = int(gid.y) * bw + int(gid.x);
    lanes[i] = fa / n; lanes[count + i] = f.x / n; lanes[2 * count + i] = f.y / n; lanes[3 * count + i] = f.z / n;
    lanes[4 * count + i] = ba / n; lanes[5 * count + i] = b.x / n; lanes[6 * count + i] = b.y / n;
    lanes[7 * count + i] = b.z / n;
    if (narrow == 0) band[i] = fa / n;
}

/// Seeds of the occluder flood: hidden pixels.
kernel void matteSeedOccluder(constant MatteFrame& m [[buffer(0)]],
                              device const float* hard [[buffer(1)]],
                              device int* sites [[buffer(2)]],
                              uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    sites[local] = hard[local] == 1 ? local : -1;
}

inline float matteModelSigma(constant MatteFrame& m, float mapDepth) {
    if (!isfinite(mapDepth) || !(mapDepth > 0)) return 0;
    float p = min(m.proximity.y, max(m.proximity.x, 1 / mapDepth));
    float blur = m.model.y * fabs(p - m.model.x);
    float analysis = sqrt(max(0.0f, blur * blur - m.model.z * m.model.z));
    return analysis * m.proximity.z / m.model.w;
}

/// Each pixel carries its occluder's measured blur; beyond the blur's reach, its negative (BB-D30's colour band skips
/// out-of-focus occluders; the blur skips anything under half a pixel).
kernel void matteSigma(constant MatteFrame& m [[buffer(0)]],
                       device const int* sites [[buffer(1)]],
                       device const float* mapDepth [[buffer(2)]],
                       device float* sigma [[buffer(3)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid.x), y = int(gid.y);
    if (x >= rw || y >= rh) return;
    int local = y * rw + x;
    float value = 0;
    int site = sites[local];
    if (site >= 0) {
        int dx = x - site % rw, dy = y - site / rw;
        float limit = m.depth.y;
        if (dx * dx + dy * dy <= int(ceil(limit * limit))) {
            float own = min(m.depth.z, m.depth.w * matteModelSigma(m, mapDepth[site]));
            if (own >= 0.5f) value = sqrt(float(dx * dx + dy * dy)) <= 2.5f * own + 1 ? own : -own;
        }
    }
    sigma[local] = value;
}

constant float SAT_SCALE = 1048576.0f;

/// Summed-area table in fixed point: (rw + 1) × (rh + 1), rows first.
kernel void matteTableRows(constant MatteFrame& m [[buffer(0)]],
                           device const float* input [[buffer(1)]],
                           device ulong* table [[buffer(2)]],
                           uint gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int y = int(gid);
    if (y > rh) return;
    int stride = rw + 1;
    ulong sum = 0;
    table[y * stride] = 0;
    for (int x = 0; x < rw; x++) {
        if (y > 0) sum += ulong(rint(clamp(input[(y - 1) * rw + x], 0.0f, 1.0f) * SAT_SCALE));
        table[y * stride + x + 1] = sum;
    }
}

kernel void matteTableColumns(constant MatteFrame& m [[buffer(0)]],
                              device ulong* table [[buffer(1)]],
                              uint gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid);
    if (x > rw) return;
    int stride = rw + 1;
    ulong sum = 0;
    for (int y = 0; y <= rh; y++) {
        sum += table[y * stride + x];
        table[y * stride + x] = sum;
    }
}

/// `PhotoOcclusionRefinement.box`: a box mean of fractional half width 1.2247 σ, where σ ≥ 0.5.
kernel void matteBlurBox(constant MatteFrame& m [[buffer(0)]],
                         device const float* input [[buffer(1)]],
                         device const ulong* table [[buffer(2)]],
                         device const float* sigma [[buffer(3)]],
                         device float* output [[buffer(4)]],
                         uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid.x), y = int(gid.y);
    if (x >= rw || y >= rh) return;
    int local = y * rw + x;
    float a = sigma[local] * 1.2247449f;
    if (!(a >= 0.5f * 1.2247449f)) {
        output[local] = input[local];
        return;
    }
    int stride = rw + 1;
    int lower = int(a);
    float fraction = a - float(lower);
    float averages[2];
    for (int k = 0; k < 2; k++) {
        int radius = lower + k;
        int left = max(0, x - radius), right = min(rw - 1, x + radius);
        int top = max(0, y - radius), bottom = min(rh - 1, y + radius);
        ulong sum = table[(bottom + 1) * stride + right + 1] - table[top * stride + right + 1] -
            table[(bottom + 1) * stride + left] + table[top * stride + left];
        averages[k] = (float(sum) / SAT_SCALE) / float((right - left + 1) * (bottom - top + 1));
    }
    output[local] = averages[0] * (1 - fraction) + averages[1] * fraction;
}

kernel void matteBlurFinish(constant MatteFrame& m [[buffer(0)]],
                            device const float* input [[buffer(1)]],
                            device const float* twice [[buffer(2)]],
                            device const float* sigma [[buffer(3)]],
                            device float* output [[buffer(4)]],
                            uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    output[local] = sigma[local] >= 0.5f ? min(1.0f, max(0.0f, twice[local])) : input[local];
}

/// A painted mask belongs to its object where that object is the nearest virtual surface (in mask order).
kernel void matteMaskOwner(constant MatteFrame& m [[buffer(0)]],
                           device const float* virtualDepth [[buffer(1)]],
                           device int* owner [[buffer(2)]],
                           constant int& index [[buffer(3)]],
                           texture2d<float, access::read> objectDepth [[texture(0)]],
                           uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    uint2 frame = uint2(uint(m.region.y) + gid.x, uint(m.region.x) + gid.y);
    if (index == 0) owner[local] = -1;
    float virtualValue = virtualDepth[frame.y * m.size.x + frame.x];
    if (!isfinite(virtualValue) || owner[local] >= 0) return;
    float own = objectDepth.read(frame).x;
    if (isfinite(own) && own > 0 && own <= virtualValue * (1 + 1e-5f)) owner[local] = index;
}

/// Around the silhouette a pixel takes the owner of its nearest virtual pixel.
kernel void matteMaskSpread(constant MatteFrame& m [[buffer(0)]],
                            device const float* virtualDepth [[buffer(1)]],
                            device const int* sites [[buffer(2)]],
                            device int* owner [[buffer(3)]],
                            uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    int x = int(gid.x), y = int(gid.y);
    if (x >= rw || y >= rh) return;
    int local = y * rw + x;
    uint pixel = uint(m.region.x + y) * m.size.x + uint(m.region.y + x);
    if (isfinite(virtualDepth[pixel])) return;
    int site = sites[local];
    int value = -1;
    if (site >= 0) {
        int dx = x - site % rw, dy = y - site / rw;
        float limit = m.depth.y;
        if (dx * dx + dy * dy <= int(ceil(limit * limit))) value = owner[site];
    }
    owner[local] = value;
}

/// The painted override replaces the automatic matte by its weight; the owner's feather becomes the blur sigma.
kernel void matteMaskCombine(constant MatteFrame& m [[buffer(0)]],
                             device const float* automatic [[buffer(1)]],
                             device const int* owner [[buffer(2)]],
                             device const float* paint [[buffer(3)]],   // per mask: value lane, weight lane
                             constant float* feather [[buffer(4)]],      // per mask, in pixels
                             device float* combined [[buffer(5)]],
                             device float* sigma [[buffer(6)]],
                             uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    int count = rw * rh;
    int o = owner[local];
    float value = automatic[local];
    float s = 0;
    if (o >= 0) {
        float weight = paint[(2 * o + 1) * count + local];
        if (weight > 0) value = automatic[local] * (1 - weight) + paint[2 * o * count + local];
        s = feather[o];
    }
    combined[local] = value;
    sigma[local] = s;
}

/// `PhotoOcclusionForeground.decontaminate`: the foreground colour and its share c of the composite at a frame pixel
/// with matte target t and photo coverage α, as float4(F, c); c = 0 where nothing changes. Layer capture can call
/// this per pixel and give c·F to the object's contributions (`PhotoLayerPixels.blend(foreground:)`).
inline float4 matteDecontaminate(constant MatteFrame& m, device const float* alpha, device const float* lanes,
                                 int local, uint2 frame, float target, float3 pixel) {
    if (m.foreground.x == 0) return float4(0);
    float a = alpha[local];
    if (!(a > 0 && a < 1)) return float4(0);
    float c = target <= a ? target : a * (1 - target) / (1 - a);
    if (!(c > 0)) return float4(0);
    float l[8];
    matteUpsample8(m, lanes, int(frame.x), int(frame.y), l);
    float3 background;
    return float4(matteForegroundEstimate(l, a, pixel, background), c);
}

/// `PhotoOcclusionMatte.apply`: each present pixel whose matte differs from the hard test moves along the
/// object-versus-plate axis to the soft occlusion; a share of the plate then moves to its foreground colour (BB-D30).
kernel void matteApply(constant MatteFrame& m [[buffer(0)]],
                       device const half4* plate [[buffer(1)]],
                       device half4* output [[buffer(2)]],
                       device const float* virtualDepth [[buffer(3)]],
                       device const float* hard [[buffer(4)]],
                       device const float* soft [[buffer(5)]],
                       device const uint* heads [[buffer(6)]],
                       device const FragmentNode* nodes [[buffer(7)]],
                       constant uint& hasFragments [[buffer(8)]],
                       device const float* alpha [[buffer(9)]],
                       device const float* foregroundLanes [[buffer(10)]],
                       device const float* mapDepth [[buffer(11)]],
                       device float* visibleDepth [[buffer(12)]],
                       constant CompositeFrame& composite [[buffer(13)]],
                       texture2d<half, access::read> color [[texture(0)]],
                       texture2d<float, access::read> depth [[texture(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    int rw = matteWidth(m), rh = matteHeight(m);
    if (int(gid.x) >= rw || int(gid.y) >= rh) return;
    int local = int(gid.y) * rw + int(gid.x);
    uint2 frame = uint2(uint(m.region.y) + gid.x, uint(m.region.x) + gid.y);
    uint pixel = frame.y * m.size.x + frame.x;
    if (!isfinite(virtualDepth[pixel])) return;
    float target = soft[local];
    if (!(fabs(target - hard[local]) > 1e-4f)) return;
    if (composite.scale.z != 0) {
        // Match PhotoOcclusionMatte.apply: one real surface per depth sample, including through a soft edge.
        float photoZ = mapDepth[local] * m.depth.x;
        visibleDepth[pixel] = target >= 0.5f && (isfinite(photoZ) || target == 1.0f) ? photoZ : virtualDepth[pixel];
    }
    float4 background = float4(plate[pixel]);
    float4 open = background;
    float4 objectColor = float4(color.read(frame));
    float objectDepth = depth.read(frame).x;
    // `unoccludedPreview`: the nearest opaque surface, then the blended fragments in front of it.
    float nearest = INFINITY;
    if (objectColor.w == 1 && objectDepth > 0 && objectDepth < INFINITY) {
        open = objectColor;
        nearest = objectDepth;
    }
    if (hasFragments != 0 && heads[pixel] != LIST_END) open = compositeFragments(open, nearest, heads[pixel], nodes);
    float4 observed = float4(output[pixel]);
    float4 axis = open - background;
    float length = dot(axis, axis);
    if (!(length > 1e-10f)) return;
    float occlusion = min(1.0f, max(0.0f, dot(observed - open, background - open) / length));
    float4 result;
    if (target >= occlusion) {
        if (!(occlusion < 1)) return;
        float keep = (1 - target) / (1 - occlusion);
        result = background + keep * (observed - background);
    } else {
        float keep = target / occlusion;
        result = open + keep * (observed - open);
    }
    float4 cleaned = matteDecontaminate(m, alpha, foregroundLanes, local, frame, target, background.xyz);
    if (cleaned.w > 0) result += cleaned.w * (float4(cleaned.xyz, background.w) - background);
    output[pixel] = half4(clamp(result, -65504.0f, 65504.0f));
}
"""#
}
