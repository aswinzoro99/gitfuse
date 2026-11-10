import AppKit
import GitFuseCore
import SwiftUI

/// Board 9b: settings that only affect this project. Saved as you change them.
struct ProjectSettingsSheet: View {
    @Bindable var session: ProjectSession
    let close: () -> Void
    @State private var staleUndoPoints: [String: [String]]?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Project Settings").font(.title3.weight(.semibold))
                Text("Only affects \(session.name)").foregroundStyle(.secondary)
            }
            GroupBox {
                HStack {
                    Text(session.root.path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([session.root]) }
                }
                .padding(4)
            } label: {
                Text("Location")
            }
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    let submodules = session.graph?.depthFirst.filter { !$0.isRoot } ?? []
                    if submodules.isEmpty {
                        Text("No submodules.").foregroundStyle(.secondary)
                    }
                    ForEach(submodules, id: \.path) { node in
                        let parentLeftOut = node.parentPath.map { session.settings.isLeftAlone($0) } ?? false
                        Toggle(isOn: included(node.path)) {
                            HStack {
                                Text(node.path).font(.callout.monospaced())
                                if !node.isInitialized { Text("not initialized").font(.subheadline).foregroundStyle(.secondary) }
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(parentLeftOut)
                        .padding(.leading, CGFloat(max(node.depth - 1, 0)) * 16)
                    }
                    Text("Unchecked submodules are shown but left alone: no fetch, pull, commit or push (nested ones too).")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(4)
                .frame(maxWidth: .infinity, alignment: .leading)
            } label: {
                Text("Submodules GitFuse works on")
            }
            GroupBox {
                Form {
                    Picker("Auto-fetch", selection: $session.settings.autoFetchMinutes) {
                        Text("Like the app (Settings)").tag(Int?.none)
                        Text("Off for this project").tag(Int?.some(0))
                        ForEach([5, 15, 30, 60], id: \.self) { Text("Every \($0) minutes").tag(Int?.some($0)) }
                    }
                    Picker("Warn before pushing files over", selection: $session.settings.largeFileWarningMB) {
                        Text("5 MB (default)").tag(Int?.none)
                        ForEach([1, 10, 25, 50], id: \.self) { Text("\($0) MB").tag(Int?.some($0)) }
                    }
                    Text("Files over 100 MB always block a push: most remotes reject them.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    TextField("After versions change, run", text: afterUpdateCommand, prompt: Text("Nothing"))
                        .font(.callout.monospaced())
                    Text("The last step of Pull, Sync and Update when repositories moved to other commits, run in \(session.name) "
                         + "with your login shell's PATH (no shell, so no pipes or &&). You can turn it off for one run in its plan. Empty = nothing.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(4)
            } label: {
                Text("Sync")
            }
            GroupBox {
                Form {
                    Toggle("Prefill may send code to Gemini", isOn: Binding {
                        session.settings.prefillSendsCode ?? true
                    } set: {
                        session.settings.prefillSendsCode = $0 ? nil : false
                    })
                    Text("Off: Prefill sends only the changed files' names and line counts, the branch and commit messages. "
                         + "Turn it off for code that mustn't leave your company. Other Gemini features never send code.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                .padding(4)
            } label: {
                Text("Gemini")
            }
            GroupBox {
                HStack {
                    let count = staleUndoPoints?.values.reduce(0) { $0 + $1.count } ?? 0
                    Text(staleUndoPoints == nil ? "Checking…"
                         : count == 0 ? "GitFuse keeps the newest \(UndoPlanner.kept) per repository. Nothing older to remove."
                         : "\(count) undo point\(count == 1 ? " is" : "s are") older than the newest \(UndoPlanner.kept) in \(staleUndoPoints!.count == 1 ? "a repository" : "\(staleUndoPoints!.count) repositories").")
                        .font(.callout)
                    Spacer()
                    Button("Remove Old…") {
                        guard let stale = staleUndoPoints else { return }
                        let model = ActionPlan(plan: UndoPlanner.cleanUpPlan(stale, root: session.root, rootName: session.name),
                                               summary: "Deletes old refs under refs/gitfuse/snapshots/. Branches and commits you can see aren't touched.",
                                               session: session)
                        model.isUndo = true
                        close()
                        Task {
                            try? await Task.sleep(for: .milliseconds(300))
                            session.actionPlan = model
                        }
                    }
                    .disabled((staleUndoPoints?.isEmpty ?? true))
                }
                .padding(4)
            } label: {
                Text("Undo points")
            }
            HStack {
                Text("Saved in ~/Library/Application Support/GitFuse/projects/. GitFuse never writes settings into your repo.")
                    .font(.subheadline).foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            guard let runner = session.appModelRunner else { return }
            staleUndoPoints = await UndoPlanner.staleSnapshots(session.graph?.initialized.map(\.path) ?? [], root: session.root, runner: runner,
                                                               action: ActionContext(.background("Count undo points"), recorder: session.log))
        }
    }

    /// The set command, or the project's default (`flutter pub get` in a Flutter project) until one is set.
    private var afterUpdateCommand: Binding<String> {
        Binding {
            session.settings.afterUpdateCommand ?? session.settings.afterUpdateTool(projectRoot: session.root)?.commandLine ?? ""
        } set: { text in
            session.settings.afterUpdateCommand = text.trimmingCharacters(in: .whitespaces)
        }
    }

    private func included(_ path: String) -> Binding<Bool> {
        Binding {
            !session.settings.isLeftAlone(path)
        } set: { include in
            if include { session.settings.leftAlone.remove(path) } else { session.settings.leftAlone.insert(path) }
        }
    }
}
