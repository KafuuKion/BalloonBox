import Foundation
struct PhotoCheckError: LocalizedError {
    let message:String
    init(_ message:String) { self.message=message }
    var errorDescription:String? { message }
}

func asURL(_ p:String)->URL { URL(fileURLWithPath:p) }
func run() throws {
    let args=Array(CommandLine.arguments.dropFirst())
    if (args.count == 6 && args[0] == "prepare-psd-backdrop" ||
        (args.count == 7 || args.count == 9) && args[0] == "prepare-psd-photo"),
       let width = Int(args[4]), width > 0, let height = Int(args[5]), height > 0 {
        let bytes = try Data(contentsOf: asURL(args[1]))
        let identity = try DepthBrushRecord.SourceIdentity(bytes)
        guard identity.heicSHA256 == args[2] else {
            throw PhotoCheckError("背景原文件已变化，请重联原背景。")
        }
        let folder = args[0] == "prepare-psd-photo" ? asURL(args[3]) : nil
        var position = (0.5, 0.5)
        if args.count == 9 {
            guard let x = Double(args[7]), let y = Double(args[8]),
                  (0...1).contains(x), (0...1).contains(y) else {
                throw PhotoCheckError("背景取景位置无效。")
            }
            position = (x, y)
        }
        if let folder {
            try PSDPhotoDepth.write(bytes, identity: identity, depthEdit: args[6] == "-" ? nil : asURL(args[6]),
                                    width: width, height: height, directory: folder, position: position)
        }
        if try LinuxAppleHDRSource.hasOpaqueAppleGainForPSD(bytes) {
            let hdr = try LinuxAppleHDRSource.read(bytes)
            try LinuxAppleHDRPreview(source: hdr).writePSDBackdrop(width: width, height: height,
                to: folder?.appendingPathComponent("backdrop-linear-p3.rgbf32") ?? asURL(args[3]), position: position)
        }
        return
    }
    if args.count == 6 && args[0] == "preview-compare",
       let requestedWidth = Int(args[4]), requestedWidth > 0,
       let requestedHeight = Int(args[5]), requestedHeight > 0 {
        let bytes = try Data(contentsOf: asURL(args[1]))
        guard try DepthBrushRecord.SourceIdentity(bytes).heicSHA256 == args[2] else {
            throw PhotoCheckError("背景原文件已变化，请重联原背景。")
        }
        let hdr = try LinuxAppleHDRSource.read(bytes)
        guard HDRBinary.hasDisplayP3Colorants(hdr.nativeICC), hdr.gainMap != nil, hdr.metadata != nil else {
            throw PhotoCheckError("原图没有已核实的 Apple HDR 增益；继续使用 SDR 预览。")
        }
        let base = hdr.nativeBaseRGB
        let scale = min(1, max(Double(requestedWidth) / Double(base.width),
                               Double(requestedHeight) / Double(base.height)))
        let width = max(1, Int((Double(base.width) * scale).rounded()))
        let height = max(1, Int((Double(base.height) * scale).rounded()))
        let folder = asURL(args[3])
        var preview = LinuxAppleHDRPreview(source: hdr)
        try preview.sdrPane(width: width, height: height)
            .write(to: folder.appendingPathComponent("gain-sdr.ppm"))
        preview.hdrEnabled = false
        try preview.sdrPane(width: width, height: height)
            .write(to: folder.appendingPathComponent("base-sdr.ppm"))
        return
    }
    if (args.count == 8 || args.count == 9 && args[8] == "--stream"),
       ["registered-occlusion-preview", "registered-occlusion-monitor", "registered-occlusion-monitor-pair"].contains(args[0]),
       let near = UInt8(args[4]), let far = UInt8(args[5]),
       let width = Int(args[6]), let height = Int(args[7]) {
        try runRegisteredOcclusion(args, near: near, far: far, width: width, height: height)
        return
    }

    if args.count == 4 && ["registered-photo-info", "registered-photo-proof"].contains(args[0]) {
        let bytes = try Data(contentsOf: asURL(args[1]))
        let record = args[3] == "-" ? nil : try DepthBrushRecord.read(asURL(args[3]))
        let source = try RegisteredPhotoSource(bytes, expected: args[2], record: record)
        _ = try LinuxRelativeDisparityGrid(source.still, displayedAs: source.orientation)
        var report: [String: Any] = ["width": source.size.0, "height": source.size.1,
                                    "orientation": source.orientation.rawValue]
        if let focal = source.lens?.equivalentFocalLengthMM { report["equivalentFocalLengthMM"] = focal }
        if args[0] == "registered-photo-proof", let depth = source.still.depthPlane {
            report["source"] = source.identity.heicSHA256
            report["depthItem"] = depth.id
            report["nativeDepthSHA256"] = try DepthBrushRecord.SourceIdentity(depth.samplesNativeEndian).heicSHA256
        }
        print(String(decoding: try JSONSerialization.data(withJSONObject: report), as: UTF8.self))
        return
    }

    if args.count == 7 && args[0] == "prepare-registered-psd",
       let near = UInt8(args[5]), let far = UInt8(args[6]) {
        try prepareRegisteredPSD(source: asURL(args[1]), identity: args[2],
                                 recordURL: args[3] == "-" ? nil : asURL(args[3]),
                                 captureDirectory: asURL(args[4]), near: near, far: far)
        return
    }

    let settings = UserDefaults(suiteName:"BalloonBox")!
    // This CLI-specific mode keeps the scientific lossless reference available
    // without erasing the project's real remembered HEIC quality.
    let losslessKey = "BalloonBox.Linux.referenceHEIC.lossless"
    if args.count == 2 && (args[0] == "heic-quality-option" || args[0] == "heic-numeric-option") {
        if args[0] == "heic-quality-option" && args[1] == "lossless" {
            settings.set(true,forKey:losslessKey)
        } else {
            guard let requested = Int(args[1]) else { throw PhotoCheckError("请提供成片画质百分比或 lossless。") }
            PhotoExportPreferences.setQuality(requested,for:.heic,in:settings)
            if args[0] == "heic-quality-option" { settings.set(false,forKey:losslessKey) }
        }
        guard settings.synchronize() else { throw PhotoCheckError("未能保存 HEIC 画质设置。") }
        return
    }
    if args.count == 1 && (args[0] == "heic-quality" || args[0] == "heic-numeric-quality") {
        if args[0] == "heic-quality" && ((settings.object(forKey:losslessKey) as? Bool) ?? true) {
            print("lossless")
        } else {
            let settingsPlan = PhotoExportPreferences.exportPlan(for:.heic,captureMetadataAvailable:false,in:settings)
            guard case let .heic(quality) = settingsPlan.encoding else { throw PhotoCheckError("未得到 HEIC 画质设置。") }
            print(Int((quality*100).rounded()))
        }
        return
    }
    if args.count == 1 && args[0] == "capture-enabled" {
        print(PhotoExportPreferences.includesCaptureMetadata(in:settings) ? "on" : "off")
        return
    }
    if args.count == 2 && args[0] == "capture-option" && ["on","off"].contains(args[1]) {
        PhotoExportPreferences.setIncludesCaptureMetadata(args[1] == "on",in:settings)
        guard settings.synchronize() else { throw PhotoCheckError("未能保存 EXIF 设置。") }
        return
    }
    if args.count == 5 && args[0] == "capture-prepare", let width = Int(args[3]), let height = Int(args[4]) {
        let source = asURL(args[1])
        let available = FileManager.default.fileExists(atPath:source.path)
        let plan = PhotoExportPreferences.exportPlan(for:.heic,captureMetadataAvailable:available,in:settings)
        if plan.includesCaptureMetadata {
            let tiff = try Data(contentsOf:source)
            guard let out = PhotoImportLens.exportRenderedTIFF(tiff,width:width,height:height) else {
                throw PhotoCheckError("无法让成片与背景照片 EXIF 的取向及尺寸一致。")
            }
            try out.write(to:asURL(args[2]),options:.atomic)
        }
        return
    }
    if args.count==2 && args[0]=="read" {
        let a=try LinuxPhotoHDRDepthPNG.readAuxiliary(Data(contentsOf:asURL(args[1])))
        let edited=try LinuxPhotoHDRDepthPNG.recoveredDepth(a)
        let cells=edited.map { raster in
            zip(a.nativeDisparity.samples,raster.samples).enumerated().compactMap { i,v in
                v.0==v.1 ? nil : [i%raster.width,i/raster.width,Int(v.0),Int(v.1)]
            }
        } ?? []
        print(String(decoding:try JSONSerialization.data(withJSONObject:[
            "nativeDepth":[a.nativeDisparity.width,a.nativeDisparity.height],
            "gain":[a.appleGain.width,a.appleGain.height],
            "changed":cells,"sparseBytes":a.nativeDepthRepairs?.count ?? 0]),as:UTF8.self))
        return
    }
    if args.count == 7 && args[0] == "write-registered-foreground",
       let near = UInt8(args[5]), let far = UInt8(args[6]) {
        let record = args[2] == "-" ? nil : try DepthBrushRecord.read(asURL(args[2]))
        let report = try exportRegisteredForeground(asURL(args[1]), record: record, folder: asURL(args[4]),
                                                     near: near, far: far, to: asURL(args[3]))
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
        return
    }
    if args.count == 7 && ["write-registered-sdr", "stage-registered-sdr-depth"].contains(args[0]),
       let near = UInt8(args[5]), let far = UInt8(args[6]) {
        let photo = try Data(contentsOf: asURL(args[1]))
        let record = args[2] == "-" ? nil : try DepthBrushRecord.read(asURL(args[2]))
        let capture = try RegisteredPhotoProjection(folder: asURL(args[4]), nearCode: near, farCode: far)
        let report = try writeRegisteredSDR(photo: photo, record: record, capture: capture, to: asURL(args[3]),
                                            includeDepth: args[0] == "stage-registered-sdr-depth")
        print(String(decoding: try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), as: UTF8.self))
        return
    }
    let isRegistered=args.count==7 && args[0]=="write-registered"
    guard isRegistered || ((args.count==4 || args.count==8) && args[0]=="write") else {
        throw LinuxHEICAuxiliaryError(message:"用法：write SOURCE.HEIC RECORD.depth-edit.json OUTPUT.png [LAYER.png LAYER.RGBA WIDTH HEIGHT]")
    }
    guard asURL(args[3]).pathExtension.lowercased()=="png" else { throw LinuxHEICAuxiliaryError(message:"成片必须使用 .png 扩展名。") }
    let source=try Data(contentsOf:asURL(args[1]))
    let record: DepthBrushRecord
    if args[2] == "-" {
        let identity = try DepthBrushRecord.SourceIdentity(source)
        if !isRegistered && args.count != 4 {
            throw PhotoCheckError("原深度模式不能带入另一个编辑记录的旧投影。")
        }
        record = .init(version: 1, sourceNameHint: asURL(args[1]).lastPathComponent,
                       sourceIdentity: identity, displayOrientation: 1, strokes: [], projection: nil)
    } else {
        record = try DepthBrushRecord.read(asURL(args[2]))
    }
    if isRegistered { _ = try RegisteredPhotoSource(source, record: record) }
    let layer:EditHDRExport.ProjectionInput?
    if args.count==8 {
        let original=try Data(contentsOf:asURL(args[4]))
        guard let saved=record.projection,
              saved.pngSHA256==(try DepthBrushRecord.SourceIdentity(original)).heicSHA256,
              let w=Int(args[6]),let h=Int(args[7]) else {
            throw LinuxHEICAuxiliaryError(message:"指定的投影 PNG 与编辑记录不符。")
        }
        layer=try .init(width:w,height:h,rgba:Data(contentsOf:asURL(args[5])))
    } else { layer=nil }
    let registered:RegisteredPhotoProjection?
    if isRegistered {
        guard let near=UInt8(args[5]),let far=UInt8(args[6]) else { throw PhotoCheckError("请输入原照片的两个相对视差码。") }
        registered=try .init(folder:asURL(args[4]),nearCode:near,farCode:far)
    } else { registered=nil }
    let environment = ProcessInfo.processInfo.environment
    let exif: Bool? = environment["BB_EXPORT_CAPTURE_EXIF"].flatMap {
        $0 == "on" ? true : $0 == "off" ? false : nil
    }
    let pngCompression: PhotoPNGCompression? = switch environment["BB_EXPORT_PNG_COMPRESSION"] {
    case "fast": .fast
    case "balanced": .balanced
    case "small": .smallest
    default: nil
    }
    let result=try EditHDRExport.render(source:source,record:record,projection:layer,registered:registered,
                                       includeCaptureMetadata:exif,pngCompression:pngCompression,
                                       encoderHandoff:environment["BB_EXPORT_ENCODER_HANDOFF"] == "full")
    try result.png.write(to:asURL(args[3]),options:.atomic)
    var report:[String:Any]=["publicFrame":[result.width,result.height],"sizeBytes":result.bytes,
                             "changedNativeDepth":result.touched,"newlyVisiblePhotographicPixels":result.newlyVisible]
    if let info=result.registeredPixels { report["scenePixels"]=info.visible; report["sceneHidden"]=info.hidden; report["scenePartialOcclusionPixels"]=info.partialEdge }
    if let p=result.sample { report["sample"]=["xy":[p.x,p.y],"linearResult":p.rgb,"linearBeforeModel":p.sourceRGB] }
    print(String(decoding:try JSONSerialization.data(withJSONObject:report,options:[.sortedKeys]),as:UTF8.self))
}

do { try run() }
catch { FileHandle.standardError.write(Data((error.localizedDescription+"\n").utf8));exit(1) }
