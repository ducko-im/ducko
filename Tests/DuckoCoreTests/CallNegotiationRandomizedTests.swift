import DuckoTestSupport
import Foundation
import Testing
@testable import DuckoCore
@testable import DuckoXMPP

/// Two people turn their cameras on and off, share their screens and lose their paths at random, while their stanzas are held
/// up at random. A seed repeats its run.
@MainActor
struct CallNegotiationRandomizedTests {
    private static let runs = ProcessInfo.processInfo.environment["DUCKO_CALL_SEEDS"].flatMap(Int.init) ?? 100

    @Test(.timeLimit(.minutes(5)), arguments: [true, false], [true, false])
    func `whatever crosses, both sides end up with the same videos, which show exactly what is on`(isBundled: Bool, twoVideos: Bool) async throws {
        for seed in 1 ... Self.runs {
            var generator = SeededGenerator(state: UInt64(seed) &* 6151)
            let (caller, callee) = try await CallSide.connected(bundles: isBundled, twoVideos: twoVideos)
            let sides = [caller, callee]
            var inputs: [String] = []
            for _ in 0 ..< Int.random(in: 4 ... 24, using: &generator) {
                let side = sides[Int.random(in: 0 ... 1, using: &generator)]
                let input = try #require([
                    "on", "on", "off", "share", "share", "stop", "restart", "hold", "hold", "deliver", "deliver", "frame", "answer"
                ].randomElement(using: &generator))
                inputs.append("\(side.jid) \(input)")
                switch input {
                case "on": side.turnCameraOn()
                case "off": side.turnCameraOff()
                case "share": side.share()
                case "stop": side.stopSharing()
                case "restart": side.negotiation?.restartICE()
                case "hold": side.isHeld = true
                case "deliver": side.isHeld = false
                case "frame":
                    side.media.receiveFrame()
                    side.media.receiveFrame(in: "2")
                default: side.find("\(side === caller ? "caller" : "callee")\(side.media.generation)")
                }
                for _ in 0 ..< Int.random(in: 0 ... 12, using: &generator) {
                    await Task.yield()
                }
                for side in sides {
                    let isClean = side.media.shownCamera?.isClosed != true && side.media.sharedScreen?.isClosed != true
                    #expect(isClean, "Seed \(seed): something that was withdrawn is shown\n\(inputs.joined(separator: "\n"))")
                }
            }
            sides.forEach { $0.isHeld = false }
            await settle(sides)
            // Whoever answered a restart tells its credentials with a candidate.
            for _ in 0 ..< 3 {
                for (side, name) in zip(sides, ["caller", "callee"]) {
                    side.find("\(name)\(side.media.generation)")
                }
                await settle(sides)
            }

            let story = "Seed \(seed):\n\(inputs.joined(separator: "\n"))\n\(caller.sent)\n\(callee.sent)"
            #expect(caller.media.activeVideos == callee.media.activeVideos, "\(story)")
            for side in sides {
                check(side, twoVideos: twoVideos, story: story)
            }
        }
    }

    private func check(_ side: CallSide, twoVideos: Bool, story: String) {
        #expect(side.media.brokenRules.isEmpty && side.failures.isEmpty && side.problems.isEmpty && side.screenProblems.isEmpty, "\(story)")
        #expect(side.media.isStable, "\(story)")
        #expect(side.media.videos.count <= (twoVideos ? 2 : 1), "\(story)")
        let screen = side.screen?.isClosed == false ? side.screen : nil
        let camera = side.camera?.isClosed == false && (twoVideos || screen == nil) ? side.camera : nil
        #expect(side.media.sharedScreen === screen?.picture, "\(story)")
        #expect(side.media.shownCamera === camera?.picture, "\(story)")
    }

    private func settle(_ sides: [CallSide]) async {
        var quiet = 0
        while quiet < 30 {
            await Task.yield()
            quiet = sides.contains { $0.negotiation?.isWorking == true } ? 0 : quiet + 1
        }
    }
}
