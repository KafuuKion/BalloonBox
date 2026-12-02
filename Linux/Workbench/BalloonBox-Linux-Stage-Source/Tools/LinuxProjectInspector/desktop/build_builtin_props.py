"""Recreate the bundled revision-1 metre-scale solid props (GLB, no dependencies)."""
from math import cos, pi, sin
import json
from pathlib import Path
import struct

RADIUS = .05  # 100 mm design default, not an editor limit.


def shape(kind):
    points, normals = [], []
    def triangle(a, b, c, ns):
        u = tuple(y-x for x, y in zip(a,b))
        v = tuple(y-x for x, y in zip(a,c))
        cross = (u[1]*v[2]-u[2]*v[1], u[2]*v[0]-u[0]*v[2], u[0]*v[1]-u[1]*v[0])
        if sum(w*w for w in cross) < 1e-30:
            return
        if sum(w*n for w,n in zip(cross, ns[0])) < 0:
            b,c,ns=c,b,(ns[0],ns[2],ns[1])
        points.extend((a,b,c)); normals.extend(ns)

    if kind == "box":
        for axis in range(3):
            others = tuple(i for i in range(3) if i != axis)
            for side in (-1,1):
                n = tuple(side if i == axis else 0 for i in range(3))
                face = []
                for u,v in ((-1,-1),(1,-1),(1,1),(-1,1)):
                    p=[0,0,0]; p[axis]=RADIUS*side
                    p[others[0]],p[others[1]]=u*RADIUS,v*RADIUS
                    face.append(tuple(p))
                triangle(face[0],face[1],face[2],(n,n,n))
                triangle(face[0],face[2],face[3],(n,n,n))
    if kind == "sphere":
        def vertex(ring, step):
            if ring in (0,24):
                n=(0,1 if ring == 0 else -1,0)
            else:
                theta,phi=pi*ring/24,pi*(step%48)/24
                n=(sin(theta)*cos(phi), cos(theta), sin(theta)*sin(phi))
            return tuple(RADIUS*v for v in n),n
        for r in range(24):
            for a in range(48):
                p=[vertex(r,a),vertex(r+1,a),vertex(r+1,a+1),vertex(r,a+1)]
                for face in ((0,1,2),(0,2,3)):
                    q=[p[i] for i in face]
                    triangle(*(x[0] for x in q),tuple(x[1] for x in q))
    if kind == "cylinder":
        for a in range(48):
            i,j=pi*a/24,pi*((a+1)%48)/24
            ni,nj=(cos(i),0,sin(i)),(cos(j),0,sin(j))
            lower=(ni[0]*RADIUS,-RADIUS,ni[2]*RADIUS)
            upper=(lower[0],RADIUS,lower[2])
            other=(nj[0]*RADIUS,-RADIUS,nj[2]*RADIUS)
            above=(other[0],RADIUS,other[2])
            triangle(lower,upper,above,(ni,ni,nj))
            triangle(lower,above,other,(ni,nj,nj))
            up,down=(0,1,0),(0,-1,0)
            triangle((0,RADIUS,0),upper,above,(up,up,up))
            triangle((0,-RADIUS,0),lower,other,(down,down,down))
    return points,normals


def glb(kind):
    points,normals=shape(kind)
    triples=lambda vectors:b"".join(struct.pack("<3f",*v) for v in vectors)
    position,normal=triples(points),triples(normals)
    data=position+normal
    info={"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
         "nodes":[{"mesh":0,"name":kind}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0,"NORMAL":1},"material":0}]}],
         "materials":[{"name":"Matte prop","pbrMetallicRoughness":{"baseColorFactor":[.58,.65,.72,1],
                                                              "metallicFactor":0,"roughnessFactor":.72}}],
         "buffers":[{"byteLength":len(data)}],
         "bufferViews":[{"buffer":0,"byteLength":len(position),"target":34962},
                        {"buffer":0,"byteOffset":len(position),"byteLength":len(normal),"target":34962}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":len(points),"type":"VEC3",
                       "min":[min(v[i] for v in points) for i in range(3)],
                       "max":[max(v[i] for v in points) for i in range(3)]},
                      {"bufferView":1,"componentType":5126,"count":len(normals),"type":"VEC3"}]}
    def aligned(b,p):return b+p*((-len(b))%4)
    def block(typ,b):return struct.pack("<I4s",len(b),typ)+b
    payload=block(b"JSON",aligned(json.dumps(info,separators=(",",":")).encode(),b" "))+block(b"BIN\0",aligned(data,b"\0"))
    return struct.pack("<4sII",b"glTF",2,len(payload)+12)+payload


if __name__ == "__main__":
    folder=Path(__file__).with_name("builtin-props")
    folder.mkdir(exist_ok=True)
    for kind in ("box","sphere","cylinder"):
        (folder/f"{kind}-100-v1.glb").write_bytes(glb(kind))
