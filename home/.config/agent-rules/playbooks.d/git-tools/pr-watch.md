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
  head changes. After a push from elsewhere, to a fork, or without updating
  a local tracking ref, match each `pr=` line's 12-character `head=` against the
  commit you pushed.
- Choose the first supported way to wait.
  1. Use native background execution that delivers completion to the agent.
     Run `git pr-watch --wait <pr>...` by itself. In Claude Code, set Bash's
     `run_in_background: true` so the turn stays available while checks run.
  2. If the runtime lacks native completion delivery, use
     `watch_pull_requests` when the optional `pr_watch` MCP server is available. This
     overlay registers it with Codex. Pass the absolute `worktree` path and
     1–20 explicit PR numbers from that repository in `pull_requests`.
     Optional `timeout_seconds` accepts 1–21600. Keep the turn open while
     the tool waits for the terminal result.
  3. If neither path is available or the host needs the shell path, run
     `git pr-watch --wait <pr>...` by itself in a shell session. Use the
     runtime's longest supported empty wait to collect the terminal result
     with as few calls as possible.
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
  - `3`: GitHub could not be read. Retry the targets in `next:`, or the
    original targets when none are printed.
  - `2`: usage, authentication, or environment; fix the cause, then rerun.
- When a retry is appropriate, use the same transport. The printed
  `next:` line gives the shell command and lists just the PRs to pass as
  `pull_requests` to the MCP tool.
