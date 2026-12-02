#if os(Linux)
import Foundation

/// Handles only the native Apple signed-rational tags and ICC parametric type-3
/// curves verified for this reader. Unsupported variants are not inferred.
enum HDRBinary {
    struct Curve {
        let g: Double
        let a: Double
        let b: Double
        let c: Double
        let d: Double
        func linearize(_ v: Double) -> Double { v >= d ? pow(a*v+b,g) : c*v }
    }

    static func appleMakerValues(_ exif: Data) -> (Double,Double)? {
        let raw = Bytes(exif)
        guard let offset = raw.u32(0,big:true) else { return nil }
        let tiff = 4+Int(offset)
        let big: Bool
        if raw.has(tiff,[77,77,0,42]) { big = true }
        else if raw.has(tiff,[73,73,42,0]) { big = false }
        else { return nil }
        guard let root = raw.u32(tiff+4,big:big),
              let exifEntry = raw.entry(0x8769,at:tiff+Int(root),big:big),
              let maker = raw.entry(0x927c,at:tiff+Int(exifEntry.value),big:big) else { return nil }
        let start = tiff+Int(maker.value)
        guard raw.has(start,Array("Apple iOS".utf8)+[0]), raw.has(start+12,[77,77]) else { return nil }
        func ratio(_ key: UInt16) -> Double? {
            guard let e = raw.entry(key,at:start+14,big:true), e.type==10, e.count==1,
                  let n = raw.u32(start+Int(e.value),big:true),
                  let d = raw.u32(start+Int(e.value)+4,big:true), d != 0 else { return nil }
            return Double(Float(Int32(bitPattern:n))/Float(Int32(bitPattern:d)))
        }
        guard let a = ratio(33), let b = ratio(48) else { return nil }
        return (a,b)
    }

    static func iccCurves(_ profile: Data) -> [Curve]? {
        let bytes = Bytes(profile)
        guard let count = bytes.u32(128,big:true) else { return nil }
        var result = [Curve]()
        for name in ["rTRC","gTRC","bTRC"] {
            let tag = Array(name.utf8)
            var curve: Curve?
            for i in 0..<Int(count) {
                let entry = 132+i*12
                guard bytes.u32(entry+8,big:true) != nil else { return nil }
                guard bytes.has(entry,tag) else { continue }
                guard let at = bytes.u32(entry+4,big:true), bytes.has(Int(at),Array("para".utf8)),
                      bytes.u16(Int(at)+8,big:true)==3 else { return nil }
                let values = (0..<5).compactMap { bytes.u32(Int(at)+12+$0*4,big:true) }
                guard values.count==5 else { return nil }
                let v = values.map { Double(Int32(bitPattern:$0))/65536 }
                curve = Curve(g:v[0],a:v[1],b:v[2],c:v[3],d:v[4])
                break
            }
            guard let curve else { return nil }
            result.append(curve)
        }
        return result
    }

    // Source RGB ICC colourants, expressed in D50 PCS. Confirm the known P3 basis
    // before calling the public cICP/PQ writer instead of mis-tagging unknown RGB.
    static func hasDisplayP3Colorants(_ profile: Data) -> Bool {
        let b=Bytes(profile)
        guard let n=b.u32(128,big:true), Int(n)<=(profile.count-132)/12 else { return false }
        let expected: [(String,[Double])] = [("rXYZ",[0.5151,0.2412,-0.00105]),
            ("gXYZ",[0.2920,0.6922,0.0419]),("bXYZ",[0.1571,0.0666,0.7841])]
        for (name,target) in expected {
            guard let record=(0..<Int(n)).map({132+12*$0}).first(where:{b.has($0,Array(name.utf8))}),
                  let p=b.u32(record+4,big:true), b.has(Int(p),Array("XYZ ".utf8)) else { return false }
            for i in 0..<3 {
                guard let raw=b.u32(Int(p)+8+4*i,big:true),
                      abs(Double(Int32(bitPattern:raw))/65536-target[i])<0.005 else { return false }
            }
        }
        return true
    }

    private struct Bytes {
        let b: [UInt8]
        init(_ data: Data) { b = Array(data) }
        func has(_ i: Int,_ prefix: [UInt8]) -> Bool {
            i>=0 && i+prefix.count<=b.count && b[i..<i+prefix.count].elementsEqual(prefix)
        }
        func u16(_ i: Int,big: Bool) -> UInt16? {
            guard i>=0, i+2<=b.count else {return nil}
            return big ? UInt16(b[i])<<8|UInt16(b[i+1]) : UInt16(b[i+1])<<8|UInt16(b[i])
        }
        func u32(_ i: Int,big: Bool) -> UInt32? {
            guard let a=u16(i,big:big),let b=u16(i+2,big:big) else{return nil}
            return big ? UInt32(a)<<16|UInt32(b) : UInt32(b)<<16|UInt32(a)
        }
        func entry(_ tag: UInt16,at start: Int,big: Bool) -> (type:UInt16,count:UInt32,value:UInt32)? {
            guard let n=u16(start,big:big) else { return nil }
            for j in 0..<Int(n) {
                let i=start+2+j*12
                guard let key=u16(i,big:big),let type=u16(i+2,big:big),
                      let count=u32(i+4,big:big),let value=u32(i+8,big:big) else{return nil}
                if key==tag { return (type,count,value) }
            }
            return nil
        }
    }
}
#endif
