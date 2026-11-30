import hashlib
import json
import re
from pathlib import Path

import numpy as np

case = Path(__file__).resolve().parent.parent
proof = case / 'proof'
layers = case / 'layers'
neutral = (layers / 'Round_Normal_Open_Static.usda').read_text()
sidecar = (proof / 'round-normal-h.json').read_bytes()
spec = json.loads(sidecar)
root = 'Round_Normal_Open_Static'
rigid = spec['roles']
selector = rigid['selector']
sha = lambda values: hashlib.sha256(values).hexdigest()

def array(text, name, dtype):
    items = re.search(r'\b' + re.escape(name) + r'\s*=\s*\[([\s\S]*?)\]', text)
    if not items:
        raise ValueError(name)
    return np.fromstring(items[1].translate(str.maketrans('', '', '()\n')), sep=',', dtype=dtype)

def packed(name, dtype):
    return array(neutral, name, dtype).tobytes()

face_indices = array(neutral, 'faceVertexIndices', '<u4').reshape(-1, 3)
face_counts = array(neutral, 'faceVertexCounts', '<u4')
assert len(face_counts) == len(face_indices) == 792_576 and np.all(face_counts == 3)
assert sha(face_indices.tobytes()) == rigid['raw_ordered_indices_le_u32_sha256']
assert sha(packed('points','<f4')) == '8955efd61391b7f39040cc74271e6b99ba1f5763768f1adf23891b17ab6b9dc6'
assert sha(packed('normals','<f4')) == '1de9113da27679f0ebedec489b4efbc73c8b9f9465418cf295c25054c0b5bb73'
assert spec['source']['glb_sha256'] in neutral
left = selector['rolled_base_vertex_start']
paired = selector['paired_vertex_offset']
roles = np.select([(face_indices % paired >= left).all(axis=1),(face_indices >= paired).all(axis=1)], [2,1], default=0).astype('u1')
assert sha(roles.tobytes()) == rigid['face_role_bytes_sha256']
assert np.bincount(roles, minlength=3).tolist() == rigid['count']
roll = np.flatnonzero(roles == 2).astype('<u4')
assert len(roll) == 48_640
(proof / 'roll-faces.u32le').write_bytes(roll.tobytes())
# Portable comparison set for RealityKit. Canonicalize rotations of each
# oriented source face by its final Float32 vertex coordinates.
points = array(neutral,'points','<f4').reshape(-1,3)
triples = points[face_indices[roll]]
def canonical_coords(positions):
    bits = np.ascontiguousarray(positions, dtype='<f4').view('<u4').reshape(-1,3,3)
    data = []
    for tri in bits:
        vertices = [tuple(int(value) for value in point) for point in tri]
        data.append(min(tuple(vertices[j:] + vertices[:j]) for j in range(3)))
    return np.array(sorted(data), dtype='<u4').tobytes()
(proof / 'roll-corners.u32le').write_bytes(canonical_coords(triples))

color = ', '.join(repr(c) for c in spec['materials']['roll']['diffuse_rgb'])
shader_source = re.search(r'def Shader "Surface"\s*\{(.*?)\}', neutral, re.S)[1].strip()
shader = re.sub(r'(color3f inputs:diffuseColor\s*=\s*)\([^)]*\)', rf'\g<1>({color})',shader_source)
assert shader != shader_source
values = [', '.join(str(n) for n in roll[start:start+24]) for start in range(0, len(roll), 24)]
faces = ',\n'.join('                    '+row for row in values)
shader = '\n'.join('                        '+line.strip() for line in shader.splitlines() if line.strip())
(layers/'Round-Normal-H-Optional-CANDIDATE.usda').write_text(f'''#usda 1.0
(
    defaultPrim = "{root}"
    metersPerUnit = 1
    upAxis = "Y"
    subLayers = [@./Round_Normal_Open_Static.usda@]
)

over "{root}" (
    prepend variantSets = "roundHColor"
    variants = {{
        string roundHColor = "neutral"
    }}
)
{{
    variantSet "roundHColor" = {{
        "neutral" {{
        }}
        "authoredRollColor" {{
            over "Geometry"
            {{
                uniform token subsetFamily:materialBind:familyType = "nonOverlapping"

                def GeomSubset "HAuthoredRollFaces" (
                    prepend apiSchemas = ["MaterialBindingAPI"]
                )
                {{
                    uniform token elementType = "face"
                    uniform token familyName = "materialBind"
                    int[] indices = [
{faces}
                    ]
                    rel material:binding = </{root}/Looks/H_Roll_Color_Only_CANDIDATE>
                }}
            }}
            over "Looks"
            {{
                def Material "H_Roll_Color_Only_CANDIDATE" (
                    customData = {{
                        string authoredParameter = "materials.roll.diffuse_rgb"
                        string sidecarSHA256 = "{sha(sidecar)}"
                    }}
                )
                {{
                    token outputs:surface.connect = </{root}/Looks/H_Roll_Color_Only_CANDIDATE/Surface.outputs:surface>
                    def Shader "Surface"
                    {{
{shader}
                    }}
                }}
            }}
        }}
    }}
}}
''')
(layers/'Round-Normal-H-Roll-On-CANDIDATE.usda').write_text(f'''#usda 1.0
(
    defaultPrim = "{root}"
    metersPerUnit = 1
    upAxis = "Y"
    subLayers = [@./Round-Normal-H-Optional-CANDIDATE.usda@]
)
over "{root}" (
    variants = {{
        string roundHColor = "authoredRollColor"
    }}
)
{{
}}
''')
result = {'carrierLayerSHA256':sha(neutral.encode()),'sidecarSHA256':sha(sidecar),'sourceGLBSHA256':spec['source']['glb_sha256'],
          'orientedSourceIndexSHA256':sha(face_indices.tobytes()),'roleByteSHA256':sha(roles.tobytes()),
          'roleCounts':np.bincount(roles,minlength=3).tolist(),
          'rollFaceIndexSHA256':sha(roll.tobytes()),'rollOrientedCornerSHA256':sha((proof/'roll-corners.u32le').read_bytes()),
          'colorLinearRGB':spec['materials']['roll']['diffuse_rgb']}
(proof/'source-receipt.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
