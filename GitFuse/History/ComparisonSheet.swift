import GitFuseCore
import SwiftUI

/// "Compare with main" and "Show Diff with Working Tree": the commits only one side has, the files that differ, and
/// each file's diff. Read-only (`git log a..b`, `git diff`).
struct ComparisonSheet: View {
    let session: ProjectSession
    let repository: String
    let target: RefComparison.Target
    let title: String
    let close: () -> Void
    @State private var comparison: RefComparison?
    @State private var error: String?
    @State private var selectedFile: Int?
    @AppStorage("diffSideBySide") private var sideBySide = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(commandSummary).font(.subheadline.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Close", action: close).keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            if let comparison {
                HStack(spacing: 0) {
                    sidebar(comparison).frame(width: 320)
                    Divider()
                    diff(comparison)
                }
            } else if let error {
                Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: 1000, height: 640)
        .task {
            guard let runner = session.appModelRunner else { return }
            let result = await RefComparison.load(target, repository: repository, root: session.root, runner: runner,
                                                  action: ActionContext(.background("Compare: \(title)"), recorder: session.log))
            switch result {
            case .success(let loaded):
                comparison = loaded
                selectedFile = loaded.files.isEmpty ? nil : 0
            case .failure(let failure):
                error = failure.message
            }
        }
    }

    /// The read-only commands behind this view, so the owner can run them too.
    private var commandSummary: String {
        let prefix = repository.isEmpty ? "git" : "git -C \(ShellQuoting.quote(repository))"
        switch target {
        case .revisions(let base, let other):
            return "\(prefix) log \(base)..\(ShellQuoting.quote(other)) · \(prefix) log \(ShellQuoting.quote(other))..\(base) · \(prefix) diff \(base) \(ShellQuoting.quote(other))"
        case .workingTree(let revision):
            return "\(prefix) diff \(ShellQuoting.quote(BranchAction.short(revision)))"
        }
    }

    private func sidebar(_ comparison: RefComparison) -> some View {
        List(selection: $selectedFile) {
            if case .revisions(let base, let other) = comparison.target {
                commitSection("Only on \(BranchAction.short(other))", comparison.onlyInOther,
                              empty: "Nothing: \(base) has every commit of \(BranchAction.short(other)).")
                commitSection("Only on \(base == "HEAD" ? (session.status?.statuses[repository]?.branch ?? "HEAD") : base)", comparison.onlyInBase,
                              empty: "Nothing: \(BranchAction.short(other)) has every commit.")
            }
            Section("\(filesTitle(comparison.target)) · \(comparison.files.count)") {
                if comparison.isTooLarge { Text("Too large to show.").foregroundStyle(.secondary) }
                if comparison.files.isEmpty, !comparison.isTooLarge { Text("No differences.").foregroundStyle(.secondary) }
                ForEach(Array(comparison.files.enumerated()), id: \.offset) { index, file in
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
                    .tag(index)
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// Which way the diff reads: a file only the first side has shows as deleted.
    private func filesTitle(_ target: RefComparison.Target) -> String {
        switch target {
        case .revisions(let base, let other):
            let baseName = base == "HEAD" ? (session.status?.statuses[repository]?.branch ?? "HEAD") : base
            return "Files, going from \(baseName) to \(BranchAction.short(other))"
        case .workingTree(let revision):
            return "Files, going from \(BranchAction.short(revision)) to yours"
        }
    }

    private func commitSection(_ title: String, _ commits: [CommitSummary], empty: String) -> some View {
        Section("\(title) · \(commits.count)\(commits.count == RefComparison.commitLimit ? "+" : "")") {
            if commits.isEmpty { Text(empty).font(.callout).foregroundStyle(.secondary) }
            ForEach(commits) { commit in
                VStack(alignment: .leading, spacing: 1) {
                    Text(commit.subject).lineLimit(1)
                    Text("\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .contextMenu { Button("Copy Hash") { Pasteboard.copy(commit.hash) } }
                .selectionDisabled()
            }
        }
    }

    @ViewBuilder
    private func diff(_ comparison: RefComparison) -> some View {
        if let index = selectedFile, index < comparison.files.count {
            DiffTableView(rows: CommitDetailView.rows(comparison.files[index]), documentID: "compare/\(index)",
                          fileName: comparison.files[index].newPath ?? comparison.files[index].oldPath, sideBySide: sideBySide) { _, _ in }
        } else {
            Text(comparison.files.isEmpty ? "The files are the same." : "Select a file")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
