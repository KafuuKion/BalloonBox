import Foundation
import simd

#if !_endian(little)
#error("ShellOpenCache stores raw little-endian elements")
#endif

/// Derived 3D OPEN models on disk, keyed by the handoff's fingerprint (BX-43). Deriving runs a fit that takes
/// minutes; a stored snapshot rebuilds the same model in well under a second.
///
/// File layout (little-endian):
/// - magic `BBSHELL\0`, format version UInt32, derivation UInt32, fingerprint as UInt32 length + UTF-8;
/// - every `ShellOpenInflation.Snapshot` field in declaration order, `display` expanded in place. Arrays are a
///   UInt64 count followed by packed elements: Double/Float64, `SIMD3<Double>` as 3 Float64, `SIMD3<Float>` as
///   3 Float32, `SIMD3<Int32>` as 3 Int32, UInt32, Bool as UInt8 (0 or 1); `Int` is Int64; nested arrays are an
///   outer count then each inner array; `family` is its rawValue as a UInt32-length UTF-8 string.
///
/// The decoder treats files as untrusted: every count is checked against the bytes left, and trailing bytes fail.
enum ShellOpenCache {
    /// Bump when the derivation changes what it produces (fit, table, display); old files are then ignored, except
    /// those of `redrawable` derivations.
    static let derivation = 12
    /// Earlier derivations whose fit and table this one still produces, only the drawn form differing: their files
    /// are redrawn (seconds) rather than refitted (minutes).
    static let redrawable: [Int] = [9, 10, 11]
    static let formatVersion: UInt32 = 1
    static let magic: [UInt8] = Array("BBSHELL\0".utf8)

    enum DecodeError: Error, Equatable {
        case truncated, badMagic, badVersion, badDerivation, fingerprintMismatch, badValue, trailingBytes
    }

    // MARK: Loading

    /// A completed file written by the worker but kept out of the cache until the caller accepts the result.
    final class PendingWrite: Sendable {
        private let file: URL
        private let temporary: URL
        private let fingerprint: String

        fileprivate init(file: URL, temporary: URL, fingerprint: String) {
            self.file = file
            self.temporary = temporary
            self.fingerprint = fingerprint
        }

        deinit { try? FileManager.default.removeItem(at: temporary) }

        func publish() {
            guard !Task.isCancelled else { return }
            if rename(temporary.path, file.path) == 0 {
                ShellOpenCache.removeEarlierDerivations(beside: file, fingerprint: fingerprint)
            }
        }
    }

    /// Rebuilds from the cache when valid. Otherwise stages the derived model's cache file for publication.
    static func prepareModel(for package: OpenBalloonPackage, cancellation: OpenBalloonFitCancellation,
                             progress: ((String) -> Void)? = nil) throws
        -> (model: ShellOpenInflation, cache: PendingWrite?) {
        try Task.checkCancellation()
        let family: ShellOpenSource.Family = package.family == .treble ? .treble : .donut
        let fingerprint = package.fingerprint
        guard ProcessInfo.processInfo.environment["BBOX_SHELL_CACHE"] != "off", let file = fileURL(for: fingerprint) else {
            let source = try ShellOpenSource.decode(package, cancellation: cancellation)
            return (try ShellOpenInflation(source: source, cancellation: cancellation, progress: progress), nil)
        }
        if let data = try? Data(contentsOf: file, options: .mappedIfSafe) {
            if let snapshot = try? decode(data, fingerprint: fingerprint), snapshot.family == family,
               safeToRebuild(snapshot), let model = ShellOpenInflation(snapshot: snapshot) {
                try Task.checkCancellation()
                return (model, nil)
            }
        }
        progress?("读取四态网格")
        let source = try ShellOpenSource.decode(package, cancellation: cancellation)
        for earlier in redrawable.reversed() {
            try Task.checkCancellation()
            let older = fileURL(for: fingerprint, derivation: earlier)!
            guard let data = try? Data(contentsOf: older, options: .mappedIfSafe),
                  let snapshot = try? decode(data, fingerprint: fingerprint, derivation: earlier),
                  snapshot.family == source.family, safeToRebuild(snapshot) else { continue }
            progress?("更新显示网格")
            let model: ShellOpenInflation
            do {
                model = try ShellOpenInflation(redrawing: snapshot, source: source, cancellation: cancellation)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                continue
            }
            return (model, try stage(model, fingerprint: fingerprint, at: file))
        }
        let model = try ShellOpenInflation(source: source, cancellation: cancellation, progress: progress)
        return (model, try stage(model, fingerprint: fingerprint, at: file))
    }

    /// What the rebuild asserts rather than checks (the subdivision stencil's preconditions), so a corrupt file
    /// is discarded instead of trapping.
    private static func safeToRebuild(_ s: ShellOpenInflation.Snapshot) -> Bool {
        let n = s.rest.count
        return s.display.levels == ShellOpenInflation.subdivisionLevels && s.fixed.count == n
            && s.stiffness.count == s.triangles.count && n < 1 << 21 && s.triangles.count < (1 << 22) / 3
            && s.triangles.allSatisfy { t in
                (0..<3).allSatisfy { t[$0] >= 0 && Int(t[$0]) < n } && t.x != t.y && t.y != t.z && t.z != t.x
            }
    }

    /// The file in the app's caches, or, when `BBOX_SHELL_CACHE` names an absolute folder, in that folder (so a
    /// diagnostic run of another derivation leaves the shared files alone).
    private static func fileURL(for fingerprint: String, derivation: Int = derivation) -> URL? {
        guard !fingerprint.isEmpty, fingerprint.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        let name = "\(fingerprint)-d\(derivation).bbshell"
        if let folder = ProcessInfo.processInfo.environment["BBOX_SHELL_CACHE"], folder.hasPrefix("/") {
            return URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name)
        }
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        return caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "BalloonBox", isDirectory: true)
            .appendingPathComponent("ShellOpen", isDirectory: true)
            .appendingPathComponent(name)
    }

    private static func stage(_ model: ShellOpenInflation, fingerprint: String, at file: URL) throws -> PendingWrite? {
        try Task.checkCancellation()
        let data = encode(model.snapshot, fingerprint: fingerprint)
        try Task.checkCancellation()
        let folder = file.deletingLastPathComponent()
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        let pending = PendingWrite(file: file, temporary: temporary, fingerprint: fingerprint)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: temporary)
        } catch {
            return nil
        }
        try Task.checkCancellation()
        return pending
    }

    /// Once this derivation's file for a handoff is in place, the files earlier derivations wrote for it (about 20 MB
    /// each) are never read again, so they go. Later derivations stay: a newer build of the program may still use them.
    private static func removeEarlierDerivations(beside file: URL, fingerprint: String) {
        let folder = file.deletingLastPathComponent()
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let prefix = "\(fingerprint)-d", suffix = ".bbshell"
        for name in names where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            guard let earlier = Int(name.dropFirst(prefix.count).dropLast(suffix.count)), earlier < derivation else { continue }
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    // MARK: Encoding

    static func encode(_ s: ShellOpenInflation.Snapshot, fingerprint: String) -> Data {
        var w = Writer()
        w.bytes(magic)
        w.scalar(formatVersion)
        w.scalar(UInt32(derivation))
        w.string(fingerprint)

        w.string(s.family.rawValue)
        w.vectors(s.rest)
        w.triples(s.triangles)
        w.bools(s.fixed)
        w.vector(s.capCentre)
        w.array(s.stiffness)
        w.scalar(s.limit)
        w.scalar(Int64(s.fitIterations))
        w.array(s.normalDistances)
        w.array(s.maxDistances)
        w.array(s.endpointAir)
        w.array(s.sampleAir)
        w.array(s.sampleVolume)
        w.array(s.samplePressure)
        w.nested(s.samplePositions)
        w.array(s.collapseVolumes)
        w.scalar(s.mouthArea)

        let d = s.display
        w.scalar(Int64(d.levels))
        w.scalar(d.restThickness)
        w.scalar(d.mouthRadius)
        w.array(d.lowerLogVolumes)
        w.vectors(d.normalDrawn)
        w.array(d.correctionLogVolumes)
        w.nested(d.correctionOffsets)
        w.array(d.smoothVertices)
        w.array(d.smoothWeights)
        w.vectors(d.slackPuffed)
        w.vectors(d.slackDeflated)
        w.vector(d.loopCentre)
        w.floatVectors(d.beadPositions)
        w.floatVectors(d.beadNormals)
        w.array(d.beadIndices)
        w.array(d.joins)
        return w.data
    }

    private struct Writer {
        var data = Data()

        mutating func bytes(_ b: [UInt8]) { data.append(contentsOf: b) }

        /// Appends `count` bytes filled in place by `fill`.
        mutating func reserve(_ count: Int, _ fill: (UnsafeMutableRawPointer) -> Void) {
            let start = data.count
            data.count += count
            guard count > 0 else { return }
            data.withUnsafeMutableBytes { fill($0.baseAddress! + start) }
        }

        mutating func scalar<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        mutating func scalar(_ v: Double) { scalar(v.bitPattern) }
        mutating func count(_ n: Int) { scalar(UInt64(n)) }

        mutating func string(_ s: String) {
            let utf8 = Array(s.utf8)
            scalar(UInt32(utf8.count))
            bytes(utf8)
        }

        /// Elements whose memory layout is already the packed little-endian form (Double, UInt32).
        mutating func array<T: BitwiseCopyable>(_ a: [T]) {
            count(a.count)
            a.withUnsafeBytes { data.append(contentsOf: $0) }
        }

        mutating func bools(_ a: [Bool]) {
            count(a.count)
            reserve(a.count) { p in for (i, b) in a.enumerated() { p.storeBytes(of: b ? 1 : 0, toByteOffset: i, as: UInt8.self) } }
        }

        mutating func vector(_ v: SIMD3<Double>) { scalar(v.x); scalar(v.y); scalar(v.z) }

        mutating func vectors(_ a: [SIMD3<Double>]) { packed(a, as: Double.self) }
        mutating func floatVectors(_ a: [SIMD3<Float>]) { packed(a, as: Float.self) }
        mutating func triples(_ a: [SIMD3<Int32>]) { packed(a, as: Int32.self) }

        /// SIMD3 has a stride of four lanes, so each element is written as three lanes.
        private mutating func packed<S: BitwiseCopyable>(_ a: [SIMD3<S>], as _: S.Type) {
            count(a.count)
            let size = MemoryLayout<S>.size
            reserve(a.count * 3 * size) { p in
                a.withUnsafeBufferPointer { src in
                    for (i, v) in src.enumerated() {
                        let q = p + 3 * size * i
                        q.storeBytes(of: v.x, as: S.self)
                        q.storeBytes(of: v.y, toByteOffset: size, as: S.self)
                        q.storeBytes(of: v.z, toByteOffset: 2 * size, as: S.self)
                    }
                }
            }
        }

        mutating func nested(_ a: [[SIMD3<Double>]]) {
            count(a.count)
            for inner in a { vectors(inner) }
        }
    }

    // MARK: Decoding

    static func decode(_ data: Data, fingerprint: String, derivation: Int = derivation) throws -> ShellOpenInflation.Snapshot {
        try data.withUnsafeBytes { buffer in
            var r = Reader(buffer: buffer)
            guard try r.bytes(magic.count).elementsEqual(magic) else { throw DecodeError.badMagic }
            guard try r.scalar(UInt32.self) == formatVersion else { throw DecodeError.badVersion }
            guard try r.scalar(UInt32.self) == UInt32(derivation) else { throw DecodeError.badDerivation }
            guard try r.string() == fingerprint else { throw DecodeError.fingerprintMismatch }

            guard let family = ShellOpenSource.Family(rawValue: try r.string()) else { throw DecodeError.badValue }
            let rest = try r.vectors()
            let triangles = try r.triples()
            let fixed = try r.bools()
            let capCentre = try r.vector()
            let stiffness = try r.array(Double.self)
            let limit = try r.double()
            let fitIterations = try r.int()
            let normalDistances = try r.array(Double.self)
            let maxDistances = try r.array(Double.self)
            let endpointAir = try r.array(Double.self)
            let sampleAir = try r.array(Double.self)
            let sampleVolume = try r.array(Double.self)
            let samplePressure = try r.array(Double.self)
            let samplePositions = try r.nested()
            let collapseVolumes = try r.array(Double.self)
            let mouthArea = try r.double()

            let display = ShellOpenDisplay.Snapshot(
                levels: try r.int(), restThickness: try r.double(), mouthRadius: try r.double(),
                lowerLogVolumes: try r.array(Double.self), normalDrawn: try r.vectors(),
                correctionLogVolumes: try r.array(Double.self), correctionOffsets: try r.nested(),
                smoothVertices: try r.array(Int32.self), smoothWeights: try r.array(Double.self),
                slackPuffed: try r.vectors(), slackDeflated: try r.vectors(), loopCentre: try r.vector(),
                beadPositions: try r.floatVectors(), beadNormals: try r.floatVectors(),
                beadIndices: try r.array(UInt32.self), joins: try r.array(UInt32.self))
            guard r.offset == buffer.count else { throw DecodeError.trailingBytes }

            return ShellOpenInflation.Snapshot(
                family: family, rest: rest, triangles: triangles, fixed: fixed, capCentre: capCentre, stiffness: stiffness,
                limit: limit, fitIterations: fitIterations, normalDistances: normalDistances, maxDistances: maxDistances,
                endpointAir: endpointAir, sampleAir: sampleAir, sampleVolume: sampleVolume, samplePressure: samplePressure,
                samplePositions: samplePositions, collapseVolumes: collapseVolumes, mouthArea: mouthArea, display: display)
        }
    }

    private struct Reader {
        let buffer: UnsafeRawBufferPointer
        var offset = 0

        var remaining: Int { buffer.count - offset }

        /// Advances past `count` bytes and returns their start; throws when fewer remain.
        mutating func take(_ count: Int) throws -> UnsafeRawPointer {
            guard count >= 0, count <= remaining else { throw DecodeError.truncated }
            defer { offset += count }
            return buffer.baseAddress! + offset
        }

        mutating func bytes(_ count: Int) throws -> UnsafeRawBufferPointer {
            guard count > 0 else { return UnsafeRawBufferPointer(start: nil, count: 0) }
            return UnsafeRawBufferPointer(start: try take(count), count: count)
        }

        mutating func scalar<T: FixedWidthInteger>(_: T.Type) throws -> T {
            T(littleEndian: try take(MemoryLayout<T>.size).loadUnaligned(as: T.self))
        }

        mutating func double() throws -> Double { Double(bitPattern: try scalar(UInt64.self)) }

        mutating func int() throws -> Int {
            guard let v = Int(exactly: try scalar(Int64.self)) else { throw DecodeError.badValue }
            return v
        }

        mutating func string() throws -> String {
            let n = Int(try scalar(UInt32.self))
            guard let s = String(validating: try bytes(n), as: UTF8.self) else { throw DecodeError.badValue }
            return s
        }

        /// Reads an element count and checks that `elementSize` bytes per element remain before anything is allocated.
        mutating func count(elementSize: Int) throws -> Int {
            let n = try scalar(UInt64.self)
            guard n <= UInt64(remaining / elementSize) else { throw DecodeError.truncated }
            return Int(n)
        }

        mutating func array<T: BitwiseCopyable>(_: T.Type) throws -> [T] {
            let n = try count(elementSize: MemoryLayout<T>.stride)
            let src = try take(n * MemoryLayout<T>.stride)
            return [T](unsafeUninitializedCapacity: n) { dst, initialized in
                if n > 0 { UnsafeMutableRawPointer(dst.baseAddress!).copyMemory(from: src, byteCount: n * MemoryLayout<T>.stride) }
                initialized = n
            }
        }

        mutating func bools() throws -> [Bool] {
            let n = try count(elementSize: 1)
            let src = try take(n)
            var valid = true
            let result = [Bool](unsafeUninitializedCapacity: n) { dst, initialized in
                for i in 0..<n {
                    let b = src.load(fromByteOffset: i, as: UInt8.self)
                    valid = valid && b <= 1
                    dst[i] = b == 1
                }
                initialized = n
            }
            guard valid else { throw DecodeError.badValue }
            return result
        }

        mutating func vector() throws -> SIMD3<Double> { SIMD3(try double(), try double(), try double()) }

        mutating func vectors() throws -> [SIMD3<Double>] { try packed(Double.self) }
        mutating func floatVectors() throws -> [SIMD3<Float>] { try packed(Float.self) }
        mutating func triples() throws -> [SIMD3<Int32>] { try packed(Int32.self) }

        private mutating func packed<S: SIMDScalar & BitwiseCopyable>(_: S.Type) throws -> [SIMD3<S>] {
            let size = MemoryLayout<S>.size
            let n = try count(elementSize: 3 * size)
            let src = try take(n * 3 * size)
            return [SIMD3<S>](unsafeUninitializedCapacity: n) { dst, initialized in
                for i in 0..<n {
                    let q = src + 3 * size * i
                    (dst.baseAddress! + i).initialize(to: SIMD3(q.loadUnaligned(as: S.self),
                                                                q.loadUnaligned(fromByteOffset: size, as: S.self),
                                                                q.loadUnaligned(fromByteOffset: 2 * size, as: S.self)))
                }
                initialized = n
            }
        }

        mutating func nested() throws -> [[SIMD3<Double>]] {
            let n = try count(elementSize: 8)  // each inner array has at least its count
            var result: [[SIMD3<Double>]] = []
            result.reserveCapacity(n)
            for _ in 0..<n { result.append(try vectors()) }
            return result
        }
    }
}
