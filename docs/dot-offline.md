# Updating hosts without internet

`dot-offline` updates the dotfiles and their programs on hosts that you reach
over ssh but that cannot reach GitHub. This machine downloads and checks
everything, copies it over, and the host's own `dot update` installs it.

```sh
dot-offline            # every host of your list, one after the other
dot-offline box attic  # these hosts; anything that ssh accepts
dot-offline -n box     # show what would happen, change nothing on the host
```

The last lines say how each host ended up:

```text
box: updated; waiting: tmux, yamllint
attic: nothing to do
```

`waiting` names programs that stay as they are for now, for example a package
that needs the host's package manager, or tmux while its server runs. The text
above says why for each.

## Your list of hosts

`~/.config/dot-offline/hosts` holds one host per line. What follows the name is
a note to yourself; it is shown, and the host is updated only after you said
yes.

```text
# comment
box
attic   Check for running jobs first.
```

A host that you name on the command line gets its note from the list, also under
another name that your ssh config or the host itself knows.

## What a host needs

- Linux on x86_64 or aarch64, Bash 4.4, Git 2.31, coreutils, procps, util-linux
  (the tools of BusyBox are not enough)
- these dotfiles, installed with `dot init`, and shdeps as a release
- the same overlays as this machine; one that is active there and missing here
  is named, and the host is left alone

Uncommitted changes, commits of its own, another branch or an unfinished merge
on the host are never touched. They are named, and the host is left alone.

## What is sent

- Commits of the base repository and the active overlays, as Git bundles.
- The newest release of each program that the host has or that the new
  configuration brings. Each file must have the SHA-256 that GitHub publishes.
  Releases of `cgraf78/*` also need the signed statement of their build. A program
  without such a proof is not sent and keeps its version.
- Of tmux, Herdr and Neovim the one version that the dotfiles name, with the
  checksum that stands beside it. It replaces a newer one too.
- Commits of programs that are Git checkouts.

Downloads stay in `~/.cache/dot-offline` until no run has used them for 30 days,
so the next host needs none. A release that had no effect twice is not sent
again; the next one is. Any other program that is newer there stays.

eza can come from the newest release too, but through a hook that installs it only
where it is missing. A working one is not sent again and keeps its version, as with
`dot update` on a host with internet.

An editor that is open keeps its version of Neovim. The new one takes over in the
first update that finds no editor open; run `dot-offline` once more for that.

## Running sessions

With a tmux or Herdr server of yours on the host, the command shows what runs in
it and asks. The answer is no unless you type `y`, and without a terminal the
host is left alone.

The servers are never restarted, reloaded or replaced, and the new configuration
is not loaded into them. Programs that nothing declares any more are not
removed. The other programs, their libraries and the shell files are replaced:
what a job has open stays as it is, and what it starts or reads later is new.

A login needs the shell files, and Git replaces each one by deleting it and
writing it again. An `autossh` link that reconnects in just that moment can fail
with status 126 or 127, and then gives up. A tmux session goes on, and
`ds --mux tmux --target SESSION HOST` opens it again.

## On the host

1. The files arrive in `~/.cache/dot-offline/run.<id>` and are checked against
   one checksum that comes with the login itself.
2. The new dot starts from there and must accept `~/.dotfiles`. Until then
   nothing has changed.
3. The new shdeps installs itself, then the new dot runs `dot update`. Git and
   shdeps read from the files instead of GitHub. Each program is replaced in one
   step, and an old one stays when the new one does not start.
4. `dot doctor`, new login shells, commits, versions, servers and panes are
   checked.

The update does not depend on the connection. If that ends, the update goes on,
except on a host that ends all programs at logout; the command says when a host
does. The next `dot-offline` shows how the update ended and does what is left.
The same holds after a full disk or a power failure. After problems the next run
is always a complete one, also when an update of the host itself was killed and
left a command at its old version. The log of the last run and its result are in
`~/.local/state/dot-offline`.

## Repairs

dot refuses every command when `~/.dotfiles` was replaced since `dot init`. The
command then names one of two options and what it does:

- `--adopt` moves dot's record of the old client aside and lets dot adopt the
  one that is there.
- `--reinit` moves the leftover of a failed `dot init` aside.

What is moved stays in `~/.local/state/dot-offline`, and goes back when dot does
not accept the result.

## Exit status

| Status | Meaning |
| --- | --- |
| 0 | every host is up to date, or a dry run found nothing in its way |
| 1 | a host failed |
| 2 | wrong usage |
| 3 | a host was left alone, by a safety check or by your answer |

## Implementation

`home/.local/lib/dotfiles/dot-offline/` has two halves. `dot_offline/` is Python
and runs here; `plan.py` holds the decisions, without any access to the outside.
`host/` is Bash and runs there, because a host may have no Python. `look.sh` only
reads, `apply.sh` is the update.
