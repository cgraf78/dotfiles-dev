-- Pyright gives completion, documentation and definitions in Python files.

local M = {}

-- To see Pyright's messages about types again, set this to "standard".
local type_checking = "off"

-- Our scripts add a folder to `sys.path` when they run, which Pyright does not
-- follow: `lib` of a project, or a folder below the library of the dotfiles. A
-- dotfiles script that is opened through its link in $HOME belongs to no
-- project, but its library is linked there, too.
local function import_paths(root)
  local paths = {}
  local function add(...)
    local dir = vim.fs.joinpath(...)
    if vim.uv.fs_stat(dir) then
      paths[#paths + 1] = dir
      return dir
    end
  end

  local library
  if root then
    add(root, "lib")
    library = add(root, "home/.local/lib/dotfiles")
  else
    library = add(vim.env.HOME, ".local/lib/dotfiles")
  end
  if library then
    for name, kind in vim.fs.dir(library) do
      if kind == "directory" then
        add(library, name)
      end
    end
  end
  return paths
end

--- LSP configuration of Pyright. For a project with a `pyrightconfig.json`,
--- Pyright takes its own type checking mode, also where that file names none.
---
--- @return table config
function M.config()
  return {
    -- When it is asked for its messages while it still reads a project, Pyright
    -- can answer that there are none, and Neovim keeps that. Without this
    -- capability it sends them when they are complete.
    capabilities = { textDocument = { diagnostic = vim.NIL } },
    settings = {
      python = {
        analysis = {
          typeCheckingMode = type_checking,
          diagnosticSeverityOverrides = {
            reportMissingImports = "error",
            -- A message about types that "off" leaves on.
            reportInvalidTypeForm = type_checking == "off" and "none" or nil,
          },
        },
      },
    },
    before_init = function(_, config)
      config.settings.python.analysis.extraPaths = import_paths(config.root_dir)
    end,
  }
end

return M
