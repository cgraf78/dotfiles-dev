# Superpowers Merge Hook

This directory declares dotfiles' `superpowers` activation policy. It has no
declarative source fragments: every `dot update` asks the tracked
`superpowers-sync` provider to reconcile the shdeps-managed `obra/superpowers`
checkout with Muse and Pi. The other agents load the upstream plugin instead.

The ownership boundary is intentionally narrow:

- `superpowers-sync` owns skill enumeration, the `superpowers-` prefix, the
  generated copy, Muse's store writes, Pi's links, and cleanup;
- dotfiles owns the `obra/superpowers` dependency declaration and activation
  timing; and
- the upstream superpowers shdeps hook runs the same provider after checkout
  changes, while this merge hook also catches drift and agents that came or
  went since the last upstream update.

The generated copy is `~/.local/share/dotfiles/superpowers-skills`. Each skill
there has the prefix in its name, working paths to the other skills, and a note
that the rules in `AGENTS.md` come first. Two skills say so again at the question
that rules often settle: how finished work ends, and whether to use a worktree.
Do not edit the copy. Pi gets links to it in `~/.pi/agent/skills`; anything else
there is left alone, also a skill of your own that has the prefix.

The executable merge adapter lives at
`~/.local/lib/dotfiles/merge-hooks.d/superpowers.sh`. It deliberately contains
no sync fallback: if a partial install or isolated merge-hook run lacks the
provider, it is a no-op.
