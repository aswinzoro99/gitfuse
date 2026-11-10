import Foundation
import Testing
@testable import GitFuseCore

/// Prefill: what's collected (read-only), the prompt, and the Gemini client against a stubbed network (nothing is
/// sent anywhere in these tests).
@Suite(.serialized) struct PrefillTests {
    @Test func collectsWhatWillBeCommittedReadOnly() async throws {
        let fixtures = try await FreshFixtures.make()
        let root = fixtures.androidApp
        let runner = GitRunner(installation: testInstallation())
        let sink = RecordingSink()
        _ = try rawGit(["-C", "libs/core", "add", "src/auth/Session.kt"], in: root)
        try "lockfileVersion: 3\n".write(to: root.appending(path: "libs/core/pubspec.lock"), atomically: true, encoding: .utf8)
        _ = try rawGit(["-C", "libs/core", "add", "pubspec.lock"], in: root)
        let graph = try await RepoOpener(runner: runner).assess(root, action: sink.context()).get().graph

        let context = await PrefillContextLoader.load(repositories: ["libs/core", ""], graph: graph, root: root, rootName: "android-app",
                                                      runner: runner, action: sink.context("Prefill"))
        let core = try #require(context.repos.first)
        #expect(core.name == "libs/core" && core.branch == "feature/login" && core.fileCount == 2)
        #expect(core.diff.contains("diff --git a/src/auth/Session.kt b/src/auth/Session.kt"))
        #expect(core.diff.contains("(generated or lock file changed; contents left out)"))
        #expect(!core.diff.contains("lockfileVersion"))
        #expect(!core.diff.contains("TokenRefresher.kt"))  // not staged, so not part of the commit
        let parent = try #require(context.repos.last)
        #expect(parent.name == "android-app" && parent.diff.isEmpty)  // the parent's own file isn't staged
        #expect(parent.submoduleLog.contains("Submodule libs/core"))
        #expect(parent.submoduleLog.contains("Add token refresh"))   // the unrecorded commit it will record
        #expect(context.recentSubjects.first == "Start login feature: core on feature/login")
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })

        let prompt = CommitMessagePrompt.userText(context)
        #expect(prompt.hasPrefix("Branch: feature/login\n"))
        #expect(prompt.contains("## libs/core · branch feature/login"))
        #expect(prompt.contains("## android-app (the parent) · branch feature/login"))
        #expect(prompt.contains("- Start login feature: core on feature/login"))

        // Without code (Project Settings): names, status and line counts; submodule commit messages still go.
        let noCode = await PrefillContextLoader.load(repositories: ["libs/core", ""], graph: graph, root: root, rootName: "android-app",
                                                     runner: runner, includeCode: false, action: sink.context("Prefill"))
        let listed = try #require(noCode.repos.first)
        #expect(!noCode.codeSent && listed.fileCount == 2)
        #expect(listed.diff.contains("M  src/auth/Session.kt  (+"))
        #expect(listed.diff.contains("pubspec.lock"))
        let stagedCode = try rawGit(["-C", "libs/core", "diff", "--cached", "--", "src/auth/Session.kt"], in: root)
        let codeLine = try #require(stagedCode.split(separator: "\n").first { $0.hasPrefix("+") && !$0.hasPrefix("+++") })
        let noCodePrompt = CommitMessagePrompt.userText(noCode)
        #expect(!noCodePrompt.contains(String(codeLine.dropFirst())))
        #expect(noCodePrompt.contains("not their code") && noCodePrompt.contains("Add token refresh"))
        #expect(await sink.records.allSatisfy { $0.commandClass == .readOnly && !$0.isFailure })
    }

    @Test func shortensLargeDiffs() {
        let big = String(repeating: "+line\n", count: 3_000)
        let diff = "diff --git a/a.txt b/a.txt\n@@ -0,0 +1 @@\n\(big)diff --git a/b.txt b/b.txt\n+b\n"
        let files = PrefillContextLoader.splitByFile(diff)
        #expect(files.map(\.path) == ["a.txt", "b.txt"])
        #expect(files[1].text == "diff --git a/b.txt b/b.txt\n+b\n")
        #expect(PrefillContextLoader.isGeneratedOrLock("app/pubspec.lock") && PrefillContextLoader.isGeneratedOrLock("lib/user.g.dart"))
        #expect(!PrefillContextLoader.isGeneratedOrLock("lib/user.dart"))
    }

    @Test func cleansTheModelsReply() {
        #expect(CommitMessagePrompt.clean("```\nAdd token refresh\n```") == "Add token refresh")
        #expect(CommitMessagePrompt.clean("Commit message: Fix login retry") == "Fix login retry")
        #expect(CommitMessagePrompt.clean("\"Fix login retry\"") == "Fix login retry")
        #expect(CommitMessagePrompt.clean("Add retry\n\n\n\nOn 401 the token is refreshed.\n") == "Add retry\n\nOn 401 the token is refreshed.")
        #expect(CommitMessagePrompt.clean("Use \"quotes\" inside") == "Use \"quotes\" inside")
    }

    @Test func readsRepliesErrorsAndModels() throws {
        let reply = Data("""
            {"candidates":[{"content":{"parts":[{"text":"thinking…","thought":true},{"text":"Add token refresh","thoughtSignature":"abc"}]},"finishReason":"STOP"}]}
            """.utf8)
        #expect(try GeminiClient.text(from: reply) == "Add token refresh")
        let blocked = Data(#"{"candidates":[{"finishReason":"SAFETY"}]}"#.utf8)
        #expect(throws: GeminiError.emptyResponse(reason: "SAFETY")) { try GeminiClient.text(from: blocked) }
        let error = GeminiClient.error(from: Data(#"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#.utf8),
                                       status: 400)
        #expect(error == .http(status: 400, message: "API key not valid. Please pass a valid API key."))
        #expect(error.explanation.contains("didn't accept the API key"))
        let models = try GeminiClient.modelNames(from: Data("""
            {"models":[{"name":"models/gemini-3.8-flash","supportedGenerationMethods":["generateContent","countTokens"]},
                       {"name":"models/text-embedding-005","supportedGenerationMethods":["embedContent"]}],"nextPageToken":""}
            """.utf8))
        #expect(models.names == ["gemini-3.8-flash"] && models.next == nil)

        let body = try #require(JSONSerialization.jsonObject(with: GeminiClient.requestBody(system: "S", user: "U", thinkingLevel: "low")) as? [String: Any])
        #expect(((body["systemInstruction"] as? [String: Any])?["parts"] as? [[String: String]])?.first?["text"] == "S")
        #expect((body["contents"] as? [[String: Any]])?.first?["role"] as? String == "user")
        #expect(((body["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: String])?["thinkingLevel"] == "low")
        #expect((body["generationConfig"] as? [String: Any])?["temperature"] == nil)
    }

    @Test func sendsTheKeyInAHeaderAndRetriesWithoutThinking() async throws {
        StubProtocol.reset([
            (400, #"{"error":{"code":400,"message":"Thinking level is not supported for this model."}}"#),
            (200, #"{"candidates":[{"content":{"parts":[{"text":"Add token refresh"}]}}]}"#),
        ])
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let client = GeminiClient(apiKey: "test-key", model: "gemini-old", session: URLSession(configuration: configuration))
        #expect(try await client.generate(system: "S", user: "U") == "Add token refresh")

        let requests = StubProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].url == URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-old:generateContent"))
        #expect(requests[0].header == "test-key")
        #expect(requests.allSatisfy { !($0.url?.absoluteString.contains("test-key") ?? true) })
        #expect(requests[0].body.contains("thinkingLevel"))
        #expect(!requests[1].body.contains("generationConfig"))
    }
}

/// Answers requests with canned responses, in order, and remembers what was asked.
final class StubProtocol: URLProtocol, @unchecked Sendable {
    struct Seen: Sendable {
        var url: URL?
        var header: String?
        var body: String
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var responses: [(Int, String)] = []
    nonisolated(unsafe) private static var seen: [Seen] = []

    static func reset(_ canned: [(Int, String)]) {
        lock.withLock {
            responses = canned
            seen = []
        }
    }

    static var requests: [Seen] { lock.withLock { seen } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        let next: (Int, String) = Self.lock.withLock {
            Self.seen.append(Seen(url: request.url, header: request.value(forHTTPHeaderField: "x-goog-api-key"),
                                  body: String(decoding: body, as: UTF8.self)))
            return Self.responses.isEmpty ? (500, "{}") : Self.responses.removeFirst()
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: next.0, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
