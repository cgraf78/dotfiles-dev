-- Go to definition as the user does it, in their own Neovim setup.
--
-- Runs in a plain Neovim (`nvim -l navigation.lua TASK`), which starts the real one in a
-- terminal. Keys go through that terminal. A click goes into Neovim's own input, because
-- only there the place can be looked up and clicked in one step; so the test looks also
-- whether Neovim takes the mouse from a terminal. TASK is a JSON file:
--   editor         command of the real Neovim, as a list
--   cases          files with tables of projects
--   share, shares  go through every project whose number leaves `share` when divided
--   coverage       true to check also that the tables have every server that is turned on
--   root           folder to write the projects into
--   socket         start of a path for sockets, which must be short
--   out            file for the results
--
-- Writes one line per check into `out`: "ok", "fail" or "skip", a tab, and what it was.

local task = vim.json.decode(table.concat(vim.fn.readfile(arg[1]), "\n"))
local projects = {}
-- Programs that are optional, if a table says so. Any other missing one is a fault then.
local absent
for _, file in ipairs(task.cases) do
  local more = dofile(file)
  vim.list_extend(projects, more)
  if more.absent then
    absent = vim.list_extend(absent or {}, more.absent)
  end
end

vim.o.columns, vim.o.lines = 160, 50
-- How long a server may need for its first answer, and an answer after that.
local first_answer, later_answer = 40000, 10000

-- Each result is written at once: they count also when the time for all runs out.
local results = assert(io.open(task.out, "w"))
results:setvbuf("line")
local function report(status, what)
  -- What is broken everywhere must not use up the time for the other checks.
  if status == "fail" then
    first_answer, later_answer = 15000, 2000
  end
  results:write(status, "\t", (what:gsub("[\t\n]", " ")), "\n")
end

-- The child ------------------------------------------------------------------

local Editor = {}
local opened = 0
Editor.__index = Editor

-- `programs` is a folder with programs to use before all others.
function Editor.open(file, directory, read_only, programs)
  local self = setmetatable({}, Editor)
  opened = opened + 1
  local socket = task.socket .. "." .. opened
  local command = vim.deepcopy(task.editor)
  if read_only then
    command[#command + 1] = "-R"
  end
  vim.list_extend(command, { "--listen", socket, file })
  -- In a terminal buffer, which answers what Neovim asks a terminal.
  vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true))
  self.terminal = vim.fn.jobstart(command, {
    term = true,
    cwd = directory,
    env = programs and { PATH = programs .. ":" .. vim.env.PATH } or nil,
  })
  assert(self.terminal > 0, "Neovim does not start")
  self.job = assert(
    Editor.wait(20000, function()
      local ok, channel = pcall(vim.fn.sockconnect, "pipe", socket, { rpc = true })
      return ok and channel > 0 and channel
    end),
    "Neovim does not answer"
  )
  return self
end

-- Run Lua in the child. It must not wait for a key there.
function Editor:lua(code, ...)
  local answer = vim.rpcrequest(self.job, "nvim_exec_lua", code, { ... })
  if answer ~= vim.NIL then
    return answer
  end
end

-- What the terminal sends for keys and the mouse.
function Editor:send(bytes)
  vim.fn.chansend(self.terminal, bytes)
end

function Editor:close()
  vim.fn.jobstop(self.terminal)
  vim.fn.jobwait({ self.terminal }, 5000)
end

-- Poll until `condition` gives something. Returns nil after `limit` milliseconds.
function Editor.wait(limit, condition)
  local result
  vim.wait(limit, function()
    result = condition()
    return result ~= nil and result ~= false
  end, 20)
  return result
end

-- Where the cursor is, once the editor waits for a key.
function Editor:place()
  if vim.rpcrequest(self.job, "nvim_get_mode").blocking then
    return nil
  end
  return self:lua([[
    local name = vim.api.nvim_buf_get_name(0)
    return {
      file = vim.uv.fs_realpath(name) or name,
      line = vim.fn.line("."),
      text = vim.api.nvim_get_current_line(),
      window = vim.api.nvim_win_get_config(0).relative,
      type = vim.bo.filetype,
    }
  ]])
end

-- Go to a place without any of the keys that are tested.
function Editor:put(file, line, column)
  self:lua(
    [[
      local file, line, column = ...
      for _, window in ipairs(vim.api.nvim_list_wins()) do
        -- Closing one can close another.
        local valid = vim.api.nvim_win_is_valid(window)
        if valid and vim.api.nvim_win_get_config(window).relative ~= "" then
          pcall(vim.api.nvim_win_close, window, true)
        end
      end
      vim.cmd("stopinsert | silent! cclose | silent! only")
      if vim.notify ~= _G.navigation_notify then
        local notify = vim.notify
        _G.navigation_notify = function(text, ...)
          _G.navigation_said = text
          return notify(text, ...)
        end
        vim.notify = _G.navigation_notify
      end
      _G.navigation_said = nil
      -- Opening it again would take the language server off for a moment.
      if vim.api.nvim_buf_get_name(0) ~= file then
        vim.cmd("buffer " .. vim.fn.bufadd(file))
        vim.bo.buflisted = true
      end
      vim.api.nvim_win_set_cursor(0, { line, column - 1 })
      vim.cmd("normal! zz")
      vim.cmd("redraw")
    ]],
    file,
    line,
    column
  )
end

local keys = {
  click = function(editor, line, column)
    -- From another place, but in the same line: a message about the line of the cursor
    -- opens a window below it, which would get a click on the next line.
    editor:lua("vim.api.nvim_win_set_cursor(0, { ..., 0 })", line)
    -- Two clicks at one place within this time are a double click.
    vim.wait(editor:lua("return vim.o.mousetime") + 50)
    -- Look up the place and click it in one step: a server can add text to the line at any
    -- time, such as the names of parameters, and that moves what stands behind it.
    editor:lua(
      [[
        vim.cmd("redraw")
        assert(vim.o.mouse:find("[an]"), "Neovim does not take the mouse from the terminal")
        local place = vim.fn.screenpos(0, ...)
        assert(place.row > 0, "the clicked line is not on the screen")
        for _, action in ipairs({ "press", "release" }) do
          vim.api.nvim_input_mouse("left", action, "C", 0, place.row - 1, place.col - 1)
        end
      ]],
      line,
      column
    )
  end,
  F12 = function(editor)
    editor:send("\27[24~")
  end,
  gd = function(editor)
    editor:send("gd")
  end,
}

-- The projects ----------------------------------------------------------------

local function write(name, project)
  local root = vim.fs.joinpath(task.root, (name:gsub("%W+", "-")))
  for file, text in pairs(project.files) do
    local path = vim.fs.joinpath(root, file)
    vim.fn.mkdir(vim.fs.dirname(path), "p")
    local output = assert(io.open(path, "wb"))
    output:write((text:gsub("@ROOT@", root)))
    output:close()
  end
  if not project.no_repository then
    vim.fn.mkdir(root .. "/.git/objects", "p")
    vim.fn.mkdir(root .. "/.git/refs", "p")
    vim.fn.writefile({ "ref: refs/heads/main" }, root .. "/.git/HEAD")
  end
  return assert(vim.uv.fs_realpath(root))
end

-- Put `program` into a folder so that it starts only once the file `go` is there. Returns the
-- folder, and `go`.
local function hold(name, program)
  -- The setup starts a script for node in its own way, so it has to see that one.
  local first = vim.fn.readfile(vim.fn.exepath(program), "", 1)[1] or ""
  program = first:find("^#!.*node") and "node" or program
  local folder = vim.fs.joinpath(task.root, (name:gsub("%W+", "-")) .. ".held")
  local held, go = vim.fs.joinpath(folder, program), vim.fs.joinpath(folder, "go")
  vim.fn.mkdir(folder, "p")
  vim.fn.writefile({
    "#!/bin/sh",
    ("until [ -e '%s' ]; do sleep 0.1; done"):format(go),
    ("exec '%s' \"$@\""):format(vim.fn.exepath(program)),
  }, held)
  vim.fn.setfperm(held, "rwx------")
  return folder, go
end

-- `text` is a part of a line with the clicked place between « and ».
local function find(path, text, nth_line)
  local before, place, after = text:match("^(.-)«(.-)»(.*)$")
  local plain = before .. place .. after
  for number, line in ipairs(vim.fn.readfile(path)) do
    local start = line:find(plain, 1, true)
    if start and (not nth_line or nth_line == number) then
      return number, start + #before
    end
  end
  error(("%s has no line with %s"):format(path, plain))
end

local function matches(root, targets, place)
  for _, target in ipairs(place and targets or {}) do
    local outside = target.file:find("^%*?/")
    local path = outside and target.file or vim.fs.joinpath(root, target.file)
    local pattern = vim.glob.to_lpeg((path:gsub("^%*/", "**/")))
    if pattern:match(place.file) and place.text:find(target.text or "", 1, true) then
      return true
    end
  end
  return false
end

local function arrived(editor, root, case)
  local place = editor:place()
  if case.list then
    -- In Insert mode it is ready for the user.
    local mode = vim.rpcrequest(editor.job, "nvim_get_mode").mode
    return place and place.type == "TelescopePrompt" and mode == "i", place
  elseif case.nothing then
    return place and editor:lua("return _G.navigation_said") == "No locations found", place
  end
  return matches(root, case.to, place), place
end

-- Press a key once, and wait for the right place.
local function try(editor, root, case, key, limit)
  local file = vim.fs.joinpath(root, case.file)
  local line, column = find(file, case.at, case.nth_line)
  editor:put(file, line, column)
  -- It leaves Insert mode, of a picker for example, only after that.
  Editor.wait(limit, function()
    return vim.rpcrequest(editor.job, "nvim_get_mode").mode == "n"
  end)
  keys[key](editor, line, column)
  local last
  return Editor.wait(limit, function()
    local right
    right, last = arrived(editor, root, case)
    return right
  end),
    last
end

local function report_try(project, case, key, right, last)
  local what = ("%s, %s: %s"):format(project.name, case.kind, key)
  if not right and last then
    what = ("%s ends at %s:%d (%s)"):format(what, last.file, last.line, vim.trim(last.text))
  elseif not right then
    what = what .. " leaves the editor waiting for a key"
  end
  report(right and "ok" or "fail", what)
end

-- The first click, as soon as Neovim has its keys: the server is still starting.
local function check_first_click(editor, root, project)
  Editor.wait(first_answer, function()
    return editor:lua([[
      return vim.v.vim_did_enter == 1 and vim.fn.maparg("<C-LeftMouse>", "n") ~= ""
        and vim.fn.maparg("gd", "n") ~= ""
    ]])
  end)
  -- A place in another file: Neovim itself finds many of those in the same file.
  local first = vim.iter(project.cases):find(function(case)
    return case.to and case.to[1].file ~= case.file
  end) or project.cases[1]
  local case = vim.tbl_extend("force", first, { kind = "before the server is there" })
  report_try(project, case, "click", try(editor, root, case, "click", first_answer))
end

-- Wait for a server, and return whether it offers definitions, or nil if it does not come.
local function offers_definitions(editor, server)
  local answer = Editor.wait(first_answer, function()
    return editor:lua(
      [[
        local client = vim.lsp.get_clients({ bufnr = 0, name = ... })[1]
        if client and client.initialized then
          return { client:supports_method("textDocument/definition", 0) }
        end
      ]],
      server
    )
  end)
  return answer and answer[1]
end

-- What Neovim has noted about servers. The editors for all projects share the file.
local function read_log(editor)
  return editor:lua([[
    local ok, lines = pcall(function()
      return vim.fn.readfile(vim.lsp.log.get_filename())
    end)
    return ok and lines or {}
  ]])
end

-- Why a server did not come: the last note since the project was opened.
local function last_words(editor)
  local lines = read_log(editor)
  local said = #lines > editor.noted and lines[#lines] or ""
  return said ~= "" and (" (Neovim's log ends with: %s)"):format(said:sub(1, 500)) or ""
end

-- Return whether the cases of the project can be tried.
local function check_servers(editor, project)
  local usable = true
  if project.server then
    local offers = offers_definitions(editor, project.server)
    local what = ("%s: %s starts"):format(project.name, project.server)
    report(
      offers and "ok" or "fail",
      offers == false and what .. ", but offers no definitions"
        or offers and what
        or what .. last_words(editor)
    )
    usable = offers == true
  end
  for _, server in ipairs(project.without_definitions or {}) do
    local offers = offers_definitions(editor, server)
    local what = ("%s: %s starts, and offers no definitions"):format(project.name, server)
    if offers then
      what = ("%s: %s offers definitions now, so it needs a case"):format(project.name, server)
    end
    if offers == nil then
      what = what .. last_words(editor)
    end
    report(offers == false and "ok" or "fail", what)
  end
  return usable
end

-- Whether a target is still in its file. One outside of the project belongs to a server.
local function has_target(root, target)
  if target.file:find("^%*?/") then
    return true
  end
  local ok, lines = pcall(vim.fn.readfile, vim.fs.joinpath(root, target.file))
  return ok
    and vim.iter(lines):any(function(line)
      return line:find(target.text or "", 1, true) ~= nil
    end)
end

-- Whether a case can show anything.
local function is_usable(root, project, case)
  local path = vim.fs.joinpath(root, case.file)
  local found, number = pcall(find, path, case.at, case.nth_line)
  local there = found
    and (
      not case.to
      or vim.iter(case.to):any(function(target)
        return has_target(root, target)
      end)
    )
  if not there then
    -- Only a project that is written here is sure to have its text.
    local status = project.directory and "skip" or "fail"
    report(status, ("%s, %s: not checked, the text is gone"):format(project.name, case.kind))
    return false
  end
  local start = { file = path, text = vim.fn.readfile(path)[number] }
  if matches(root, case.to, start) then
    report(
      "fail",
      ("%s, %s: the clicked line counts as the target"):format(project.name, case.kind)
    )
    return false
  end
  return true
end

local function check_cases(editor, root, project)
  local limit = first_answer
  local cases = vim.tbl_filter(function(case)
    return is_usable(root, project, case)
  end, project.cases or {})
  for _, case in ipairs(cases) do
    for _, key in ipairs({ "click", "F12", "gd" }) do
      report_try(project, case, key, try(editor, root, case, key, limit))
      limit = later_answer
    end
  end
end

-- The first of the files that cannot be read within a few seconds.
local function find_unreadable(root, files)
  for _, file in ipairs(files) do
    local path = vim.fs.joinpath(root, file)
    local read = vim.system({ "head", "-c", "1", path }, { timeout = 5000 }):wait()
    if read.code ~= 0 or read.signal ~= 0 then
      return path
    end
  end
end

local function check(project)
  local missing = vim.tbl_filter(function(program)
    return vim.fn.executable(program) ~= 1
  end, project.needs or {})
  if #missing > 0 then
    local what = ("%s: no server, %s is not installed"):format(
      project.name,
      table.concat(missing, ", ")
    )
    local lost = absent
      and not vim.iter(missing):all(function(program)
        return vim.list_contains(absent, program)
      end)
    report(lost and "fail" or "skip", what)
    return
  end

  local file = project.open or project.cases[1].file
  local root = project.directory
  if root then
    local unreadable = find_unreadable(root, vim.list_extend({ file }, project.reads or {}))
    if unreadable then
      report("skip", ("%s: not checked, %s does not answer"):format(project.name, unreadable))
      return
    end
    root = assert(vim.uv.fs_realpath(root))
  else
    root = write(project.name, project)
  end
  local programs, go
  if project.held then
    programs, go = hold(project.name, project.needs[1])
  end
  local editor = Editor.open(vim.fs.joinpath(root, file), root, project.directory ~= nil, programs)
  local ok, message = pcall(function()
    editor.noted = #read_log(editor)
    if project.server and not project.directory then
      check_first_click(editor, root, project)
    end
    if go then
      vim.fn.writefile({}, go)
    end
    if check_servers(editor, project) then
      check_cases(editor, root, project)
    end
  end)
  editor:close()
  if not ok then
    report("fail", ("%s: %s"):format(project.name, message))
  end
end

-- Every server that is turned on has to be in a table. Neovim itself says which are, so that
-- no list here can become old. The file needs no server, so this is checked everywhere.
local function check_coverage()
  local what = "every server that is turned on has a project"
  local root = write("coverage", { files = { ["notes.txt"] = "Notes.\n" } })
  local editor = Editor.open(vim.fs.joinpath(root, "notes.txt"), root)
  local ok, message = pcall(function()
    if not editor:lua("return vim.lsp.get_configs ~= nil") then
      report("skip", what .. ": this Neovim does not tell them")
      return
    end
    local known = {}
    for _, project in ipairs(projects) do
      known[project.server or ""] = true
      for _, server in ipairs(project.without_definitions or {}) do
        known[server] = true
      end
    end
    local enabled = Editor.wait(first_answer, function()
      local names = editor:lua([[
        return vim.tbl_map(function(config)
          return config.name
        end, vim.lsp.get_configs({ enabled = true }))
      ]])
      return #names > 0 and names
    end)
    local unknown = vim.tbl_filter(function(server)
      return not known[server]
    end, assert(enabled, "Neovim has no server"))
    local without = #unknown > 0 and ", but not " .. table.concat(unknown, ", ") or ""
    report(#unknown == 0 and "ok" or "fail", what .. without)
  end)
  editor:close()
  if not ok then
    report("fail", ("%s: %s"):format(what, message))
  end
end

if task.coverage then
  check_coverage()
end
for number, project in ipairs(projects) do
  if number % task.shares == task.share then
    check(project)
  end
end
results:close()
