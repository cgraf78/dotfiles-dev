# Git

The Git merge hook keeps `~/.config/git/config` in Git's effective global
configuration stack. Git normally discovers the XDG config directly, but some
hosts with an existing `~/.gitconfig` omit it. On those hosts, the hook adds one
portable include while preserving every host-specific setting already present.

Where `~/.gitconfig` does not exist, the hook creates it with only a comment.
Keep the line that says so: it tells the hook to add no include.
Git then writes `git config --global` settings, also those of tools such as
`git lfs install`, to that local file. Without it Git writes them through the
`~/.config/git/config` link into the overlay checkout. A file created this way
gets no include, because Git reads the XDG file beside it. The hook
never replaces an existing `~/.gitconfig` or a link, and the file stays when a
machine leaves the `dev` profile. `dot doctor` warns when the checkout's copy of
`~/.config/git/config` has local changes.
