--# selene: allow(undefined_variable)

-- Finds the shell libraries that VS Code does not index for HOME.
--
-- Its language server takes one fixed pattern and stops after 500 files, so the
-- pattern is a list written by hand. A library that moves, or a new folder of
-- them, would drop out of it without a word.
--
-- A shell file can build the path of a library in many ways. So this does not
-- read the commands that load one, but looks for the names of all libraries in
-- each file that has such a command.

local M = {}

local extensions = { sh = true, bash = true, zsh = true, inc = true, command = true }

local function lines_of(file)
  local ok, lines = pcall(vim.fn.readfile, file)
  return ok and lines or {}
end

local function is_shell(file)
  if extensions[vim.fn.fnamemodify(file, ":e")] then
    return true
  end
  local first = lines_of(file)[1] or ""
  return first:match("^#!.*sh%f[%W]") ~= nil or first:match("^# shellcheck shell=") ~= nil
end

local function defines_functions(file)
  for _, line in ipairs(lines_of(file)) do
    if line:match("^%s*[%a_][%w_]*%s*%(%)%s*{") or line:match("^%s*function%s+[%a_][%w_]*") then
      return true
    end
  end
  return false
end

-- Whether the pattern of the language server matches a HOME-relative path. It is a
-- list in braces, whose entries use `*`, `**/` and one group of file extensions.
local function indexed_by(glob)
  local patterns = {}
  for _, entry in ipairs(vim.split(assert(glob:match("^{(.*)}$")), ",", { plain = true })) do
    local ends = { "" }
    local group = entry:match("@%((.-)%)$")
    if group then
      ends = vim.split(group, "|", { plain = true })
      entry = entry:gsub("@%(.-%)$", "")
    end
    for _, ending in ipairs(ends) do
      local pattern = vim.pesc(entry .. ending)
      pattern = pattern:gsub("%%%*%%%*/", "\0"):gsub("%%%*", "[^/]*"):gsub("%z", ".-")
      patterns[#patterns + 1] = "^" .. pattern .. "$"
    end
  end
  return function(path)
    for _, pattern in ipairs(patterns) do
      if path:match(pattern) then
        return true
      end
    end
    return false
  end
end

-- The ends of the library paths that a file names, as Lua patterns. None for a file
-- that loads nothing.
local function named_by(file)
  local loads, found = false, {}
  for _, line in ipairs(lines_of(file)) do
    if not line:match("^%s*#") then
      loads = loads or (" " .. line):match("[%s;&|{(!](%.)%s+[%$\"'~/%w]") ~= nil
      loads = loads or line:match("%f[%w_]source%s+[%$\"'~/%w]") ~= nil
      -- `$folder/` can be any folder.
      line = line:gsub("%$[%a_][%w_]*/", "/")
      for path, extension in line:gmatch("([%w_./*-]+)%.(%a+)%f[^%w_]") do
        if extensions[extension] then
          -- What comes before `..` is a folder that only the shell knows, and a dash
          -- in front belongs to `${name:-path}`.
          path = ("/" .. path:gsub("^%-+", "") .. "." .. extension)
            :gsub("^.*/%.%./", "/")
            :gsub("^.*//", "/")
          found[vim.pesc(path):gsub("%%%*", "[^/]*") .. "$"] = true
        end
      end
    end
  end
  return loads and vim.tbl_keys(found) or {}
end

--- Libraries with functions that a startup file, another indexed file or a command in
--- ~/.local/bin loads, and that are not indexed, each as "library (from file)", sorted.
--- What a library loads itself is not asked for.
---
--- @param home string
--- @param glob string `bashIde.globPattern` of the HOME workspace.
--- @param files string[] All files of the dotfiles, relative to HOME.
--- @return string[] missing
--- @return integer count How many libraries are loaded.
function M.unlisted(home, glob, files)
  local is_indexed = indexed_by(glob)
  local readers, libraries = {}, {}
  for _, file in ipairs(files) do
    -- Tests have helpers of their own beside them, and name many files.
    if
      not file:match("/tests?/")
      and vim.fn.filereadable(home .. "/" .. file) == 1
      and is_shell(home .. "/" .. file)
    then
      if
        vim.fs.dirname(file) == ".local/bin"
        or (is_indexed(file) and not vim.startswith(file, ".local/lib/"))
      then
        readers[#readers + 1] = file
      end
      if extensions[vim.fn.fnamemodify(file, ":e")] and defines_functions(home .. "/" .. file) then
        libraries[#libraries + 1] = file
      end
    end
  end

  local missing, loaded = {}, {}
  for _, reader in ipairs(readers) do
    for _, name in ipairs(named_by(home .. "/" .. reader)) do
      local candidates, covered = {}, false
      for _, library in ipairs(libraries) do
        if library ~= reader and ("/" .. library):match(name) then
          candidates[#candidates + 1] = library
          covered = covered or is_indexed(library)
        end
      end
      for _, library in ipairs(candidates) do
        loaded[library] = true
        if not covered then
          missing[library] = missing[library] or reader
        end
      end
    end
  end

  local result = {}
  for library, reader in pairs(missing) do
    result[#result + 1] = ("%s (from %s)"):format(library, reader)
  end
  table.sort(result)
  return result, vim.tbl_count(loaded)
end

--- The files of the installed dotfiles, relative to HOME: those of the base repository
--- and of the named overlays.
function M.installed_files(home, overlays)
  local files = {}
  local function add(args, prefix)
    local list = vim.fn.systemlist(vim.list_extend({ "git", "-C" }, args))
    assert(vim.v.shell_error == 0, "cannot list the files of the dotfiles: " .. (list[1] or ""))
    for _, file in ipairs(list) do
      if vim.startswith(file, prefix) then
        files[#files + 1] = file:sub(#prefix + 1)
      end
    end
  end
  if vim.fn.isdirectory(home .. "/.dotfiles") == 1 then
    add({ home, "--git-dir=" .. home .. "/.dotfiles", "--work-tree=" .. home, "ls-files" }, "")
  else
    -- A home that is an ordinary clone.
    add({ home, "ls-files" }, "")
  end
  for _, name in ipairs(overlays) do
    local overlay = home .. "/.dotfiles-" .. name
    if vim.fn.isdirectory(overlay .. "/home") == 1 then
      add({ overlay, "ls-files", "home" }, "home/")
    end
  end
  table.sort(files)
  return files
end

return M
