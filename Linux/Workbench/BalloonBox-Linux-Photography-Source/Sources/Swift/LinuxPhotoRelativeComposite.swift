#if os(Linux)
import Foundation

struct RelativePhotoRGBAFrame {
    let width: Int
    let height: Int
    /// Straight-alpha 8-bit sRGB in display order. The background is a flattened photo.
    let rgba: Data
}

struct RelativePhotoProjectionPlacement {
    let left: Int
    let top: Int
    /// A position in the displayed photo's own near/far ordering, not in world metres.
    var relativeDisparityCode: UInt8
}

enum LinuxPhotoRelativeComposite {
    enum InputError: Error { case invalidProjection }
    enum Coverage: Equatable {
        case hardDepth, photoGuided, photoGuidedWithSlope
    }

    struct Patch {
        let left: Int
        let top: Int
        let frame: RelativePhotoRGBAFrame
    }

    struct Result {
        let frame: RelativePhotoRGBAFrame
        let visibleModelPixels: Int
        let photoOccludedModelPixels: Int
        let reestimatedEdgePixels: Int
        var renderedModelPatch: Patch? = nil
    }

    /// Composites a real projected model card against the *same photo's* relative disparity.
    /// The background image and grid must already share display orientation and crop.
    /// A larger photo code means the photo surface is nearer and covers the model card.
    static func compose(
        photo: RelativePhotoRGBAFrame, depth: LinuxRelativeDisparityGrid,
        model: RelativePhotoRGBAFrame, placement: RelativePhotoProjectionPlacement,
        coverage: Coverage = .hardDepth, includeModelPatch: Bool = false
    ) throws -> Result {
        guard photo.width > 0, photo.height > 0, model.width > 0, model.height > 0,
              photo.rgba.count == photo.width * photo.height * 4,
              model.rgba.count == model.width * model.height * 4 else {
            throw LinuxHEICAuxiliaryError(message: "摄影预览画幅与 RGBA 数据不符。")
        }
        let x0 = max(0, placement.left), x1 = min(photo.width, placement.left + model.width)
        let y0 = max(0, placement.top), y1 = min(photo.height, placement.top + model.height)
        guard x0 < x1, y0 < y1 else {
            return Result(frame: photo, visibleModelPixels: 0, photoOccludedModelPixels: 0, reestimatedEdgePixels: 0)
        }
        var output = photo.rgba
        var visible = 0, occluded = 0, reestimated = 0
        let ow = photo.width
        let copy = model.rgba
        let patchWidth = x1-x0, patchHeight = y1-y0
        var patch = includeModelPatch ? [UInt8](repeating:0,count:patchWidth*patchHeight*4) : []
        output.withUnsafeMutableBytes { (dest: UnsafeMutableRawBufferPointer) in
            photo.rgba.withUnsafeBytes { (ground: UnsafeRawBufferPointer) in
                copy.withUnsafeBytes { (layer: UnsafeRawBufferPointer) in
                    for y in y0..<y1 {
                        let displayDepthY = (2 * y + 1) * depth.height / (2 * photo.height)
                        for x in x0..<x1 {
                            let mi = ((y - placement.top) * model.width + x - placement.left) * 4
                            let alphaByte = layer[mi + 3]
                            if alphaByte == 0 { continue }
                            let displayDepthX = (2 * x + 1) * depth.width / (2 * ow)
                            let (coverageValue,blocked)=occlusionAt(ground,frameSize:(ow,photo.height),
                                   point:(x,y),depth:depth,cell:(displayDepthX,displayDepthY),
                                   code:placement.relativeDisparityCode,method:coverage)
                            if coverageValue != (blocked ? 1 : 0) { reestimated += 1 }
                            if coverageValue == 1 {
                                occluded += 1
                                continue
                            }
                            let di = (y * ow + x) * 4
                            let alpha = Double(alphaByte) / 255 * (1 - coverageValue)
                            if alpha == 1 {
                                for component in 0..<3 { dest[di + component] = layer[mi + component] }
                            } else {
                                for component in 0..<3 {
                                    let value = linear(layer[mi + component]) * alpha
                                              + linear(dest[di + component]) * (1 - alpha)
                                    dest[di + component] = srgbByte(value)
                                }
                            }
                            if includeModelPatch {
                                let pi = ((y-y0)*patchWidth+x-x0)*4
                                for component in 0..<3 { patch[pi+component] = dest[di+component] }
                                patch[pi+3] = 255
                            }
                            visible += 1
                        }
                    }
                }
            }
        }
        return Result(frame: RelativePhotoRGBAFrame(width: ow, height: photo.height, rgba: output),
                      visibleModelPixels: visible, photoOccludedModelPixels: occluded, reestimatedEdgePixels: reestimated,
                      renderedModelPatch: includeModelPatch
                          ? Patch(left:x0,top:y0,frame:.init(width:patchWidth,height:patchHeight,rgba:Data(patch)))
                          : nil)
    }

    static func occlusionAt(_ photo: UnsafeRawBufferPointer, frameSize:(Int,Int),point:(Int,Int),
                            depth:LinuxRelativeDisparityGrid,cell:(Int,Int),code:UInt8,method:Coverage)
    -> (Double,Bool) {
        let blocked=(depth.code(displayX:cell.0,displayY:cell.1) ?? 0)>code
        if method == .hardDepth { return (blocked ? 1 : 0,blocked) }
        return (guidedCoverage(photo,frameSize:frameSize,point:point,depth:depth,cell:cell,
                               code:code,hard:blocked,reconstructSlopes:method == .photoGuidedWithSlope),blocked)
    }

    /// Full-geometry registration gets a geometric matte. Fit the visible
    /// two-sided contour, not the discontinuous depth codes or photo colors.
    static func registeredOcclusion(frameSize:(Int,Int),point:(Int,Int),depth:LinuxRelativeDisparityGrid,
                                    cell:(Int,Int),code candidate:UInt8, continuousCandidate:Double? = nil,
                                    quarter: SIMD2<Double>? = nil, actorSlope: (() -> SIMD2<Double>)? = nil) -> (Double,Bool) {
        let (cx,cy)=cell
        guard let own=depth.code(displayX:cx,displayY:cy) else { return (1,true) }
        let hard=own>=candidate
        let baseline: Double=hard ? 1 : 0
        var opposite=false
        for y in (cy-1)...(cy+1) {
            for x in (cx-1)...(cx+1) {
                if depth.isEdited(displayX:x,displayY:y) { return (baseline,hard) }
                if let d=depth.code(displayX:x,displayY:y), (d>=candidate) != hard { opposite=true }
            }
        }
        guard opposite else { return (baseline,hard) }
        let sx=Double(depth.width)/Double(frameSize.0),sy=Double(depth.height)/Double(frameSize.1)
        let offset = quarter ?? .zero, footprint = quarter == nil ? 1.0 : 0.5
        let p = (Double(point.0) + offset.x, Double(point.1) + offset.y)
        let gridX=(p.0+0.5)*sx-0.5,gridY=(p.1+0.5)*sy-0.5
        let threshold=(continuousCandidate ?? Double(candidate))-0.5
        let modelSlope = actorSlope?() ?? .zero
        // Fit a continuous surface only after finding a relevant boundary.
        // The binned test is still authoritative for discontinuous depths.
        if cx>0 && cy>0 && cx+1<depth.width && cy+1<depth.height {
            var neighborhood=SIMD16<Double>()
            for y in -1...1 {
                for x in -1...1 { neighborhood[(y+1)*3+(x+1)]=Double(depth.code(displayX:cx+x,displayY:cy+y)!) }
            }
            if let area=coherentLayerCoverage(neighborhood,frameSize:frameSize,point:p,depth:depth,cell:cell,
                                               threshold:threshold, footprint:footprint, actorSlope:modelSlope) {
                return (area,hard)
            }
        }
        // A shifted neighborhood may corroborate the same four native taps.
        // Both sides of a cell-centre boundary use the same candidate patches
        // around those taps; the evidence cannot jump at the nearest cell.
        let left=Int(floor(gridX)),top=Int(floor(gridY))
        var rampSum=0.0, rampCount=0.0
        for row in top...top+1 {
            for column in left...left+1 {
                guard let patch=unpaintedPatch(depth, x:column, y:row),
                      let area=coherentLayerCoverage(patch,frameSize:frameSize,point:p,depth:depth,
                                                    cell:(column,row),threshold:threshold,footprint:footprint,
                                                    allowsCorroboratedRamp:true, actorSlope:modelSlope) else { continue }
                rampSum+=area
                rampCount+=1
            }
        }
        if rampCount>0 { return (rampSum/rampCount,hard) }

        struct Line { let slope, intercept, nearSign, error: Double }
        func fit(transposed: Bool) -> Line? {
            // All coordinates in native-cell center units; swap axes for steep edges.
            let u0=transposed ? cy : cx, v0=transposed ? cx : cy
            func tap(_ u:Int,_ v:Int) -> (Bool,Bool)? {
                let (x,y)=transposed ? (v,u) : (u,v)
                guard let d=depth.code(displayX:x,displayY:y) else { return nil }
                return (d>=candidate,depth.isEdited(displayX:x,displayY:y))
            }
            var xs=0.0,ys=0.0,xx=0.0,xy=0.0,yy=0.0
            var count=0.0,sign:Bool?=nil,ownCross:Double?=nil, minU=0,maxU=0
            for offset in -6...6 {
                var cross:Double?=nil,side=false,open=false
                for t in -3..<3 {
                    guard let a=tap(u0+offset,v0+t),let b=tap(u0+offset,v0+t+1) else { continue }
                    if a.0==b.0 { continue }
                    if a.1 || b.1 || cross != nil { open=true;break }
                    cross=Double(t)+0.5;side=b.0
                }
                guard !open, let v=cross else { continue }
                if let sign, sign != side { return nil }
                sign=side
                let u=Double(offset)
                if offset==0 { ownCross=v }
                minU=min(minU,offset);maxU=max(maxU,offset)
                count+=1;xs+=u;ys+=v;xx+=u*u;xy+=u*v;yy+=v*v
            }
            guard let sign, let ownCross, count>=7,minU <= -2,maxU>=2 else { return nil }
            let varU=xx-xs*xs/count
            let slope=(xy-xs*ys/count)/varU, intercept=(ys-slope*xs)/count
            guard abs(slope)<=1,abs(intercept-ownCross)<=0.70 else { return nil }
            let mse=max(0,(yy-ys*ys/count-slope*slope*varU)/count)
            guard mse<=0.23 else { return nil }
            return Line(slope:slope,intercept:intercept,nearSign:sign ? 1 : -1,error:mse)
        }
        let normal=fit(transposed:false),vertical=fit(transposed:true)
        let transposed=(vertical?.error ?? .infinity)<(normal?.error ?? .infinity)
        guard let line=transposed ? vertical : normal else {
            return (shortContourCoverage(depth, x:gridX, y:gridY, stepX:sx*footprint, stepY:sy*footprint,
                                         code:candidate) ?? baseline,hard)
        }
        let x=gridX-Double(cx),y=gridY-Double(cy)
        let (u,v,du,dv)=transposed ? (y,x,sy,sx) : (x,y,sx,sy)
        let distance=(v-line.slope*u-line.intercept)*line.nearSign
        return (planarPixelCoverage(centerDistance:distance,halfX:abs(line.slope)*du*footprint/2,halfY:dv*footprint/2),hard)
    }

    private static func unpaintedPatch(_ depth:LinuxRelativeDisparityGrid, x:Int, y:Int) -> SIMD16<Double>? {
        var result=SIMD16<Double>()
        for row in -1...1 {
            for column in -1...1 {
                guard !depth.isEdited(displayX:x+column,displayY:y+row),
                      let d=depth.code(displayX:x+column,displayY:y+row) else { return nil }
                result[(row+1)*3+column+1]=Double(d)
            }
        }
        return result
    }

    /// Join the known midpoints of a short, unambiguous native-cell contour.
    /// This is raster coverage of the depth ordering, not blur of the photo or
    /// interpolation across the near/far disparity discontinuity.
    private static func shortContourCoverage(_ depth:LinuxRelativeDisparityGrid, x:Double, y:Double,
                                             stepX:Double, stepY:Double, code:UInt8) -> Double? {
        let x0=Int(floor(x)),y0=Int(floor(y))
        func tap(_ dx:Int,_ dy:Int)->Bool? {
            guard !depth.isEdited(displayX:x0+dx,displayY:y0+dy),
                  let d=depth.code(displayX:x0+dx,displayY:y0+dy) else { return nil }
            return d>=code
        }
        guard let a=tap(0,0),let b=tap(1,0),let c=tap(0,1),let d=tap(1,1) else { return nil }
        let sides=[a,b,c,d]
        let nearCount=sides.filter { $0 }.count
        let fx=x-Double(x0),fy=y-Double(y0)
        if nearCount==1 || nearCount==3 {
            let nearCorner=nearCount==1
            let corner=sides.firstIndex(of:nearCorner)!
            let dx=corner%2==0 ? fx : 1-fx,dy=corner/2==0 ? fy : 1-fy
            let sign:Double=nearCorner ? 1 : -1
            return planarPixelCoverage(centerDistance:(0.5-dx-dy)*sign,halfX:stepX/2,halfY:stepY/2)
        }
        guard nearCount==2 else { return nil }
        let sign:Double=a ? 1 : -1
        if a==b { return planarPixelCoverage(centerDistance:(0.5-fy)*sign,halfX:0,halfY:stepY/2) }
        if a==c { return planarPixelCoverage(centerDistance:(0.5-fx)*sign,halfX:stepX/2,halfY:0) }
        return nil  // A diagonal saddle doesn't establish which near regions connect.
    }

    private static func guidedCoverage(
        _ photo: UnsafeRawBufferPointer, frameSize: (Int, Int), point: (Int, Int),
        depth: LinuxRelativeDisparityGrid, cell: (Int, Int), code: UInt8, hard: Bool, reconstructSlopes: Bool
    ) -> Double {
        let (cx, cy) = cell
        let baseline: Double = hard ? 1 : 0
        var hasOpposite = false
        var nativePatch = SIMD16<Double>()
        var patchComplete = reconstructSlopes
        // Only boundary cells are candidates. A hand-edited boundary remains authoritative.
        for y in (cy - 1)...(cy + 1) {
            for x in (cx - 1)...(cx + 1) {
                if depth.isEdited(displayX: x, displayY: y) { return baseline }
                if let d = depth.code(displayX: x, displayY: y) {
                    if (d > code) != hard { hasOpposite = true }
                    if reconstructSlopes { nativePatch[(y-cy+1)*3 + (x-cx+1)] = Double(d) }
                } else {
                    patchComplete = false
                }
            }
        }
        guard hasOpposite else { return baseline }
        func rgb(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let i = (y * frameSize.0 + x) * 4
            return .init(linear(photo[i]), linear(photo[i+1]), linear(photo[i+2]))
        }
        func cellRGB(_ x: Int, _ y: Int) -> SIMD3<Double> {
            let px = (2 * x + 1) * frameSize.0 / (2 * depth.width)
            let py = (2 * y + 1) * frameSize.1 / (2 * depth.height)
            return rgb(px, py)
        }
        func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            a.x * b.x + a.y * b.y + a.z * b.z
        }
        let current = rgb(point.0, point.1)
        var bestContrast = 0.0, result = baseline
        for (dx,dy) in [(2,0), (0,2), (2,2), (2,-2)] {
            let ax = cx - dx, ay = cy - dy, bx = cx + dx, by = cy + dy
            guard let a = depth.code(displayX: ax, displayY: ay),
                  let b = depth.code(displayX: bx, displayY: by), (a > code) != (b > code),
                  abs(Int(a) - Int(b)) >= 24,
                  !depth.isEdited(displayX: ax, displayY: ay), !depth.isEdited(displayX: bx, displayY: by) else { continue }
            let colourA = cellRGB(ax, ay), colourB = cellRGB(bx, by)
            let (foreground, background) = a > code ? (colourA, colourB) : (colourB, colourA)
            let vector = foreground - background, local = current - background
            let contrast = dot(vector, vector)
            // These provisional confidence weights govern the optional visual estimation only.
            guard contrast >= 0.02, contrast > bestContrast else { continue }
            let t = dot(local, vector) / contrast
            let residual = local - vector * min(1, max(0, t))
            guard dot(residual, residual) <= 0.16 * contrast else { continue }
            bestContrast = contrast
            result = t <= 0.06 ? 0 : (t >= 0.94 ? 1 : t)
        }
        if bestContrast > 0 || !patchComplete { return result }
        // The threshold lies midway between the last blocked/unblocked integer bins.
        return coherentLayerCoverage(nativePatch,frameSize:frameSize,point:(Double(point.0),Double(point.1)),depth:depth,cell:cell,
                                     threshold:Double(code)+0.5) ?? result
    }

    private static func coherentLayerCoverage(_ nativePatch:SIMD16<Double>, frameSize:(Int,Int), point:(Double,Double),
                                               depth:LinuxRelativeDisparityGrid, cell:(Int,Int), threshold:Double,
                                               footprint:Double = 1, allowsCorroboratedRamp:Bool = false,
                                               actorSlope:SIMD2<Double> = .zero)
    -> Double? {
        // Fit only small, well-supported ramps, never colour/occlusion discontinuities.
        let cx=cell.0,cy=cell.1
        let mid = (0..<9).reduce(0.0) { $0 + nativePatch[$1] } / 9
        let gx = (nativePatch[2]+nativePatch[5]+nativePatch[8]-nativePatch[0]-nativePatch[3]-nativePatch[6]) / 6
        let gy = (nativePatch[6]+nativePatch[7]+nativePatch[8]-nativePatch[0]-nativePatch[1]-nativePatch[2]) / 6
        let sameLayerStep = 5.0
        guard max(abs(gx),abs(gy)) >= 0.7, max(abs(gx),abs(gy)) <= sameLayerStep else { return nil }
        var fitsWholePatch = true
        for row in 0..<3 {
            for column in 0..<3 {
                let fit = mid + gx*Double(column-1) + gy*Double(row-1)
                if abs(nativePatch[row*3+column]-fit) > 1.35 { fitsWholePatch = false }
            }
        }
        if !fitsWholePatch {
            guard allowsCorroboratedRamp,
                  confirmsOneLayerRamp(nativePatch, horizontal:abs(gx)>abs(gy),
                                       rises:abs(gx)>abs(gy) ? gx>0 : gy>0, step:sameLayerStep) else { return nil }
        }
        // Across a coherent surface only: never contradict confident native samples.
        // Ambiguous near-threshold samples use the area above the local planar boundary.
        if abs(nativePatch[4]-threshold) > 1.5 + (abs(gx)+abs(gy))*0.5 { return nil }
        let scaleX = Double(depth.width) / Double(frameSize.0)
        let scaleY = Double(depth.height) / Double(frameSize.1)
        let dx = (point.0+0.5)*scaleX - (Double(cx)+0.5)
        let dy = (point.1+0.5)*scaleY - (Double(cy)+0.5)
        if !fitsWholePatch {
            // The three profiles agree on the direction of this physical
            // layer. Use their shared plane rather than letting an individual
            // quantized tap introduce a full native-cell tooth in the matte.
            return planarPixelCoverage(centerDistance:mid+gx*dx+gy*dy-threshold,
                                       halfX:abs(gx*scaleX-actorSlope.x)*footprint/2,halfY:abs(gy*scaleY-actorSlope.y)*footprint/2)
        }
        let ax = dx < 0 ? 0 : 1, ay = dy < 0 ? 0 : 1
        let fx = dx < 0 ? dx+1 : dx, fy = dy < 0 ? dy+1 : dy
        let p00 = nativePatch[ay*3+ax], p10 = nativePatch[ay*3+ax+1]
        let p01 = nativePatch[(ay+1)*3+ax], p11 = nativePatch[(ay+1)*3+ax+1]
        let top = p00+(p10-p00)*fx, bottom = p01+(p11-p01)*fx
        let center = top + (bottom-top)*fy-threshold
        let sx = (1-fy)*(p10-p00)+fy*(p11-p01), sy = bottom-top
        return planarPixelCoverage(centerDistance:center, halfX:abs(sx*scaleX-actorSlope.x)*footprint/2, halfY:abs(sy*scaleY-actorSlope.y)*footprint/2)
    }

    private static func confirmsOneLayerRamp(_ patch:SIMD16<Double>, horizontal:Bool, rises:Bool, step:Double) -> Bool {
        let sense = rises ? 1.0 : -1.0
        func tap(_ lane:Int, _ along:Int) -> Double {
            patch[horizontal ? 3*lane+along : 3*along+lane]
        }
        for lane in 0..<3 {
            let a=tap(lane,0), b=tap(lane,1), c=tap(lane,2)
            let first=(b-a)*sense, second=(c-b)*sense
            // No crest, trough or abrupt jump: those can be a thin near
            // feature or a true two-layer boundary and retain their hard path.
            guard first>=0, second>=0, first<=step, second<=step, first+second>0 else { return false }
            if lane==0 { continue }
            for along in 0..<3 where abs(tap(lane,along)-tap(lane-1,along))>step { return false }
        }
        return true
    }

    /// Exact half-plane/rectangular pixel intersection. No extra blur radius.
    private static func planarPixelCoverage(centerDistance: Double, halfX: Double, halfY: Double) -> Double {
        let m = centerDistance, a = max(halfX,halfY), b = min(halfX,halfY)
        if m <= -a-b { return 0 }
        if m >= a+b { return 1 }
        let t = abs(m)
        let tail: Double
        if t <= a-b {
            tail = (a-t)/(2*a)
        } else {
            let edge = a+b-t
            tail = edge*edge/(8*a*b)
        }
        return m < 0 ? tail : 1-tail
    }

    private static func linear(_ byte: UInt8) -> Double {
        let v = Double(byte) / 255
        return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }

    private static func srgbByte(_ linear: Double) -> UInt8 {
        let v = linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
        return UInt8((v * 255).rounded())
    }
}
#endif
