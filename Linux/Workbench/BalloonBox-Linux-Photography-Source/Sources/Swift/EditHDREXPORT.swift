#if os(Linux)
import Foundation

/// Independent Linux edit handoff: final public HDR with exact original and authored
/// disparity available to BB. Projection depth remains photo-relative, not metric.
enum EditHDRExport {
    typealias PNG = LinuxPhotoHDRDepthPNG

    struct ProjectionInput {
        let width,height: Int
        let rgba: Data  // straight sRGB, decoded from the exact recorded file
    }
    struct Report {
        let bytes, width, height, touched, newlyVisible: Int
        let sample: (x:Int,y:Int,rgb:[Float],sourceRGB:[Float])?
        let registeredPixels: (visible:Int,hidden:Int,partialEdge:Int)?
        let png: Data
    }

    static func render(source bytes:Data, record:DepthBrushRecord, projection:ProjectionInput?,
                       registered:RegisteredPhotoProjection? = nil,
                       includeCaptureMetadata: Bool? = nil, pngCompression: PhotoPNGCompression? = nil,
                       encoderHandoff: Bool = false,
                       referenceWhite:Double=203, defaults:UserDefaults = .standard) throws -> Report {
        let identity=try DepthBrushRecord.SourceIdentity(bytes)
        guard identity.heicSHA256==record.sourceIdentity.heicSHA256 else {
            throw LinuxHEICAuxiliaryError(message:"这份深度编辑不属于所选原始 HEIC。")
        }
        let still=try LinuxHEICAuxiliary.read(bytes)
        let hdr=try LinuxAppleHDRSource.read(bytes)
        guard HDRBinary.hasDisplayP3Colorants(hdr.nativeICC), let gain=hdr.gainMap, let meta=hdr.metadata else {
            throw LinuxHEICAuxiliaryError(message:"未能核实源照片的 Display P3／Apple HDR，未写出错误标记的 HDR。")
        }
        let orientation: RelativeDisparityDisplayOrientation=record.displayOrientation==6 ? .right : .up
        var grid=try LinuxRelativeDisparityGrid(still,displayedAs:orientation)
        let sourceGrid=grid
        try record.restore(into:&grid)
        let base=hdr.nativeBaseRGB
        let w=orientation.swapsAxes ? base.height : base.width
        let h=orientation.swapsAxes ? base.width : base.height
        guard abs(Double(w)/Double(h)-Double(grid.width)/Double(grid.height))<2/Double(h),
              hdr.captureEXIFTIFF.flatMap({PhotoImportLens.readTIFF($0)?.exifOrientation}) ?? 1 == 1 else {
            throw LinuxHEICAuxiliaryError(message:"原色面和原深度的取向未核实，无法导出同位置遮挡。")
        }
        var frame=try LinuxAppleHDRPreview(source:hdr).render(width:base.width,height:base.height).nativeLinearRGB
        if orientation == .right {
            let previous=frame
            for y in 0..<h {
                for x in 0..<w {
                    let si=((base.height-1-x)*base.width+y)*3, o=(y*w+x)*3
                    frame[o]=previous[si]; frame[o+1]=previous[si+1]; frame[o+2]=previous[si+2]
                }
            }
        }
        var newlyVisible=0
        var sample:(x:Int,y:Int,rgb:[Float],sourceRGB:[Float])?
        var registeredPixels:(visible:Int,hidden:Int,partialEdge:Int)?
        var composedDepth=grid.editedSourceRaster
        if let registered {
            let aligned=try registered.registeredBlend(&frame,width:w,height:h,photoDepth:grid)
            registeredPixels=(aligned.scenePixels,aligned.hiddenScenePixels,aligned.partialEdgePixels)
            composedDepth=aligned.composedSourceDepth
        } else if let recorded=record.projection,let projection {
            let mapped=try blend(&frame, source:base, width:w,height:h, depth:grid, original:sourceGrid,
                                 placement:recorded, layer:projection)
            newlyVisible=mapped.newlyVisible
            sample=mapped.sample
        } else if record.projection != nil {
            throw LinuxHEICAuxiliaryError(message:"含投影的编辑记录需要确切的原投影 PNG，避免漏掉合成内容。")
        }
        let (mask,repairs)=try PNG.encodeNativeRepairs(original:grid.originalRaster,edited:composedDepth)
        let auxiliary=PNG.Auxiliary(sourceICC:hdr.nativeICC,
                         appleGain:.init(width:gain.width,height:gain.height,samples:gain.data),
                         nativeDisparity:.init(width:grid.sourceWidth,height:grid.sourceHeight,samples:grid.originalRaster),
                         authorMask:.init(width:grid.sourceWidth,height:grid.sourceHeight,samples:mask),
                         minDisparity:grid.nativeDisparityRange.lowerBound,maxDisparity:grid.nativeDisparityRange.upperBound,
                         gainVersion:UInt32(meta.version),gainMaker33:meta.maker33,gainMaker48:meta.maker48,
                         gainHeadroom:meta.headroom,referenceWhiteNits:referenceWhite,nativeDepthRepairs:repairs,
                         registeredSource:registered != nil || encoderHandoff ? identity.heicSHA256 : nil)
        let hasCaptureMetadata = hdr.captureEXIFTIFF != nil || hdr.captureXMP != nil
        let preferred = PhotoExportPreferences.exportPlan(for:.png,captureMetadataAvailable:hasCaptureMetadata,in:defaults)
        let encoding = pngCompression.map { PhotoExportEncoding.png(compression: $0) } ?? preferred.encoding
        let plan = PhotoExportPlan(encoding: encoding,
                                   includesCaptureMetadata: (includeCaptureMetadata ?? preferred.includesCaptureMetadata) && hasCaptureMetadata)
        let capture=PNG.BackgroundCapture(exifTIFF:hdr.captureEXIFTIFF,sourceXMP:hdr.captureXMP,rasterIsUpright:true)
        let png=try PNG.encode(width:w,height:h,linearP3RGB:frame,auxiliary:auxiliary,plan:plan,background:capture)
        return .init(bytes:png.count,width:w,height:h,touched:repairs.map { ($0.count-4)/5 } ?? 0,
                     newlyVisible:newlyVisible,sample:sample,registeredPixels:registeredPixels,png:png)
    }

    private static func blend(_ frame:inout [Float],source:LinuxAppleHDRSource.Raster,width w:Int,height h:Int,
                              depth:LinuxRelativeDisparityGrid,original:LinuxRelativeDisparityGrid,
                              placement p:DepthBrushRecord.Projection,layer:ProjectionInput) throws
    -> (newlyVisible:Int,sample:(x:Int,y:Int,rgb:[Float],sourceRGB:[Float])?) {
        guard layer.width>0,layer.height>0,layer.rgba.count==layer.width*layer.height*4 else {
            throw LinuxPhotoRelativeComposite.InputError.invalidProjection
        }
        func linearSRGB(_ byte:UInt8)->Float {
            let v=Float(byte)/255
            return v<=0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4)
        }
        // Real sRGB overlay into linear Display P3. Interpolate the premultiplied
        // layer to avoid adding a dark border around translucent model pixels.
        var src=[SIMD4<Float>]()
        src.reserveCapacity(layer.width*layer.height)
        for i in stride(from:0,to:layer.rgba.count,by:4) {
            let r=linearSRGB(layer.rgba[i]),g=linearSRGB(layer.rgba[i+1]),b=linearSRGB(layer.rgba[i+2])
            let a=Float(layer.rgba[i+3])/255
            src.append(.init((0.822462*r+0.177538*g)*a,(0.033194*r+0.966806*g)*a,
                             (0.017083*r+0.072397*g+0.910520*b)*a,a))
        }
        let nativeSize=(Double(min(depth.width,depth.height))*160/576).rounded()
        let factor=nativeSize/Double(max(layer.width,layer.height))
        let nativeW=(Double(layer.width)*factor).rounded(),nativeH=(Double(layer.height)*factor).rounded()
        let px=Double(p.x)*Double(w)/Double(depth.width), py=Double(p.y)*Double(h)/Double(depth.height)
        let iw=nativeW*Double(w)/Double(depth.width), ih=nativeH*Double(h)/Double(depth.height)
        let x0=max(0,Int(px.rounded())), y0=max(0,Int(py.rounded()))
        let x1=min(w,Int((px+iw).rounded())), y1=min(h,Int((py+ih).rounded()))
        guard x0<x1,y0<y1 else { return (0,nil) }
        var guidance=Data(count:w*h*4)
        guidance.withUnsafeMutableBytes { (dst:UnsafeMutableRawBufferPointer) in
            source.data.withUnsafeBytes { (rgb:UnsafeRawBufferPointer) in
                for y in 0..<h {
                    for x in 0..<w {
                        let i=depth.displayOrientation.swapsAxes ? ((source.height-1-x)*source.width+y)*3 : (y*w+x)*3
                        let o=(y*w+x)*4
                        // Colour evidence stays in source Display P3; no SDR conversion
                        // touches the HDR output. Guided decisions use its 8-bit base RGB.
                        dst[o]=rgb[i];dst[o+1]=rgb[i+1];dst[o+2]=rgb[i+2]
                    }
                }
            }
        }
        var revealed=0
        var sample:(x:Int,y:Int,rgb:[Float],sourceRGB:[Float])?
        guidance.withUnsafeBytes { g in
            for y in y0..<y1 {
                let v=min(Double(layer.height-1),max(0,((Double(y)+0.5-py)/ih)*Double(layer.height)-0.5))
                let yi=Int(v),yj=min(yi+1,layer.height-1),ty=Float(v-Double(yi))
                let dy=(2*y+1)*depth.height/(2*h)
                for x in x0..<x1 {
                    let u=min(Double(layer.width-1),max(0,((Double(x)+0.5-px)/iw)*Double(layer.width)-0.5))
                    let xi=Int(u),xj=min(xi+1,layer.width-1),tx=Float(u-Double(xi))
                    let t=src[yi*layer.width+xi]*(1-tx)+src[yi*layer.width+xj]*tx
                    let b=src[yj*layer.width+xi]*(1-tx)+src[yj*layer.width+xj]*tx
                    let rgba=t*(1-ty)+b*ty
                    guard rgba.w>0 else { continue }
                    let dx=(2*x+1)*depth.width/(2*w)
                    let coverage=LinuxPhotoRelativeComposite.occlusionAt(g,frameSize:(w,h),point:(x,y),
                                depth:depth,cell:(dx,dy),code:p.relativeDisparityCode,method:.photoGuidedWithSlope).0
                    let visible=Float(1-coverage)
                    guard visible>0 else { continue }
                    let i=(y*w+x)*3
                    let repaired=depth.isEdited(displayX:dx,displayY:dy)
                        && (original.code(displayX:dx,displayY:dy) ?? 0)>p.relativeDisparityCode
                    let old=[frame[i],frame[i+1],frame[i+2]]
                    if repaired { revealed+=1 }
                    for k in 0..<3 { frame[i+k]=rgba[k]*visible+frame[i+k]*(1-rgba.w*visible) }
                    if repaired && sample==nil && rgba.w>0.8 {
                        sample=(x,y,[frame[i],frame[i+1],frame[i+2]],old)
                    }
                }
            }
        }
        return (revealed,sample)
    }
}
#endif
