import Foundation
import GitFuseCore
import Observation

/// One open project: what GitFuse knows about it and its command log.
@MainActor @Observable
final class ProjectSession: Identifiable {
    enum State {
        case opening
        case ready(RepoAssessment)
        case failed(RepoOpenError)
    }

    let id: ProjectID
    let ref: ProjectRef
    let name: String
    let root: URL
    let log: CommandLog
    let logModel: CommandLogModel
    private(set) var state: State = .opening
    @ObservationIgnored private var pending: AppModel.PendingOpen?

    init(ref: ProjectRef, paths: AppPaths, pending: AppModel.PendingOpen?) {
        id = ref.id
        self.ref = ref
        root = URL(filePath: ref.path, directoryHint: .isDirectory)
        name = root.lastPathComponent
        log = CommandLog(scope: .project(ref.id), paths: paths)
        logModel = CommandLogModel(log: log, rootLabel: root.lastPathComponent)
        self.pending = pending
    }

    var assessment: RepoAssessment? {
        if case .ready(let assessment) = state { assessment } else { nil }
    }

    /// Loads the log, then uses the open flow's assessment, or re-checks the folder (a restored window).
    func start(appModel: AppModel) {
        Task {
            await log.load()
            if let pending {
                self.pending = nil
                await log.add(contentsOf: pending.records)
                state = .ready(pending.assessment)
                return
            }
            await reassess(appModel: appModel, action: .background("Restore project"))
        }
    }

    func reassess(appModel: AppModel, action: ActionInfo = ActionInfo(title: "Refresh project")) async {
        guard let runner = await appModel.waitForRunner() else { return }
        let result = await RepoOpener(runner: runner).assess(root, action: ActionContext(action, recorder: log))
        switch result {
        case .success(let assessment):
            state = .ready(assessment)
            appModel.updateRecent(id, head: assessment.head, submodules: assessment.submodules)
        case .failure(let error):
            state = .failed(error)
        }
    }

    func close() {
        logModel.stop()
    }
}
