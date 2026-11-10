import GitFuseCore
import SwiftUI

/// The one next step GitFuse suggests for submodules, worked out from status alone (no extra git commands), most
/// important first: set up the ones never downloaded; sync the ones that aren't at the commit their parent uses (or
/// sit without a branch when `.gitmodules` names one); update the ones whose branch has newer commits (after a fetch).
struct SubmoduleSuggestion: Equatable {
    enum Kind: Equatable {
        case setUp
        case sync
        case update
    }

    var kind: Kind
    var repositories: [String]
    var title: String
    var detail: String
    var button: String

    var flowKind: SyncFlow.Kind {
        switch kind {
        case .setUp: .setUp
        case .sync: .sync
        case .update: .update
        }
    }

    @MainActor
    static func current(_ session: ProjectSession) -> SubmoduleSuggestion? {
        guard let snapshot = session.status, snapshot.refreshedAt != nil else { return nil }
        let graph = snapshot.graph
        let settings = session.settings
        let submodules = graph.submodules.filter { !settings.isLeftAlone($0.path) }
        guard !submodules.isEmpty else { return nil }

        let missing = submodules.filter { node in
            !node.isInitialized && (node.parentPath.flatMap { graph[$0]?.isInitialized } ?? false)
        }
        if !missing.isEmpty {
            return SubmoduleSuggestion(
                kind: .setUp, repositories: missing.map(\.path),
                title: missing.count == 1 ? "\(missing[0].path) isn't downloaded yet" : "\(missing.count) submodules aren't downloaded yet",
                detail: "GitFuse can't show their changes until they're set up. "
                    + (missing.count == 1 ? "" : names(missing.map(\.path)) + "."),
                button: "Initialize…")
        }

        let mismatched = submodules.filter { node in
            guard node.isInitialized, let report = snapshot.pointers[node.path] else { return false }
            return report.checkedOut != nil && report.recorded != nil && report.commitsBehind > 0
        }
        let offBranch = submodules.filter { node in
            node.isInitialized && node.followBranch != nil && snapshot.statuses[node.path]?.isDetached == true
                && !mismatched.contains(node)
        }
        if !mismatched.isEmpty || !offBranch.isEmpty {
            let all = mismatched + offBranch
            let title: String
            if mismatched.isEmpty {
                title = offBranch.count == 1 ? "\(offBranch[0].path) isn't on its branch" : "\(offBranch.count) submodules aren't on their branch"
            } else {
                title = mismatched.count == 1
                    ? "\(mismatched[0].path) isn't at the commit \(parentName(mismatched[0], session)) uses"
                    : "\(mismatched.count) submodules aren't at the commit their parent uses"
            }
            return SubmoduleSuggestion(
                kind: .sync, repositories: all.map(\.path), title: title,
                detail: (all.count == 1 ? "" : names(all.map(\.path)) + ". ")
                    + (mismatched.isEmpty
                        ? "Sync puts them back on the branch .gitmodules names, without changing files."
                        : "Usually after a pull or switching branches. Sync moves them there, on their branch where possible."),
                button: "Update…")
        }

        let outdated = submodules.filter { node in
            guard node.isInitialized, let status = snapshot.statuses[node.path] else { return false }
            return (status.behind ?? 0) > 0 && (status.ahead ?? 0) == 0
        }
        if !outdated.isEmpty {
            return SubmoduleSuggestion(
                kind: .update, repositories: outdated.map(\.path),
                title: outdated.count == 1 ? "\(outdated[0].path) has newer commits on its branch"
                    : "\(outdated.count) submodules have newer commits on their branch",
                detail: (outdated.count == 1 ? "" : names(outdated.map(\.path)) + ". ")
                    + "Update brings them in and stages them in the parent, ready to commit.",
                button: "Update…")
        }
        return nil
    }

    private static func names(_ paths: [String]) -> String {
        let shown = paths.prefix(3).joined(separator: ", ")
        return paths.count > 3 ? "\(shown) and \(paths.count - 3) more" : shown
    }

    @MainActor
    private static func parentName(_ node: RepoNode, _ session: ProjectSession) -> String {
        guard let parent = node.parentPath else { return session.name }
        return parent.isEmpty ? session.name : parent
    }
}

/// Above the changes list: the suggested next step for submodules, with the button that opens its plan.
struct SubmoduleSuggestionBanner: View {
    @Bindable var session: ProjectSession

    var body: some View {
        if let suggestion = SubmoduleSuggestion.current(session), suggestion != session.dismissedSuggestion {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: suggestion.flowKind.symbol)
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(suggestion.title).fontWeight(.semibold)
                        Text(suggestion.detail)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Button("Not Now") { session.dismissedSuggestion = suggestion }
                        .help("Hide this until something changes")
                    Button(suggestion.button) { session.beginSync(suggestion.flowKind, scope: .some(nil)) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.syncFlow != nil || session.commitFlow != nil)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }
            .accessibilityElement(children: .contain)
        }
    }
}
