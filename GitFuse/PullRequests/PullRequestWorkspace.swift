import AppKit
import GitFuseCore
import SwiftUI

/// The pull requests of the selected repository on GitHub (the parent for "All repos"): the list on the left, the
/// selected one's description, checks, commits and files on the right, with Checkout… (a plan of plain git) and
/// Open in Browser.
///
/// Everything is read through the owner's GitHub CLI (`gh pr list`, `gh pr view`), shown in the Command log. GitFuse
/// holds no GitHub login: Sign In runs `gh auth login` in the built-in terminal and gh keeps the login itself.
struct PullRequestWorkspace: View {
    @Bindable var session: ProjectSession
    @Environment(\.typeIntoTerminal) private var typeIntoTerminal
    @AppStorage("pullRequestFilter") private var filter = PullRequestFilter.open
    @State private var phase = Phase.loading
    @State private var source: Source?
    @State private var pullRequests: [PullRequest] = []
    @State private var selection: Int?
    @State private var reloadToken = 0
    @State private var isReloading = false
    /// The repository `pullRequests` and `source` belong to (the sidebar selection may already be another one).
    @State private var loadedRepository: String?
    @State private var recheck: Task<Void, Never>?

    struct Source: Equatable {
        var github: GitHubRepository
        var remote: String
    }

    enum Phase: Equatable {
        case loading
        case noRemote
        case notGitHub(remote: String, url: String)
        case ghMissing
        case signedOut
        case failed(String)
        case loaded
    }

    private struct LoadKey: Hashable {
        var repository: String
        var filter: PullRequestFilter
        var token: Int
    }

    private var isWaitingForGH: Bool { phase == .signedOut || phase == .ghMissing }

    /// The repository the sidebar selects; the parent for "All repos".
    private var repository: String { session.actionScope ?? "" }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                Divider()
                content
            }
            .frame(width: 360)
            .background(Color(nsColor: .controlBackgroundColor))
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
        }
        .task(id: LoadKey(repository: repository, filter: filter, token: reloadToken)) { await reload() }
        // Coming back from the browser after signing in (or from installing gh): look again.
        // gh may still be finishing (it polls GitHub every few seconds; brew may still be installing), so look a few times.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isWaitingForGH else { return }
            recheck?.cancel()
            recheck = Task {
                for delay in [0, 4, 8, 15] {
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, isWaitingForGH else { return }
                    reloadToken += 1
                }
            }
        }
        .onDisappear { recheck?.cancel() }
    }

    // MARK: Left

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Pull Requests").font(.headline)
                    Text(source?.github.slug ?? session.repositoryName(repository))
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if isReloading { ProgressView().controlSize(.small) }
                Button {
                    reloadToken += 1
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("Ask GitHub again (gh pr list)")
                .accessibilityLabel("Reload")
                Menu {
                    if let source, let url = URL(string: "https://github.com/\(source.github.slug)/pulls") {
                        Button("Open the List on GitHub") { NSWorkspace.shared.open(url) }
                    }
                    Button("Sign In to GitHub…") { signIn() }
                    Button("Sign Out of GitHub…") { typeIntoTerminal?(PullRequests.signOutCommand, repository) }
                        .help("Types \(PullRequests.signOutCommand) into the Terminal; press Return there to sign out")
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More: open on GitHub, sign in or out (runs gh in the Terminal)")
                .accessibilityLabel("More")
            }
            Picker("Show", selection: $filter) {
                ForEach(PullRequestFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .help("Open: every open pull request · Mine: the open ones you created · All: also merged and closed (newest \(PullRequests.listLimit))")
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .noRemote:
            message(symbol: "icloud.slash", title: "No remote",
                    text: "\(session.repositoryName(repository)) has no remote, so there's nowhere to ask for pull requests.")
        case .notGitHub(let remote, let url):
            message(symbol: "questionmark.circle", title: "Not on GitHub",
                    text: "GitFuse shows pull requests for repositories on github.com. \(remote) points to:", command: url)
        case .ghMissing:
            message(symbol: "shippingbox", title: "GitHub's command line tool is needed",
                    text: "GitFuse reads pull requests through **gh**, GitHub's own tool, so it never holds your GitHub login itself.",
                    command: PullRequests.installCommand) {
                if session.appModelRunner?.findTool("brew") != nil {
                    Button("Install in Terminal") { run(PullRequests.installCommand) }
                        .buttonStyle(.borderedProminent)
                        .help("Runs the command above in GitFuse's Terminal (Homebrew)")
                } else {
                    Button("Get gh…") { NSWorkspace.shared.open(URL(string: "https://cli.github.com")!) }
                        .help("Opens cli.github.com: Homebrew isn't installed, so install gh from there")
                }
                Button("Check Again") { reloadToken += 1 }
            }
        case .signedOut:
            message(symbol: "person.crop.circle.badge.questionmark", title: "Sign in to GitHub",
                    text: "The Terminal shows a one-time code and opens github.com. Enter the code there and approve; **gh** keeps the login in your Keychain. GitFuse never sees it.",
                    command: PullRequests.signInCommand) {
                Button("Sign In…") { signIn() }
                    .buttonStyle(.borderedProminent)
                    .help("Runs the command above in GitFuse's Terminal")
                Button("Check Again") { reloadToken += 1 }
            }
        case .failed(let text):
            message(symbol: "exclamationmark.triangle", title: source == nil ? "Couldn't read the remote" : "GitHub didn't answer",
                    text: source == nil ? "git said:" : "gh said:", command: text) {
                Button("Try Again") { reloadToken += 1 }
                Button("Sign In Again…") { signIn() }
                    .help("If your login expired: runs \(PullRequests.signInCommand) in GitFuse's Terminal")
            }
        case .loaded:
            if pullRequests.isEmpty {
                message(symbol: "checkmark.circle", title: emptyTitle,
                        text: filter == .all ? "This repository has no pull requests." : "Nothing is waiting here.")
            } else {
                list
            }
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .open: "No open pull requests"
        case .mine: "No open pull requests of yours"
        case .all: "No pull requests"
        }
    }

    private func message<Actions: View>(symbol: String, title: String, text: LocalizedStringKey, command: String? = nil,
                                        @ViewBuilder actions: () -> Actions = { EmptyView() }) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if let command, !command.isEmpty {
                Text(command)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(8)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary.opacity(0.5)))
            }
            HStack(spacing: 8) { actions() }
                .controlSize(.regular)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var list: some View {
        List(selection: $selection) {
            ForEach(pullRequests) { pullRequest in
                PullRequestRow(pullRequest: pullRequest)
                    .tag(pullRequest.number)
                    .contextMenu {
                        Button("Checkout…") { checkout(pullRequest) }
                            .disabled(pullRequest.state != .open)
                        if let url = pullRequest.url {
                            Button("Open in Browser") { NSWorkspace.shared.open(url) }
                            Button("Copy Link") { copy(url.absoluteString) }
                        }
                        Button("Copy Branch Name") { copy(pullRequest.headBranch) }
                    }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if pullRequests.count >= PullRequests.listLimit {
                Text("Showing the newest \(PullRequests.listLimit). The “…” menu opens the full list on GitHub.")
                    .font(.caption).foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
    }

    // MARK: Right

    @ViewBuilder
    private var detail: some View {
        if phase == .loaded, loadedRepository == repository, let source, let pullRequest = pullRequests.first(where: { $0.number == selection }) {
            PullRequestDetail(session: session, repository: repository, github: source.github, pullRequest: pullRequest,
                              isCurrent: session.status?.statuses[repository]?.branch == pullRequest.localBranch) {
                checkout(pullRequest)
            }
            // A new push to the pull request reads its commits and files again.
            .id("\(pullRequest.number)-\(pullRequest.updatedAt.timeIntervalSince1970)")
        } else {
            Text(phase == .loaded && !pullRequests.isEmpty ? "Select a pull request to see what it changes." : "")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Actions

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    /// Runs the command in a new tab of GitFuse's Terminal (the button said what it runs).
    private func run(_ command: String) {
        let folder = session.graph?.url(for: repository) ?? session.root
        session.terminals.run(command, in: folder, name: repository.isEmpty ? session.name : folder.lastPathComponent,
                              environment: session.terminalEnvironment)
        // Typing nothing shows the Terminal panel with that new tab.
        typeIntoTerminal?("", repository)
    }

    private func signIn() {
        run(PullRequests.signInCommand)
    }

    /// Opens the plan card: fetch the pull request's branch, then switch to it. Plain git, nothing forced.
    private func checkout(_ pullRequest: PullRequest) {
        guard let source, let runner = session.appModelRunner, loadedRepository == repository else { return }
        let repository = repository
        Task {
            let exists = await PullRequests.localBranchExists(
                pullRequest.localBranch, repository: repository, root: session.root, runner: runner,
                action: ActionContext(.background("Look for \(pullRequest.localBranch)"), recorder: session.log))
            let plan = PullRequests.checkoutPlan(
                pullRequest, remote: source.remote, currentBranch: session.status?.statuses[repository]?.branch,
                localBranchExists: exists, repository: repository, root: session.root)
            let summary = pullRequest.isFromFork
                ? "Gets “\(pullRequest.title)” from \(pullRequest.author)'s fork as the local branch \(pullRequest.localBranch) and switches to it."
                : "Gets \(pullRequest.headBranch) (“\(pullRequest.title)”) from \(source.remote) and switches to it."
            var notes = ["Only in \(session.repositoryName(repository)): other repositories stay where they are."]
            if session.status?.statuses[repository]?.branch == pullRequest.localBranch {
                notes.insert("You're already on \(pullRequest.localBranch): this only brings its new commits.", at: 0)
            }
            session.show(ActionPlan(plan: plan, summary: summary, notes: notes, session: session))
        }
    }

    // MARK: Loading

    private func reload() async {
        guard let runner = session.appModelRunner, session.graph != nil else { return }
        let repository = repository
        if loadedRepository != repository {
            // Another repository: nothing of the previous one may stay clickable while this one loads.
            loadedRepository = repository
            source = nil
            pullRequests = []
            selection = nil
            phase = .loading
        } else if phase != .loaded {
            phase = .loading
        }
        isReloading = true
        // A cancelled load was replaced by a newer one, which owns the spinner now.
        defer { if !Task.isCancelled { isReloading = false } }
        let found = await PullRequests.source(
            repository: repository, root: session.root, runner: runner,
            action: ActionContext(.background("Find \(session.repositoryName(repository))'s GitHub repository"), recorder: session.log))
        guard !Task.isCancelled else { return }
        switch found {
        case .unreadable(let text):
            source = nil
            phase = .failed(text)
        case .noRemote:
            source = nil
            phase = .noRemote
        case .notGitHub(let remote, let url):
            source = nil
            phase = .notGitHub(remote: remote, url: url)
        case .ghMissing(let github):
            source = Source(github: github, remote: "")
            phase = .ghMissing
        case .ready(let github, let remote):
            let next = Source(github: github, remote: remote)
            if source != next {
                source = next
                pullRequests = []
                phase = .loading
            }
            let result = await PullRequests.list(
                filter, in: github, directory: session.graph?.url(for: repository) ?? session.root,
                repositoryLabel: session.repositoryName(repository), runner: runner,
                action: ActionContext(ActionInfo(title: "Pull requests of \(github.slug)"), recorder: session.log))
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let list):
                pullRequests = list
                phase = .loaded
                if selection.map({ number in !list.contains { $0.number == number } }) ?? true { selection = list.first?.number }
            case .failure(.signedOut):
                pullRequests = []
                phase = .signedOut
            case .failure(.failed(let text)):
                pullRequests = []
                phase = .failed(text)
            }
        }
    }
}

// MARK: - Row

private struct PullRequestRow: View {
    let pullRequest: PullRequest

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            PullRequestStateIcon(pullRequest: pullRequest)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(pullRequest.title).lineLimit(2)
                Text("#\(pullRequest.number) · \(pullRequest.author) · \(pullRequest.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                HStack(spacing: 6) {
                    Text("\(pullRequest.headBranch) → \(pullRequest.baseBranch)")
                        .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    ChecksBadge(checks: pullRequest.checks, showsText: false)
                    ReviewBadge(pullRequest: pullRequest, compact: true)
                }
            }
        }
        .padding(.vertical, 2)
    }
}

/// Open (green), draft (gray), merged (purple) or closed (red), always with its own symbol and a tooltip.
private struct PullRequestStateIcon: View {
    let pullRequest: PullRequest

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(tint)
            .help(label)
            .accessibilityLabel(label)
    }

    private var symbol: String {
        switch pullRequest.state {
        case .merged: "arrow.triangle.merge"
        case .closed: "xmark.circle"
        case .open: pullRequest.isDraft ? "pencil.circle" : "arrow.triangle.pull"
        }
    }

    private var tint: Color {
        switch pullRequest.state {
        case .merged: .purple
        case .closed: .red
        case .open: pullRequest.isDraft ? .secondary : .green
        }
    }

    var label: String {
        switch pullRequest.state {
        case .merged: "Merged"
        case .closed: "Closed without merging"
        case .open: pullRequest.isDraft ? "Draft: not ready for review yet" : "Open"
        }
    }
}

private struct ChecksBadge: View {
    let checks: PullRequest.Checks
    var showsText = true

    var body: some View {
        if let symbol {
            HStack(spacing: 3) {
                Image(systemName: symbol).foregroundStyle(tint)
                if showsText { Text(label) }
            }
            .font(.caption)
            .help(label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
        }
    }

    private var symbol: String? {
        switch checks {
        case .none: nil
        case .pending: "clock"
        case .passing: "checkmark.circle.fill"
        case .failing: "xmark.circle.fill"
        }
    }

    private var tint: Color {
        switch checks {
        case .none: .secondary
        case .pending: .orange
        case .passing: .green
        case .failing: .red
        }
    }

    private var label: String {
        switch checks {
        case .none: "No checks"
        case .pending: "Checks running"
        case .passing: "Checks passed"
        case .failing: "Checks failed"
        }
    }
}

private struct ReviewBadge: View {
    let pullRequest: PullRequest
    var compact = false

    var body: some View {
        if pullRequest.state == .open, let review = pullRequest.review {
            let (text, tint): (String, Color) = switch review {
            case .approved: ("Approved", .green)
            case .changesRequested: ("Changes requested", .red)
            case .required: (compact ? "Needs review" : "Review needed", .orange)
            }
            Chip(text: text, tint: tint)
        }
    }
}

// MARK: - Detail

private struct PullRequestDetail: View {
    let session: ProjectSession
    let repository: String
    let github: GitHubRepository
    let pullRequest: PullRequest
    let isCurrent: Bool
    let checkout: () -> Void
    @State private var details: PullRequestDetails?
    @State private var failure: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    summary
                    if let details {
                        description(details)
                        if !details.checks.isEmpty { checks(details) }
                        commits(details)
                        files(details)
                    } else if let failure {
                        Text("GitFuse couldn't read the details. gh said: \(failure)")
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else {
                        ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .task {
            guard let runner = session.appModelRunner else { return }
            let result = await PullRequests.details(
                of: pullRequest.number, in: github, directory: session.graph?.url(for: repository) ?? session.root,
                repositoryLabel: session.repositoryName(repository), runner: runner,
                action: ActionContext(ActionInfo(title: "Show pull request #\(pullRequest.number)"), recorder: session.log))
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let value): details = value
            case .failure(.signedOut): failure = "you're signed out."
            case .failure(.failed(let text)): failure = text
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            PullRequestStateIcon(pullRequest: pullRequest).font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(pullRequest.title).font(.headline).lineLimit(2).textSelection(.enabled)
                Text("#\(pullRequest.number) by \(pullRequest.author) · updated \(pullRequest.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            if let url = pullRequest.url {
                Button("Open in Browser") { NSWorkspace.shared.open(url) }
                    .help(url.absoluteString)
            }
            Button(isCurrent ? "Get New Commits…" : "Checkout…", action: checkout)
                .buttonStyle(.borderedProminent)
                .disabled(pullRequest.state != .open)
                .help(checkoutHelp)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var checkoutHelp: String {
        guard pullRequest.state == .open else { return "Only open pull requests can be checked out here." }
        return isCurrent
            ? "You're on \(pullRequest.localBranch). Fetches and fast-forwards it; shows the commands first."
            : "Fetch this pull request and switch to \(pullRequest.localBranch) in \(session.repositoryName(repository)). Shows the commands first."
    }

    private var summary: some View {
        FlowLayout(spacing: 6) {
            Chip(text: stateLabel, tint: stateTint)
            Chip(text: "\(pullRequest.headBranch) → \(pullRequest.baseBranch)", monospaced: true)
            if pullRequest.isFromFork { Chip(text: "from a fork") }
            if isCurrent { Chip(text: "checked out", tint: .accentColor) }
            ReviewBadge(pullRequest: pullRequest)
            ChecksBadge(checks: pullRequest.checks)
                .padding(.vertical, 2)
        }
    }

    private var stateLabel: String {
        switch pullRequest.state {
        case .merged: "Merged"
        case .closed: "Closed"
        case .open: pullRequest.isDraft ? "Draft" : "Open"
        }
    }

    private var stateTint: Color {
        switch pullRequest.state {
        case .merged: .purple
        case .closed: .red
        case .open: pullRequest.isDraft ? .secondary : .green
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private func description(_ details: PullRequestDetails) -> some View {
        section("Description") {
            let body = details.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if body.isEmpty {
                Text("No description.").foregroundStyle(.tertiary)
            } else {
                Text(Self.markdown(body))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Bold, italics, code and links; line breaks as written. Anything it can't read shows as plain text.
    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    private func checks(_ details: PullRequestDetails) -> some View {
        section("Checks") {
            ForEach(details.checks) { check in
                HStack(spacing: 6) {
                    ChecksBadge(checks: check.state, showsText: false)
                    Text(check.name).lineLimit(1)
                    Text(Self.word(check.state)).foregroundStyle(.secondary)
                }
                .font(.callout)
            }
        }
    }

    static func word(_ state: PullRequest.Checks) -> String {
        switch state {
        case .none: ""
        case .pending: "running"
        case .passing: "passed"
        case .failing: "failed"
        }
    }

    private func commits(_ details: PullRequestDetails) -> some View {
        section(details.commits.count == 1 ? "1 commit" : "\(details.commits.count) commits") {
            ForEach(details.commits) { commit in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(commit.hash.prefix(7)).font(.callout.monospaced()).foregroundStyle(.secondary)
                    Text(commit.subject).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(commit.author).foregroundStyle(.secondary).lineLimit(1)
                }
                .font(.callout)
                .textSelection(.enabled)
            }
        }
    }

    private func files(_ details: PullRequestDetails) -> some View {
        section("\(details.files.count == 1 ? "1 file" : "\(details.files.count) files") · +\(details.additions) −\(details.deletions)") {
            ForEach(details.files) { file in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(file.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("+\(file.additions)").foregroundStyle(.green)
                    Text("−\(file.deletions)").foregroundStyle(.red)
                }
                .font(.callout.monospacedDigit())
                .textSelection(.enabled)
            }
            if details.files.count >= 100 {
                Text("GitHub lists the first 100 files here. Open in Browser shows all of them.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
