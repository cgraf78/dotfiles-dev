# Pi

The `pi` merge hook installs AgentGuard's extension for the
[Pi coding agent](https://github.com/earendil-works/pi). It resolves
`share/agentguard/integrations/pi/agentguard.js` through shdeps and copies those
bytes to `~/.pi/agent/extensions/dotfiles-agentguard.js`.

AgentGuard owns the adapter and its behavior, including what it does not cover:
read `share/agentguard/integrations/pi/README.md` there. Do not edit the
installed copy or keep one in dotfiles.

It also adds two entries to Pi's own `~/.pi/agent/keybindings.json`; see
[Keys](#keys).

## Ownership

- The first line, `// agentguard-managed:pi-extension`, marks a copy that this
  hook may replace. Any other file or link at that path is yours: the hook warns
  and leaves it, and Pi then runs without the guard.
- When AgentGuard is not available, the hook fails and keeps the last copy.
- Leaving the dev profile removes a marked copy, and the two key entries where
  they still have the hook's values.

## Loading

Pi reads its extension directory at startup and at `/reload`; no settings entry
is needed. A running session keeps the version it loaded.

A file that exists is not always a file that Pi loads. `dot doctor` warns when

- the directory has an `index.ts` or `index.js`, or a `package.json` that names
  other extensions, because Pi then loads only those;
- a `.gitignore`, `.ignore`, or `.fdignore` in the directory ignores more than
  `node_modules`;
- an `extensions` entry in `~/.pi/agent/settings.json` excludes the guard. An
  entry for another extension, as `pi config` writes it, is fine;
- `PI_CODING_AGENT_DIR` moves Pi to another directory;
- Pi is older than 1.2.0, the first version with the events the guard needs.

## Keys

`~/.pi/agent/keybindings.json` gets these entries:

- `app.session.deleteNoninvasive`: no key. By default, Ctrl-Backspace in the
  session list with an empty search asks to delete the selected session. Letters
  typed at that question are ignored, so Enter after a search deletes it. Ctrl-D
  still deletes a session, after the same question.
- `tui.editor.deleteWordBackward`: Pi's defaults and Ctrl-Backspace. It then
  deletes a word in the prompt and in the search of the session list.

Your own entries stay, also a different value for one of these two: to undo one,
give it the value you want instead of deleting it. A link, an unreadable file,
and a file that is not one JSON object are left as they are; the hook names the
file and fails. A running Pi takes new keys
at `/reload`.

## Starting Pi

In an interactive shell `pi` is a function that runs `pi-guarded`. It loads the
guard by name, so from Pi 1.2.0 on nothing in the list above can hide it, and does
not start Pi when the file is missing or with `--no-extensions`. Commands that
start no agent, such as `pi update`, run without it.

A guard loaded by name comes before every other extension. If an extension
changes a tool call after the guard has judged it, the guard refuses that call.

It does not cover a Pi that starts without that function: from a script, an
editor, or a program that embeds Pi, or as `command pi`. Such a Pi loads the
installed file by itself, under the conditions above, and with `--no-extensions`
it has no guard.

Pi's rules file, `~/.pi/agent/AGENTS.md`, comes from the shared agent-rule merge
in the base repository.
