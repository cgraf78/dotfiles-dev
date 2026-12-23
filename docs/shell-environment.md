# Development environment

Ordered files under `home/.config/shell/env.d/` provide development-only
environment variables. None of them is a credential: programs read the stored
GitHub token from the user-owned `~/.config/gh/github-pat` when they run.

Older versions exported the token under three names: `GH_TOKEN`,
`GITHUB_PERSONAL_ACCESS_TOKEN` and `CODEX_GITHUB_PERSONAL_ACCESS_TOKEN`. A shell
that inherits all three with one value, from an agent or a tmux server started
back then, unsets them. Any other combination is a caller's choice and stays.
