import Testing
@testable import DuckoUI

struct SubmissionOpeningsTests {
    @Test func `a submission is in progress until it finishes`() {
        var openings = SubmissionOpenings()
        #expect(!openings.isInProgress)

        let token = openings.begin()
        #expect(openings.isInProgress)
        #expect(openings.isCurrent(token))

        openings.finish(token)
        #expect(!openings.isInProgress)
        #expect(openings.isCurrent(token))
    }

    @Test func `closing ends the submission and the opening`() {
        var openings = SubmissionOpenings()
        let token = openings.begin()

        openings.close()

        #expect(!openings.isInProgress)
        #expect(!openings.isCurrent(token))
    }

    @Test func `an old submission leaves a later opening's submission in progress`() {
        var openings = SubmissionOpenings()
        let old = openings.begin()
        openings.close()
        let current = openings.begin()

        openings.finish(old)

        #expect(openings.isInProgress)
        #expect(!openings.isCurrent(old))
        #expect(openings.isCurrent(current))

        openings.finish(current)
        #expect(!openings.isInProgress)
    }

    @Test func `a submission begun after closing belongs to the new opening`() {
        var openings = SubmissionOpenings()
        openings.close()
        openings.close()

        let token = openings.begin()

        #expect(openings.isCurrent(token))
    }
}
