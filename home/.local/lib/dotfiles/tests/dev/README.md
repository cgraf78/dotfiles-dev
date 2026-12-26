# Development capability tests

The top-level executable suites in the parent directory exercise only behavior
owned by `dotfiles-dev`. Shared support lives in this directory because the
capability repository is tested without assembling the base or editor source
trees.

`surfaces-test` and `editor-surfaces-test` send the same samples, which Checkrun
owns, through the edit hooks, the commit gate, and Neovim, and compare each with
`checkrun`. The second one needs the installed Neovim plugins and is skipped
elsewhere, also in CI.
