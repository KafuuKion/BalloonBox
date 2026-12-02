"""Read the existing Notes A BB USDZ composition into VTK directly, with independent actor-backed material subsets."""
from pathlib import Path
import argparse, base64, hashlib, json, math, sys
from pxr import Gf,Usd,UsdGeom,UsdShade
import numpy as np
from vtkmodules.vtkCommonCore import vtkPoints
from vtkmodules.vtkCommonDataModel import vtkCellArray,vtkPolyData
from vtkmodules.vtkCommonMath import vtkMatrix4x4
from vtkmodules.util.numpy_support import numpy_to_vtk,numpy_to_vtkIdTypeArray,vtk_to_numpy
from vtkmodules.vtkRenderingCore import vtkActor,vtkCellPicker,vtkLightKit,vtkRenderer,vtkPolyDataMapper,vtkWindowToImageFilter
from vtkmodules.vtkRenderingOpenGL2 import vtkEGLRenderWindow
from vtkmodules.vtkIOImage import vtkPNGWriter
S='5690a465f94afde4340d5134b6fc7fe9375ff555504eff40e9f66cc8221571d7'
FP={
 'p':'92b0938c6b4c7c1bd8bf513bf6a5b3559973916d0f32d2d32440aa7fb512a663',
 'f':'e7571e3e91da1506040cf6689a00f2bd053285d0218f54cc94a42f50ca96016a',
 'n':'692cab60104bdde9ebc67b9add9fad997f07803b071be40f9e6151c30680affe'}
OWNER={'NotesA':'NotesA/MouthAnchor','Near_Ruler':'Near_Ruler','Rear_Tile':'Rear_Tile','Far_Wall':'Far_Wall'}
def arr(x,ty):return np.ascontiguousarray(x,dtype=ty)
def hx(x):return hashlib.sha256(np.ascontiguousarray(x)).hexdigest()
def filepin(path):
 with path.open('rb') as r:return hashlib.file_digest(r,'sha256').hexdigest()
def matrix4(m):
 cpp=vtkMatrix4x4()
 for i in range(4):
  for k in range(4):cpp.SetElement(i,k,float(m[k,i])) # Gf row to VTK column
 return cpp

class StaticUsdScene:
 def __init__(self,path,sidecar=None,*,balloon_only=False):
  self.path=Path(path)
  if sidecar is not None:raise ValueError('This USDZ has its own exact mouth reference; no GLB sidecar applies.')
  self.pin=filepin(self.path)
  if self.pin!=S:raise ValueError('Use the exact dual-material Notes A static preset; do not reinterpret a different USDZ asset.')
  self.stage=Usd.Stage.Open(str(self.path));self.root=self.stage.GetDefaultPrim()
  assert self.stage and UsdGeom.GetStageMetersPerUnit(self.stage)==1. and UsdGeom.GetStageUpAxis(self.stage)==UsdGeom.Tokens.y
  self.stage.SetEditTarget(self.stage.GetSessionLayer())
  self.base=self.root.GetPath()
  self.window=vtkEGLRenderWindow();self.window.SetOffScreenRendering(True);self.window.SetMultiSamples(0)
  self.renderer=vtkRenderer();self.renderer.SetBackground(.14,.18,.23);self.window.AddRenderer(self.renderer)
  self.lights=vtkLightKit();self.lights.AddLightsToRenderer(self.renderer)
  self.cache=UsdGeom.XformCache()
  self.actors={};self.pose={}
  self.variant=self.root.GetVariantSet('MaterialStudy')
  assert self.variant.GetVariantSelection()=='Original'
  self.mouth_warning=None
  for owner,key in ([("NotesA",OWNER["NotesA"])] if balloon_only else OWNER.items()):
   parent=self.base.AppendPath(key)
   op,=UsdGeom.Xformable(self.stage.GetPrimAtPath(parent)).GetOrderedXformOps()
   assert op.GetOpType()==UsdGeom.XformOp.TypeTranslate
   self.pose[owner]=op.Get()
   m=UsdGeom.Mesh.Get(self.stage,parent.AppendChild('Geometry' if owner=='NotesA' else 'Surface'))
   self.add_mesh(owner,m)
  self.refresh()
  a=self.actors['EditableBody']['actor'].GetBounds(); b=self.actors['EditableRoll']['actor'].GetBounds()
  self.bounds=tuple((min if i%2==0 else max)(a[i],b[i]) for i in range(6))
  self.span=tuple(self.bounds[i+1]-self.bounds[i] for i in (0,2,4))
  self.center=tuple(.5*(self.bounds[i+1]+self.bounds[i]) for i in (0,2,4))
  self.diagonal=math.hypot(*self.span)
  self.image=vtkWindowToImageFilter();self.image.SetInput(self.window);self.image.ReadFrontBufferOff();self.image.SetInputBufferTypeToRGB();self.image.ShouldRerenderOff()
  self.writer=vtkPNGWriter();self.writer.WriteToMemoryOn();self.writer.SetInputConnection(self.image.GetOutputPort())
  self.writer.SetCompressionLevel(1)
 def add_mesh(self,owner,m):
  pts=arr(m.GetPointsAttr().Get(),'<f4');orig=arr(m.GetFaceVertexIndicesAttr().Get(),'<i4');cnt=arr(m.GetFaceVertexCountsAttr().Get(),'<i4');n=m.GetNormalsAttr().Get()
  points=vtkPoints();points.SetData(numpy_to_vtk(pts,deep=True))
  ns=None
  if n is not None and len(n):
   n=arr(n,'<f4');assert m.GetNormalsInterpolation()==UsdGeom.Tokens.vertex and n.shape==pts.shape
   ns=numpy_to_vtk(n,deep=True);ns.SetName('exact_USD_source_normals')
  splits=list(UsdShade.MaterialBindingAPI(m.GetPrim()).GetMaterialBindSubsets())
  if owner=='NotesA':
   assert (hx(pts),hx(orig),hx(n))==(FP['p'],FP['f'],FP['n'])
   assert UsdGeom.Subset.ValidateFamily(m,UsdGeom.Tokens.face,'materialBind')[0]
   assert {x.GetPrim().GetName() for x in splits}=={'EditableRoll','EditableBody'}
   assert np.all(cnt==3)
  items=([(str(s.GetPrim().GetName()),arr(s.GetIndicesAttr().Get(),'<i4'),s.GetPrim()) for s in splits]
         if splits else [(owner,np.arange(len(cnt),dtype='i4'),m.GetPrim())])
  off=np.r_[0,np.cumsum(cnt,dtype='i8')]
  for key,sel,binding in items:
   polygons=vtkCellArray()
   if (cnt[sel]==3).all():
    source=orig.reshape(-1,3)[sel].astype('i8')
    offsets=3*np.arange(len(sel)+1,dtype='i8')
    polygons.SetData(numpy_to_vtkIdTypeArray(offsets,deep=True),numpy_to_vtkIdTypeArray(source.ravel(),deep=True))
   else:
    for i in sel:
     verts=orig[off[i]:off[i+1]];polygons.InsertNextCell(len(verts))
     for v in verts:polygons.InsertCellPoint(int(v))
   data=vtkPolyData();data.SetPoints(points);data.SetPolys(polygons)
   if ns is not None:data.GetPointData().SetNormals(ns)
   base=numpy_to_vtk(sel,deep=True);base.SetName('real_original_usd_face_id');data.GetCellData().AddArray(base)
   mp=vtkPolyDataMapper();mp.SetInputData(data);mp.ScalarVisibilityOff()
   actor=vtkActor();actor.SetMapper(mp)
   self.renderer.AddActor(actor)
   self.actors[key]={'actor':actor,'data':data,'mesh':m.GetPrim(),'binding':binding,'owner':owner,'face_ids':sel}
 def refresh(self):
  self.cache.Clear();self.materials={}
  for key,a in self.actors.items():
   mat,_=UsdShade.MaterialBindingAPI(a['binding']).ComputeBoundMaterial()
   out=mat.ComputeSurfaceSource()[0]
   if not out or out.GetIdAttr().Get()!='UsdPreviewSurface':raise ValueError('Missing support for the authored surface.')
   def value(key, fallback):
    attr=out.GetInput(key)
    v=attr.Get() if attr else None
    if v is None:
     if a['owner']=='NotesA':raise ValueError(f'Missing exact authored balloon surface input {key}')
     return fallback
    return v
   rgba=[*value('diffuseColor',(.18,.18,.18)),value('opacity',1.)]
   rough,metal=(float(value(x,d)) for x,d in [('roughness',.5),('metallic',0.)])
   prop=a['actor'].GetProperty()
   prop.SetInterpolationToPBR();prop.SetColor(*rgba[:3]);prop.SetRoughness(rough);prop.SetMetallic(metal);prop.SetOpacity(rgba[3])
   a['actor'].SetUserMatrix(matrix4(np.asarray(self.cache.GetLocalToWorldTransform(a['mesh']))))
   self.materials[key]={'actual_binding':str(mat.GetPath()),'actual_diffuse':[float(v) for v in rgba[:3]],'roughness':rough,'metallic':metal,'opacity':rgba[3]}
  p=self.stage.GetPrimAtPath(self.base.AppendPath(OWNER['NotesA']))
  origin=np.asarray(self.cache.GetLocalToWorldTransform(p))[3,:3]
  self.mouth=(tuple(origin),'+Y',(0.,1.,0.))
 def change_variant(self,name):
  if name not in ('Original','EditWitness','RollEditWitness'):raise ValueError('Unexpected packaged material option.')
  assert self.variant.SetVariantSelection(name)
  self.refresh()
 def move(self,owner,offset):
  if owner not in ('NotesA','Near_Ruler','Rear_Tile'):raise ValueError('Unknown independent stage item.')
  a=self.stage.GetPrimAtPath(self.base.AppendPath(OWNER[owner]))
  op,=UsdGeom.Xformable(a).GetOrderedXformOps()
  op.Set(self.pose[owner]+Gf.Vec3d(*[float(x) for x in offset]))
  self.refresh()
 def describe(self):
  return {'asset_format':'USDZ/OpenUSD direct', 'bounds_m':self.span,'mouth_m':self.mouth[0],'mouth_axis':self.mouth[1],'mouth_warning':None,'named_materials':self.materials,'material_face_counts':{k:a['data'].GetNumberOfCells() for k,a in self.actors.items()},'asset_sha256':self.pin}
 def authored(self,size):
  self.window.SetSize(size,size)
  c=UsdGeom.Camera.Get(self.stage,self.base.AppendChild('ReviewCamera'))
  camera=c.GetCamera();camera.transform=self.cache.GetLocalToWorldTransform(c.GetPrim())
  f=camera.frustum; pos=np.array(f.GetPosition());direction=np.array(f.ComputeViewDirection());up=np.array(f.ComputeUpVector())
  k=self.renderer.GetActiveCamera();k.ParallelProjectionOn();k.SetPosition(*pos);k.SetFocalPoint(*(pos+direction));k.SetViewUp(*up)
  k.SetParallelScale(float(f.GetWindow().GetMax()[1]));k.SetClippingRange(float(f.GetNearFar().GetMin()),float(f.GetNearFar().GetMax()))
 def frame(self,state,diagonal=None,focus=None):
  width,height=state.get('view',[416,416])
  if state.get('authored',True):
   if width!=height:raise ValueError('Original camera witness uses its square source gate; crop is not silently changed.')
   self.authored(width)
  else: # Matching the workbench's optional orbit/view calculation.
   diagonal=self.diagonal if diagonal is None else diagonal
   focus=self.center if focus is None else focus
   self.window.SetSize(width,height)
   yaw,pitch=map(math.radians,state['angles']);zoom=float(state['zoom'])
   direction=np.array([math.sin(yaw)*math.cos(pitch),math.sin(pitch),math.cos(yaw)*math.cos(pitch)])
   camera=self.renderer.GetActiveCamera();camera.ParallelProjectionOn();camera.SetViewUp(0,1,0);camera.SetFocalPoint(focus)
   camera.SetPosition(*(focus+2*diagonal*direction))
   camera.SetParallelScale(diagonal*.57/zoom*max(1,height/width))
   self.renderer.ResetCameraClippingRange()
  self.window.Render();self.image.Modified();self.writer.Write()
  return base64.b64encode(memoryview(self.writer.GetResult())).decode('ascii')
 def pick(self,x,y):
  w,h=self.window.GetSize()
  k=vtkCellPicker();k.SetTolerance(1.e-6)
  if not k.Pick(x,h-1-y,0,self.renderer): return None
  actor=k.GetActor()
  for key,a in self.actors.items():
   if a['actor']==actor:
    local=int(k.GetCellId());assert 0<=local<len(a['face_ids'])
    return {'actor':key,'original_usd_face':int(a['face_ids'][local]),'world_m':list(k.GetPickPosition())}
  raise RuntimeError('Picked actor has no source material partition.')
def emit(**q):print(json.dumps(q),flush=True)
def main():
 p=argparse.ArgumentParser();p.add_argument('asset',type=Path);a=p.parse_args();s=StaticUsdScene(a.asset)
 emit(**s.describe())
 for line in sys.stdin:
  try:
   q=json.loads(line)
   if 'variant' in q:s.change_variant(q['variant'])
   if 'move' in q:s.move(q['move'][0],q['move'][1])
   reply={'frame_png':s.frame(q)}
   if 'pick' in q:reply['exact_source_pick']=s.pick(*q['pick'])
   emit(**reply)
  except (ValueError,KeyError,RuntimeError) as e:emit(error=str(e))
if __name__=='__main__':main()
