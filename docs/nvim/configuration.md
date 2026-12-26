# Development Neovim configuration

This overlay contributes language, LSP, DAP, formatting, linting, Git, and
repository-development settings. It is additive to the editor overlay and does
not replace editor navigation, presentation, or session behavior.

## Python types

Pyright gives completion, documentation and definitions, and reports imports that
it cannot find. Its messages about types are off, because nearly all of them are
about code that works. To see them again, set `type_checking` to `"standard"` in
`home/.config/nvim/lua/config/pyright.lua`. A project with settings of its own,
in `pyrightconfig.json` or under `[tool.pyright]`, follows those.
