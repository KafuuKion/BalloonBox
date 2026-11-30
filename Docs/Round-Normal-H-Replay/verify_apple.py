import hashlib
import json
import re
from pathlib import Path

import numpy as np

folder = Path(__file__).resolve().parent
source = (folder.parent/'layers/Round_Normal_Open_Static.usda').read_text()
default = (folder/'default-flat.usda').read_text()
selected = (folder/'packed-roll-flat.usda').read_text()
expected = json.loads((folder/'source-receipt.json').read_text())
neutral_binding = '</Round_Normal_Open_Static/Looks/Neutral_technical_NOT_final_latex>'
roll_binding = '</Round_Normal_Open_Static/Looks/H_Roll_Color_Only_CANDIDATE>'

def digest(value):
    return hashlib.sha256(value).hexdigest()

def array(text, name, dtype):
    match = re.search(r'\b' + re.escape(name) + r'\s*=\s*\[([\s\S]*?)\]', text)
    assert match, name
    return np.fromstring(match[1].translate(str.maketrans('', '', '()\n')), sep=',', dtype=dtype)

def material(text, name):
    block = re.search(r'def Material "' + name + r'".*?def Shader "Surface"\s*\{(.*?)\}',text,re.S)[1]
    diffuse = tuple(float(np.float32(x)) for x in re.search(r'inputs:diffuseColor\s*=\s*\(([^)]+)',block)[1].split(','))
    pbr = {key: float(np.float32(re.search(fr'inputs:{key}\s*=\s*([\d.]+)',block)[1])) for key in ('roughness','metallic','opacity')}
    return pbr,diffuse

geometry = {}
for name, dtype in [('points','<f4'),('normals','<f4'),('faceVertexCounts','<u4'),('faceVertexIndices','<u4')]:
    before, neutral, colored = (array(t,name,dtype).tobytes() for t in (source,default,selected))
    assert before == neutral == colored, name
    geometry[name] = digest(before)
assert 'HAuthoredRollFaces' not in default and 'H_Roll_Color_Only_CANDIDATE' not in default
assert re.findall(r'rel material:binding\s*=\s*(<[^>]+>)',default)==[neutral_binding]
assert re.findall(r'rel material:binding\s*=\s*(<[^>]+>)',selected)==[neutral_binding,roll_binding]
mouths = [re.search(r'def Xform "MouthAnchor"\s*\{(.*?)\}',t,re.S)[1] for t in [source,default,selected]]
def canonical_anchor(block):
    return tuple(float(x) for x in re.search(r'xformOp:translate\s*=\s*\(([^)]+)',block)[1].split(','))
assert canonical_anchor(mouths[0]) == canonical_anchor(mouths[1]) == canonical_anchor(mouths[2])
sub = re.search(r'def GeomSubset "HAuthoredRollFaces"(.*?)\n        \}',selected,re.S)[1]
assert 'elementType = "face"' in sub and 'familyName = "materialBind"' in sub
roll = array(sub,'indices','<u4')
assert roll.tobytes() == (folder/'roll-faces.u32le').read_bytes()
src_material = material(source,'Neutral_technical_NOT_final_latex')
assert material(default,'Neutral_technical_NOT_final_latex') == src_material
assert material(selected,'Neutral_technical_NOT_final_latex') == src_material
active = material(selected,'H_Roll_Color_Only_CANDIDATE')
assert active[0] == src_material[0] and np.array_equal(np.array(active[1],dtype='f4'),np.array(expected['colorLinearRGB'],dtype='f4'))
report = {'sameGeometryByteDigests':geometry,'sameMouthAuthoredTranslation':canonical_anchor(mouths[0]),
          'defaultHasOnlyNeutralBinding':True,'optInOnlyColorFaceCount':int(len(roll)), 'remainingFaceCount':792576-len(roll),
          'appleResolvedRollFaceSHA256':digest(roll.tobytes()),'neutralMaterial':src_material,'rollMaterial':active}
(folder/'apple-receipt.json').write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2))
