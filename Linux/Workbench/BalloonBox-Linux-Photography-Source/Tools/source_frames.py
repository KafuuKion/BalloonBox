"""Connect the earlier, real edited-HEIF-to-PNG pipeline to the HEVC writer."""
from pathlib import Path
from hashlib import sha256
import struct,json,zlib,sys,subprocess,os
import numpy as np

def boxes(raw,start=0,end=None):
    end=len(raw) if end is None else end
    while start<end:
        assert end-start>=8
        size,key=struct.unpack_from('>I4s',raw,start)
        skip=8
        if size==1: size=struct.unpack_from('>Q',raw,start+8)[0];skip=16
        if size==0:size=end-start
        assert size>=skip and start+size<=end
        yield key,start+skip,start+size
        start+=size

def properties_by_item(raw):
    def children(start,end):return {tag:(a,b) for tag,a,b in boxes(raw,start,end)}
    meta=children(0,len(raw))[b'meta']
    m=children(meta[0]+4,meta[1])
    iprp=children(*m[b'iprp'])
    items=[]
    for tag,a,b in boxes(raw,*iprp[b'ipco']):items.append((tag,raw[a:b]))
    for key,s,e in boxes(raw,*m[b'iprp']):
        if key!=b'ipma':continue
        v=raw[s]; flags=int.from_bytes(raw[s+1:s+4],'big');count=struct.unpack_from('>I',raw,s+4)[0]
        p=s+8;itembytes=4 if v>=1 else 2;propbytes=2 if flags&1 else 1;mask=0x7fff if propbytes==2 else 0x7f
        for _ in range(count):
            i=int.from_bytes(raw[p:p+itembytes],'big');p+=itembytes
            n=raw[p];p+=1;out=[]
            for __ in range(n):
                prop=int.from_bytes(raw[p:p+propbytes],'big') & mask;p+=propbytes
                if prop:out.append(items[prop-1])
            yield i,out
        assert p==e

def png_parts(path):
    raw=path.read_bytes();assert raw[:8]==b'\x89PNG\x0d\x0a\x1a\x0a'
    p=8; items={}; idat=[]
    while p<len(raw):
        size,key=struct.unpack_from('>I4s',raw,p);a=p+8;part=raw[a:a+size]
        if key==b'IDAT':idat.append(part)
        else:items[key]=part
        p=a+size+4
    w,h,bd,typ=struct.unpack_from('>IIBB',items[b'IHDR'])
    assert (bd,typ)==(16,2) and items[b'cICP']==bytes([12,16,0,1])
    lines=np.frombuffer(zlib.decompress(b''.join(idat)),np.uint8).reshape(h,6*w+1)
    assert not lines[:,0].any()
    rgb=lines[:,1:].copy().view('>u2').reshape(h,w,3)
    return rgb,items

def main10_frame(rgb, path):
    h,w,_=rgb.shape
    if w%2 or h%2:
        raise ValueError("4:2:0 requires even raster dimensions.")
    # FFmpeg/zimg converts Display P3 in linear light before the BT.2020 PQ
    # luma/chroma matrix, starting from the actual 16-bit Swift frame.
    gbr=rgb.transpose(2,0,1)[[1,2,0]].astype('<u2').tobytes()
    ffmpeg=os.environ.get('FFMPEG','ffmpeg')
    vf=('zscale=pin=12:tin=16:min=0:rin=full:p=9:t=16:m=9:r=limited:'
        'chromal=left,format=yuv420p10le')
    subprocess.run([ffmpeg,'-v','error','-filter_threads','2','-threads','1',
        '-f','rawvideo','-pixel_format','gbrp16le','-video_size',f'{w}x{h}',
        '-i','pipe:0','-vf',vf,'-frames:v','1','-f','rawvideo',str(path)],
        input=gbr,check=True)
    if path.stat().st_size!=w*h*3:
        raise ValueError("Unexpected 10-bit limited-range 4:2:0 plane dimensions.")

def confirm_main10(heic):
    data=heic.read_bytes()
    for _, rows in properties_by_item(data):
        props=dict(rows)
        nclx=props.get(b'colr',b'')
        # This output's only image item with public HDR BT.2020 NCLX (not aux).
        if nclx[:10]!=b'nclx\x00\x09\x00\x10\x00\x09':
            continue
        hvcc=props[b'hvcC']
        if hvcc[1]&31==2 and hvcc[16]&3==1 and hvcc[17]&7==2 and hvcc[18]&7==2:
            return
    raise ValueError("HEIF bitstream did not declare actual Main 10 4:2:0 PQ; not publishing.")

def prepare(orig,png,work,mode,profile,orientation=1,proof=None):
    source=orig.read_bytes()
    identity=sha256(source).hexdigest()
    props=dict(properties_by_item(source))
    rgb,parts=png_parts(png)
    dw,dh=struct.unpack_from('>II',parts[b'bbDP'])
    if proof is not None and b'bbID' in parts:
        if (mode!='full' or parts[b'bbID']!=identity.encode() or proof['source']!=identity
                or proof['orientation']!=orientation
                or sha256(parts[b'bbDP'][8:]).hexdigest()!=proof['nativeDepthSHA256']):
            raise ValueError("The full HDR frame and the source photo/disparity do not match.")
        depth_item=proof['depthItem']
        if rgb.shape[:2]!=(proof['height'],proof['width']):
            raise ValueError("The full HDR colour frame does not match the original photo's oriented dimensions.")
    else:
        proof=None  # Older D84 frames use their original independent fixture proofs.
        if (identity!="fc467db9634bf8333366521ae480c00e4386fc3918c4243da33fcd656ca3bbef"
                or (dw,dh)!=(576,768)
                or sha256(parts[b'bbDP'][8:]).hexdigest()!='8cdfc4822d0e3464eebfa2ca0ffbdc9793fe6058c61e521738cad2a995ced396'
                or sha256(parts[b'bbIC']).hexdigest()!='20789fdbea9835251a4f0796c8bf45cbd964896044886540da21ffc7457af0ab'):
            raise ValueError("Unregistered or older encoded frame does not match the verified legacy original.")
        depth_item=53
    aux=dict(props[depth_item])[b'auxC']
    assert aux[4:].startswith(b'urn:mpeg:hevc:2015:auxid:2\0') and len(aux)>4+len('urn:mpeg:hevc:2015:auxid:2')+1
    dep=np.frombuffer(parts[b'bbDP'][8:],np.uint8).copy()
    fix=parts.get(b'bbED',struct.pack('>I',1));assert fix[:4]==struct.pack('>I',1)
    edit=[]
    for i in range(4,len(fix),5):
        at,v=struct.unpack_from('>IB',fix,i);edit.append((at%dw,at//dw,int(dep[at]),v));dep[at]=v
    dep=dep.reshape(dh,dw)
    # The Swift PNG already physically orients its public color plane, but its
    # private disparity and edit offsets always stay on the acquisition grid.
    # Apply exact repairs above, then orient the complete depth raster once.
    crop=(352,468,80,80)
    if orientation==6:
        x,y,w,h=crop
        crop=(dh-y-h,x,h,w)
        dep=np.rot90(dep,k=-1)
    elif orientation!=1:
        raise ValueError("The Swift HDR edit pipeline does not support this orientation.")
    view_h,view_w=dep.shape
    if proof is None and rgb.shape[:2]!=(view_h*21//4,view_w*21//4):
        raise ValueError("Rendered color dimensions disagree with the saved edit orientation.")
    for group,rect in [('slice',crop),('full',(0,0,view_w,view_h))]:
        if mode not in ('both',group):continue
        wd=work/group;wd.mkdir(parents=True,exist_ok=True)
        x,y,w,h=rect
        if group=='full':
            hh,ww=rgb.shape[:2]
            xx=yy=0
        else:
            # The legacy source's 21/4 calibration is for the sampling demo alone.
            assert all(a%4==0 for a in rect)
            xx,yy,ww,hh=(a*21//4 for a in rect)
        frame=rgb[yy:yy+hh,xx:xx+ww]
        if profile=='main10':
            main10_frame(frame,wd/'yuv420p10le.raw')
        else:
            data=((frame.astype('u4')*1023+32767)//65535).astype('<u2')
            (wd/'rgb10le.raw').write_bytes(data.tobytes())
        max_p3_code=int((int(frame.max())*1023+32767)//65535)
        (wd/'depth.u8').write_bytes(dep[y:y+h,x:x+w].tobytes())
        (wd/'depth-auxC.bin').write_bytes(aux)
        (wd/'original.icc').write_bytes(parts[b'bbIC'])
        (wd/'dims').write_text(f'{ww} {hh} {w} {h}\n')
        (wd/'source.json').write_text(json.dumps(dict(editedRectangles=edit,rgbRect=[xx,yy,ww,hh],depthRect=rect,
              auxCPayloadSHA256=sha256(aux).hexdigest(),P3PQMaxCode10=max_p3_code,
              numberOfAuthoredDisparities=len(edit)),indent=2))

def prepare_registered_sdr_aux(source, bundle, output):
    raw = source.read_bytes()
    meta = json.loads((bundle / "registered-sdr.json").read_text())
    if sha256(raw).hexdigest() != meta["source"]:
        raise ValueError("This native disparity belongs to a different original HEIC.")
    aux = dict(dict(properties_by_item(raw))[meta["item"]])[b"auxC"]
    if not aux[4:].startswith(b"urn:mpeg:hevc:2015:auxid:2\0"):
        raise ValueError("The original depth property is not uniform disparity.")
    (output / "depth-auxC.bin").write_bytes(aux)
    print(*meta["color"], *meta["depth"])

if __name__=='__main__':
    if len(sys.argv)==5 and sys.argv[1]=='registered-sdr-aux':
        prepare_registered_sdr_aux(*map(Path,sys.argv[2:]))
    elif len(sys.argv)==3 and sys.argv[1]=='confirm-main10':
        confirm_main10(Path(sys.argv[2]))
    else:
        orig,png,output=map(Path,sys.argv[1:4])
        mode=sys.argv[4]
        profile=sys.argv[5] if len(sys.argv)>5 else 'p3-444'
        assert mode in ('slice','full','both') and profile in ('p3-444','main10')
        # Without a repair record the export preserves the verified primary orientation.
        record = sys.argv[6] if len(sys.argv)>6 else "-"
        orientation = 1 if record == "-" else json.loads(Path(record).read_text())['displayOrientation']
        proof = json.loads(Path(sys.argv[7]).read_text()) if len(sys.argv)>7 else None
        prepare(orig,png,output,mode,profile,orientation,proof)
