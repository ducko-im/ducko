import AppKit
import DuckoTestSupport
import Testing
import UniformTypeIdentifiers
@testable import DuckoCore
@testable import DuckoUI

/// A drag in progress, as AppKit hands one to the view under it.
@MainActor
private final class Drag: NSObject, @MainActor NSDraggingInfo {
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = .copy
    let draggedImageLocation = NSPoint.zero
    let draggedImage: NSImage? = nil
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight = NSSpringLoadingHighlight.none

    init(_ board: ComposerPasteboardTests.Board, at location: NSPoint = .zero, in window: NSWindow? = nil) {
        self.draggingPasteboard = board.pasteboard
        self.draggingLocation = location
        self.draggingDestinationWindow = window
    }

    func slideDraggedImage(to _: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options _: NSDraggingItemEnumerationOptions, for _: NSView?, classes _: [AnyClass],
        searchOptions _: [NSPasteboard.ReadingOptionKey: Any], using _: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

/// Promises one file, as a browser does for a picture dragged out of it. The promise is never called in here, which AppKit
/// allows only during a drag.
private final class PromisedFile: NSObject, NSFilePromiseProviderDelegate {
    func filePromiseProvider(_: NSFilePromiseProvider, fileNameForType _: String) -> String {
        "pond.png"
    }

    func filePromiseProvider(_: NSFilePromiseProvider, writePromiseTo _: URL) async throws {}
}

/// Receives promised files outside a drag, where AppKit's own receiver raises an exception. Like that one, it reports each
/// file on the queue it was given.
private final class StandInReceiver: NSFilePromiseReceiver {
    /// Without contents, the promise fails.
    typealias File = (name: String, contents: Data?)

    private let files: [File]
    private(set) var destination: URL?
    private var queue: OperationQueue?
    private var reader: ((URL, (any Error)?) -> Void)?

    init(_ files: File...) {
        self.files = files
        super.init()
    }

    @available(*, unavailable)
    required init?(pasteboardPropertyList _: Any, ofType _: NSPasteboard.PasteboardType) {
        fatalError("init(pasteboardPropertyList:ofType:) is not supported")
    }

    override var fileNames: [String] {
        files.map(\.name)
    }

    override func receivePromisedFiles(
        atDestination destinationDir: URL, options _: [AnyHashable: Any] = [:], operationQueue: OperationQueue,
        reader: @escaping (URL, (any Error)?) -> Void
    ) {
        destination = destinationDir
        queue = operationQueue
        self.reader = reader
    }

    func deliver() {
        guard let destination, let queue, let reader else { return }
        nonisolated(unsafe) let report = reader
        for (name, contents) in files {
            let file = destination.appending(path: name)
            let isWritten = contents.map { (try? $0.write(to: file)) != nil } ?? false
            queue.addOperations([BlockOperation { report(file, isWritten ? nil : CocoaError(.fileWriteOutOfSpace)) }], waitUntilFinished: true)
        }
    }
}

private extension [NSPasteboard.PasteboardType] {
    func contains(all types: [NSPasteboard.PasteboardType]) -> Bool {
        Set(types).isSubset(of: self)
    }
}

@MainActor
struct ChatDropTests {
    private typealias Board = ComposerPasteboardTests.Board

    private static func text(_ string: String) -> Data {
        ComposerPasteboardTests.text(string)
    }

    // MARK: - Choice

    @Test func `files come before promises, promises before text, and text before an image`() throws {
        let file = URL(fileURLWithPath: "/tmp/first.txt")
        let image = try ComposerPasteboardTests.image(.png)
        let promised = PromisedFile()
        let board = Board()

        board.write([[.fileURL: Self.text(file.absoluteString), .string: Self.text("first.txt")]])
        #expect(ComposerPasteboard.drop(on: board.pasteboard) == .attachment(.files([file])))

        board.pasteboard.clearContents()
        board.pasteboard.writeObjects([NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: promised), "https://example.com/pond.png" as NSString])
        guard case let .attachment(.promises(receivers)) = ComposerPasteboard.drop(on: board.pasteboard) else {
            Issue.record("Expected a promise")
            return
        }
        #expect(receivers.count == 1)
        #expect(ComposerPasteboard.offersDroppedAttachment(board.pasteboard))
        // AppKit hands a promise over only during a drag.
        #expect(ComposerPasteboard.paste(on: board.pasteboard) == .text("https://example.com/pond.png"))

        board.write([[.string: Self.text("Look at this"), .png: image]])
        #expect(ComposerPasteboard.drop(on: board.pasteboard) == .text("Look at this"))
        #expect(!ComposerPasteboard.offersDroppedAttachment(board.pasteboard))

        board.write([[.png: image, .string: Self.text(ComposerPasteboardTests.imageAddress)]])
        #expect(ComposerPasteboard.drop(on: board.pasteboard) == .attachment(.image(image, name: "Image")))
        #expect(ComposerPasteboard.offersDroppedAttachment(board.pasteboard))
    }

    @Test func `whether a drag can be attached is decided without reading an image`() {
        let board = Board()
        board.pasteboard.clearContents()
        board.pasteboard.declareTypes([.png], owner: nil)

        #expect(ComposerPasteboard.offersDroppedAttachment(board.pasteboard))
        #expect(ComposerPasteboard.drop(on: board.pasteboard) == .attachment(.unreadableImage))
    }

    // MARK: - Over the messages

    @Test func `the drop view takes what can be attached, refuses text and lets clicks through`() throws {
        let view = ChatDropView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        var targeted: [Bool] = []
        var dropped: [ComposerPasteboard.Attachment] = []
        view.onTargetedChange = { targeted.append($0) }
        view.onDrop = { dropped.append($0) }
        let board = Board()
        #expect(view.hitTest(NSPoint(x: 50, y: 50)) == nil)
        // AppKit offers a view only the types it registered.
        let promises = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }
        #expect(view.registeredDraggedTypes.contains(all: [.fileURL, .png, .tiff] + promises))

        board.write([[.string: Self.text("hello")]])
        #expect(view.draggingEntered(Drag(board)) == [])
        #expect(targeted.isEmpty)

        let image = try ComposerPasteboardTests.image(.png)
        board.write([[.png: image]])
        #expect(view.draggingEntered(Drag(board)) == .copy)
        #expect(view.performDragOperation(Drag(board)))
        view.draggingEnded(Drag(board))
        #expect(targeted == [true, false])
        #expect(dropped == [.image(image, name: "Image")])
    }

    // MARK: - Over the message field

    /// Drops `board` at the end of the text, and returns the text then.
    private func drop(_ board: Board, on tab: ComposerTextViewTests.Tab) throws -> String {
        let fixture = try ComposerTextViewTests.Fixture(tab, board: board)
        let textView = fixture.textView
        textView.layoutSubtreeIfNeeded()
        let end = textView.convert(NSPoint(x: textView.bounds.maxX - 1, y: 4), to: nil)
        let drag = Drag(board, at: end, in: fixture.window)
        guard textView.draggingEntered(drag) != [], textView.draggingUpdated(drag) != [], textView.prepareForDragOperation(drag) else {
            return "refused"
        }
        guard textView.performDragOperation(drag) else { return "failed" }
        textView.concludeDragOperation(drag)
        return textView.string
    }

    @Test func `dropped text and links are inserted at the drop point, also beside a picture`() throws {
        let board = Board()
        let text = Self.text("dropped")
        board.write([[.string: text]])
        #expect(try drop(board, on: ComposerTextViewTests.Tab("Hi ")) == "Hi dropped")

        let tab = ComposerTextViewTests.Tab("Hi ")
        try board.write([[.string: text, .rtf: ComposerPasteboardTests.rtf("dropped"), .png: ComposerPasteboardTests.image(.png)]])
        #expect(try drop(board, on: tab) == "Hi dropped")
        #expect(tab.attachments.isEmpty)

        board.pasteboard.clearContents()
        let page = try #require(URL(string: "https://example.com/page"))
        board.pasteboard.writeObjects([page as NSURL])
        #expect(try drop(board, on: ComposerTextViewTests.Tab()).contains(page.absoluteString))
    }

    @Test func `a browser's picture dropped on the field is attached, not inserted as its address`() throws {
        let board = Board()
        let promised = PromisedFile()
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: promised)
        board.pasteboard.clearContents()
        board.pasteboard.writeObjects([provider, ComposerPasteboardTests.imageAddress as NSString])
        let tab = ComposerTextViewTests.Tab("Hi ")

        #expect(try drop(board, on: tab) == "Hi ")

        guard case .promises? = tab.attachments.first else {
            Issue.record("Expected a promise, got \(tab.attachments)")
            return
        }
    }

    @Test func `files dropped on the field are attached, not inserted as their paths`() throws {
        let files = ["/tmp/first.txt", "/tmp/second.png"].map { URL(fileURLWithPath: $0) }
        let board = Board()
        board.pasteboard.clearContents()
        // As Finder does, this also writes the addresses under their older type names.
        board.pasteboard.writeObjects(files.map { $0 as NSURL })
        let tab = ComposerTextViewTests.Tab("Hi ")

        #expect(try drop(board, on: tab) == "Hi ")
        #expect(tab.attachments == [.files(files)])
    }

    // MARK: - Queuing

    @Test func `promised files are queued in the order dragged under their names, and the send error names one that failed`() async throws {
        try await withTemporaryDirectory { root in
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: root))
            let receivers = [
                StandInReceiver(("one.gif", Self.text("one")), ("two.gif", Self.text("two"))), StandInReceiver(("three.png", nil)),
                StandInReceiver(("four.png", Self.text("four")))
            ]

            fixture.windowState.addPastedContent(.promises(receivers))
            // They arrive in another order than they were dragged.
            for receiver in receivers.reversed() {
                #expect(fixture.windowState.pendingAttachments.isEmpty)
                receiver.deliver()
                await leaveTimeForUnwantedWork()
            }
            try await eventually { fixture.windowState.lastSendError != nil }

            let queued = fixture.windowState.pendingAttachments
            #expect(queued.map(\.fileName) == ["one.gif", "two.gif", "four.png"])
            #expect(try queued.map { try Data(contentsOf: $0.url) } == ["one", "two", "four"].map(Self.text))
            #expect(queued.allSatisfy { SessionFiles.contains($0.url) })
            #expect(fixture.windowState.lastSendError?.hasPrefix("Could not attach three.png: ") == true)
            #expect(Set(receivers.map(\.destination)).count == 1)
        }
    }

    @Test func `an image's data is queued as a session file, under its name and format`() async throws {
        try await withTemporaryDirectory { root in
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: root))
            let image = try ComposerPasteboardTests.image(.png)

            fixture.windowState.addPastedContent(.image(image, name: "Image"))
            try await eventually { !fixture.windowState.pendingAttachments.isEmpty }

            let queued = try #require(fixture.windowState.pendingAttachments.first)
            #expect(queued.fileName == "Image.png")
            #expect(try Data(contentsOf: queued.url) == image)
            #expect(SessionFiles.contains(queued.url))
        }
    }

    /// The system's own words would name the folder, which means nothing to the user.
    @Test func `a session folder that can't be made is not named in the send error`() async throws {
        try await withTemporaryDirectory { directory in
            let root = directory.appending(path: "no folder")
            try Data().write(to: root)
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: root))

            try fixture.windowState.addPastedContent(.image(ComposerPasteboardTests.image(.png), name: "Image"))
            try await eventually { fixture.windowState.lastSendError == "The image could not be saved for sending" }

            fixture.windowState.addPastedContent(.promises([StandInReceiver(("one.gif", nil))]))
            #expect(fixture.windowState.lastSendError == "The dragged files could not be saved for sending")
        }
    }

    /// As the thumbnail macOS shows for a fresh screenshot, whose file is gone soon after the drop.
    @Test func `a dropped temporary file is queued as a copy, and any other file where it is`() async throws {
        try await withTemporaryDirectory { directory in
            let root = directory.appending(path: "tmp")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
            let fixture = try await ChatWindowFixture.make(sessionFiles: SessionFiles(root: root))
            let temporary = root.appending(path: "Screenshot.png")
            let own = directory.appending(path: "photo.png")
            for file in [temporary, own] { try Self.text("picture").write(to: file) }

            fixture.windowState.addPastedContent(.files([temporary, own, root.appending(path: "gone.png")]))
            try FileManager.default.removeItem(at: temporary)

            let queued = fixture.windowState.pendingAttachments.map(\.url)
            #expect(queued.map(\.lastPathComponent) == ["Screenshot.png", "photo.png"])
            #expect(try queued.map { try Data(contentsOf: $0) } == [Self.text("picture"), Self.text("picture")])
            #expect(queued.last == own)
            #expect(fixture.windowState.lastSendError?.hasPrefix("Could not attach gone.png: ") == true)
        }
    }
}
