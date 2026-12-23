# Gemini Merge Hook

The Gemini CLI is no longer a supported agent. The executable hook at
`~/.local/lib/dotfiles/merge-hooks.d/gemini.sh` only removes the AgentGuard hooks
that earlier versions merged into `~/.gemini/settings.json`, and the receipt for
that merge. It leaves every other setting and file in `~/.gemini` alone.

This directory takes no settings layers. It goes away together with the hook
once every host has run it.
