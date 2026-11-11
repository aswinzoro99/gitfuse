import GitFuseCore
import SwiftUI

/// The final look before pushing: per repository, the commits that leave this Mac and the file changes they add up to
/// (the same range the secret and large-file checks scanned), with each file's diff. Its last button pushes.
struct PushReviewSheet: View {
    let flow: SyncFlow
    let session: ProjectSession
    /// Closes this review and runs the push.
    let push: () -> Void
    let close: () -> Void
    @State private var repos: [PushReview.Repo]?
    @State private var selection: FileID?
    /// The same switch as Settings › Safety: off = Push pushes straight from the checks (Review Changes… stays there).
    @AppStorage(PreferenceKey.reviewBeforePush) private var reviewBeforePush = true
    @AppStorage("diffSideBySide") private var sideBySide = false

    private struct FileID: Hashable {
        var repository: String
        var index: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let repos {
                HStack(spacing: 0) {
                    sidebar(repos).frame(width: 360)
                    Divider()
                    diff(repos)
                }
            } else {
                ProgressView("Reading what will be pushed…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 1080, height: 700)
        .task {
            guard let runner = session.appModelRunner, let outgoing = flow.draft?.outgoing else { return }
            let loaded = await PushReview.load(outgoing, root: session.root, runner: runner,
                                               action: ActionContext(.background("Review the push"), recorder: session.log))
            repos = loaded
            if let first = loaded.first(where: { !$0.files.isEmpty }) { selection = FileID(repository: first.id, index: 0) }
            #if DEBUG
            // GITFUSE_DEBUG_PUSH_SUBMODULE=1: selects the first submodule in the review.
            if ProcessInfo.processInfo.environment["GITFUSE_DEBUG_PUSH_SUBMODULE"] != nil,
               let repo = loaded.first(where: { $0.files.contains(where: \.isGitlink) }),
               let index = repo.files.firstIndex(where: \.isGitlink) {
                selection = FileID(repository: repo.id, index: index)
            }
            #endif
        }
    }

    private var header: some View {
        let outgoing = flow.draft?.outgoing ?? []
        let commits = outgoing.map(\.commits).reduce(0, +)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "eye")
                .font(.title2.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentColor.opacity(0.14)))
            VStack(alignment: .leading, spacing: 3) {
                Text("Review before pushing").font(.title3.weight(.semibold))
                Text("\(commits) commit\(commits == 1 ? "" : "s") in \(outgoing.count) repo\(outgoing.count == 1 ? "" : "s") will go to the remote. "
                     + (flow.draft?.hasWarnings == true ? "Nothing has been pushed yet." : "Every check passed; nothing has been pushed yet."))
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(18)
    }

    private func sidebar(_ repos: [PushReview.Repo]) -> some View {
        List(selection: $selection) {
            ForEach(repos) { repo in
                Section {
                    DisclosureGroup("\(repo.outgoing.commits) commit\(repo.outgoing.commits == 1 ? "" : "s")") {
                        ForEach(repo.commits) { commit in
                            VStack(alignment: .leading, spacing: 1) {
                                Text(commit.subject).lineLimit(2)
                                Text("\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            .selectionDisabled()
                        }
                        if repo.hasMoreCommits {
                            Text("…and more (showing the newest \(PushReview.commitLimit))").font(.subheadline).foregroundStyle(.secondary)
                                .selectionDisabled()
                        }
                    }
                    if repo.isTooLarge {
                        Text("Too many changes to show here.").font(.callout).foregroundStyle(.secondary).selectionDisabled()
                    } else if repo.files.isEmpty {
                        Text("No file changes.").font(.callout).foregroundStyle(.secondary).selectionDisabled()
                    }
                    ForEach(Array(repo.files.enumerated()), id: \.offset) { index, file in
                        fileRow(file).tag(FileID(repository: repo.id, index: index))
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(repo.id.isEmpty ? session.name : repo.id).font(.headline).foregroundStyle(.primary)
                        HStack(spacing: 6) {
                            Text("→ \(repo.outgoing.destination)")
                            if repo.outgoing.isNewBranch {
                                Text("new branch").font(.subheadline.weight(.medium)).foregroundStyle(.blue)
                                    .padding(.horizontal, 5).padding(.vertical, 1)
                                    .background(Capsule().fill(Color.blue.opacity(0.12)))
                            }
                            Text("· \(repo.files.count) file\(repo.files.count == 1 ? "" : "s")")
                        }
                        .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                    .padding(.top, 6)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func fileRow(_ file: FileDiff) -> some View {
        HStack(spacing: 6) {
            StatusBadge(kind: file.isNewFile ? .added : file.isDeletedFile ? .deleted : file.isRename ? .renamed : .modified)
            Text(file.newPath ?? file.oldPath ?? "").lineLimit(1).truncationMode(.head)
            Spacer()
            if file.isGitlink {
                Text("submodule").font(.subheadline).foregroundStyle(.secondary)
            } else if file.isBinary {
                Text("binary").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("+\(file.additions)").font(.subheadline.monospacedDigit()).foregroundStyle(.green)
                Text("−\(file.deletions)").font(.subheadline.monospacedDigit()).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private func diff(_ repos: [PushReview.Repo]) -> some View {
        if let selection, let repo = repos.first(where: { $0.id == selection.repository }), selection.index < repo.files.count,
           repo.files[selection.index].isGitlink {
            // A submodule: the commits this push makes the parent use, not two hashes.
            let file = repo.files[selection.index]
            let path = file.newPath ?? file.oldPath ?? ""
            let commits = file.gitlinkCommits
            PushPointerView(session: session, submodule: repo.id.isEmpty ? path : repo.id + "/" + path, title: path,
                            parentName: repo.id.isEmpty ? session.name : repo.id, from: commits.from, to: commits.to)
                .id("\(repo.id)/\(selection.index)")
        } else if let selection, let repo = repos.first(where: { $0.id == selection.repository }), selection.index < repo.files.count {
            let file = repo.files[selection.index]
            VStack(alignment: .leading, spacing: 0) {
                Text("\(repo.id.isEmpty ? session.name : repo.id) · \(file.newPath ?? file.oldPath ?? "")")
                    .font(.callout.weight(.semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                DiffTableView(rows: CommitDetailView.rows(file), documentID: "push/\(repo.id)/\(selection.index)",
                              fileName: file.newPath ?? file.oldPath, sideBySide: sideBySide) { _, _ in }
            }
        } else {
            Text("Select a file to see what changes on the remote.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        let draft = flow.draft
        let count = draft?.plan.stages.count ?? 0
        return HStack(spacing: 10) {
            Toggle("Show this review before every push", isOn: $reviewBeforePush)
                .toggleStyle(.checkbox)
                .help(reviewBeforePush ? "Uncheck to push straight from the checks next time (Review Changes… stays available there). Also in Settings › Safety."
                      : "Next time, Push won't open this review first. Check to bring it back (also in Settings › Safety).")
            Text("Never force-pushes.").font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Back", action: close).keyboardShortcut(.cancelAction)
            Button(draft?.hasWarnings == true ? "Push Anyway" : "Push \(count == 1 ? "1 repo" : "\(count) repos")", action: push)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(repos == nil || draft?.isBlocked != false)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// A submodule in the push review: what the parent will use after the push, as commits.
private struct PushPointerView: View {
    let session: ProjectSession
    let submodule: String
    let title: String
    let parentName: String
    let from: String?
    let to: String?
    @State private var move: PointerMove?

    var body: some View {
        VStack(spacing: 0) {
            if let move {
                PointerMoveHeader(session: session, move: move, title: title, parentName: parentName, context: .push) {
                    EmptyView()
                }
                Divider()
                PointerCommitsView(session: session, move: move)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            move = await PointerMoveLoader.load(submodule: submodule, from: from, to: to, root: session.root, runner: runner,
                                                action: ActionContext(.background("Read \(title)'s commits"), recorder: session.log))
        }
    }
}
