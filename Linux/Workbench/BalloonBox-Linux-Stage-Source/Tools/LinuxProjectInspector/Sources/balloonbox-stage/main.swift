import BBProjectArchive
import Foundation
import Glibc

let args = Array(CommandLine.arguments.dropFirst())
let sceneOperation = args.count == 2 && ["open", "save", "encode"].contains(args[0])
let psdOperation = args.count == 3 && args[0] == "write-psd"
let clipboardOperation = args == ["clipboard-objects"]
guard sceneOperation || psdOperation || clipboardOperation else {
    FileHandle.standardError.write(Data("Usage: balloonbox-stage open|save|encode <scene.bbstage|scene.bbstagegz> | write-psd <capture-dir> <output.psd> | clipboard-objects\n".utf8))
    exit(2)
}
do {
    if clipboardOperation {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        FileHandle.standardOutput.write(try StaticStageDocument.checkedClipboardObjects(data))
    } else {
        let url = URL(fileURLWithPath: args[1])
        if psdOperation {
            try StagePSD.write(capture: url, destination: URL(fileURLWithPath: args[2]))
        } else if args[0] == "open" {
            let document = try StaticStageDocument.open(url)
            FileHandle.standardOutput.write(try JSONEncoder().encode(document))
            FileHandle.standardOutput.write(Data([10]))
        } else {
            let data = FileHandle.standardInput.readDataToEndOfFile()
            let document = try JSONDecoder().decode(StaticStageDocument.self, from: data)
            if args[0] == "encode" {
                FileHandle.standardOutput.write(try document.encodedForSave(url))
            } else {
                try document.save(url)
            }
        }
    }
} catch {
    FileHandle.standardError.write(Data(("balloonbox-stage: " + error.localizedDescription + "\n").utf8))
    exit(1)
}
