# Development capability tests

The top-level executable suites in the parent directory exercise only behavior
owned by `dotfiles-dev`. Shared support lives in this directory because the
capability repository is tested without assembling the base or editor source
trees.

`surfaces-test` and `editor-surfaces-test` send the same samples, which Checkrun
owns, through the edit hooks, the commit gate, and Neovim, and compare each with
`checkrun`. The second one needs the installed Neovim plugins and is skipped
elsewhere, also in CI.

`nvim-navigation-test` clicks and presses F12 and `gd` in the installed Neovim, in small
made-up projects of every language, and looks where the cursor ends. The projects are in
`navigation-cases.lua`. A project whose language server is not installed is skipped and
named, so elsewhere, also in CI, this suite proves nothing.
