# Development commands

Executable files below `home/.local/bin/` are development-facing launchers.
Reusable implementation remains in each provider repository; this overlay owns
only activation and user-environment policy.

## `dot-offline`

Updates the dotfiles and their programs on hosts that you reach over ssh but
that cannot reach GitHub. See [dot-offline.md](dot-offline.md).

```sh
dot-offline            # every host of ~/.config/dot-offline/hosts
dot-offline -n box     # show what would happen on one host
```

## `gh-ci-status`

Summarizes CI for every repository an owner has on GitHub: each default
branch's latest check rollup, the latest scheduled run of each active workflow
on that branch, and every open pull request's rollup, draft, and auto-merge
state. Repositories are discovered live on every run, so new
repositories appear without configuration.

```sh
gh-ci-status                 # authenticated gh user, all repositories
gh-ci-status --failing       # only failing, pending, or advisory items
gh-ci-status --watch         # poll until nothing is pending (30 min cap)
gh-ci-status --owner my-org  # another user or organization
gh-ci-status --porcelain     # key=value summary plus tab-separated records
gh-ci-status --no-scheduled  # skip scheduled runs and missing-rollup recovery
```

Only repositories the owner owns are listed; archived repositories and forks
are skipped unless `--include-archived` or `--include-forks` is given.
When GitHub reports no check rollup for a default-branch commit, the normal
view reads classic branch protection's required check runs and commit statuses
on that commit. It reports a pass only when each required context has a passing
result from the configured GitHub App; unrelated checks cannot make the branch
green. A protected branch with unavailable required-check metadata stays
unknown. The same row distinguishes no active workflows from missing required
checks. A head that has CI configured but no result of its own, such as the
squash merge an automation's `GITHUB_TOKEN` auto-merge makes (GitHub starts
no workflows for it), takes the rollup of the pull request it came from,
shown as `main@6dd54ca (via PR #193)` and in porcelain as a `credit` record
after the repository record. That requires the pull request to be merged into
the default branch with the head as its merge commit, and its final head
commit to have the same tree, so its CI tested exactly the merged content. An
`EXPECTED` rollup, a required check that never reported, is not credited. The
lookup is one small GraphQL query per such head; if it fails, the head keeps
its own result, or under `--watch` its earlier credit for the same commit.
`--no-scheduled` retains the faster rollup-only view. Repositories without a
current CI result report `none` and never fail the run. Each repository's
oldest 30 open pull requests are checked. A longer queue prints a warning and
makes the overall state `unknown`, because a pull request that was not read may
be failing.

Scheduled runs catch nightly failures that a later push would otherwise hide,
since a push moves the default branch past the commit the nightly ran on.
Failing, running, or stale scheduled runs are listed under their repository;
runs from workflows that somebody disabled, older than 45 days, or
cancelled/skipped are ignored. A cancelled run does not hide the result of the
run before it. A run waiting on an approval counts as failing because it needs a
person. A workflow whose newest scheduled result is older than `--stale-days`
(default: 10) fails as stale, also when GitHub disabled it for inactivity, so a
schedule that suddenly stops cannot keep reporting its last pass as ok; workflows that run less often need
a higher value, and 45 or higher disables stale detection.

A successful scheduled workflow can opt in to a yellow dashboard advisory
by uploading an Actions artifact named `ci-advisory-v1` containing
`advisories.txt` (one plain-text message per line, up to 4 KiB total).
Reading a published advisory uses Python 3 from the dev overlay.
Use artifact overwrite and an empty file for a clean result if the same
workflow run can be retried, so a retry can clear a previous message.

The advisory links to its workflow run and does not affect the pass count or
exit code. The newest scheduled result replaces the previous one, so a clean
run clears the warning. A newer successful `workflow_dispatch` run of the
same workflow also replaces the scheduled advisory, in either direction,
when it ran on the default branch at the current head or at an ancestor no
advisory input (workflow code, `development.lock`, a `*.patch` file, or
`build.lock`'s patch inventory) changed since; anything ambiguous keeps the
scheduled advisory, so a manual dispatch after a fix clears the warning without
waiting for the next schedule. Ordinary GitHub annotations do not become
advisories.
Porcelain prints `advisory<TAB>warning<TAB>repo<TAB>workflow<TAB>message<TAB>url`.

When GitHub does not answer for some repository, for example because of a rate
limit, the overall state is `unknown` unless something else failed: the summary
says so, `--failing` keeps the repository visible, and porcelain counts such
repositories in `head_errors` (branch checks) and `sched_errors` (scheduled
runs). `--watch` asks them once more before it ends. A lasting refusal, such as
a token that may not read a repository's Actions, only leaves a warning, and a
failed lookup of the pull request behind a merge never fails a run.

Exit status is 0 when nothing failed (checks still running are not failures),
1 on any failure or a state of `unknown`, 2 on a usage or local environment
error, and 8 when `--watch` times out with checks still pending.

This command is self-contained rather than a launcher: it is one script with
no provider of its own. Extract it to a provider repository if it grows an
independent lifecycle.
