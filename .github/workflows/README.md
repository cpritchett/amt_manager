# GitHub Actions

- [Platform builds, artifact checks and release tags](../../docs/releases.md)
- [Handbook previews and GitHub Pages setup](../../docs/publishing.md)

## Triage and repository health

The issue chooser offers a bug report, feature request and hardware report. Blank issues remain available. Share sensitive security evidence only through a private channel.

**Label pull requests** runs every two hours in the upstream repository. To apply labels sooner, run it from the Actions tab on `main`. Each run checks all open PRs targeting `main`, including PRs from forks. This also catches changes after a missed run. It works with `pull_request_target` disabled.

The labeler reads the base branch rules and changed file names through the GitHub API. It adds area labels and marks dependency changes and documentation-only PRs. It leaves existing labels alone, including manual labels such as `bug` and `enhancement`. If the scope changes, remove stale labels before generating release notes.

The labeler needs PR write access to apply labels and issue write access to create missing labels. Keep this job isolated. Never check out a contributor branch, run contributor code or download build artifacts in this workflow. After merging, check a documentation-only PR and a mixed PR from a fork. Verify that neither run checks out code.

[OpenSSF Scorecard](https://github.com/ossf/scorecard-action) runs on the upstream default branch on Thursdays at 06:27 UTC and when its workflow changes on `main`. Use **Actions → OpenSSF Scorecard** to review the job summary and download the 30-day JSON artifact. Compare changes with the previous report. Investigate low scores individually. A negative score means the check was unavailable. The read-only token may limit branch protection details.

The manual trigger is experimental in Scorecard. Forks skip analysis. No external publishing, badge, personal access token or permission to write security events is configured. Like other Actions artifacts in this public repository, the report may be downloaded by signed-in visitors.
