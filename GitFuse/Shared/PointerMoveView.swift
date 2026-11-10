import GitFuseCore
import SwiftUI

/// Where a submodule move is shown; it changes a few words (before/after, what "removed" means).
enum PointerMoveContext {
    /// Changes: the commit the parent uses → the submodule's checkout.
    case workingTree
    /// History: before → after a commit of the parent.
    case commit
    /// Push review: the remote's → what the push sends.
    case push
}

extension PointerMove {
    /// Red when commits drop out, green when it only adds, gray otherwise.
    var tint: Color {
        if problem != nil { return .secondary }
        if dropsCommits { return .red }
        return addedCount > 0 ? .green : .secondary
    }

    var fromTo: String {
        "\(from.map { String($0.prefix(7)) } ?? "none") → \(to.map { String($0.prefix(7)) } ?? "none")"
    }
}

/// The top of a submodule move: which submodule, what the move brings in plain words, the two commits, and what to do
/// when the commits can't be listed.
struct PointerMoveHeader<Actions: View>: View {
    let session: ProjectSession
    let move: PointerMove
    /// The submodule as its parent names it.
    let title: String
    /// The parent's name, for "super-app uses …".
    let parentName: String
    let context: PointerMoveContext
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                    .foregroundStyle(.blue)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(move.summary)
                    .font(.title3)
                    .foregroundStyle(move.tint)
                    .fixedSize()
                Spacer(minLength: 8)
                if move.added.count >= 5 {
                    SummarizeButton(groups: [CommitDigestGroup(name: title, commits: move.added, total: move.addedCount)])
                }
                actions
            }
            Text(move.fromTo)
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .help(fromToHelp)
            notes
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fromToHelp: String {
        switch context {
        case .workingTree: "The commit \(parentName) uses → the one checked out in \(title)"
        case .commit: "Before → after this commit of \(parentName)"
        case .push: "What the remote has → what this push sends"
        }
    }

    @ViewBuilder
    private var notes: some View {
        switch move.problem {
        case .commitMissing(let commit)?:
            HStack(spacing: 10) {
                Label("\(title) doesn't have \(commit.prefix(7)) yet, so its commits can't be listed.",
                      systemImage: "icloud.and.arrow.down")
                Button("Fetch \(title)") {
                    Task { await session.fetchAll(title: "Fetch \(move.submodule)", only: [move.submodule]) }
                }
                .disabled(session.isFetching)
                .help("Downloads \(move.submodule)'s new commits (git fetch). Changes nothing else; the command shows in the Command log.")
            }
            .font(.callout)
        case .notInitialized?:
            Label("\(title) isn't initialized on this Mac, so its commits can't be listed.", systemImage: "circle.dashed")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .noCheckout?:
            Label("\(title) has no commit checked out.", systemImage: "circle.dashed")
                .font(.callout)
                .foregroundStyle(.secondary)
        case .gitFailed(let message)?:
            Label("git couldn't compare the two commits: \(message)", systemImage: "xmark.octagon")
                .font(.callout)
                .foregroundStyle(.red)
                .textSelection(.enabled)
        case nil:
            if move.dropsCommits {
                Label(dropsText, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        if context == .workingTree, let changes = session.status?.statuses[move.submodule]?.changedPaths, changes > 0 {
            Label("\(title) also has \(changes == 1 ? "1 uncommitted change" : "\(changes) uncommitted changes"). "
                  + "They aren't part of this: commit them in \(title) first if they belong here.", systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dropsText: String {
        switch context {
        case .workingTree:
            "Staging this would take \(parentName) back to an older \(title): the commits under “No longer included” would drop out. "
                + "If you just pulled \(parentName), use Update Submodules instead."
        case .commit:
            "This commit took \(parentName) back: the commits under “No longer included” dropped out."
        case .push:
            "Pushing this takes \(parentName) back for everyone: the commits under “No longer included” drop out."
        }
    }
}

/// The commits a submodule move brings (and the ones it drops), newest first, and below them the selected commit's
/// files and diff: the same view as History.
struct PointerCommitsView: View {
    let session: ProjectSession
    let move: PointerMove
    /// "Show in History" for the commits not listed (a sheet closes itself first).
    var showHistory: (() -> Void)?
    @State private var selected: String?

    var body: some View {
        let commits = move.added + move.removed
        if let first = commits.first {
            let current = commits.first { $0.hash == selected } ?? first
            VStack(spacing: 0) {
                List(selection: $selected) {
                    if !move.added.isEmpty {
                        Section {
                            rows(move.added, total: move.addedCount)
                        } header: {
                            Text(move.addedCount == 1 ? "New" : "New · \(move.addedCount)")
                        }
                    }
                    if !move.removed.isEmpty {
                        Section {
                            rows(move.removed, total: move.removedCount)
                        } header: {
                            Text(move.removedCount == 1 ? "No longer included" : "No longer included · \(move.removedCount)")
                                .foregroundStyle(.red)
                        }
                    }
                }
                .listStyle(.inset)
                .frame(height: listHeight)
                Divider()
                CommitDetailView(session: session, repository: move.submodule, commit: HistoryCommit(current))
                    .id(current.hash)
            }
            .onAppear { if selected == nil { selected = first.hash } }
            .onChange(of: move) {
                if !commits.contains(where: { $0.hash == selected }) { selected = commits.first?.hash }
            }
        } else {
            Text(move.problem == nil ? "No commits to show." : "The commits can't be listed.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func rows(_ commits: [CommitSummary], total: Int) -> some View {
        ForEach(commits) { commit in
            HStack(spacing: 10) {
                Text(commit.shortHash)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                Text(commit.subject)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("\(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .tag(commit.hash)
        }
        if total > commits.count {
            HStack(spacing: 8) {
                Text("and \(total - commits.count) more").foregroundStyle(.secondary)
                Button("Show in History") {
                    if let showHistory {
                        showHistory()
                    } else {
                        session.showHistory(of: move.to.map { .ref($0) }, in: move.submodule)
                    }
                }
                .buttonStyle(.link)
            }
            .font(.subheadline)
            .selectionDisabled()
        }
    }

    /// Room for up to about six rows; the selected commit's files and diff get the rest.
    private var listHeight: CGFloat {
        let rows = move.added.count + move.removed.count
            + (move.addedCount > move.added.count ? 1 : 0) + (move.removedCount > move.removed.count ? 1 : 0)
        let sections = (move.added.isEmpty ? 0 : 1) + (move.removed.isEmpty ? 0 : 1)
        return min(CGFloat(rows) * 26 + CGFloat(sections) * 28 + 10, 220)
    }
}

/// A submodule move from History (a commit of the parent moved it): its commits, files and diffs.
struct PointerMoveSheet: View {
    let session: ProjectSession
    let bump: PointerBump
    let parentName: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            PointerMoveHeader(session: session, move: bump.move, title: bump.path, parentName: parentName, context: .commit) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            Divider()
            PointerCommitsView(session: session, move: bump.move) {
                dismiss()
                session.showHistory(of: bump.move.to.map { .ref($0) }, in: bump.submodule)
            }
        }
        .frame(width: 1000, height: 680)
    }
}
