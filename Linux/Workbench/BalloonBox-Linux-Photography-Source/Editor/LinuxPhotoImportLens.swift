#if os(Linux)
import CHeif
import Foundation

extension PhotoImportLens {
    /// Reads only the primary image's standard EXIF item. It neither decodes nor
    /// modifies the background, and is independent from export EXIF preferences.
    static func readHEIC(_ url: URL) throws -> Self? {
        guard let context = heif_context_alloc() else {
            throw LinuxHEICAuxiliaryError(message: "Cannot allocate HEIC reader")
        }
        defer { heif_context_free(context) }
        try check(heif_context_read_from_file(context, url.path, nil))
        var handle: OpaquePointer?
        try check(heif_context_get_primary_image_handle(context, &handle))
        guard let handle else { return nil }
        defer { heif_image_handle_release(handle) }
        var item: UInt32 = 0
        guard heif_image_handle_get_list_of_metadata_block_IDs(handle, "Exif", &item, 1) == 1 else {
            return nil
        }
        var data = Data(count: heif_image_handle_get_metadata_size(handle, item))
        try data.withUnsafeMutableBytes { try check(heif_image_handle_get_metadata(handle, item, $0.baseAddress)) }
        guard data.count >= 4 else { return nil }
        let pointer = data.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        guard pointer <= data.count - 4 else { return nil }
        return readTIFF(data.dropFirst(4 + pointer))
    }

    /// Standard EXIF containers used by the background import panel. This
    /// mode reads only metadata and never parses/decodes the auxiliary raster.
    static func readPhoto(_ url: URL) throws -> Self? {
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        if data.count >= 8, data[4..<8].elementsEqual("ftyp".utf8) {
            return try readHEIC(url)
        }
        if data.starts(with:[0x89,80,78,71,13,10,26,10]) {
            var cursor=8
            while cursor <= data.count-12 {
                let count=data[cursor..<cursor+4].reduce(0) { ($0<<8)|Int($1) }
                let start=cursor+8
                guard count <= data.count-start-4 else { return nil }
                if data[cursor+4..<start].elementsEqual("eXIf".utf8) {
                    return readTIFF(data[start..<start+count])
                }
                cursor=start+count+4
            }
        } else if data.starts(with:[0xff,0xd8]) {
            var cursor=2
            while cursor < data.count, data[cursor]==0xff {
                while cursor < data.count, data[cursor]==0xff { cursor += 1 }
                guard cursor < data.count else { return nil }
                let marker=data[cursor]
                cursor += 1
                if marker==0xda || marker==0xd9 { return nil }
                if marker==0x01 || (0xd0...0xd7).contains(marker) { continue }
                guard cursor <= data.count-2 else { return nil }
                let size=Int(data[cursor])*256+Int(data[cursor+1])
                guard size>=2, size<=data.count-cursor else { return nil }
                let start=cursor+2
                if marker==0xe1, size>=8, data[start..<start+6].elementsEqual([69,120,105,102,0,0]) {
                    return readTIFF(data[start+6..<cursor+size])
                }
                cursor+=size
            }
        }
        return nil
    }

    private static func check(_ error: heif_error) throws {
        guard error.code == heif_error_Ok else {
            throw LinuxHEICAuxiliaryError(message: error.message.map { String(cString: $0) } ?? "HEIC metadata read failed")
        }
    }
}
#endif
