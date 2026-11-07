@testable import GitFuseCore
import Testing

@Suite struct GitCommandErrorTests {
    @Test func shortCommandIsKeptWhole() {
        let error = GitCommandError(commandLine: "git add -- a.txt", message: "fatal: nope")
        #expect(error.commandLine(limit: 240) == ("git add -- a.txt", false))
        #expect(error.message(limit: 800) == ("fatal: nope", false))
    }

    @Test func longCommandIsCutAtASpace() {
        let paths = (0..<676).map { "brag-output/work/frames/f\($0).jpg" }
        let error = GitCommandError(commandLine: "git --literal-pathspecs add -- " + paths.joined(separator: " "), message: "")
        let short = error.commandLine(limit: 240)
        #expect(short.isShortened)
        #expect(short.text.count <= 242)
        #expect(short.text.hasPrefix("git --literal-pathspecs add -- brag-output/work/frames/f0.jpg "))
        #expect(short.text.hasSuffix(".jpg …"))
    }

    @Test func textWithoutSpacesIsCutAtTheLimit() {
        let short = GitCommandError.shorten(String(repeating: "x", count: 50), limit: 10)
        #expect(short == (String(repeating: "x", count: 10) + " …", true))
    }
}
