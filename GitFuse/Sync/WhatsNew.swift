import GitFuseCore
import SwiftUI

/// "What's New": after a fetch, the commits teammates pushed that this Mac hasn't pulled yet, across the parent and
/// every submodule, each with its files and diff, and an optional summary from Gemini (commit messages only).
/// Read-only: nothing changes until the owner pulls.
extension ProjectSession {
    /// Repositories whose branch is behind its upstream, as of the last fetch (left-alone ones out).
    var incomingSummary: [(repository: String, upstream: String, count: Int)] {
        guard let snapshot = status else { return [] }
        let settings = settings
        return IncomingLoader.behind(snapshot) { settings.isLeftAlone($0) }
    }

    /// What the banner shows; "Not Now" hides it until this changes (a new fetch brings more).
    var incomingKey: String { incomingSummary.map { "\($0.repository)@\($0.count)" }.joined(separator: ",") }

    func displayName(_ repository: String) -> String { repository.isEmpty ? name : repository }
}

/// Above the changes list, after a fetch brought commits: how many, where, and the way to look at them.
struct WhatsNewBanner: View {
    @Bindable var session: ProjectSession

    var body: some View {
        let incoming = session.incomingSummary
        if !incoming.isEmpty, session.incomingKey != session.dismissedIncoming {
            let total = incoming.map(\.count).reduce(0, +)
            let shown = incoming.prefix(4).map { "\(session.displayName($0.repository)) ↓\($0.count)" }
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .font(.title3)
                        .foregroundStyle(.blue)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(total == 1 ? "1 new commit on the remote" : "\(total) new commits on the remote").fontWeight(.semibold)
                        Text("Fetched, not pulled yet: " + (shown + (incoming.count > 4 ? ["\(incoming.count - 4) more"] : []))
                            .joined(separator: " · "))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button("Not Now") { session.dismissedIncoming = session.incomingKey }
                        .help("Hide this until more commits arrive")
                    Button("What's New…") { session.showsWhatsNew = true }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.blue.opacity(0.06))
                Divider()
            }
            .accessibilityElement(children: .contain)
        }
    }
}

struct WhatsNewSheet: View {
    let session: ProjectSession
    let close: () -> Void
    @State private var incoming: [IncomingCommits]?
    @State private var selection: CommitKey?

    private struct CommitKey: Hashable {
        var repository: String
        var hash: String
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let incoming {
                if incoming.isEmpty {
                    ContentUnavailableView("You're up to date", systemImage: "checkmark.circle",
                                           description: Text("Nothing fetched is waiting to be pulled. Fetch to check the remote again."))
                } else {
                    HStack(spacing: 0) {
                        list(incoming).frame(width: 380)
                        Divider()
                        detail(incoming)
                    }
                }
            } else {
                ProgressView("Reading the fetched commits…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 1100, height: 700)
        .task { await load() }
    }

    private var header: some View {
        let total = incoming?.map(\.total).reduce(0, +) ?? 0
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.down.circle")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.blue)
                .frame(width: 38, height: 38)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.blue.opacity(0.14)))
            VStack(alignment: .leading, spacing: 3) {
                Text("What's new on the remote").font(.title3.weight(.semibold))
                Text(incoming == nil ? "Fetched commits this Mac doesn't have yet."
                     : "\(total) commit\(total == 1 ? "" : "s") in \(incoming?.count ?? 0) repo\(incoming?.count == 1 ? "" : "s") "
                        + "were fetched but not pulled. Nothing changes until you pull.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let incoming, !incoming.isEmpty {
                SummarizeButton(groups: incoming.map {
                    CommitDigestGroup(name: session.displayName($0.repository), note: "from \($0.upstream)", commits: $0.commits,
                                      total: $0.total)
                })
            }
        }
        .padding(18)
    }

    private func list(_ incoming: [IncomingCommits]) -> some View {
        List(selection: $selection) {
            ForEach(incoming) { repo in
                Section {
                    ForEach(repo.commits) { commit in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(commit.subject).lineLimit(2)
                            Text("\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(.relative(presentation: .named)))")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .tag(CommitKey(repository: repo.repository, hash: commit.hash))
                    }
                    if repo.total > repo.commits.count {
                        Text("and \(repo.total - repo.commits.count) older").font(.subheadline).foregroundStyle(.secondary)
                            .selectionDisabled()
                    }
                } header: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(session.displayName(repo.repository)).font(.headline).foregroundStyle(.primary)
                        Text("↓\(repo.total) from \(repo.upstream)").font(.subheadline).foregroundStyle(.secondary)
                    }
                    .textCase(nil)
                    .padding(.top, 6)
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func detail(_ incoming: [IncomingCommits]) -> some View {
        if let selection, let repo = incoming.first(where: { $0.repository == selection.repository }),
           let commit = repo.commits.first(where: { $0.hash == selection.hash }) {
            CommitDetailView(session: session, repository: repo.repository, commit: HistoryCommit(commit))
                .id(selection)
        } else {
            Text("Select a commit to see what it changes.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let fetched = session.status?.lastFetched[""] {
                Text("Fetched \(Format.lastOpened(fetched))").font(.callout).foregroundStyle(.secondary)
            }
            Button("Fetch Again") {
                Task {
                    await session.fetchAll()
                    await load()
                }
            }
            .disabled(session.isFetching)
            Spacer()
            Button("Done", action: close).keyboardShortcut(.cancelAction)
            Button("Pull All…") {
                close()
                session.beginSync(.pull, scope: .some(nil))
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(incoming?.isEmpty != false || session.syncFlow != nil)
            .help("Opens Pull with its checks and plan card; nothing runs until you press Run")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func load() async {
        guard let runner = session.appModelRunner, let snapshot = session.status else { return }
        let settings = session.settings
        let loaded = await IncomingLoader.load(snapshot, root: session.root, runner: runner, skipping: { settings.isLeftAlone($0) },
                                               action: ActionContext(.background("Read what's new on the remote"), recorder: session.log))
        incoming = loaded
        if selection == nil || !loaded.contains(where: { $0.repository == selection?.repository }),
           let first = loaded.first, let commit = first.commits.first {
            selection = CommitKey(repository: first.repository, hash: commit.hash)
        }
    }
}
