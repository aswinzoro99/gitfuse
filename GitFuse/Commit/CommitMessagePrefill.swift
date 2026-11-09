import Foundation
import GitFuseCore

/// "Prefill" in the commit box (and Project › Prefill Commit Message): writes a starting message for the checked
/// changes into "What did you change?", for the owner to edit before committing.
///
/// Placeholder: the action is in place (button, menu item, enabled state); what it writes isn't decided yet.
/// To implement, fill in `prefillCommitMessage()`:
/// - input: `commitCandidates` (the repositories with checked changes) and their staged changes / pointer moves;
/// - output: set `commitMessage` (only when the box is empty, or ask before replacing what the owner typed);
/// - it must only read (no git command that changes anything), and anything it runs goes through `GitRunner` so it
///   shows in the Command log like everything else.
extension ProjectSession {
    /// Whether Prefill has something to work from: at least one repository with checked changes.
    var canPrefillCommitMessage: Bool { !commitCandidates.isEmpty }

    func prefillCommitMessage() {
        // TODO: write a message from the checked changes (see above).
        showCommitBoxNote("Prefill isn't built yet: the message stays as it is.")
    }

    /// A short note under the commit box, cleared after a few seconds.
    func showCommitBoxNote(_ note: String) {
        commitBoxNote = note
        Task {
            try? await Task.sleep(for: .seconds(4))
            if commitBoxNote == note { commitBoxNote = nil }
        }
    }
}
