import Foundation

/// BX-41: Metal source of the photoreal tracer. Command Line Tools have no offline `metal` compiler, so the
/// app compiles this string once per device at run time. Every function mirrors the CPU `PhotoRayTracer`
/// in single precision; record layouts match the `PhotoGPU*` structs in PhotoGPU.swift field for field.
enum PhotoGPUShader {
    static let source = #"""
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace metal::raytracing;

constant uint NONE = 0xffffffffu;
constant float MIN_BRANCH_WEIGHT = 1.0f / 4096.0f; // same cutoff as PhotoRayTracer.minimumBranchWeight
constant float NEAR_DEPTH = 0.01f;
#define MAX_PENDING 12
#define MAX_PASSED 8
#define MAX_WRITERS 8
#define MAX_ENTRIES 8
#define NOINLINE __attribute__((noinline))
// build-token-2

constant uint SURFACE_PLAIN = 0;
constant uint SURFACE_MATERIAL = 1;
constant uint SURFACE_OPTICS = 2;

constant uint QUERY_CAMERA = 0;
constant uint QUERY_OPAQUE = 1;
constant uint QUERY_MEMBRANE = 2;

// Instance masks (PhotoGPU.cameraMask and the rest): an opaque shadow skips films and glass, which never block it,
// and outline hulls, which cast no shadow; a membrane shadow also meets the films and glass.
constant uint INSTANCE_OPAQUE_SHADOW = 2;
constant uint INSTANCE_MEMBRANE = 4;
constant uint MASK_CAMERA = 0xffu;
constant uint MASK_OPAQUE_SHADOW = INSTANCE_OPAQUE_SHADOW;
constant uint MASK_MEMBRANE_SHADOW = INSTANCE_OPAQUE_SHADOW | INSTANCE_MEMBRANE;

constant uint MAT_DOUBLE_SIDED = 1u << 0;
constant uint MAT_TOON = 1u << 1;
constant uint MAT_OUTLINE_HULL = 1u << 2;
constant uint MAT_TRANSPARENT_DEPTH = 1u << 3;
constant uint MAT_OUTLINE = 1u << 4;
constant uint MAT_AUTHOR_QUEUE = 1u << 5;
constant uint MAT_EMISSION = 1u << 6;
constant uint MAT_RIM = 1u << 7;

constant int ROLE_INNER = 1;
constant int ROLE_ROLL = 2;

struct ObjectRecord {
    device const float4* positions;
    device const uint* indices;
    device const float4* normals;
    device const float2* texcoords[4];
    device const float4* colors;
    device const uchar* faceRoles;
    device const float4* tangents;
    uint surface;
    uint opaqueSurface;
    uint faceCount;
    uint vertexCount;
};

struct SurfaceRecord {
    float4 albedo;
    uint kind;
    uint material;
    uint optics;
    uint owner;
    uint object;
    uint reversesWinding;
    uint hasNormals;
    uint pad;
};

struct MaterialRecord {
    float4 baseColorFactor;
    float4 shade;
    float4 emission;
    float4 outline;
    float4 params;       // alphaCutoff, shadingShift, giEqualization, lightColorAttenuation
    int4 textures;
    uint4 sets;
    uint4 modes;
    float4 rim;          // MToon rim colour, Fresnel power
    float4 rimParams;    // lift, lighting mix, MatCap UV scale, MatCap joins the rim
    float4 matcapFactor;
    int4 rimTextures;    // rim mask slot (set: sets.w)
    int4 normalTextures; // normal map data slot, coordinate set, UV mode, UV mask set
    float4 normalMap;    // scale
    int4 shadingTexture;  // shading map slot, coordinate set, legacy grade (1) or shift (0), UV mask slot
    float4 shadingStrengthAndUV; // strength, UV displacement X, Y, rotation
};

struct OpticsRecord {
    float4 albedo;      // surface albedo, surface share
    float4 absorption;  // per metre, refractive index
    float4 params;      // film thickness (< 0: walls), light lobe (< 0: none), roughness alpha, custom
    float4 extra;       // absorbs between walls, has absorption, reference wall thickness (BX-56), crystal kind (0 off, 1 tinted, 2 clear pink)
    float4 rolledLip;   // crystal latex roll colour in linear sRGB, optional static wall thickness
};

struct EmitterRecord {
    float4 radiance;       // rgb, kind
    float4 worldDirection; // xyz, casts shadows
    float4 viewDirection;  // xyz, radius
    float4 worldPosition;
    float4 viewPosition;
    float4 worldAxis;
    float4 viewAxis;
};

struct TextureEntry {
    texture2d<float> texture;
    sampler smp;
    float4 transformRow0; // KHR_texture_transform: a, b, tx
    float4 transformRow1; // c, d, ty
};

struct FrameUniforms {
    float4 eye;
    float4 right;
    float4 up;
    float4 forward;
    float4 lens;          // dimensions, focal
    float4 center;
    float4 toCamera;      // 2x2 by columns
    float4 toScreen;
    float4 keyView;       // xyz, has lighting
    float4 keyWorld;      // xyz, has key light
    float4 key;
    float4 fill;
    float4 defaultLight;
    float4 receiverRect;  // lower, upper
    float4 receiverInfo;  // height, has receiver, key-only multiplier is one
    float4 receiverMultiplier;
    float4 keyDiskAxis;
    float4 offsets01;
    float4 offsets23;
    uint4 counts;         // emitters, key disk points, pattern points, membrane shadows
    uint4 options;        // samples, has occlusion, plate when untouched, frame width
    uint4 request;        // request count, first request
};

struct PixelRequest {
    float4 limits;
    float photoDepth;
    int guide;
    uint x;
    uint y;
};

struct GuideRecord {
    float4 nearInput;
    float4 farInput;
    float4 depths;    // near limit, far limit, near depth, far depth
    float4 coverage;  // near, far
};

struct Scene {
    constant FrameUniforms* frame;
    device const ObjectRecord* objects;
    device const SurfaceRecord* surfaces;
    device const MaterialRecord* materials;
    device const OpticsRecord* optics;
    device const EmitterRecord* emitters;
    device const float4* keyDisk;
    device const float2* pattern;
    device const TextureEntry* textures;
};

// MARK: - Small helpers

inline float ulpOf(float x) {
    return as_type<float>(as_type<uint>(fabs(x)) & 0x7f800000u) * 1.1920929e-7f;
}

inline float maxAbs(float3 v) { return max(fabs(v.x), max(fabs(v.y), fabs(v.z))); }

/// Where a ray leaving a see-through face from the exact hit point may next hit: once it is `lift` off the face's plane,
/// but never later than `latest`. The hit point's single-precision error is a few ulps of the coordinates and the
/// distance travelled, so the re-hit of the face or its neighbours lies within that lift of the plane. A fixed distance
/// along the ray (64 ulps, 7.6 µm within 2 m) would also pass over the inner wall of an inflated balloon (5–8 µm).
inline float continuationMinimum(float3 dir, float3 normal, float lift, float latest) {
    return min(latest, lift / max(1e-3f, fabs(dot(dir, normal))));
}

inline float3 toLinearSRGB(float3 rgb) {
    return float3x3(float3(1.22494018f, -0.04205695f, -0.01963755f),
                    float3(-0.22494018f, 1.04205695f, -0.07863605f),
                    float3(0.0f, 0.0f, 1.09827360f)) * rgb;
}

inline float3 fromLinearSRGB(float3 rgb) {
    return float3x3(float3(0.82246197f, 0.03319420f, 0.01708263f),
                    float3(0.17753803f, 0.96680580f, 0.07239744f),
                    float3(0.0f, 0.0f, 0.91051993f)) * rgb;
}

inline float3 viewPoint(thread const Scene& s, float3 offset) {
    return float3(dot(s.frame->right.xyz, offset), dot(s.frame->up.xyz, offset), dot(s.frame->forward.xyz, offset));
}

inline float2 projectView(thread const Scene& s, float3 view) {
    float2 v = float2(view.x, -view.y);
    float4 m = s.frame->toScreen;
    float2 oriented = float2(m.x * v.x + m.z * v.y, m.y * v.x + m.w * v.y);
    return s.frame->center.xy + s.frame->lens.zw * oriented / view.z;
}

inline float3 cameraDirection(thread const Scene& s, float2 sample) {
    float2 relative = (sample - s.frame->center.xy) / s.frame->lens.zw;
    float4 m = s.frame->toCamera;
    float2 offset = float2(m.x * relative.x + m.z * relative.y, m.y * relative.x + m.w * relative.y);
    return normalize(s.frame->forward.xyz + offset.x * s.frame->right.xyz - offset.y * s.frame->up.xyz);
}

inline ulong samplePhase(float2 sample, ulong salt) {
    ulong x = ulong(max(0.0f, sample.x * 4.0f));
    ulong y = ulong(max(0.0f, sample.y * 4.0f));
    ulong coordinate = (x * 0x9e3779b97f4a7c15UL) ^ (y * 0xbf58476d1ce4e5b9UL) ^ (salt * 0xd6e8feb86659fd93UL);
    ulong mixed = (coordinate ^ (coordinate >> 30)) * 0x94d049bb133111ebUL;
    return mixed ^ (mixed >> 31);
}

inline void tangents(float3 axis, thread float3& tangent, thread float3& bitangent) {
    float3 helper = fabs(axis.y) < 0.9f ? float3(0, 1, 0) : float3(1, 0, 0);
    tangent = normalize(cross(helper, axis));
    bitangent = cross(axis, tangent);
}

inline float3 pathTransmission(float distance, float3 absorption) {
    return exp(-distance * absorption);
}

// MARK: - Geometry

struct Tri {
    uint3 idx;
    float3 normal;
};

inline Tri loadTri(device const ObjectRecord& o, uint prim) {
    Tri t;
    t.idx = uint3(o.indices[3 * prim], o.indices[3 * prim + 1], o.indices[3 * prim + 2]);
    float3 a = o.positions[t.idx.x].xyz, b = o.positions[t.idx.y].xyz, c = o.positions[t.idx.z].xyz;
    t.normal = normalize(cross(b - a, c - a));
    return t;
}

inline float3 baryWeights(float2 bary) { return float3(1.0f - bary.x - bary.y, bary.x, bary.y); }

inline uint surfaceIndex(device const ObjectRecord& o, uint prim) {
    if (o.faceRoles != nullptr && (o.faceRoles[prim] & 4u) != 0) return o.opaqueSurface;
    return o.surface;
}

inline int hRole(device const ObjectRecord& o, device const SurfaceRecord& sf, uint prim) {
    if (sf.kind != SURFACE_OPTICS || o.faceRoles == nullptr) return -1;
    uint role = o.faceRoles[prim] & 3u;
    return role == 0 ? -1 : int(role) - 1;
}

inline bool isCrystal(thread const Scene& s, device const SurfaceRecord& sf) {
    return sf.kind == SURFACE_OPTICS && s.optics[sf.optics].extra.w != 0;
}

inline float3 interpolatedNormal(device const ObjectRecord& o, uint3 idx, float3 w) {
    return o.normals[idx.x].xyz * w.x + o.normals[idx.y].xyz * w.y + o.normals[idx.z].xyz * w.z;
}

inline bool hasNormals(device const ObjectRecord& o, device const SurfaceRecord& sf) {
    return sf.hasNormals != 0 && o.normals != nullptr;
}

// MARK: - Textures and MToon

inline float2 transformedUV(device const TextureEntry& e, float2 uv) {
    return float2(dot(e.transformRow0.xy, uv) + e.transformRow0.z, dot(e.transformRow1.xy, uv) + e.transformRow1.z);
}

inline float4 sampleTexture(thread const Scene& s, int t, float2 uv, bool transformed = false) {
    if (t < 0) return float4(1);
    if (!isfinite(uv.x) || !isfinite(uv.y)) return float4(1);
    device const TextureEntry& e = s.textures[t];
    float2 moved = transformed ? uv : transformedUV(e, uv);
    if (!isfinite(moved.x) || !isfinite(moved.y)) return float4(1);
    return e.texture.sample(e.smp, moved, level(0));
}

inline bool uvAt(device const ObjectRecord& o, uint set, uint3 idx, float3 w, thread float2& uv) {
    if (set >= 4) return false;
    device const float2* coords = o.texcoords[set];
    if (coords == nullptr) return false;
    uv = coords[idx.x] * w.x + coords[idx.y] * w.y + coords[idx.z] * w.z;
    return true;
}

inline float4 animatedTexture(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o,
                              int t, float2 uv, uint3 idx, float3 w) {
    if (m.normalTextures.z == 0) return sampleTexture(s, t, uv);
    bool legacy = m.normalTextures.z == 2;
    float weight = 1;
    float2 maskUV;
    if (m.shadingTexture.w >= 0 && uvAt(o, uint(m.normalTextures.w), idx, w, maskUV)) {
        float4 mask = sampleTexture(s, m.shadingTexture.w, maskUV);
        weight = legacy ? mask.x : mask.z;
    }
    if (weight == 0) return sampleTexture(s, t, uv);
    float3 displacement = m.shadingStrengthAndUV.yzw * weight;
    if (legacy) uv = transformedUV(s.textures[t], uv) + displacement.xy;
    if (displacement.z != 0) {
        float c = cos(displacement.z), sn = sin(displacement.z);
        float2 p = uv - 0.5f;
        uv = float2(c * p.x + sn * p.y, -sn * p.x + c * p.y) + 0.5f;
    }
    if (!legacy) uv += displacement.xy;
    return sampleTexture(s, t, uv, legacy);
}

inline float4 texel(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o,
                    int t, uint set, uint3 idx, float3 w) {
    if (t < 0) return float4(1);
    float2 uv;
    if (!uvAt(o, set, idx, w, uv)) return float4(1);
    return animatedTexture(s, m, o, t, uv, idx, w);
}

/// Grades half-Lambert illumination in 0.x, or adds the 1.0 signed shading shift.
inline float toonIllumination(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o,
                              uint3 idx, float3 w, float illumination) {
    if (m.shadingTexture.x < 0) return illumination + m.params.y;
    float2 uv;
    if (!uvAt(o, uint(m.shadingTexture.y), idx, w, uv)) return illumination + m.params.y;
    float red = animatedTexture(s, m, o, m.shadingTexture.x, uv, idx, w).x;
    if (m.shadingTexture.z == 0) return illumination + m.params.y + red * m.shadingStrengthAndUV.x;
    float grade = 1 - m.shadingStrengthAndUV.x * (1 - red);
    return (illumination + 1) * grade - 1 + m.params.y;
}

inline float4 baseColor(device const MaterialRecord& m, float4 sampled, device const ObjectRecord& o, uint3 idx, float3 w) {
    float4 tint = float4(1);
    if ((m.modes.x & MAT_TOON) == 0 && o.colors != nullptr) {
        tint = o.colors[idx.x] * w.x + o.colors[idx.y] * w.y + o.colors[idx.z] * w.z;
    }
    return sampled * m.baseColorFactor * tint;
}

inline bool castsOpaque(thread const Scene& s, uint inst, uint prim, float2 bary, float3 toward) {
    device const ObjectRecord& o = s.objects[inst];
    device const SurfaceRecord& sf = s.surfaces[surfaceIndex(o, prim)];
    if (sf.kind == SURFACE_OPTICS) return false;
    if (sf.kind == SURFACE_PLAIN) return true;
    device const MaterialRecord& m = s.materials[sf.material];
    uint flags = m.modes.x;
    if ((flags & MAT_OUTLINE_HULL) != 0) return false;
    Tri t = loadTri(o, prim);
    if ((flags & MAT_DOUBLE_SIDED) == 0) {
        float3 outward = sf.reversesWinding != 0 ? -t.normal : t.normal;
        if (!(dot(toward, outward) > 0)) return false;
    }
    uint mode = m.modes.y;
    if (mode == 0) return true;
    if (mode == 2) return false;
    float3 w = baryWeights(bary);
    float4 base = baseColor(m, texel(s, m, o, m.textures.x, m.sets.x, t.idx, w), o, t.idx, w);
    return base.w >= m.params.x;
}

// MARK: - Scene queries

struct Hit {
    bool valid;
    uint inst;
    uint prim;
    float distance;
    float2 bary;
};

inline bool isPassed(thread const uint2* passed, int count, uint inst, uint prim) {
    for (int i = 0; i < count; i++) {
        if (passed[i].x == inst && passed[i].y == prim) return true;
    }
    return false;
}

/// Coincident faces, such as two-sided VRM cloth and its reversed twin, or the faces either side of a shared edge, can
/// meet a ray at exactly the same distance, and the traversal returns them in an order that changes with each
/// acceleration-structure build. Resolve such a tie as the CPU tracer does: a face that blocks the view (its opaque
/// shadow test from the ray's origin) wins over one that does not, such as a film. Then the lower instance and
/// primitive win, so the hit never depends on traversal order.
inline bool winsTie(thread const Scene& s, uint inst, uint prim, float2 bary, uint otherInst, uint otherPrim,
                    float2 otherBary, float3 toward) {
    bool blocks = castsOpaque(s, inst, prim, bary, toward);
    if (blocks != castsOpaque(s, otherInst, otherPrim, otherBary, toward)) return blocks;
    return inst != otherInst ? inst < otherInst : prim < otherPrim;
}

/// Inlined into its callers: about 8% faster on the iPhone portrait than a call, for 0.4 s more cold compile time.
inline Hit nearest(instance_acceleration_structure accel, thread const Scene& s, float3 origin, float3 dir,
            float tmin, float tmax, uint2 previous, thread const uint2* passed, int passedCount, uint query,
            uint crystalReflector) {
    Hit h;
    h.valid = false;
    if (!(tmin < tmax)) return h;
    // A ray may start a little behind its origin to keep coincident faces eligible.
    float shift = 0;
    if (tmin < 0) {
        shift = -tmin;
        origin -= shift * dir;
        tmax += shift;
        tmin = 0;
    }
    ray r(origin, dir, tmin, tmax);
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    // An opaque-shadow ray only asks whether anything blocks it, and the first blocker ends the traversal. Plain
    // objects are opaque instances that commit without calling back; a shadow ray leaving one starts above it along
    // the geometric normal, so skipping the excluded-face test is safe. Every other query sees each face, plain ones
    // included, so that equal distances resolve by `winsTie` (about 1-5% of a frame on M1 Pro).
    if (query == QUERY_OPAQUE) params.accept_any_intersection(true);
    else params.force_opacity(forced_opacity::non_opaque);
    intersection_query<triangle_data, instancing> q;
    uint mask = query == QUERY_CAMERA ? MASK_CAMERA : (query == QUERY_OPAQUE ? MASK_OPAQUE_SHADOW : MASK_MEMBRANE_SHADOW);
    q.reset(r, accel, mask, params);
    float3 toward = query == QUERY_CAMERA ? -dir : dir;
    while (q.next()) {
        if (q.get_candidate_intersection_type() != intersection_type::triangle) continue;
        uint inst = q.get_candidate_instance_id();
        uint prim = q.get_candidate_primitive_id();
        if (inst == previous.x && prim == previous.y) continue;
        if (passedCount > 0 && isPassed(passed, passedCount, inst, prim)) continue;
        device const ObjectRecord& o = s.objects[inst];
        device const SurfaceRecord& sf = s.surfaces[surfaceIndex(o, prim)];
        if (isCrystal(s, sf) && (sf.owner == crystalReflector || hRole(o, sf, prim) == ROLE_INNER)) continue;
        bool committed = q.get_committed_intersection_type() == intersection_type::triangle;
        float distance = q.get_candidate_triangle_distance();
        if (committed && distance > q.get_committed_distance()) continue;
        float2 bary = q.get_candidate_triangle_barycentric_coord();
        if (query != QUERY_CAMERA) {
            bool accept;
            if (query == QUERY_MEMBRANE) {
                accept = sf.kind == SURFACE_OPTICS || castsOpaque(s, inst, prim, bary, dir);
            } else {
                accept = castsOpaque(s, inst, prim, bary, dir);
            }
            if (!accept) continue;
        }
        if (committed && distance == q.get_committed_distance() &&
            (query == QUERY_OPAQUE || !winsTie(s, inst, prim, bary, q.get_committed_instance_id(), q.get_committed_primitive_id(),
                                               q.get_committed_triangle_barycentric_coord(), toward))) continue;
        q.commit_triangle_intersection();
    }
    if (q.get_committed_intersection_type() == intersection_type::triangle) {
        h.valid = true;
        h.inst = q.get_committed_instance_id();
        h.prim = q.get_committed_primitive_id();
        h.distance = q.get_committed_distance() - shift;
        h.bary = q.get_committed_triangle_barycentric_coord();
    }
    return h;
}

// MARK: - Optics

struct Dielectric {
    bool hasTransmitted;
    float3 transmitted;
    float3 reflected;
    float3 normal;
    float cosine;
    float reflectance;
};

inline Dielectric splitInterface(float3 incident, float3 normal, float ratio) {
    Dielectric d;
    float cosine = min(1.0f, max(0.0f, -dot(incident, normal)));
    float discriminant = 1 - ratio * ratio * (1 - cosine * cosine);
    d.reflected = normalize(incident + 2 * cosine * normal);
    d.normal = normal;
    d.cosine = cosine;
    if (discriminant < 0) {
        d.hasTransmitted = false;
        d.transmitted = float3(0);
        d.reflectance = 1;
        return d;
    }
    float cosineT = sqrt(discriminant);
    float perpendicular = (ratio * cosine - cosineT) / (ratio * cosine + cosineT);
    float parallel = (cosine - ratio * cosineT) / (cosine + ratio * cosineT);
    d.reflectance = min(1.0f, max(0.0f, 0.5f * (parallel * parallel + perpendicular * perpendicular)));
    d.transmitted = normalize(ratio * incident + (ratio * cosine - cosineT) * normal);
    d.hasTransmitted = true;
    return d;
}

inline Dielectric dielectricDirections(device const ObjectRecord& o, device const SurfaceRecord& sf, Tri t, float3 w,
                                       float3 incident, float3 opposing, float ratio) {
    if (hasNormals(o, sf)) {
        float3 unit = normalize(interpolatedNormal(o, t.idx, w));
        float3 smooth = dot(unit, opposing) < 0 ? -unit : unit;
        if (dot(incident, smooth) < 0) {
            Dielectric d = splitInterface(incident, smooth, ratio);
            bool staysInMedium = dot(d.reflected, opposing) > 0;
            bool crossesInterface = d.hasTransmitted ? dot(d.transmitted, opposing) <= 0 : true;
            if (staysInMedium && crossesInterface) return d;
        }
    }
    return splitInterface(incident, opposing, ratio);
}

inline float slabReflectance(float single) { return 2 * single / (1 + single); }

inline float filmCosine(Dielectric d) {
    return d.hasTransmitted ? max(1e-3f, -dot(d.transmitted, d.normal)) : 1.0f;
}

inline float3 scatterPass(device const OpticsRecord& op, float share) {
    return (1 - share) + share * 0.5f * op.albedo.xyz;
}

// The scattering share of a real wall from the thickness its corners carry in the normals' fourth lane (BX-56),
// as `PhotoMembraneOptics.surfaceShare(thickness:)`: what passes unscattered falls as exp(-σh).
inline float wallShare(device const ObjectRecord& o, device const SurfaceRecord& sf, device const OpticsRecord& op,
                       Tri t, float3 w) {
    float share = op.albedo.w;
    if (!hasNormals(o, sf) || !(share > 0) || !(share < 1) || !(op.extra.z > 0)) return share;
    float h = o.normals[t.idx.x].w * w.x + o.normals[t.idx.y].w * w.y + o.normals[t.idx.z].w * w.z;
    if (!(h > 0)) return share;
    return 1 - pow(1 - share, h / op.extra.z);
}

inline float3 hNormal(device const ObjectRecord& o, device const SurfaceRecord& sf, Tri t, float3 w, float3 opposing) {
    if (!hasNormals(o, sf)) return opposing;
    float3 n = interpolatedNormal(o, t.idx, w);
    float len = length(n);
    if (!(len > 0) || !isfinite(len)) return opposing;
    return (dot(n, opposing) < 0 ? -n : n) / len;
}

struct HLobes {
    float through;
    float3 tint;
    float diffuse;
    float3 diffuseRGB;
    float gloss;
};

inline HLobes hLobes(float cosine, int role) {
    HLobes l;
    if (role == ROLE_INNER) {
        l.through = 1; l.tint = float3(1); l.diffuse = 0; l.diffuseRGB = float3(0); l.gloss = 0;
        return l;
    }
    const float eta = 1.46f;
    float c = min(1.0f, fabs(cosine));
    float ct = sqrt(max(0.0f, 1 - (1 - c * c) / (eta * eta)));
    float sp = (c - eta * ct) / (c + eta * ct);
    float pp = (eta * c - ct) / (eta * c + ct);
    float f = 0.5f * (sp * sp + pp * pp);
    float r = 2 * f / (1 + f);
    bool roll = role == ROLE_ROLL;
    float loss = 1 / ct - 1;
    float diffuseMix = roll ? 0.9850000143051147f : 1 - exp(-8 * loss * loss);
    l.tint = roll ? float3(1.0f, 0.4000000059604645f, 0.5799999833106995f)
                  : float3(1.0f, 0.5899999737739563f, 0.7699999809265137f);
    l.diffuseRGB = roll ? float3(0.6200000047683716f, 0.04500000178813934f, 0.1899999976158142f)
                        : float3(0.6299999952316284f, 0.27000001072883606f, 0.4000000059604645f);
    l.through = (1 - r) * (1 - diffuseMix);
    l.diffuse = (1 - r) * diffuseMix;
    l.gloss = r;
    return l;
}

// Same symmetric sheet and Beer-Lambert tint as PhotoCrystalLatex.lobes. The inner control geometry is skipped.
inline HLobes crystalLobes(device const ObjectRecord& o, device const SurfaceRecord& sf,
                           device const OpticsRecord& op, Tri t, float3 w, float cosine, int role) {
    float wall = op.rolledLip.w > 0 ? op.rolledLip.w : op.extra.z;
    if (hasNormals(o, sf)) {
        float thickness = o.normals[t.idx.x].w * w.x + o.normals[t.idx.y].w * w.y + o.normals[t.idx.z].w * w.z;
        if (thickness > 0 && isfinite(thickness)) wall = thickness;
    }
    float c = min(1.0f, fabs(cosine));
    float eta = op.absorption.w;
    float ct = sqrt(max(0.0f, 1 - (1 - c * c) / (eta * eta)));
    float sp = (c - eta * ct) / (c + eta * ct);
    float pp = (eta * c - ct) / (eta * c + ct);
    float fresnel = 0.5f * (sp * sp + pp * pp);
    bool roll = role == ROLE_ROLL;
    float gloss = (2 * fresnel / (1 + fresnel)) * (roll ? 0.9f : 1.0f);
    if (op.extra.w == 2) {
        float share = roll ? 0.55f : 1.0f;
        float3 sigma = roll ? (1 - float3(0.967816174f, 0.047619049f, 0.476678401f)) * 1157.1766f : op.absorption.xyz;
        HLobes l;
        l.through = (1 - gloss) * share;
        l.tint = pathTransmission(wall / ct, sigma) * (roll ? op.rolledLip.xyz : float3(1));
        l.diffuse = (1 - gloss) * (1 - share);
        l.diffuseRGB = roll ? op.rolledLip.xyz : float3(1);
        l.gloss = gloss;
        return l;
    }
    float grazing = 1 / ct - 1;
    float scatter = roll ? 0.985f : 1 - exp(-(0.05f + 7 * grazing * grazing) * wall / op.extra.z);
    HLobes l;
    l.through = (1 - gloss) * (1 - scatter);
    l.tint = pathTransmission(wall / ct, op.absorption.xyz);
    l.diffuse = (1 - gloss) * scatter;
    l.diffuseRGB = roll ? op.rolledLip.xyz : op.albedo.xyz;
    l.gloss = gloss;
    return l;
}

inline float3 glossyReflection(float3 incident, float3 mirror, float3 normal, float alpha, float2 sample, int interface) {
    if (!(alpha > 0)) return mirror;
    ulong bits = samplePhase(sample, ulong(interface + 1));
    float u = min(0.999f, float(uint(bits & 0xffffffffUL)) / 4294967296.0f);
    float v = float(uint(bits >> 32)) / 4294967296.0f;
    float slope = alpha * sqrt(u / (1 - u));
    float angle = 2 * M_PI_F * v;
    float3 tangent, bitangent;
    tangents(normal, tangent, bitangent);
    float3 facet = normalize(normal + slope * (cos(angle) * tangent + sin(angle) * bitangent));
    float3 reflected = incident - 2 * dot(incident, facet) * facet;
    return dot(reflected, normal) > 0 ? normalize(reflected) : mirror;
}

// MARK: - Lights and shadows

struct Incidence {
    float3 direction;
    float distance;
    float scale;
};

inline Incidence incidence(device const EmitterRecord& e, float3 point, bool view) {
    Incidence inc;
    uint kind = uint(e.radiance.w);
    if (kind == 0) {
        inc.direction = view ? e.viewDirection.xyz : e.worldDirection.xyz;
        inc.distance = INFINITY;
        inc.scale = 1;
        return inc;
    }
    float3 position = view ? e.viewPosition.xyz : e.worldPosition.xyz;
    float3 offset = position - point;
    float squared = max(1e-8f, dot(offset, offset));
    float distance = sqrt(squared);
    float3 toward = offset / distance;
    float scale = 1 / squared;
    if (kind == 2) scale *= max(0.0f, -dot(view ? e.viewAxis.xyz : e.worldAxis.xyz, toward));
    inc.direction = toward;
    inc.distance = distance;
    inc.scale = scale;
    return inc;
}

struct MembraneState {
    float3 transmission;
    uint owner[MAX_ENTRIES];
    float distance[MAX_ENTRIES];
    float pass[MAX_ENTRIES];
    int count;
};

/// One crossing of a see-through surface on a straight shadow ray, in distance order.
void membraneCrossing(thread const Scene& s, thread MembraneState& state, float3 dir, uint inst, uint prim,
                      float2 bary, float distance) {
    device const ObjectRecord& o = s.objects[inst];
    device const SurfaceRecord& sf = s.surfaces[surfaceIndex(o, prim)];
    device const OpticsRecord& op = s.optics[sf.optics];
    Tri t = loadTri(o, prim);
    float3 outward = sf.reversesWinding != 0 ? -t.normal : t.normal;
    bool entering = dot(dir, outward) < 0;
    float3 w = baryWeights(bary);
    int role = hRole(o, sf, prim);
    if (role >= 0 || op.extra.w != 0) {
        if (role != ROLE_INNER) {
            float3 n = hNormal(o, sf, t, w, entering ? outward : -outward);
            float cosine = dot(dir, n);
            HLobes lobes = op.extra.w != 0 ? crystalLobes(o, sf, op, t, w, cosine, role) : hLobes(cosine, role);
            state.transmission *= lobes.through * lobes.tint;
        }
        return;
    }
    // A straight visibility ray: at exit evaluate the reciprocal Fresnel interface from air.
    float3 airDirection = entering ? dir : -dir;
    Dielectric d = dielectricDirections(o, sf, t, w, airDirection, outward, 1 / op.absorption.w);
    float film = op.params.x;
    if (film >= 0) {
        float path = film / filmCosine(d);
        state.transmission *= (1 - slabReflectance(d.reflectance)) * pathTransmission(path, op.absorption.xyz) *
            scatterPass(op, op.albedo.w);
        return;
    }
    float pass = 1 - d.reflectance;
    int slot = -1;
    for (int i = 0; i < state.count; i++) if (state.owner[i] == sf.owner) slot = i;
    if (entering) {
        if (slot < 0 && state.count < MAX_ENTRIES) slot = state.count++;
        if (slot >= 0) {
            state.owner[slot] = sf.owner;
            state.distance[slot] = distance;
            state.pass[slot] = pass;
        }
    } else if (slot >= 0) {
        // Only pair crossings of the same film, so air gaps and unmatched faces do not absorb.
        float entryLength = distance - state.distance[slot];
        state.transmission *= state.pass[slot] * pass;
        if (op.extra.x != 0) state.transmission *= pathTransmission(entryLength, op.absorption.xyz);
        if (op.params.w != 0) state.transmission *= scatterPass(op, wallShare(o, sf, op, t, w));
        state.count -= 1;
        state.owner[slot] = state.owner[state.count];
        state.distance[slot] = state.distance[state.count];
        state.pass[slot] = state.pass[state.count];
    }
}

#define MAX_FILM_HITS 16

/// Film crossings at the same distance keep instance and primitive order, as `winsTie` does.
inline bool nearerFilm(float distance, uint2 id, float otherDistance, uint2 otherID) {
    if (distance != otherDistance) return distance < otherDistance;
    return id.x != otherID.x ? id.x < otherID.x : id.y < otherID.y;
}

/// Coloured shadow through see-through surfaces. One traversal gathers the crossings in distance order and
/// stops at any opaque blocker; a ray with more crossings than the list holds continues one hit at a time.
NOINLINE float3 membraneShadow(instance_acceleration_structure accel, thread const Scene& s, float3 origin, float3 dir,
                               float roundoff, float maximum, uint2 exclude) {
    MembraneState state;
    state.transmission = float3(1);
    state.count = 0;
    float hitDistance[MAX_FILM_HITS];
    uint2 hitID[MAX_FILM_HITS];
    float2 hitBary[MAX_FILM_HITS];
    int hits = 0;
    bool overflow = false;
    if (!(roundoff < maximum)) return state.transmission;
    ray r(origin, dir, roundoff, maximum);
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    intersection_query<triangle_data, instancing> q;
    q.reset(r, accel, MASK_MEMBRANE_SHADOW, params);
    while (q.next()) {
        if (q.get_candidate_intersection_type() != intersection_type::triangle) continue;
        uint inst = q.get_candidate_instance_id();
        uint prim = q.get_candidate_primitive_id();
        if (inst == exclude.x && prim == exclude.y) continue;
        float2 bary = q.get_candidate_triangle_barycentric_coord();
        device const ObjectRecord& o = s.objects[inst];
        device const SurfaceRecord& sf = s.surfaces[surfaceIndex(o, prim)];
        if (sf.kind != SURFACE_OPTICS) {
            if (castsOpaque(s, inst, prim, bary, dir)) return float3(0);
            continue;
        }
        if (sf.owner == 0) return float3(0);
        if (isCrystal(s, sf) && hRole(o, sf, prim) == ROLE_INNER) continue;
        float distance = q.get_candidate_triangle_distance();
        uint2 id = uint2(inst, prim);
        int at = hits;
        if (hits == MAX_FILM_HITS) {
            overflow = true;
            if (!nearerFilm(distance, id, hitDistance[MAX_FILM_HITS - 1], hitID[MAX_FILM_HITS - 1])) continue;
            at = MAX_FILM_HITS - 1;
        } else {
            hits += 1;
        }
        while (at > 0 && nearerFilm(distance, id, hitDistance[at - 1], hitID[at - 1])) {
            hitDistance[at] = hitDistance[at - 1];
            hitID[at] = hitID[at - 1];
            hitBary[at] = hitBary[at - 1];
            at -= 1;
        }
        hitDistance[at] = distance;
        hitID[at] = id;
        hitBary[at] = bary;
    }
    // Opaque objects never call back. Any one committed in range blocks the light.
    if (q.get_committed_intersection_type() == intersection_type::triangle) return float3(0);
    float minimum = roundoff;
    uint2 previous = exclude;
    // The ray stays the same, so a second report of one crossing (a neighbouring face at a shared edge) lies within a
    // few ulps of its distance. The inner wall of an inflated balloon lies 5–8 µm on, and must still be counted.
    float window = roundoff / 8;
    for (int i = 0; i < hits; i++) {
        float distance = hitDistance[i];
        if (!(distance > minimum)) continue;
        membraneCrossing(s, state, dir, hitID[i].x, hitID[i].y, hitBary[i], distance);
        minimum = distance + max(window, 8 * ulpOf(distance));
        previous = hitID[i];
    }
    if (!overflow) return state.transmission;
    for (int step = 0; step < 256; step++) {
        Hit h = nearest(accel, s, origin, dir, minimum, maximum, previous, nullptr, 0, QUERY_MEMBRANE, NONE);
        if (!h.valid) break;
        device const SurfaceRecord& sf = s.surfaces[surfaceIndex(s.objects[h.inst], h.prim)];
        if (sf.kind != SURFACE_OPTICS || sf.owner == 0) return float3(0);
        membraneCrossing(s, state, dir, h.inst, h.prim, h.bary, h.distance);
        minimum = h.distance + max(window, 8 * ulpOf(h.distance));
        previous = uint2(h.inst, h.prim);
    }
    return state.transmission;
}

inline float3 traceShadow(instance_acceleration_structure accel, thread const Scene& s, float3 origin, float3 dir,
                          float roundoff, float maximum, uint2 exclude) {
    if (s.frame->counts.w != 0) return membraneShadow(accel, s, origin, dir, roundoff, maximum, exclude);
    Hit h = nearest(accel, s, origin, dir, roundoff, maximum, exclude, nullptr, 0, QUERY_OPAQUE, NONE);
    return h.valid ? float3(0) : float3(1);
}

/// The key light's disk, or its single direction. Exactly one where nothing occludes it.
NOINLINE float3 directShadow(instance_acceleration_structure accel, thread const Scene& s, float3 point, float3 normal,
                    float3 key, float scale, uint2 exclude, float2 sample) {
    float roundoff = 64 * ulpOf(scale);
    float3 origin = point + roundoff * normal;
    uint points = s.frame->counts.y;
    if (points == 0) return traceShadow(accel, s, origin, key, roundoff, INFINITY, exclude);
    float3 axis = s.frame->keyDiskAxis.xyz;
    uint phase = uint(samplePhase(sample, 0) % 32UL);
    int occluded = 0;
    float total = 0;
    float3 weighted = float3(0);
    for (uint i = 0; i < points; i++) {
        float3 position = s.keyDisk[phase * points + i].xyz;
        float3 offset = position - origin;
        float squared = dot(offset, offset);
        if (!isfinite(squared) || !(squared > roundoff * roundoff)) continue;
        float distance = sqrt(squared);
        float3 direction = offset / distance;
        float receiverCosine = dot(normal, direction);
        float emitterCosine = dot(axis, direction);
        if (!(receiverCosine > 0) || !(emitterCosine > 0)) continue;
        float weight = receiverCosine * emitterCosine / squared;
        total += weight;
        float3 t = traceShadow(accel, s, origin, direction, roundoff, distance - roundoff, exclude);
        if (any(t != float3(1))) occluded += 1;
        weighted += weight * t;
    }
    if (occluded == 0 || !isfinite(total) || !(total > 0)) return float3(1);
    return clamp(weighted / total, float3(0), float3(1));
}

NOINLINE float3 emitterShadow(instance_acceleration_structure accel, thread const Scene& s, device const EmitterRecord& e,
                     float3 origin, float3 normal, float roundoff, uint2 exclude, float2 sample) {
    Incidence inc = incidence(e, origin, false);
    if (!(dot(normal, inc.direction) > 0) || !(inc.scale > 0)) return float3(1);
    uint kind = uint(e.radiance.w);
    bool directional = kind == 0;
    float radius = e.viewDirection.w;
    if (!(radius > 0)) {
        return traceShadow(accel, s, origin, inc.direction, roundoff, directional ? INFINITY : inc.distance - roundoff, exclude);
    }
    float3 center, axis;
    float diskRadius;
    if (kind == 0) {
        center = origin + inc.direction;
        axis = -inc.direction;
        diskRadius = tan(min(radius, 1.4f));
    } else if (kind == 1) {
        center = e.worldPosition.xyz;
        axis = -inc.direction;
        diskRadius = radius;
    } else {
        center = e.worldPosition.xyz;
        axis = e.worldAxis.xyz;
        diskRadius = radius;
    }
    float3 tangent, bitangent;
    tangents(axis, tangent, bitangent);
    uint points = s.frame->counts.z;
    uint phase = uint(samplePhase(sample, 0) % 32UL);
    int occluded = 0;
    float total = 0;
    float3 weighted = float3(0);
    for (uint i = 0; i < points; i++) {
        float2 offset = s.pattern[phase * points + i];
        float3 position = center + diskRadius * (offset.x * tangent + offset.y * bitangent);
        float3 toward = position - origin;
        float squared = dot(toward, toward);
        if (!isfinite(squared) || !(squared > roundoff * roundoff)) continue;
        float distance = sqrt(squared);
        float3 direction = toward / distance;
        float receiverCosine = dot(normal, direction);
        float emitterCosine = kind == 2 ? -dot(axis, direction) : 1.0f;
        if (!(receiverCosine > 0) || !(emitterCosine > 0)) continue;
        float weight = receiverCosine * emitterCosine / (directional ? 1.0f : squared);
        total += weight;
        float3 t = traceShadow(accel, s, origin, direction, roundoff, directional ? INFINITY : distance - roundoff, exclude);
        if (any(t != float3(1))) occluded += 1;
        weighted += weight * t;
    }
    if (occluded == 0 || !isfinite(total) || !(total > 0)) return float3(1);
    return clamp(weighted / total, float3(0), float3(1));
}

/// Where a lit surface takes its shadows from. Disabled contexts see every light.
struct ShadowContext {
    bool enabled;
    float3 point;
    float3 normal;
    float scale;
    uint2 exclude;
    float2 sample;
};

inline ShadowContext noShadows() {
    ShadowContext c;
    c.enabled = false;
    c.point = float3(0); c.normal = float3(0); c.scale = 1; c.exclude = uint2(NONE); c.sample = float2(0);
    return c;
}

NOINLINE float3 linearColor(instance_acceleration_structure accel, thread const Scene& s, float3 albedo, float3 viewNormal,
                   float3 viewPt, thread const ShadowContext& ctx) {
    constant FrameUniforms& f = *s.frame;
    float3 light = f.fill.xyz;
    float keyCosine = max(0.0f, dot(viewNormal, f.keyView.xyz));
    float3 keyTransmission = float3(1);
    if (ctx.enabled && keyCosine > 0 && f.keyWorld.w != 0 && dot(ctx.normal, f.keyWorld.xyz) > 0) {
        keyTransmission = directShadow(accel, s, ctx.point, ctx.normal, f.keyWorld.xyz, ctx.scale, ctx.exclude, ctx.sample);
    }
    light += f.key.xyz * keyCosine * keyTransmission;
    uint count = f.counts.x;
    float3 added = float3(0);
    for (uint i = 0; i < count; i++) {
        device const EmitterRecord& e = s.emitters[i];
        Incidence inc = incidence(e, viewPt, true);
        float cosine = max(0.0f, dot(viewNormal, inc.direction));
        if (!(cosine > 0) || !(inc.scale > 0)) continue;
        float3 transmission = float3(1);
        if (ctx.enabled && e.worldDirection.w != 0) {
            float roundoff = 64 * ulpOf(ctx.scale);
            transmission = emitterShadow(accel, s, e, ctx.point + roundoff * ctx.normal, ctx.normal, roundoff, ctx.exclude, ctx.sample);
        }
        added += e.radiance.xyz * (inc.scale * cosine) * transmission;
    }
    return albedo * (light + added);
}

inline float3 surfaceLight(instance_acceleration_structure accel, thread const Scene& s, float3 albedo, float3 normal,
                           float3 point, float diffuseBase, float diffuseKey) {
    float3 viewNormal = viewPoint(s, normal);
    if (s.frame->keyView.w != 0) {
        ShadowContext none = noShadows();
        return linearColor(accel, s, albedo, viewNormal, viewPoint(s, point - s.frame->eye.xyz), none);
    }
    return albedo * (diffuseBase + diffuseKey * max(0.0f, dot(viewNormal, s.frame->defaultLight.xyz)));
}

inline float lobeProfile(float alignment, float exponent) {
    if (!isfinite(exponent) || exponent < 0 || !(alignment > 0)) return 0;
    return (exponent + 1) / (2 * M_PI_F) * pow(min(1.0f, alignment), exponent);
}

inline float softboxProfile(float alignment) {
    return 3.8f * pow(min(1.0f, max(0.0f, alignment)), 22.0f);
}

inline float crystalKeyReflection(float3 reflected, float3 light) {
    if (!(dot(reflected, light) > 0)) return 0;
    float horizontal = dot(light.xz, light.xz);
    float3 across = horizontal > 1e-6f ? float3(-light.z, 0, light.x) / sqrt(horizontal) : float3(1, 0, 0);
    float x = dot(reflected, across);
    float y = dot(reflected, cross(light, across));
    return 14 * exp(-230 * x * x - 42 * y * y);
}

inline float reflectionLobe(device const OpticsRecord& op, float emitter) {
    float lightLobe = op.params.y;
    if (lightLobe < 0) return 0;
    if (isinf(lightLobe)) return emitter;
    if (isinf(emitter)) return lightLobe;
    return 1 / (1 / max(emitter, 1e-6f) + 1 / max(lightLobe, 1e-6f));
}

inline float emitterLobe(device const EmitterRecord& e, float distance) {
    float radius = e.viewDirection.w;
    float angular = uint(e.radiance.w) == 0 ? radius : atan(radius / max(distance, 1e-6f));
    float cosine = cos(max(angular, 3 * M_PI_F / 180));
    return log(0.5f) / log(cosine);
}

NOINLINE float3 lightReflection(thread const Scene& s, float3 reflected, float3 viewPt, device const OpticsRecord& op) {
    constant FrameUniforms& f = *s.frame;
    bool crystal = op.extra.w != 0;
    if (f.keyView.w == 0) {
        if (crystal) return float3(crystalKeyReflection(reflected, f.defaultLight.xyz));
        float lobe = reflectionLobe(op, 22);
        float alignment = dot(reflected, f.defaultLight.xyz);
        return float3(lobe == 22 ? softboxProfile(alignment) : lobeProfile(alignment, lobe));
    }
    float keyLobe = reflectionLobe(op, 22);
    float keyAlignment = dot(reflected, f.keyView.xyz);
    float3 radiance = crystal ? f.key.xyz * crystalKeyReflection(reflected, f.keyView.xyz)
        : keyLobe == 22 ? f.key.xyz * softboxProfile(keyAlignment) : f.key.xyz * lobeProfile(keyAlignment, keyLobe);
    for (uint i = 0; i < f.counts.x; i++) {
        device const EmitterRecord& e = s.emitters[i];
        Incidence inc = incidence(e, viewPt, true);
        if (!(inc.scale > 0)) continue;
        float lobe = reflectionLobe(op, emitterLobe(e, inc.distance));
        radiance += e.radiance.xyz * inc.scale * lobeProfile(dot(reflected, inc.direction), lobe);
    }
    return radiance;
}

/// The registered ground's shadowed-to-open ratio where the camera sample reaches the photo.
NOINLINE bool receiverShadow(instance_acceleration_structure accel, thread const Scene& s, float2 sample, float3 direction,
                    float depth, thread float3& multiplier) {
    constant FrameUniforms& f = *s.frame;
    if (f.receiverInfo.y == 0) return false;
    float2 relative = sample / f.lens.xy;
    if (!(relative.x >= f.receiverRect.x && relative.x < f.receiverRect.z &&
          relative.y >= f.receiverRect.y && relative.y < f.receiverRect.w)) return false;
    float3 eye = f.eye.xyz;
    float height = f.receiverInfo.x;
    if (!(eye.y > height) || !(direction.y < 0)) return false;
    float distance = (height - eye.y) / direction.y;
    if (!isfinite(distance) || !(distance > 0)) return false;
    float receiverDepth = distance * dot(direction, f.forward.xyz);
    if (!(receiverDepth > NEAR_DEPTH) || !(receiverDepth <= depth)) return false;
    float3 point = eye + distance * direction;
    float scale = max(1.0f, max(maxAbs(point), max(maxAbs(eye), distance)));
    float3 up = float3(0, 1, 0);
    uint2 none = uint2(NONE);
    if (f.counts.x > 0) {
        if (f.keyView.w == 0) return false;
        float3 keyTransmission = float3(1);
        if (f.keyWorld.w != 0 && f.keyWorld.y > 0) {
            keyTransmission = directShadow(accel, s, point, up, f.keyWorld.xyz, scale, none, sample);
        }
        float roundoff = 64 * ulpOf(scale);
        float3 viewUp = viewPoint(s, up);
        float3 viewPt = viewPoint(s, point - eye);
        float3 keyLight = f.key.xyz * max(0.0f, dot(viewUp, f.keyView.xyz));
        float3 openAdded = float3(0), shadowedAdded = float3(0);
        for (uint i = 0; i < f.counts.x; i++) {
            device const EmitterRecord& e = s.emitters[i];
            Incidence inc = incidence(e, viewPt, true);
            float cosine = max(0.0f, dot(viewUp, inc.direction));
            if (!(cosine > 0) || !(inc.scale > 0)) continue;
            float3 contribution = e.radiance.xyz * (inc.scale * cosine);
            float3 transmission = float3(1);
            if (e.worldDirection.w != 0) {
                transmission = emitterShadow(accel, s, e, point + roundoff * up, up, roundoff, none, sample);
            }
            openAdded += contribution;
            shadowedAdded += contribution * transmission;
        }
        float3 open = f.fill.xyz + keyLight + openAdded;
        float3 shadowed = f.fill.xyz + keyLight * keyTransmission + shadowedAdded;
        multiplier = float3(open.x > 0 ? shadowed.x / open.x : 1, open.y > 0 ? shadowed.y / open.y : 1,
                            open.z > 0 ? shadowed.z / open.z : 1);
        return any(multiplier != float3(1));
    }
    if (f.keyWorld.w == 0 || !(f.keyWorld.y > 0) || f.receiverInfo.z != 0) return false;
    float3 transmission = directShadow(accel, s, point, up, f.keyWorld.xyz, scale, none, sample);
    if (all(transmission == float3(1))) return false;
    float3 base = f.receiverMultiplier.xyz;
    multiplier = base + (1 - base) * transmission;
    return true;
}

// MARK: - Materials

struct Sampled {
    bool valid;
    float4 color;
};

/// `PhotoMaterial.mappedNormal` with the interpolated tangent `along` given in the space of `normal` (handedness in
/// w): the glTF tangent-space normal map (OpenGL convention) bends a smooth unit normal.
inline float3 mappedNormalAlong(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o, uint3 idx,
                                float3 w, float3 normal, float4 along) {
    if (m.normalTextures.x < 0) return normal;
    float2 uv;
    if (!uvAt(o, uint(m.normalTextures.y), idx, w, uv)) return normal;
    float3 orthogonal = along.xyz - dot(along.xyz, normal) * normal;
    float len = length(orthogonal);
    if (!(len > 0) || !isfinite(len)) return normal;
    float3 tangent = orthogonal / len;
    float3 bitangent = cross(normal, tangent) * (along.w < 0 ? -1.0f : 1.0f);
    float3 stored = animatedTexture(s, m, o, m.normalTextures.x, uv, idx, w).xyz;
    float3 mapped = tangent * ((stored.x * 2 - 1) * m.normalMap.x) + bitangent * ((stored.y * 2 - 1) * m.normalMap.x) +
        normal * (stored.z * 2 - 1);
    float mappedLength = length(mapped);
    return mappedLength > 0 && isfinite(mappedLength) ? mapped / mappedLength : normal;
}

/// `PhotoMaterial.mappedNormal` with the object's tangents, in the space of `normal` (world, in the photoreal pass).
inline float3 mappedNormal(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o, uint3 idx,
                           float3 w, float3 normal) {
    if (m.normalTextures.x < 0 || o.tangents == nullptr) return normal;
    float4 along = o.tangents[idx.x] * w.x + o.tangents[idx.y] * w.y + o.tangents[idx.z] * w.z;
    return mappedNormalAlong(s, m, o, idx, w, normal, along);
}

/// Desaturates a light colour toward its Rec. 709 luminance by `attenuation` in `[0, 1]` (MToon 0.x
/// `_LightColorAttenuation`).
inline float3 attenuateLightColor(float3 color, float attenuation) {
    if (!(attenuation > 0)) return color;
    float lum = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    return mix(color, float3(lum), attenuation);
}

/// Unshadowed irradiance of all added emitters at a view-space point and normal.
inline float3 unshadowedEmitters(device const EmitterRecord* emitters, uint count, float3 viewNormal, float3 viewPt) {
    float3 added = float3(0);
    for (uint i = 0; i < count; i++) {
        Incidence inc = incidence(emitters[i], viewPt, true);
        float cosine = max(0.0f, dot(viewNormal, inc.direction));
        if (!(cosine > 0) || !(inc.scale > 0)) continue;
        added += emitters[i].radiance.xyz * (inc.scale * cosine);
    }
    return added;
}

/// MToon direct and indirect GI lighting shared by photoreal and preview shaders (`VRMC_materials_mtoon`
/// `giEqualizationFactor` & MToon 0.x `_IndirectLightIntensity` / `_LightColorAttenuation`).
inline float3 mtoonShade(float3 sampled, float3 baseRGB, float3 normal, float3 right, float3 up, float3 forward,
                         float3 keyView, float hasKeyLight, float3 keyColor, float3 fillColor, float3 emitterIrradiance,
                         float giEqualization, float lightAttenuation, thread float3& totalLight) {
    float3 viewUp = float3(right.y, up.y, forward.y);
    float3 giAxis = hasKeyLight != 0 ? normalize(keyView + 0.5f * viewUp) : normalize(viewUp);
    float3 rawGi = fillColor * (1.0f + 0.85f * dot(normal, giAxis));
    float3 uniformedGi = 0.5f * (fillColor * (1.0f + 0.85f * dot(viewUp, giAxis)) +
                                 fillColor * (1.0f + 0.85f * dot(-viewUp, giAxis)));
    float3 gi = mix(rawGi, uniformedGi, giEqualization);
    float3 direct = attenuateLightColor(keyColor, lightAttenuation) + attenuateLightColor(emitterIrradiance, lightAttenuation);
    float3 indirect = attenuateLightColor(gi, lightAttenuation);
    totalLight = direct + indirect;
    return sampled * direct + baseRGB * indirect;
}

/// `PhotoMaterial.rimRadiance`: MToon MatCap and rim in view space. `light` is what this pass multiplied into the
/// surface colour (white where unlit).
inline float3 mtoonRim(thread const Scene& s, device const MaterialRecord& m, device const ObjectRecord& o, uint3 idx,
                       float3 w, float3 normal, float3 towardsEye, float3 light) {
    float3 matcap = float3(0);
    if (m.textures.w >= 0) {
        float3 horizontal = float3(-towardsEye.z, 0, towardsEye.x);
        if (dot(horizontal, horizontal) > 0) {
            float3 right = normalize(horizontal);
            float3 upward = cross(right, normalize(towardsEye));
            float2 uv = float2(dot(right, normal), -dot(upward, normal)) * m.rimParams.z + 0.5f;
            matcap = sampleTexture(s, m.textures.w, uv).xyz * m.matcapFactor.xyz;
        }
    }
    if ((m.modes.x & MAT_RIM) == 0) return matcap;
    bool joins = m.rimParams.w != 0;
    float3 term = joins ? matcap : float3(0);
    if (any(m.rim.xyz != float3(0)) && dot(towardsEye, towardsEye) > 0) {
        float facing = dot(normal, normalize(towardsEye));
        term += m.rim.xyz * pow(min(1.0f, max(0.0f, 1 - facing + m.rimParams.x)), max(m.rim.w, 0.00001f));
    }
    if (m.rimTextures.x >= 0) {
        float2 uv;
        term = uvAt(o, m.sets.w, idx, w, uv) ? term * animatedTexture(s, m, o, m.rimTextures.x, uv, idx, w).xyz : float3(0);
    }
    term *= mix(float3(1), light, m.rimParams.y);
    return joins ? term : term + matcap;
}

NOINLINE Sampled materialSample(instance_acceleration_structure accel, thread const Scene& s, device const MaterialRecord& m,
                       device const ObjectRecord& o, device const SurfaceRecord& sf, Tri t, float3 w, float3 point,
                       float3 normal, thread const ShadowContext& ctx) {
    constant FrameUniforms& f = *s.frame;
    Sampled result;
    result.valid = false;
    float3 surfaceNormal = normal;
    if (hasNormals(o, sf)) {
        float3 smooth = interpolatedNormal(o, t.idx, w);
        float len = length(smooth);
        if (len > 0 && isfinite(len)) {
            // glTF negates the whole tangent frame on a back face, which negates the mapped normal with it.
            float3 unit = mappedNormal(s, m, o, t.idx, w, smooth / len);
            surfaceNormal = dot(smooth, normal) < 0 ? -unit : unit;
        }
    }
    uint flags = m.modes.x;
    bool hull = (flags & MAT_OUTLINE_HULL) != 0;
    if (hull) surfaceNormal = -surfaceNormal;
    float3 view = viewPoint(s, surfaceNormal);
    bool lit = f.keyView.w != 0;
    float illumination = dot(view, lit ? f.keyView.xyz : f.defaultLight.xyz);
    float brightness = lit ? 1.0f : 0.58f + 0.42f * max(0.0f, illumination);
    float4 baseTexel = texel(s, m, o, m.textures.x, m.sets.x, t.idx, w);
    float4 base = baseColor(m, baseTexel, o, t.idx, w);
    float opacity;
    uint mode = m.modes.y;
    if (mode == 0) {
        opacity = 1;
    } else if (mode == 1) {
        if (!(base.w >= m.params.x)) return result;
        opacity = 1;
    } else {
        if (!(base.w > 0)) return result;
        opacity = min(1.0f, base.w);
    }
    float3 litColor = base.xyz;
    float4 sampled;
    bool toon = (flags & MAT_TOON) != 0;
    if (!toon) {
        sampled = float4(litColor * brightness, opacity);
    } else {
        float4 shadeSample = texel(s, m, o, m.textures.y, m.sets.y, t.idx, w);
        float3 shade = shadeSample.xyz * m.shade.xyz;
        float feather = 1 - m.shade.w;
        float shifted = toonIllumination(s, m, o, t.idx, w, illumination);
        float amount = feather > 0 ? min(1.0f, max(0.0f, (shifted + feather) / (2 * feather))) : (shifted >= 0 ? 1.0f : 0.0f);
        sampled = float4(mix(shade, litColor, amount), opacity);
    }
    float3 mtoonLight = float3(1);
    if (lit) {
        float3 viewPt = viewPoint(s, point - f.eye.xyz);
        if (!toon) {
            sampled.xyz = linearColor(accel, s, sampled.xyz, view, viewPt, ctx);
        } else {
            float3 added = f.counts.x > 0 ? unshadowedEmitters(s.emitters, f.counts.x, view, viewPt) : float3(0);
            sampled.xyz = mtoonShade(sampled.xyz, litColor, view, f.right.xyz, f.up.xyz, f.forward.xyz,
                                     f.keyView.xyz, f.keyWorld.w, f.key.xyz, f.fill.xyz, added,
                                     m.params.z, m.params.w, mtoonLight);
        }
    }
    if (hull && (flags & MAT_OUTLINE) != 0) {
        result.valid = true;
        result.color = float4(m.outline.xyz * mix(float3(1), sampled.xyz, m.outline.w), sampled.w);
        return result;
    }
    if ((flags & MAT_EMISSION) != 0) {
        float3 emission = m.emission.xyz;
        if (m.textures.z >= 0) {
            float2 uv;
            if (uvAt(o, m.sets.z, t.idx, w, uv)) {
                emission *= animatedTexture(s, m, o, m.textures.z, uv, t.idx, w).xyz;
            } else {
                emission = float3(0);
            }
        }
        sampled.xyz += emission;
    }
    if (m.textures.w >= 0 || (flags & MAT_RIM) != 0) {
        sampled.xyz += mtoonRim(s, m, o, t.idx, w, view, viewPoint(s, f.eye.xyz - point),
                                (flags & MAT_RIM) != 0 ? mtoonLight : float3(1));
    }
    result.valid = true;
    result.color = sampled;
    return result;
}

\#(PhotoGPULayerShader.common)
// MARK: - Layer hooks of the camera paths

/// The plain tracer records no layers: its hooks compile to nothing.
struct NoLayer {
    int unused;
};

inline void layerReceiver(thread NoLayer&) {}
inline void layerSurface(thread NoLayer&, uint, float4) {}
inline void layerTerminal(thread NoLayer&, uint) {}

/// One pixel's PSD layers in the layer tracer (PhotoGPULayerShader.trace): its contributions so far, and the camera
/// sample in progress as `PhotoRayTracer.LayerSample.accumulate` folds it, blends in hit order.
struct LayerTrace {
    LayerList list;
    device const int* subjects;   // surface owner index: captured subject, else -1
    float remaining;
    float4 taken;
    float4 offset;                // the guide's plate change, w zero
    float weight;
    int terminal;
    bool receiver;
};

inline float4 layerP3(float4 value) { return float4(fromLinearSRGB(value.xyz), value.w); }

inline void layerReceiver(thread LayerTrace& layer) { layer.receiver = true; }

/// A visible material surface with coverage on the camera's own path: an opaque one ends the sample's layers, a
/// blended one of a captured object adds its share at once.
inline void layerSurface(thread LayerTrace& layer, uint owner, float4 sampled) {
    int subject = layer.subjects[owner];
    if (sampled.w == 1) {
        layer.terminal = subject;
        return;
    }
    if (subject < 0) return;
    float coverage = layer.remaining * sampled.w;
    float4 value = float4(sampled.xyz, 1) * coverage;
    layer.taken += value;
    layer.remaining -= coverage;
    layerAdd(layer.list, subject, layerP3((value + layer.offset * coverage) * layer.weight));
}

inline void layerTerminal(thread LayerTrace& layer, uint owner) { layer.terminal = layer.subjects[owner]; }

// MARK: - Camera paths

struct Path {
    float3 origin;
    float3 direction;
    float minimum;
    float maximum;
    uint2 previous;
    int interfaces;
    float weight;
    float3 filter;
    int wallCount;
    float3 wallAbsorption;
    int firstReflection;
    float3 highlight;
    bool hasHighlight;
};

struct PackedPath {
    packed_float3 origin;
    packed_float3 direction;
    float minimum;
    float maximum;
    uint previousInstance;
    uint previousPrimitive;
    int interfaces;
    float weight;
    packed_float3 filter;
    int wallCount;
    packed_float3 wallAbsorption;
    int firstReflection;
    packed_float3 highlight;
    int hasHighlight;
};

inline PackedPath pack(Path p) {
    PackedPath q;
    q.origin = p.origin; q.direction = p.direction; q.minimum = p.minimum; q.maximum = p.maximum;
    q.previousInstance = p.previous.x; q.previousPrimitive = p.previous.y;
    q.interfaces = p.interfaces; q.weight = p.weight; q.filter = p.filter; q.wallCount = p.wallCount;
    q.wallAbsorption = p.wallAbsorption; q.firstReflection = p.firstReflection; q.highlight = p.highlight;
    q.hasHighlight = p.hasHighlight ? 1 : 0;
    return q;
}

inline Path unpack(PackedPath q) {
    Path p;
    p.origin = q.origin; p.direction = q.direction; p.minimum = q.minimum; p.maximum = q.maximum;
    p.previous = uint2(q.previousInstance, q.previousPrimitive);
    p.interfaces = q.interfaces; p.weight = q.weight; p.filter = q.filter; p.wallCount = q.wallCount;
    p.wallAbsorption = q.wallAbsorption; p.firstReflection = q.firstReflection; p.highlight = q.highlight;
    p.hasHighlight = q.hasHighlight != 0;
    return p;
}

inline float limitAtPhoto(thread const Scene& s, float3 origin, float3 dir, float depth, float2 sample) {
    constant FrameUniforms& f = *s.frame;
    float forward = dot(dir, f.forward.xyz);
    if (!isfinite(depth) || !(forward > 0)) return INFINITY;
    float startZ = dot(origin - f.eye.xyz, f.forward.xyz);
    float distance = (depth - startZ) / forward;
    if (!(distance >= 0)) return INFINITY;
    float3 stop = origin + distance * dir;
    float2 pixel = projectView(s, viewPoint(s, stop - f.eye.xyz));
    if (floor(pixel.x) != floor(sample.x) || floor(pixel.y) != floor(sample.y)) return INFINITY;
    return distance;
}

struct TraceResult {
    float4 color;
    float depth;
    bool touched;
    // Diagnostic cost: path segments traced and paths started.
    uint segments;
    uint paths;
};

inline void absorbWall(thread Path& path, float distance, thread float4& lightChange, float4 base) {
    if (path.wallCount <= 0) return;
    float3 before = path.weight * path.filter;
    path.filter *= pathTransmission(distance, path.wallAbsorption);
    lightChange += float4(path.weight * path.filter - before, 0) * base;
}

/// One camera sample in progress: the path being traced, the reflections waiting behind it (latest first) and the
/// light they have changed so far. A thread advances it one segment at a time, so every thread of a SIMD group that
/// still has work intersects together, whichever path, sample or pixel it is on.
struct TraceState {
    Path path;
    PackedPath pending[MAX_PENDING];
    int pendingCount;
    float4 lightChange;
    float firstSurfaceDepth;
    float3 cameraDirection;
    float2 sample;
    float4 base;
    float depth;
    // Per path: whether it is the camera's own, transparent-depth writers and author queues met so far, and the
    // coincident faces just passed.
    bool primary;
    uint writerSurface[MAX_WRITERS];
    uint writerFace[MAX_WRITERS];
    int writerCount;
    uint queueOwner[MAX_WRITERS];
    int queueValue[MAX_WRITERS];
    int queueCount;
    uint2 passed[MAX_PASSED];
    int passedCount;
    uint segments;
    uint paths;
};

inline void startPath(thread TraceState& t) {
    t.primary = t.path.firstReflection < 0;
    t.writerCount = 0;
    t.queueCount = 0;
    t.passedCount = 0;
}

inline bool pathRuns(thread const Path& path) {
    return path.interfaces < 24 && path.weight >= MIN_BRANCH_WEIGHT;
}

inline void beginTrace(thread const Scene& s, thread TraceState& t, float2 sample, float4 base, float depth) {
    constant FrameUniforms& f = *s.frame;
    float3 direction = cameraDirection(s, sample);
    float depthComponent = dot(direction, f.forward.xyz);
    t.path.origin = f.eye.xyz;
    t.path.direction = direction;
    t.path.minimum = NEAR_DEPTH / depthComponent;
    t.path.maximum = depth / depthComponent;
    t.path.previous = uint2(NONE);
    t.path.interfaces = 0;
    t.path.weight = 1;
    t.path.filter = float3(1);
    t.path.wallCount = 0;
    t.path.wallAbsorption = float3(0);
    t.path.firstReflection = -1;
    t.path.highlight = float3(0);
    t.path.hasHighlight = false;
    t.pendingCount = 0;
    t.lightChange = float4(0);
    t.firstSurfaceDepth = INFINITY;
    t.cameraDirection = direction;
    t.sample = sample;
    t.base = base;
    t.depth = depth;
    t.segments = 0;
    t.paths = 1;
    startPath(t);
}

constant int SEGMENT_CONTINUES = 0;  // the path goes on from the hit
constant int SEGMENT_ENDS = 1;       // the path stops here
constant int SEGMENT_FINISHES = 2;   // the sample's colour is decided; `result` holds it

/// One segment of the current path, branch for branch as `PhotoRayTracer.trace`. `layer` records PSD layers in the
/// layer tracer and nothing in the plain one.
template <typename Layer>
inline int segment(instance_acceleration_structure accel, thread const Scene& s, thread TraceState& t,
                   thread TraceResult& result, thread Layer& layer) {
    constant FrameUniforms& f = *s.frame;
    float3 eye = f.eye.xyz;
    thread Path& path = t.path;
    thread float4& lightChange = t.lightChange;
    float4 base = t.base;
    float depth = t.depth;
    float2 sample = t.sample;
    t.segments += 1;
    uint crystalReflector = NONE;
    if (path.firstReflection >= 0 && path.firstReflection == path.interfaces - 1 && path.previous.x != NONE) {
        device const ObjectRecord& reflectedObject = s.objects[path.previous.x];
        device const SurfaceRecord& reflectedSurface = s.surfaces[surfaceIndex(reflectedObject, path.previous.y)];
        if (isCrystal(s, reflectedSurface)) crystalReflector = reflectedSurface.owner;
    }
    Hit hit = nearest(accel, s, path.origin, path.direction, path.minimum, path.maximum, path.previous,
                      t.passed, t.passedCount, QUERY_CAMERA, crystalReflector);
    if (!hit.valid) {
        if (isfinite(path.maximum)) absorbWall(path, path.maximum, lightChange, base);
        if (t.primary && path.interfaces == 0) {
            float3 multiplier;
            if (receiverShadow(accel, s, sample, t.cameraDirection, depth, multiplier)) {
                lightChange += path.weight * float4(multiplier - 1, 0) * base;
                layerReceiver(layer);
            }
        }
        if (!isfinite(path.maximum) && path.interfaces == 1 && path.firstReflection == 0 && path.previous.x != NONE) {
            device const ObjectRecord& po = s.objects[path.previous.x];
            device const SurfaceRecord& ps = s.surfaces[surfaceIndex(po, path.previous.y)];
            if (ps.kind == SURFACE_OPTICS && !isCrystal(s, ps) && s.optics[ps.optics].params.y >= 0) {
                float3 reflected = viewPoint(s, path.hasHighlight ? path.highlight : path.direction);
                float3 radiance = lightReflection(s, reflected, viewPoint(s, path.origin - eye), s.optics[ps.optics]);
                lightChange += float4(path.weight * path.filter * radiance * base.w, 0);
            }
        }
        return SEGMENT_ENDS;
    }
    device const ObjectRecord& o = s.objects[hit.inst];
    uint surfaceSlot = surfaceIndex(o, hit.prim);
    device const SurfaceRecord& sf = s.surfaces[surfaceSlot];
    Tri tri = loadTri(o, hit.prim);
    float3 w = baryWeights(hit.bary);
    float3 point = path.origin + path.direction * hit.distance;
    float3 outward = sf.reversesWinding != 0 ? -tri.normal : tri.normal;
    bool entering = dot(path.direction, outward) < 0;
    float3 opposing = entering ? outward : -outward;
    uint2 hitID = uint2(hit.inst, hit.prim);
    absorbWall(path, max(0.0f, hit.distance), lightChange, base);

    if (sf.kind != SURFACE_OPTICS) {
        ShadowContext ctx = noShadows();
        if (path.interfaces == 0) {
            ctx.point = point;
            ctx.normal = opposing;
            ctx.scale = max(1.0f, max(maxAbs(point), max(maxAbs(path.origin), hit.distance)));
            ctx.exclude = hitID;
            ctx.sample = sample;
        }
        if (sf.kind == SURFACE_MATERIAL) {
            device const MaterialRecord& m = s.materials[sf.material];
            uint flags = m.modes.x;
            bool visibleSide = entering || (flags & MAT_DOUBLE_SIDED) != 0;
            if (visibleSide && path.interfaces == 0 && (flags & MAT_TRANSPARENT_DEPTH) != 0) {
                // Hits arrive nearest first. A nearer face from the same draw blocks this face only
                // when its source order is earlier.
                int slot = -1;
                for (int i = 0; i < t.writerCount; i++) if (t.writerSurface[i] == surfaceSlot) slot = i;
                uint earlier = slot >= 0 ? t.writerFace[slot] : NONE;
                visibleSide = hit.prim <= earlier;
                if (visibleSide) {
                    if (slot < 0 && t.writerCount < MAX_WRITERS) slot = t.writerCount++;
                    if (slot >= 0) { t.writerSurface[slot] = surfaceSlot; t.writerFace[slot] = hit.prim; }
                    if (sf.owner != 0 && (flags & MAT_AUTHOR_QUEUE) != 0) {
                        int queue = as_type<int>(m.modes.z);
                        int q = -1;
                        for (int i = 0; i < t.queueCount; i++) if (t.queueOwner[i] == sf.owner) q = i;
                        int nearer = q >= 0 ? t.queueValue[q] : queue;
                        visibleSide = queue <= nearer;
                        if (visibleSide) {
                            if (q < 0 && t.queueCount < MAX_WRITERS) q = t.queueCount++;
                            if (q >= 0) { t.queueOwner[q] = sf.owner; t.queueValue[q] = queue; }
                        }
                    }
                }
            }
            ctx.enabled = visibleSide && path.interfaces == 0 && (flags & MAT_TOON) == 0 && m.modes.y != 2;
            if (visibleSide) {
                Sampled sampled = materialSample(accel, s, m, o, sf, tri, w, point, opposing, ctx);
                if (sampled.valid) {
                    float alpha = sampled.color.w;
                    if (alpha > 0 && path.interfaces == 0 && isinf(t.firstSurfaceDepth)) {
                        t.firstSurfaceDepth = dot(point - eye, f.forward.xyz);
                    }
                    if (alpha > 0 && path.interfaces == 0) layerSurface(layer, sf.owner, sampled.color);
                    if (alpha == 1 && path.weight == 1 && path.interfaces == 0) {
                        result.color = sampled.color;
                        result.depth = t.firstSurfaceDepth;
                        result.touched = true;
                        return SEGMENT_FINISHES;
                    }
                    float4 light = float4(sampled.color.xyz, 1);
                    lightChange += alpha * float4(path.weight * path.filter, path.weight) * (light - base);
                    if (alpha == 1) return SEGMENT_ENDS;
                    path.weight *= 1 - alpha;
                }
            }
            // Two-sided cloth often pairs each face with a coincident reversed copy. Keep faces within
            // single-precision rounding behind this point eligible and skip faces already passed here.
            float contact = 8 * ulpOf(max(1.0f, maxAbs(point)));
            if (hit.distance > contact) t.passedCount = 0;
            if (t.passedCount < MAX_PASSED) {
                t.passed[t.passedCount++] = hitID;
            } else {
                for (int i = 1; i < MAX_PASSED; i++) t.passed[i - 1] = t.passed[i];
                t.passed[MAX_PASSED - 1] = hitID;
            }
            path.origin = point;
            path.minimum = -contact;
            path.maximum -= hit.distance;
            path.previous = hitID;
            return SEGMENT_CONTINUES;
        }
        ctx.enabled = path.interfaces == 0;
        if (path.interfaces == 0 && isinf(t.firstSurfaceDepth)) t.firstSurfaceDepth = dot(point - eye, f.forward.xyz);
        if (path.interfaces == 0) layerTerminal(layer, sf.owner);
        float3 viewNormal = viewPoint(s, opposing);
        float4 pixel;
        if (f.keyView.w != 0) {
            pixel = float4(linearColor(accel, s, sf.albedo.xyz, viewNormal, viewPoint(s, point - eye), ctx), 1);
        } else {
            float brightness = 0.58f + 0.42f * min(1.0f, max(0.0f, dot(viewNormal, f.defaultLight.xyz)));
            pixel = float4(sf.albedo.xyz * brightness, 1);
        }
        if (path.interfaces == 0 && path.weight == 1) {
            result.color = pixel;
            result.depth = t.firstSurfaceDepth;
            result.touched = true;
            return SEGMENT_FINISHES;
        }
        if (path.weight >= MIN_BRANCH_WEIGHT) {
            lightChange += float4(path.weight * path.filter, path.weight) * (pixel - base);
        }
        return SEGMENT_ENDS;
    }

    device const OpticsRecord& op = s.optics[sf.optics];
    if (path.interfaces == 0 && isinf(t.firstSurfaceDepth)) t.firstSurfaceDepth = dot(point - eye, f.forward.xyz);
    if (path.interfaces == 0) layerTerminal(layer, sf.owner);
    int role = hRole(o, sf, hit.prim);
    if (role >= 0 || op.extra.w != 0) {
        float roundoff = 64 * ulpOf(max(1.0f, maxAbs(point)));
        if (role != ROLE_INNER) {
            float3 normal = hNormal(o, sf, tri, w, opposing);
            float cosine = dot(path.direction, normal);
            HLobes h = op.extra.w != 0 ? crystalLobes(o, sf, op, tri, w, cosine, role) : hLobes(cosine, role);
            float geometricCosine = dot(path.direction, opposing);
            float3 smooth = path.direction - 2 * cosine * normal;
            float3 reflectedDirection = dot(smooth, opposing) > 0
                ? normalize(smooth) : normalize(path.direction - 2 * geometricCosine * opposing);
            if (op.extra.w != 0) {
                float3 radiance = lightReflection(s, viewPoint(s, smooth), viewPoint(s, point - eye), op);
                lightChange += float4(h.gloss * path.weight * path.filter * radiance * base.w, 0);
            }
            if (path.weight * h.gloss >= MIN_BRANCH_WEIGHT && t.pendingCount < MAX_PENDING) {
                Path reflected = path;
                reflected.origin = point;
                reflected.direction = reflectedDirection;
                reflected.minimum = roundoff;
                reflected.maximum = limitAtPhoto(s, point, reflectedDirection, depth, sample);
                reflected.previous = hitID;
                reflected.firstReflection = path.firstReflection >= 0 ? path.firstReflection : path.interfaces;
                reflected.interfaces += 1;
                reflected.weight *= h.gloss;
                t.pending[t.pendingCount++] = pack(reflected);
            }
            if (h.diffuse > 0) {
                float4 diffuse = float4(surfaceLight(accel, s, h.diffuseRGB, normal, point, 0.58f, 0.42f), 1);
                lightChange += float4(h.diffuse * path.weight * path.filter, h.diffuse * path.weight) * (diffuse - base);
            }
            path.weight *= h.through;
            float3 uncoloured = path.weight * path.filter;
            path.filter *= h.tint;
            lightChange += float4(path.weight * path.filter - uncoloured, 0) * base;
        }
        // Inner control keeps the original geometry and depth but adds no optical layer.
        path.origin = point;
        path.minimum = roundoff;
        path.maximum -= hit.distance;
        path.previous = hitID;
        t.passedCount = 0;
        path.interfaces += 1;
        return SEGMENT_CONTINUES;
    }
    float film = op.params.x;
    float ior = op.absorption.w;
    float alpha = op.params.z;
    float share = op.albedo.w;
    if (film >= 0) {
        // A thin film bends the ray twice in opposite directions. It leaves parallel to the incident ray.
        Dielectric scatter = dielectricDirections(o, sf, tri, w, path.direction, opposing, 1 / ior);
        float reflectance = slabReflectance(scatter.reflectance);
        float roundoff = 64 * ulpOf(max(1.0f, maxAbs(point)));
        float lift = 8 * ulpOf(max(1.0f, max(maxAbs(point), max(maxAbs(path.origin), hit.distance))));
        t.passedCount = 0;
        float reflectedWeight = path.weight * reflectance;
        if (reflectedWeight >= MIN_BRANCH_WEIGHT && t.pendingCount < MAX_PENDING) {
            Path reflected = path;
            reflected.origin = point;
            reflected.direction = glossyReflection(path.direction, scatter.reflected, scatter.normal, alpha, sample,
                                                   path.interfaces);
            reflected.minimum = continuationMinimum(reflected.direction, opposing, lift, roundoff);
            reflected.maximum = limitAtPhoto(s, point, reflected.direction, depth, sample);
            reflected.previous = hitID;
            reflected.weight = reflectedWeight;
            reflected.interfaces += 1;
            reflected.firstReflection = path.firstReflection >= 0 ? path.firstReflection : path.interfaces;
            if (alpha > 0) { reflected.highlight = scatter.reflected; reflected.hasHighlight = true; }
            t.pending[t.pendingCount++] = pack(reflected);
        }
        path.weight -= reflectedWeight;
        if (share > 0) {
            float surfaceWeight = path.weight * share;
            float4 diffuse = float4(surfaceLight(accel, s, op.albedo.xyz, scatter.normal, point, 0.68f, 0.32f), 1);
            lightChange += float4(surfaceWeight * path.filter, surfaceWeight) * (diffuse - base);
            path.weight -= surfaceWeight;
        }
        if (op.extra.y != 0) {
            float filmLength = film / filmCosine(scatter);
            float3 before = path.weight * path.filter;
            path.filter *= pathTransmission(filmLength, op.absorption.xyz);
            lightChange += float4(path.weight * path.filter - before, 0) * base;
        }
        path.origin = point;
        path.minimum = continuationMinimum(path.direction, opposing, lift, roundoff);
        path.maximum -= hit.distance;
        path.previous = hitID;
        path.interfaces += 1;
        return SEGMENT_CONTINUES;
    }
    float from = entering ? 1.0f : ior;
    float to = entering ? ior : 1.0f;
    Dielectric scatter = dielectricDirections(o, sf, tri, w, path.direction, opposing, from / to);
    // Reject numerical re-hits without shifting either wall's physical intersection, so the path inside the wall
    // keeps its length; the inner wall of an inflated balloon lies only 5–8 µm behind the outer one.
    float roundoff = 64 * ulpOf(max(1.0f, maxAbs(point)));
    float lift = 8 * ulpOf(max(1.0f, max(maxAbs(point), max(maxAbs(path.origin), hit.distance))));
    path.previous = hitID;
    t.passedCount = 0;
    path.interfaces += 1;
    float3 incident = path.direction;
    if (scatter.hasTransmitted) {
        float reflectedWeight = path.weight * scatter.reflectance;
        if (reflectedWeight >= MIN_BRANCH_WEIGHT && t.pendingCount < MAX_PENDING) {
            Path reflected = path;
            reflected.origin = point;
            reflected.direction = glossyReflection(incident, scatter.reflected, scatter.normal, alpha, sample,
                                                   path.interfaces);
            reflected.minimum = continuationMinimum(reflected.direction, opposing, lift, roundoff);
            reflected.maximum = limitAtPhoto(s, point, reflected.direction, depth, sample);
            reflected.weight = reflectedWeight;
            reflected.firstReflection = path.firstReflection >= 0 ? path.firstReflection : path.interfaces - 1;
            if (alpha > 0) { reflected.highlight = scatter.reflected; reflected.hasHighlight = true; }
            t.pending[t.pendingCount++] = pack(reflected);
        }
        path.weight -= reflectedWeight;
        if (op.extra.x != 0) {
            path.wallCount = max(0, path.wallCount + (entering ? 1 : -1));
            if (entering) path.wallAbsorption = op.absorption.xyz;
        }
        if (entering && share > 0) {
            float surfaceWeight = path.weight * wallShare(o, sf, op, tri, w);
            float4 diffuse = float4(surfaceLight(accel, s, op.albedo.xyz, scatter.normal, point, 0.68f, 0.32f), 1);
            lightChange += float4(surfaceWeight * path.filter, surfaceWeight) * (diffuse - base);
            path.weight -= surfaceWeight;
        }
        path.direction = scatter.transmitted;
    } else {
        path.direction = scatter.reflected;
    }
    path.origin = point;
    path.minimum = continuationMinimum(path.direction, opposing, lift, roundoff);
    path.maximum = limitAtPhoto(s, point, path.direction, depth, sample);
    return SEGMENT_CONTINUES;
}

/// Traces one segment of the sample. Returns true when the sample is complete, with `result` set.
template <typename Layer>
NOINLINE bool stepTrace(instance_acceleration_structure accel, thread const Scene& s, thread TraceState& t,
                        thread TraceResult& result, thread Layer& layer) {
    int outcome = segment(accel, s, t, result, layer);
    if (outcome != SEGMENT_FINISHES) {
        if (outcome == SEGMENT_CONTINUES && pathRuns(t.path)) return false;
        // The path stops. The latest reflection still waiting goes next.
        while (t.pendingCount > 0) {
            t.paths += 1;
            t.pendingCount -= 1;
            t.path = unpack(t.pending[t.pendingCount]);
            startPath(t);
            if (pathRuns(t.path)) return false;
        }
        result.color = t.base + t.lightChange;
        result.depth = t.firstSurfaceDepth;
        result.touched = any(t.lightChange != float4(0));
    }
    result.segments = t.segments;
    result.paths = t.paths;
    return true;
}

// MARK: - Kernel

/// One pixel's camera samples in progress. A guided sample traces its near and then its far input.
struct PixelState {
    uint index;
    uint k;
    uint phase;  // guided sample: 0 near next, 1 far next, 2 both in
    float4 plateValue;
    float4 base;
    float4 sum;
    float4 combined;
    float nearest;
    float nearestPhoto;
    bool touched;
    uint segments;
    uint paths;
};

inline float2 sampleOffset(constant FrameUniforms& frame, uint k) {
    return k == 0 ? frame.offsets01.xy : (k == 1 ? frame.offsets01.zw : (k == 2 ? frame.offsets23.xy : frame.offsets23.zw));
}

inline void beginPixel(constant FrameUniforms& frame, thread PixelState& p, uint index, device const PixelRequest* requests,
                       device const half4* plate) {
    PixelRequest request = requests[index];
    p.index = index;
    p.k = 0;
    p.phase = 0;
    p.plateValue = float4(plate[request.y * frame.options.w + request.x]);
    p.base = float4(toLinearSRGB(p.plateValue.xyz), p.plateValue.w);
    p.sum = float4(0);
    p.combined = p.base;
    p.nearest = INFINITY;
    p.nearestPhoto = INFINITY;
    p.touched = false;
    p.segments = 0;
    p.paths = 0;
}

/// Starts the pixel's next traced sample. Returns false when every sample is in.
inline bool nextTrace(thread const Scene& s, thread PixelState& p, thread TraceState& t, device const PixelRequest* requests,
                      device const GuideRecord* guides) {
    constant FrameUniforms& frame = *s.frame;
    PixelRequest request = requests[p.index];
    float2 point = float2(float(request.x), float(request.y));
    while (p.k < frame.options.x) {
        float2 sample = point + sampleOffset(frame, p.k);
        if (request.guide < 0) {
            beginTrace(s, t, sample, p.base, request.limits[p.k]);
            return true;
        }
        GuideRecord g = guides[request.guide];
        if (p.phase == 0) {
            if (g.coverage.x > 0) {
                beginTrace(s, t, sample, g.nearInput, g.depths.x);
                return true;
            }
            p.phase = 1;
        }
        if (p.phase == 1) {
            if (g.coverage.y > 0) {
                beginTrace(s, t, sample, g.farInput, g.depths.y);
                return true;
            }
            p.phase = 2;
        }
        p.sum += p.combined;
        p.combined = p.base;
        p.phase = 0;
        p.k += 1;
    }
    return false;
}

/// Adds a finished trace to its pixel, in the order the samples were taken.
inline void foldTrace(thread PixelState& p, TraceResult r, device const PixelRequest* requests,
                      device const GuideRecord* guides) {
    PixelRequest request = requests[p.index];
    if (request.guide < 0) {
        p.sum += r.color;
        p.nearest = min(p.nearest, r.depth);
        p.nearestPhoto = min(p.nearestPhoto, request.limits[p.k]);
        p.k += 1;
    } else {
        GuideRecord g = guides[request.guide];
        if (p.phase == 0) {
            p.combined += g.coverage.x * (r.color - g.nearInput);
            p.nearest = min(p.nearest, r.depth);
            p.nearestPhoto = min(p.nearestPhoto, g.depths.z);
            p.phase = 1;
        } else {
            p.combined += g.coverage.y * (r.color - g.farInput);
            p.nearest = min(p.nearest, r.depth);
            p.nearestPhoto = min(p.nearestPhoto, g.depths.w);
            p.phase = 2;
        }
    }
    p.touched = p.touched || r.touched;
    p.segments += r.segments;
    p.paths += r.paths;
}

inline void finishPixel(constant FrameUniforms& frame, thread const PixelState& p, device const PixelRequest* requests,
                        device float4* outColor, device float* outDepth) {
    uint count = frame.options.x;
    float visible = frame.options.y != 0 ? (isfinite(p.nearest) ? min(p.nearest, p.nearestPhoto) : requests[p.index].photoDepth)
                                         : p.nearest;
    outDepth[p.index] = visible;
    if (frame.request.z != 0) {
        // Diagnostic heat map: red = segments per sample / 32, green = paths per sample / 8.
        float n = float(max(1u, count));
        outColor[p.index] = float4(min(1.0f, float(p.segments) / (32 * n)), min(1.0f, float(p.paths) / (8 * n)), 0, 1);
        return;
    }
    if (!p.touched && frame.options.z != 0) {
        outColor[p.index] = p.plateValue;
        return;
    }
    float4 average = p.sum / float(count);
    outColor[p.index] = float4(fromLinearSRGB(average.xyz), average.w);
}

/// Idle threads of a SIMD group wait until this many of them (or all that remain) are free, then take neighbouring
/// pixels together. Taken one at a time, pixels drift apart, and a primary hit's shadow rays (up to 16 per light at
/// the standard tier) no longer run beside its neighbours': the studio frame took 1.4 s instead of 0.83 s.
constant uint FETCH_TOGETHER = 16;

/// Each thread takes pixels from the slice until none are left; `work` counts the pixels handed out. Every loop
/// turn traces one segment on each thread that has a pixel, and threads that finish a pixel take the next ones
/// together, so a SIMD group stays busy while the slice lasts instead of waiting on its longest path. A pixel is
/// traced by one thread in sample and path order, so where it runs never changes its value.
kernel void photoTrace(instance_acceleration_structure accel [[buffer(0)]],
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
                       device atomic_uint* work [[buffer(16)]]) {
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
    NoLayer none;
    bool tracing = false;
    while (true) {
        if (tracing) {
            TraceResult r;
            if (stepTrace(accel, s, t, r, none)) {
                foldTrace(p, r, requests, guides);
                tracing = nextTrace(s, p, t, requests, guides);
                if (!tracing) finishPixel(frame, p, requests, outColor, outDepth);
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
        // A cancelled frame's remaining pixels are dropped. Their outputs are never read.
        if (item >= frame.request.x || atomic_load_explicit(cancelled, memory_order_relaxed) != 0) break;
        beginPixel(frame, p, frame.request.y + item, requests, plate);
        tracing = nextTrace(s, p, t, requests, guides);
        if (!tracing) finishPixel(frame, p, requests, outColor, outDepth);
    }
}
"""#
}
