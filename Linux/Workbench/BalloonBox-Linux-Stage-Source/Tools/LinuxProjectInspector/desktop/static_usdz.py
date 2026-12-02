"""Read the existing Notes A BB USDZ composition into VTK directly, with independent actor-backed material subsets."""
from pathlib import Path
import hashlib
from pxr import Usd,UsdGeom,UsdShade
import numpy as np
from vtkmodules.vtkCommonCore import vtkPoints
from vtkmodules.vtkCommonDataModel import vtkCellArray,vtkPolyData
from vtkmodules.vtkCommonMath import vtkMatrix4x4
from vtkmodules.util.numpy_support import numpy_to_vtk,numpy_to_vtkIdTypeArray
from vtkmodules.vtkRenderingCore import vtkActor,vtkRenderer,vtkPolyDataMapper
from vtkmodules.vtkRenderingOpenGL2 import vtkEGLRenderWindow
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
  self.base=self.root.GetPath()
  self.window=vtkEGLRenderWindow();self.window.SetOffScreenRendering(True);self.window.SetMultiSamples(0)
  self.renderer=vtkRenderer();self.window.AddRenderer(self.renderer)
  self.cache=UsdGeom.XformCache()
  self.actors={}
  assert self.root.GetVariantSet('MaterialStudy').GetVariantSelection()=='Original'
  for owner,key in ([("NotesA",OWNER["NotesA"])] if balloon_only else OWNER.items()):
   parent=self.base.AppendPath(key)
   op,=UsdGeom.Xformable(self.stage.GetPrimAtPath(parent)).GetOrderedXformOps()
   assert op.GetOpType()==UsdGeom.XformOp.TypeTranslate
   m=UsdGeom.Mesh.Get(self.stage,parent.AppendChild('Geometry' if owner=='NotesA' else 'Surface'))
   self.add_mesh(owner,m)
  self.refresh()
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
