// Puts files or an image on the general pasteboard, as Finder's Copy or a screenshot to the clipboard does.
// Usage: swift ducko-pasteboard.swift file PATH...   one item per file, carrying its URL and its name
//        swift ducko-pasteboard.swift image PATH     the image file's data alone, under its own type
import AppKit
import UniformTypeIdentifiers

let arguments = Array(CommandLine.arguments.dropFirst())
guard let mode = arguments.first, ["file", "image"].contains(mode), arguments.count > 1, mode == "file" || arguments.count == 2 else {
    FileHandle.standardError.write(Data("Usage: ducko-pasteboard.swift file PATH... | image PATH\n".utf8))
    exit(1)
}
let urls = arguments.dropFirst().map { URL(fileURLWithPath: $0).standardizedFileURL }
for url in urls where !FileManager.default.fileExists(atPath: url.path) {
    FileHandle.standardError.write(Data("ERROR: File not found: \(url.path)\n".utf8))
    exit(1)
}

let pasteboard = NSPasteboard.general
pasteboard.clearContents()
if mode == "file" {
    let items = urls.map { url in
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setString(url.lastPathComponent, forType: .string)
        return item
    }
    guard pasteboard.writeObjects(items) else {
        FileHandle.standardError.write(Data("ERROR: The pasteboard took no files\n".utf8))
        exit(1)
    }
} else {
    let url = urls[0]
    guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image), let data = try? Data(contentsOf: url) else {
        FileHandle.standardError.write(Data("ERROR: Not a readable image: \(url.path)\n".utf8))
        exit(1)
    }
    guard pasteboard.setData(data, forType: NSPasteboard.PasteboardType(type.identifier)) else {
        FileHandle.standardError.write(Data("ERROR: The pasteboard took no image\n".utf8))
        exit(1)
    }
}
print("Copied \(urls.map(\.lastPathComponent).joined(separator: ", "))")
