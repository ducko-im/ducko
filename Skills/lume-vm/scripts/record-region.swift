import AppKit
import ScreenCaptureKit
import Synchronization

// Records a region of the main display frame by frame, up to 60 frames a second, as it changes.
// Runs in the VM's GUI session, through `vm.sh gui`.
//   record-region <folder> <x,y,w,h> <seconds>                 region in points from the top left
//   record-region <folder> <x,y,w,h> <seconds> <second> <x,y>  also moves the pointer there at that second
// Replaces <folder> with 000.png, 001.png, … at 2x, and prints each frame's time, counted from the pointer move, or from
// the start without one. The screen sends a frame only when the region changes.

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(code)
}

func numbers(_ list: String, count: Int) -> [Double] {
    let values = list.split(separator: ",").compactMap { Double($0) }
    guard values.count == count else { fail("expected \(count) numbers separated by commas, got \(list)", code: 2) }
    return values
}

final class FrameSink: NSObject, SCStreamOutput, Sendable {
    private let context = CIContext()
    private let frames = Mutex<[(time: Double, image: CGImage)]>([])

    var recorded: [(time: Double, image: CGImage)] {
        frames.withLock { $0 }
    }

    func stream(_: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of _: SCStreamOutputType) {
        guard let pixels = buffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixels)
        guard let frame = context.createCGImage(image, from: image.extent) else { return }
        frames.withLock { $0.append((buffer.presentationTimeStamp.seconds, frame)) }
    }
}

/// Records `region` for `seconds`, moving the pointer to `pointer.target` at `pointer.second`. The times of the frames
/// count from that move, or from the start without one.
func record(_ region: CGRect, seconds: Double, pointer: (second: Double, target: CGPoint)?) async throws -> [(time: Double, image: CGImage)] {
    guard let display = try await SCShareableContent.current.displays.first else { fail("no display to record: it is off or the screen is locked") }
    let configuration = SCStreamConfiguration()
    configuration.sourceRect = region
    configuration.width = Int(region.width * 2)
    configuration.height = Int(region.height * 2)
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 60)
    configuration.showsCursor = false

    let sink = FrameSink()
    let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: nil)
    try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
    try await stream.startCapture()
    try await Task.sleep(for: .seconds(pointer?.second ?? 0))
    let origin = CACurrentMediaTime()
    if let pointer {
        // Two moves, since one to the place the pointer already is would change nothing.
        for offset in [20.0, 0] {
            let point = CGPoint(x: pointer.target.x + offset, y: pointer.target.y)
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        }
    }
    try await Task.sleep(for: .seconds(max(seconds - (pointer?.second ?? 0), 0)))
    try await stream.stopCapture()
    return sink.recorded.map { ($0.time - origin, $0.image) }
}

let args = CommandLine.arguments
guard args.count == 4 || args.count == 6, let seconds = Double(args[3]) else {
    fail("usage: record-region <folder> <x,y,w,h> <seconds> [<second> <x,y>]", code: 2)
}
let folder = URL(fileURLWithPath: args[1])
let region = numbers(args[2], count: 4)
var pointer: (second: Double, target: CGPoint)?
if args.count == 6 {
    guard let second = Double(args[4]) else { fail("expected the second of the pointer move, got \(args[4])", code: 2) }
    let target = numbers(args[5], count: 2)
    pointer = (second, CGPoint(x: target[0], y: target[1]))
}

// Emptied before recording, so that a failed take leaves no old frames behind.
try? FileManager.default.removeItem(at: folder)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

// Connects to the window server, which ScreenCaptureKit needs in a command-line tool.
_ = NSApplication.shared
let frames = try await record(
    CGRect(x: region[0], y: region[1], width: region[2], height: region[3]), seconds: seconds, pointer: pointer
)
guard !frames.isEmpty else { fail("no frames arrived") }

for (index, frame) in frames.enumerated() {
    let name = String(format: "%03d.png", index)
    try NSBitmapImageRep(cgImage: frame.image).representation(using: .png, properties: [:])?.write(to: folder.appending(path: name))
    print(name, String(format: "%.3f", frame.time))
}
