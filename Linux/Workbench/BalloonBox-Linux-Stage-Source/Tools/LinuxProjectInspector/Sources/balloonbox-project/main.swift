import BBProjectArchive
import Foundation
import Glibc

let args = Array(CommandLine.arguments.dropFirst())
let copyOriginal = (args.count == 3 || args.count == 4) && args[1] == "--original"
let handoffManifest = args.count == 2 && args[1] == "--handoff-manifest"
let transferBackdrop = args.count == 3 && args[1] == "--transfer-background"
guard args.count == 1 || copyOriginal || transferBackdrop || handoffManifest || (args.count == 3 && ["--preview", "--preview-if-present"].contains(args[1])) else {
    FileHandle.standardError.write(Data("Usage: balloonbox-project <project> [--preview|--preview-if-present <new.png> | --original <new-file> [expected-sha256] | --transfer-background <staged-original> | --handoff-manifest]\n".utf8))
    exit(2)
}
do {
    if handoffManifest {
        let manifest = try NativeHandoff.inspect(URL(fileURLWithPath: args[0]))
        FileHandle.standardOutput.write(try JSONEncoder().encode(manifest))
        FileHandle.standardOutput.write(Data([10]))
        exit(0)
    }
    if copyOriginal {
        try LinuxProjectInspection.saveEmbeddedOriginal(from: URL(fileURLWithPath: args[0]),
                                                        to: URL(fileURLWithPath: args[2]),
                                                        observed: args.count == 4 ? args[3] : nil)
        exit(0)
    }
    if transferBackdrop {
        let backdrop = try LinuxProjectInspection.transferNativeBackground(from: URL(fileURLWithPath: args[0]),
                                                                             to: URL(fileURLWithPath: args[2]))
        FileHandle.standardOutput.write(try JSONEncoder().encode(backdrop))
        FileHandle.standardOutput.write(Data([10]))
        exit(0)
    }
    let info = try LinuxProjectInspection.open(URL(fileURLWithPath: args[0]))
    if args.count == 3 {
        if let png = info.preview?.png {
            try png.write(to: URL(fileURLWithPath: args[2]), options: .withoutOverwriting)
        } else if args[1] == "--preview" {
            throw CocoaError(.fileReadNoSuchFile)
        }
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    FileHandle.standardOutput.write(try encoder.encode(info))
    FileHandle.standardOutput.write(Data([10]))
} catch {
    FileHandle.standardError.write(Data(("balloonbox-project: " + error.localizedDescription + "\n").utf8))
    exit(1)
}
