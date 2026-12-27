import math, pathlib, struct, zipfile, json
from math import sin,cos,tau
dest=pathlib.Path(__file__).resolve().parent
M,N=24,12
v=[]; faces=[]
for i in range(M):
 for j in range(N):
  a=i*tau/M;b=j*tau/N
  r=0.028+0.011*cos(b)
  v.append((r*cos(a),0.011*sin(b),r*sin(a)))
  q=i*N+j;s=i*N+(j+1)%N;t=(i+1)%M*N+j;u=(i+1)%M*N+(j+1)%N
  faces.extend(((q,s,t),(t,s,u)))
points=', '.join('(%0.10g, %0.10g, %0.10g)'%p for p in v)
text='''#usda 1.0
(
  defaultPrim = "Torus"
  metersPerUnit = 1
  upAxis = "Y"
)
def Mesh "Torus"
{
  uniform token subdivisionScheme = "none"
  uniform token orientation = "rightHanded"
  int[] faceVertexCounts = %s
  int[] faceVertexIndices = %s
  point3f[] points = [%s]
  color3f[] primvars:displayColor = [(0.2, 0.55, 0.95)]
}
'''%([3]*len(faces),[x for t in faces for x in t],points)
info=zipfile.ZipInfo('torus.usda')
size=64-30-len(info.filename)-4
info.extra=struct.pack('<HH',0x1986,size)+bytes(size)
with zipfile.ZipFile(dest/'torus.usdz','x') as w:w.writestr(info,text.encode())
assert (dest/'torus.usdz').read_bytes()[64:69]==b'#usda'
edges=set()
for f in faces:
 for a,b in zip(f,f[1:]+f[:1]):
  assert (a,b) not in edges
  edges.add((a,b))
assert all((b,a) in edges for a,b in edges)
print(len(v),len(faces),len(edges)//2)
