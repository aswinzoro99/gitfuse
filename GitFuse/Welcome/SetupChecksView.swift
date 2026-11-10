import GitFuseCore
import SwiftUI

/// The setup checks card (board 9d, without the GitHub row): git, commit identity, SSH key, git-lfs.
struct SetupChecksList: View {
    @Environment(AppModel.self) private var appModel

    var body: some View {
        VStack(spacing: 0) {
            gitRow
            Divider()
            identityRow
            Divider()
            sshRow
            Divider()
            lfsRow
        }
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator))
    }

    private var report: SetupReport? { appModel.setupReport }
    private var checking: Bool { report == nil && appModel.isCheckingSetup }

    @ViewBuilder
    private var gitRow: some View {
        switch appModel.gitState {
        case .locating:
            CheckRow(state: .checking, title: "Git", detail: "Looking for git…")
        case .ready(let runner):
            let installation = runner.installation
            let version = installation.versionText.replacing("git version ", with: "")
            CheckRow(state: .ok, title: "Git found",
                     detail: "git \(version) · \(FilePaths.abbreviatingHome(installation.executable.path))")
        case .failed(let error):
            VStack(alignment: .leading) {
                GitProblemView(error: error)
            }
            .padding(12)
        }
    }

    @ViewBuilder
    private var identityRow: some View {
        if let identity = report?.identity {
            CheckRow(
                state: identity.isComplete ? .ok : .attention,
                title: "Your commit identity",
                detail: identity.isComplete
                    ? "user.name and user.email are set globally"
                    : "Not set globally. It may be set per repository; GitFuse checks again when you commit."
            ) {
                IdentityDetailsButton(identity: identity)
            }
        } else {
            CheckRow(state: checking ? .checking : .info, title: "Your commit identity", detail: checking ? "Checking…" : "Not checked yet")
        }
    }

    @ViewBuilder
    private var sshRow: some View {
        if let ssh = report?.ssh {
            if let key = ssh.keyFiles.first {
                let agent = switch ssh.agent {
                case .keysLoaded: "loaded in ssh-agent"
                case .noKeysLoaded: "not loaded in ssh-agent yet (macOS loads it on first use)"
                case .notRunning: "no ssh-agent running"
                case .unknown: "ssh-agent state unknown"
                }
                let others = ssh.keyFiles.count > 1 ? " (+\(ssh.keyFiles.count - 1) more)" : ""
                CheckRow(state: .ok, title: "SSH key", detail: "\(key)\(others) · \(agent)")
            } else {
                CheckRow(state: .info, title: "SSH key", detail: "No key pair in ~/.ssh. Fine if your remotes use HTTPS.")
            }
        } else {
            CheckRow(state: checking ? .checking : .info, title: "SSH key", detail: checking ? "Checking…" : "Not checked yet")
        }
    }

    @ViewBuilder
    private var lfsRow: some View {
        switch report?.lfs {
        case .installed(let version)?:
            CheckRow(state: .ok, title: "git-lfs · optional", detail: version)
        case .notInstalled?:
            CheckRow(state: .info, title: "git-lfs · optional",
                     detail: "Not installed. Only needed if a repository uses Git LFS.")
        case nil:
            CheckRow(state: checking ? .checking : .info, title: "git-lfs · optional", detail: checking ? "Checking…" : "Not checked yet")
        }
    }
}

struct CheckRow<Accessory: View>: View {
    enum State {
        case ok, attention, problem, info, checking
    }

    var state: State
    var title: String
    var detail: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).fontWeight(.semibold)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .ok: Image(systemName: "checkmark.circle").foregroundStyle(.green).accessibilityLabel("OK")
        case .attention: Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).accessibilityLabel("Needs attention")
        case .problem: Image(systemName: "xmark.octagon").foregroundStyle(.red).accessibilityLabel("Problem")
        case .info: Image(systemName: "circle").foregroundStyle(.secondary).accessibilityLabel("Optional")
        case .checking: ProgressView().controlSize(.small)
        }
    }
}

extension CheckRow where Accessory == EmptyView {
    init(state: State, title: String, detail: String) {
        self.init(state: state, title: title, detail: detail) { EmptyView() }
    }
}

/// "View": the identity values, the commands that read them, and how to set them.
private struct IdentityDetailsButton: View {
    let identity: IdentityCheck
    @State private var isPresented = false

    var body: some View {
        Button("View") { isPresented.toggle() }
            .controlSize(.small)
            .popover(isPresented: $isPresented, arrowEdge: .trailing) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Global commit identity").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow {
                            Text("user.name").font(.callout.monospaced()).foregroundStyle(.secondary)
                            Text(identity.name ?? "not set").foregroundStyle(identity.name == nil ? .orange : .primary)
                        }
                        GridRow {
                            Text("user.email").font(.callout.monospaced()).foregroundStyle(.secondary)
                            Text(identity.email ?? "not set").foregroundStyle(identity.email == nil ? .orange : .primary)
                        }
                    }
                    Text("Read with `git config --global --get user.name` and `… user.email`. GitFuse never changes your git settings.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !identity.isComplete {
                        Text("To set them, run in Terminal:").font(.callout)
                        let commands = [
                            identity.name == nil ? "git config --global user.name 'Your Name'" : nil,
                            identity.email == nil ? "git config --global user.email 'you@example.com'" : nil,
                        ].compactMap { $0 }.joined(separator: "\n")
                        Text(commands)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
                        Button("Copy Commands") { Pasteboard.copy(commands) }
                            .controlSize(.small)
                    }
                }
                .padding(16)
                .frame(width: 380)
            }
    }
}

/// The setup checks as a sheet, from the projects home.
struct SetupChecksSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Setup checks").font(.title3.weight(.bold))
            Text("Read-only checks of this Mac. Each command appears in Window › App Command Log.")
                .font(.callout)
                .foregroundStyle(.secondary)
            SetupChecksList()
            HStack {
                Button("Show App Command Log") { appModel.showAppLog() }
                Spacer()
                Button("Check Again") { appModel.runSetupChecks() }
                    .disabled(appModel.isCheckingSetup)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 520)
        .onAppear {
            if appModel.setupReport == nil { appModel.runSetupChecks() }
        }
    }
}
