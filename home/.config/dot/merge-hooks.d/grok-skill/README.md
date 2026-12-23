# Grok Skill Merge Hook

`hive-memory-attach/SKILL.md` tells Grok to use `hm context` and
`hm search` instead of its native memory. It lives here rather than below
`~/.grok`, so that a host without Grok gets no `~/.grok` directory.

The hook at `~/.local/lib/dotfiles/merge-hooks.d/grok-skill.sh` asks the shared
agent table whether Grok is on this host (base `agent-rules/README.md`, "Agent
Presence"):

- present: link the skill to `~/.grok/skills/hive-memory-attach/SKILL.md`;
- gone for two updates in a row: remove that link, and the directories above it
  that are empty then; and
- unsure: change nothing.

A `SKILL.md` that is not our link belongs to the user. It is never replaced or
removed.
