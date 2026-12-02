#if os(Linux)
import Foundation
import FoundationXML
import zlib

/// Public PNG-3 RGB16/P3-D65/PQ picture with private, lossless BB auxiliaries.
/// Other PNG consumers can display the picture; private chunks are not Apple depth.
enum LinuxPhotoHDRDepthPNG {
    struct Plane: Equatable {
        let width, height: Int
        let samples: Data // Source-aligned unsigned 8-bit samples.
    }
    struct Auxiliary: Equatable {
        let sourceICC: Data
        let appleGain: Plane
        let nativeDisparity: Plane
        let authorMask: Plane
        let minDisparity, maxDisparity: Double
        let gainVersion: UInt32
        let gainMaker33, gainMaker48, gainHeadroom: Double
        let referenceWhiteNits: Double
        var nativeDepthRepairs: Data? = nil // Sparse replacement values, in native grid coordinates.
        var registeredSource: String? = nil // Exact HEIC identity for a registered encoder handoff.
    }
    enum InputError: Error { case invalidFrame, invalidAuxiliary, invalidPNG, requiresPNGEncoding }
    private static let signature = Data([137,80,78,71,13,10,26,10])

    /// Connect the existing export picker and preferences without coupling metadata choices.
    static func encode(width: Int, height: Int, linearP3RGB: [Float],
                       auxiliary: Auxiliary, encoding: PhotoExportEncoding) throws -> Data {
        guard case .png(let compression) = encoding else { throw InputError.requiresPNGEncoding }
        return try encode(width:width,height:height,linearP3RGB:linearP3RGB,
                          auxiliary:auxiliary,compression:compression)
    }

    struct BackgroundCapture {
        let exifTIFF: Data?
        let sourceXMP: Data?
        let rasterIsUpright: Bool

        fileprivate var pngEXIF: Data? {
            exifTIFF.flatMap { PhotoImportLens.exportTIFF($0,rasterIsUpright:rasterIsUpright) }
        }

        fileprivate var pngXMP: Data? {
            guard let sourceXMP else { return nil }
            let packet: Data
            if rasterIsUpright {
                // Existing XMP may independently express TIFF orientation. Remove
                // the source packet only if it cannot be safely parsed.
                guard let xml=try? XMLDocument(data:sourceXMP,options:[.nodeLoadExternalEntitiesNever]),
                      let nodes=try? xml.nodes(forXPath:
                        "//*[local-name()='Orientation' and namespace-uri()='http://ns.adobe.com/tiff/1.0/'] | //@*[local-name()='Orientation' and namespace-uri()='http://ns.adobe.com/tiff/1.0/']")
                else { return nil }
                for n in nodes { n.stringValue="1" }
                packet = nodes.isEmpty ? sourceXMP : xml.xmlData
            } else {
                packet = sourceXMP
            }
            var contents=Data(PhotoPNGCompression.backgroundXMPKeyword.utf8)
            contents.append(contentsOf:[0,0,0,0,0]) // uncompressed iTXt
            contents.append(packet)
            return contents
        }
    }

    /// Existing persistent export policy is the sole gate for background metadata.
    static func encode(width: Int, height: Int, linearP3RGB: [Float], auxiliary: Auxiliary,
                       plan: PhotoExportPlan, background: BackgroundCapture?) throws -> Data {
        guard case .png(let compression)=plan.encoding else { throw InputError.requiresPNGEncoding }
        return try encode(width:width,height:height,linearP3RGB:linearP3RGB,auxiliary:auxiliary,
                          compression:compression, background:plan.includesCaptureMetadata ? background : nil)
    }

    // Caller supplies verified, rendered linear P3-D65 (not arbitrary input ICC primaries).
    static func encode(width: Int, height: Int, linearP3RGB: [Float],
                       auxiliary a: Auxiliary, compression: PhotoPNGCompression = .balanced) throws -> Data {
        try encode(width:width,height:height,linearP3RGB:linearP3RGB,auxiliary:a,compression:compression,background:nil)
    }

    private static func encode(width: Int, height: Int, linearP3RGB: [Float], auxiliary a: Auxiliary,
                               compression: PhotoPNGCompression, background: BackgroundCapture?) throws -> Data {
        guard width > 0, height > 0, width <= Int(Int32.max), height <= Int(Int32.max),
              width <= Int.max/6/height, linearP3RGB.count == width*height*3,
              a.referenceWhiteNits.isFinite, a.referenceWhiteNits > 0 else { throw InputError.invalidFrame }
        guard !a.sourceICC.isEmpty, a.nativeDisparity.width == a.authorMask.width,
              a.nativeDisparity.height == a.authorMask.height else { throw InputError.invalidAuxiliary }
        var pixels = Data(capacity:(width*6+1)*height)
        let scale = a.referenceWhiteNits / 10_000
        for y in 0..<height {
            pixels.append(0) // PNG filter None; zlib compression is lossless.
            for i in (y*width*3)..<((y+1)*width*3) {
                let absolute = Double(linearP3RGB[i]) * scale
                guard absolute.isFinite, absolute >= 0, absolute <= 1 else { throw InputError.invalidFrame }
                let z = pow(absolute,1305.0/8192)
                let pq = pow((3424.0/4096 + 2413.0/128*z)/(1 + 2392.0/128*z),2523.0/32)
                var q = UInt16((pq * 65_535).rounded()).bigEndian
                withUnsafeBytes(of:&q) { pixels.append(contentsOf:$0) }
            }
        }
        let compressed = try deflatePNG(pixels,level:Int32(compression.rawValue))
        var result = signature
        var ihdr = Data()
        ihdr.push(UInt32(width)); ihdr.push(UInt32(height))
        ihdr.append(contentsOf:[16,2,0,0,0])
        result.chunk("IHDR", ihdr)
        result.chunk("cICP", Data([12,16,0,1])) // P3-D65, SMPTE PQ, RGB, full range.

        var meta = Data()
        meta.push(1 as UInt32)
        meta.push(a.gainVersion)
        for v in [a.referenceWhiteNits,a.gainMaker33,a.gainMaker48,a.gainHeadroom,a.minDisparity,a.maxDisparity] {
            meta.push(v.bitPattern)
        }
        result.chunk("bbMD",meta)
        result.chunk("bbIC",a.sourceICC) // Provenance only, not iCCP on PQ output.
        result.chunk("bbGM",try packPlane(a.appleGain))
        result.chunk("bbDP",try packPlane(a.nativeDisparity))
        if let source=a.registeredSource { result.chunk("bbID",Data(source.utf8)) }
        result.chunk("bbMK",try packPlane(a.authorMask))
        if let repairs=a.nativeDepthRepairs {
            _ = try recoveredDepth(source:a.nativeDisparity.samples, mask:a.authorMask.samples, repairs:repairs)
            result.chunk("bbED",repairs)
        }
        if let exif=background?.pngEXIF { result.chunk(PhotoPNGCompression.backgroundEXIFTag,exif) }
        if let xmp=background?.pngXMP { result.chunk("iTXt",xmp) }
        result.chunk("IDAT",compressed)
        result.chunk("IEND",Data())
        return result
    }

    /// Reads the lossless auxiliaries back directly from the containing PNG.
    static func readAuxiliary(_ source: Data) throws -> Auxiliary {
        guard source.starts(with:signature) else { throw InputError.invalidPNG }
        var pos = signature.count
        var parts = [String:Data]()
        let expected: Set<String> = ["bbMD","bbIC","bbGM","bbDP","bbMK","bbED"]
        var ended = false
        while source.count-pos >= 12 {
            let count = Int(source.u32(pos))
            guard count <= source.count-pos-12 else { throw InputError.invalidPNG }
            let tag = String(decoding:source[(pos+4)..<(pos+8)],as:UTF8.self)
            let end = pos+8+count
            if expected.contains(tag) {
                let body = source.subdata(in:(pos+4)..<end)
                guard parts[tag] == nil, body.crc == source.u32(end) else { throw InputError.invalidPNG }
                parts[tag] = source.subdata(in:(pos+8)..<end)
            }
            pos = end+4
            if tag == "IEND" { ended = count == 0 && pos == source.count; break }
        }
        guard ended, let m=parts["bbMD"], m.count==56, m.u32(0)==1,
              let profile=parts["bbIC"], !profile.isEmpty,
              let gain=parts["bbGM"], let depth=parts["bbDP"], let mask=parts["bbMK"] else { throw InputError.invalidAuxiliary }
        func v(_ i:Int) -> Double {
            Double(bitPattern:(UInt64(m.u32(i))<<32) | UInt64(m.u32(i+4)))
        }
        let native = try unpackPlane(depth), edited = try unpackPlane(mask)
        guard native.width == edited.width, native.height == edited.height else { throw InputError.invalidAuxiliary }
        let repair=parts["bbED"]
        if let repair { _ = try recoveredDepth(source:native.samples,mask:edited.samples,repairs:repair) }
        return try .init(sourceICC:profile,appleGain:unpackPlane(gain),nativeDisparity:native,authorMask:edited,
                         minDisparity:v(40),maxDisparity:v(48),gainVersion:m.u32(4),
                         gainMaker33:v(16),gainMaker48:v(24),gainHeadroom:v(32),referenceWhiteNits:v(8),
                         nativeDepthRepairs:repair)
    }

    /// Sparse native-grid format: version then ordered (big-endian UInt32 index, UInt8 value).
    static func encodeNativeRepairs(original: Data, edited: Data) throws -> (mask:Data, repairs:Data?) {
        guard original.count==edited.count, original.count<=Int(UInt32.max) else { throw InputError.invalidAuxiliary }
        var mask=Data(count:original.count), delta=Data()
        delta.push(1 as UInt32)
        for (i,pair) in zip(original,edited).enumerated() where pair.0 != pair.1 {
            mask[i]=255
            delta.push(UInt32(i))
            delta.append(pair.1)
        }
        return (mask,delta.count==4 ? nil : delta)
    }

    static func recoveredDepth(_ parts: Auxiliary) throws -> Plane? {
        guard let repairs=parts.nativeDepthRepairs else { return nil } // Older masks alone never imply value recovery.
        return try Plane(width:parts.nativeDisparity.width,height:parts.nativeDisparity.height,
                         samples:recoveredDepth(source:parts.nativeDisparity.samples,
                                                mask:parts.authorMask.samples, repairs:repairs))
    }

    private static func recoveredDepth(source: Data, mask: Data, repairs: Data) throws -> Data {
        guard source.count==mask.count, repairs.count>=9, repairs.u32(0)==1,
              (repairs.count-4)%5==0 else { throw InputError.invalidAuxiliary }
        var edited=source, last = -1
        for i in stride(from:4,to:repairs.count,by:5) {
            let index=Int(repairs.u32(i)), value=repairs[i+4]
            guard index>last,index<edited.count,mask[index]==255,value != source[index] else { throw InputError.invalidAuxiliary }
            edited[index]=value; last=index
        }
        guard mask.filter({ $0 != 0 }).count == (repairs.count-4)/5 else { throw InputError.invalidAuxiliary }
        return edited
    }

    private static func packPlane(_ p: Plane) throws -> Data {
        guard p.width>0,p.height>0,p.width<=Int(UInt32.max),p.height<=Int(UInt32.max),
              p.samples.count/p.width == p.height, p.samples.count%p.width == 0 else { throw InputError.invalidAuxiliary }
        var b=Data()
        b.push(UInt32(p.width)); b.push(UInt32(p.height)); b.append(p.samples)
        return b
    }

    private static func unpackPlane(_ data: Data) throws -> Plane {
        guard data.count>=8 else { throw InputError.invalidAuxiliary }
        let w=Int(data.u32(0)), h=Int(data.u32(4)), n=data.count-8
        guard w>0,h>0,n/w==h,n%w==0 else { throw InputError.invalidAuxiliary }
        return Plane(width:w,height:h,samples:data.subdata(in:8..<data.count))
    }

    private static func deflatePNG(_ data: Data, level: Int32) throws -> Data {
        let inBytes = UInt(data.count)
        var outBytes = compressBound(inBytes)
        var output = Data(count:Int(outBytes))
        let status = output.withUnsafeMutableBytes { out in
            data.withUnsafeBytes { src in
                compress2(out.bindMemory(to:UInt8.self).baseAddress,&outBytes,
                          src.bindMemory(to:UInt8.self).baseAddress,inBytes,level)
            }
        }
        guard status==Z_OK,outBytes<=Int32.max else { throw InputError.invalidPNG }
        output.removeSubrange(Int(outBytes)..<output.count)
        return output
    }
}

private extension Data {
    mutating func push<T: FixedWidthInteger>(_ v: T) {
        var b=v.bigEndian
        Swift.withUnsafeBytes(of:&b) { append(contentsOf:$0) }
    }
    func u32(_ i:Int) -> UInt32 {
        withUnsafeBytes { $0.loadUnaligned(fromByteOffset:i,as:UInt32.self).bigEndian }
    }
    var crc: UInt32 {
        withUnsafeBytes { UInt32(crc32(0,$0.bindMemory(to:UInt8.self).baseAddress,UInt32($0.count))) }
    }
    mutating func chunk(_ type:String,_ payload:Data) {
        push(UInt32(payload.count))
        var body=Data(type.utf8)
        body.append(payload)
        append(body)
        push(body.crc)
    }
}
#endif
