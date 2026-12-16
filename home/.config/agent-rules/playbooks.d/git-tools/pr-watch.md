# git-tools Pull Request Watching

<!-- agent-rule-id: dev-git-tools-pr-watch -->
<!-- agent-rule-trigger: Monitoring a GitHub pull request's checks to green -->

`git pr-watch` judges each pull request on its current head: the newest run of
each workflow, only finished runs counted green, failures confirmed against
automatic re-runs, plus merge conflicts and auto-merge. It is this host's
watcher for the base playbook's "Monitor checks to green" step. Where GitHub
is reachable only through a host wrapper, follow the on-demand playbook that
names that wrapper first; it says how to run this watcher, if at all.

- Start a watch after creating a pull request, after every push, and after
  enabling auto-merge. Use the clone or linked worktree you pushed from so
  the watcher can wait for GitHub to see that push. It also follows subsequent
  changes to the head. Before relying on exit 0 after a push, verify each
  `pr=` line's 12-character `head=` prefix against the expected commit.
- Use `watch_pull_requests` from the `pr_watch` MCP server when available.
  This overlay registers it with Codex. Pass the absolute `worktree` path and
  1–20 explicit PR numbers from that repository in `pull_requests`. An
  optional `timeout_seconds` between 1 and 21600 bounds the watch. The call
  stays pending and returns its result to the active turn when the watcher
  exits. Keep that turn open through completion.
- Use `git pr-watch --wait <pr>...` when the MCP tool is unavailable or
  the host requires the shell path. Prefer native background execution that
  delivers completion. If the runtime only returns a shell session ID, keep
  the turn open and collect its terminal result using the runtime's wait
  mechanism. Run the command by itself so the runtime reports the watcher's
  exit status and preserves its full report.
- Act on the watcher's exit status. For MCP, read `exit_code`, the per-PR
  status lines in `pr_statuses`, and any follow-up details in `output`.
  A tool error means the result could not be obtained. In the shell, use
  the terminal exit status and report. The report's
  `result: <status> reason=<word> prs=<list>` line restates the outcome.
  - `0`: every pull request is done: checks green, no CI, or merged once
    auto-merge is on. Read each `pr=` line's `reason`: `review-required` or
    `changes-requested` means green checks still waiting on review, and
    `no-ci` means the repository runs no CI, so `git pr-land` may land it:
    report it under the base no-checks rule (local tests are the only
    verification), never as green.
  - `1`: one needs action, and the whole watch ends. `check` lines name
    failing checks and each `run:` line is a command that prints a failed
    job's full log, also while the rest of its workflow run is still going.
    Read the log before deciding a failure is a flake; rerun a job only when
    the log shows an infrastructure flake. A conflict, a closed pull
    request, falling behind, or auto-merge turned off is reported the same
    way. Fix, push, and watch again.
  - `8`: still pending at its time cap, or stalled. Each `action:` line names
    what a stalled pull request waits on (a review, a maintainer's approval, a
    check that never reported); report that instead of restarting the watch.
  - `3`: GitHub could not be read; rerun the printed `next:` line, or the
    original command when none is printed.
  - `2`: usage, authentication, or environment; fix the cause, then rerun.
- When a retry is appropriate, use the same transport. The printed
  `next:` line gives the shell command and lists just the PRs to pass as
  `pull_requests` to the MCP tool.
