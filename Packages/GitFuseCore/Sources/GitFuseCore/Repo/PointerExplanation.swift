import Foundation

/// Plain-English explanations of pointer health, for tooltips and the detail pane.
public struct PointerExplanation: Sendable {
    public var submodule: String
    public var parent: String
    public var report: PointerReport
    /// When the submodule last fetched; nil when it never has (or it's unknown).
    public var submoduleLastFetched: Date?

    public init(submodule: String, parent: String, report: PointerReport, submoduleLastFetched: Date?) {
        self.submodule = submodule
        self.parent = parent
        self.report = report
        self.submoduleLastFetched = submoduleLastFetched
    }

    /// Short label shown in the row ("not recorded", "in sync"…).
    public static func label(_ health: PointerHealth) -> String {
        switch health {
        case .inSync: "in sync"
        case .submoduleAhead: "not recorded"
        case .checkoutBehind: "behind"
        case .diverged: "diverged"
        case .pointerUnpushed: "unpushed"
        case .pointerBackwards: "backwards"
        case .unknown: "unknown"
        }
    }

    /// One line per state, for the legend.
    public static func legend(_ health: PointerHealth) -> String {
        switch health {
        case .inSync: "In sync — parent records the latest commit"
        case .submoduleAhead: "Not recorded — new commits not in parent"
        case .checkoutBehind: "Behind — checkout older than the recorded commit"
        case .diverged: "Diverged — checkout and recorded commit differ"
        case .pointerUnpushed: "Unpushed — parent points at a local-only commit"
        case .pointerBackwards: "Backwards — older than the parent's upstream records"
        case .unknown: "Unknown — not enough fetched data to decide"
        }
    }

    /// A sentence or two per finding, most serious first.
    public var sentences: [String] {
        report.findings.flatMap(sentences(for:))
    }

    public var text: String { sentences.joined(separator: " ") }

    private func sentences(for health: PointerHealth) -> [String] {
        let recorded = Self.short(report.recorded)
        switch health {
        case .inSync:
            return ["\(parent) records the commit \(submodule) has checked out (\(recorded)), and it's on \(submodule)'s remote."]
        case .submoduleAhead:
            return ["\(submodule) has \(Self.commits(report.commitsAhead)) that \(parent) doesn't record yet. "
                + "Commit \(parent) to record \(report.commitsAhead == 1 ? "it" : "them")."]
                + stagedSentence()
        case .checkoutBehind:
            return ["\(submodule) is checked out \(Self.commits(report.commitsBehind)) behind what \(parent) records (\(recorded)), "
                + "usually after pulling \(parent) without updating submodules. Committing \(parent) with this checkout "
                + "would move the pointer backwards."]
                + stagedSentence()
        case .diverged:
            return ["\(submodule)'s checkout and the commit \(parent) records (\(recorded)) have each moved on: "
                + "\(Self.commits(report.commitsAhead)) only in the checkout, \(Self.commits(report.commitsBehind)) only in the "
                + "recorded commit. Decide which one \(parent) should record before committing it."]
                + stagedSentence()
        case .pointerUnpushed:
            return ["\(parent) records \(recorded), which isn't on \(submodule)'s remote\(fetchedClause()). "
                + "Teammates can't check it out until \(submodule) is pushed, so push \(submodule) before \(parent)."]
        case .pointerBackwards:
            let upstream = report.parentUpstream ?? "the upstream branch"
            return ["\(parent) records \(recorded), which is older than \(Self.short(report.upstreamRecorded)) recorded on "
                + "\(upstream). Pushing \(parent) would move \(submodule) backwards for everyone."]
        case .unknown:
            return report.unknownReasons.map(sentence(for:))
        }
    }

    private func stagedSentence() -> [String] {
        guard let staged = report.staged else { return [] }
        return ["\(parent) has \(Self.short(staged)) staged as the new pointer (not committed yet)."]
    }

    private func sentence(for reason: PointerUnknownReason) -> String {
        switch reason {
        case .notInParent:
            "\(parent) doesn't have an entry for \(submodule) yet."
        case .noCheckout:
            "\(submodule) has no commits yet."
        case .recordedCommitMissing:
            "\(parent) records \(Self.short(report.recorded)), which \(submodule) doesn't have: it needs a fetch. "
                + "GitFuse can't compare the two until then."
        case .noRemoteTrackingRefs:
            "\(submodule) has never been fetched (or has no remote), so GitFuse can't tell whether the recorded commit is pushed."
        case .upstreamCommitMissing:
            "\(report.parentUpstream ?? "The upstream branch") records \(Self.short(report.upstreamRecorded)) for \(submodule), "
                + "which \(submodule) hasn't fetched, so GitFuse can't check whether \(parent) moves it backwards."
        case .gitFailed(let message):
            "A check failed. git said: \(message)"
        }
    }

    private func fetchedClause() -> String {
        guard let submoduleLastFetched else { return " (as of its last fetch)" }
        return " (as of its last fetch, \(submoduleLastFetched.formatted(date: .abbreviated, time: .shortened)))"
    }

    public static func short(_ commit: String?) -> String {
        commit.map { String($0.prefix(7)) } ?? "nothing"
    }

    static func commits(_ count: Int) -> String {
        count == 1 ? "1 commit" : "\(count) commits"
    }
}
