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

-- The folders with the packages of an environment. Pyright itself follows the `.pth` files
-- in them. `vim.fn.glob` would run what stands between backticks in the name of a folder.
local function package_paths(environment)
  local paths, seen = {}, {}
  for _, library in ipairs({ "lib", "lib64" }) do
    for name in vim.fs.dir(vim.fs.joinpath(environment, library)) do
      local site = vim.fs.joinpath(environment, library, name, "site-packages")
      -- One of the two libraries is often a link to the other.
      local real = vim.startswith(name, "python3") and vim.uv.fs_realpath(site)
      if real and not seen[real] then
        seen[real] = true
        paths[#paths + 1] = site
      end
    end
  end
  return paths
end

-- Whether the project's own settings for Pyright name an environment.
local function names_environment(root)
  for file, setting in pairs({
    ["pyrightconfig.json"] = '"venv"%s*:',
    -- Also indented, quoted, dotted or in an inline table.
    ["pyproject.toml"] = '[{,.\n][ \t]*"?venv"?[ \t]*=',
  }) do
    local path = vim.fs.joinpath(root, file)
    local stat = vim.uv.fs_stat(path)
    if stat and stat.type == "file" then
      local input = io.open(path, "rb")
      -- With a limit: some files of the system never end.
      local text = input and input:read(1024 * 1024) or ""
      if input then
        input:close()
      end
      if ("\n" .. text):find(setting) then
        return true
      end
    end
  end
  return false
end

-- The packages of the project's own environment. An activated environment is the first
-- Python on PATH, which Pyright asks by itself.
--
-- Pyright could ask the Python of the project, too, and would run it as soon as a file
-- opens. In a repository of somebody else, that can be any program, so only list folders.
local function environment_paths(root)
  if not root or vim.env.VIRTUAL_ENV or vim.env.CONDA_PREFIX or names_environment(root) then
    return {}
  end
  -- A member of a workspace uses the environment of the repository above it.
  local top = vim.fs.root(root, ".git") or root
  local dir = root
  while true do
    for _, name in ipairs({ ".venv", "venv" }) do
      local environment = vim.fs.joinpath(dir, name)
      if vim.uv.fs_stat(environment .. "/pyvenv.cfg") then
        return package_paths(environment)
      end
    end
    if dir == top or dir == vim.fs.dirname(dir) then
      return {}
    end
    dir = vim.fs.dirname(dir)
  end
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
      local python = config.settings.python
      local paths = import_paths(config.root_dir)
      -- Somebody has chosen another environment, as `:VenvSelect` does.
      if not python.pythonPath then
        vim.list_extend(paths, environment_paths(config.root_dir))
      end
      python.analysis.extraPaths = paths
    end,
  }
end

return M
