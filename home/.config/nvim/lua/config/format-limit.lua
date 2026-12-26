-- Runs the formatter of a saved file with a time limit.
--
-- Saving waits for the formatter, so `:wq` takes as long as it does. When
-- conform.nvim's own limit ends, it only stops the program that it started. The
-- tools behind that program run on, and one can write conform's temporary copy
-- of the file again after Neovim removed it. A `:wq` ends before Neovim removes
-- the copy at all, and before anyone can read that the formatter was stopped.
-- And the copy has another name than the file, so that Checkrun did not know a
-- `.zshrc` or a script without an extension and left it as it was.
--
-- Here, the formatter and the processes in its group stop together at the
-- limit, and the copy goes with them, also when Neovim is killed. Checkrun hears
-- which file the copy stands for. A message that a quit cut off shows at the next
-- start instead.

local M = {}

-- Everyday files take 0.2 to 0.3 seconds. This has to end before conform.nvim's
-- own limit, which LazyVim sets to 3 seconds.
local limit_ms = 2500

-- How long a message needs on the screen before it counts as seen.
local seen_ms = 1000

-- Formatters that run now, by process id.
local running = {}

-- Files whose formatter was stopped, by path, until the user had time to read
-- it.
local unseen = {}

local function notice_file()
  return vim.fn.stdpath("state") .. "/formatting-skipped"
end

local function notify(names)
  -- Short, because the notification window cuts long lines off. It does not
  -- say that the file was saved: formatting by hand saves nothing.
  local message = "Formatting skipped, too slow: " .. table.concat(names, ", ")
  vim.notify(message, vim.log.levels.WARN, { title = "Formatting" })
end

local function remove_copy(copy)
  vim.uv.fs_unlink(copy)
  -- conform.nvim's own helper for files in directories that do not exist yet.
  require("conform.dir_manager").cleanup()
end

local function stop(job)
  running[job.pid] = nil
  -- Once the program has ended, its number can belong to another one.
  if not job.ended then
    -- The negative number stands for the process group.
    pcall(vim.uv.kill, -job.pid, "sigkill")
  end
  remove_copy(job.copy)
end

local function read_lines(path, eol)
  local file, err = io.open(path, "rb")
  if not file then
    return nil, err
  end
  local text, read_err = file:read("*a")
  file:close()
  if not text then
    return nil, read_err or "cannot read the formatted copy"
  end
  local lines = vim.split(text, "\r?\n")
  if eol and #lines > 1 and lines[#lines] == "" then
    table.remove(lines)
  end
  return lines
end

-- Write all of the text, or return an error. A full disk can take only a part
-- of it without one, and that part would come back as the user's text.
local function write_all(fd, text)
  local written, err = vim.uv.fs_write(fd, text)
  local closed, close_err = vim.uv.fs_close(fd)
  if not written or not closed then
    return err or close_err
  end
  return written ~= #text and "cannot write a copy to format, is the disk full?" or nil
end

-- Write text to a new file beside `path`, where the formatter finds the same
-- project configuration. The name is that of conform.nvim's own copies, which
-- ignore rules know. Returns the copy, or nil and an error.
local function write_copy(path, text)
  require("conform.dir_manager").ensure_parent(path)
  local copy, fd, err, code
  -- An editor that was killed can have left a copy, and Neovim's random numbers
  -- are the same in every session.
  for _ = 1, 100 do
    local name = (".conform.%d.%s"):format(math.random(1000000, 9999999), vim.fs.basename(path))
    copy = vim.fs.joinpath(vim.fs.dirname(path), name)
    -- "x" refuses a file that exists, so this never touches one of the user's.
    fd, err, code = vim.uv.fs_open(copy, "wx", 448) -- 0700
    if fd or code ~= "EEXIST" then
      break
    end
  end
  if fd then
    err = write_all(fd, text)
    if not err then
      return copy
    end
    remove_copy(copy)
  end
  return nil, err
end

-- Start the program so that the copy goes away with it when Neovim is no longer
-- there to do that. $1 is Neovim, $2 the copy, and the rest is the program.
local guard = [[
nvim=$1 copy=$2
shift 2
"$@"
status=$?
kill -0 "$nvim" 2>/dev/null || rm -f "$copy"
exit "$status"
]]

local function report_timeout(path, limit)
  require("conform.log").warn("Stopped the formatter of %s after %d ms", path, limit)
  local mark = {}
  unseen[path] = mark
  vim.schedule(function()
    notify({ vim.fs.basename(path) })
    vim.defer_fn(function()
      if unseen[path] == mark then
        unseen[path] = nil
      end
    end, seen_ms)
  end)
end

-- The lines of the formatted copy, or nil and what went wrong.
local function result_lines(job, result, eol)
  -- A shell that a signal ended has the exit code 0.
  if result.code == 0 and result.signal == 0 then
    return read_lines(job.copy, eol)
  end
  local output = vim.trim(result.stderr ~= "" and result.stderr or result.stdout)
  if output ~= "" then
    return nil, output
  end
  -- Of a program that a signal ended, the shell between makes the code 128 + n.
  return nil, result.signal ~= 0 and "signal " .. result.signal or "exit code " .. result.code
end

--- Give a conform.nvim formatter that works on a copy of the file a time limit.
---
--- @param spec table Formatter with `command` and `args`, `$FILENAME` in `args`
---   standing for the copy.
--- @param ms integer|nil Limit in milliseconds instead of the usual one.
--- @return table formatter Conform-compatible Lua formatter.
function M.wrap(spec, ms)
  local limit = ms or limit_ms

  local function format(_, ctx, lines, callback)
    -- After an interrupted save, the formatter of that save can still run.
    for _, job in pairs(running) do
      if job.buf == ctx.buf then
        job.cancel()
      end
    end

    local eol = vim.bo[ctx.buf].eol
    local text = table.concat(lines, "\n") .. (eol and "\n" or "")
    -- For a link, the settings around the file behind it count, as in Checkrun.
    local file = vim.uv.fs_realpath(ctx.filename) or ctx.filename
    local copy, err = write_copy(file, text)
    if not copy and file ~= ctx.filename then
      -- That folder can be one that only others may write to.
      copy, err = write_copy(ctx.filename, text)
    end
    if not copy then
      return callback(err)
    end

    local cmd = { "sh", "-c", guard, "sh", tostring(vim.uv.os_getpid()), copy, spec.command }
    for _, arg in ipairs(spec.args) do
      cmd[#cmd + 1] = arg == "$FILENAME" and copy or arg
    end

    local job = { buf = ctx.buf, copy = copy }
    local timer = assert(vim.uv.new_timer())
    -- The end of the program, the limit, and a newer run compete. The first one
    -- closes the timer, and the others then do nothing.
    local function finish(...)
      timer:close()
      callback(...)
    end

    -- `detach` gives the program a process group of its own.
    local options = { detach = true, text = true, env = { CHECKRUN_FORMAT_AS = file } }
    local ok, process = pcall(vim.system, cmd, options, function(result)
      job.ended = true
      vim.schedule(function()
        if timer:is_closing() then
          return
        end
        running[job.pid] = nil
        local output, problem = result_lines(job, result, eol)
        remove_copy(copy)
        if output then
          unseen[ctx.filename] = nil
          finish(nil, output)
        else
          finish(vim.fs.basename(spec.command) .. ": " .. problem)
        end
      end)
    end)
    if not ok then
      remove_copy(copy)
      return finish(process)
    end

    job.pid = process.pid
    running[job.pid] = job
    -- Only for a job in `running`. Without lines, conform.nvim keeps the text as
    -- it is.
    function job.cancel()
      stop(job)
      finish()
    end
    timer:start(
      limit,
      0,
      vim.schedule_wrap(function()
        if not timer:is_closing() then
          job.cancel()
          report_timeout(ctx.filename, limit)
        end
      end)
    )
  end

  return {
    condition = function()
      return vim.fn.executable(spec.command) == 1
    end,
    format = format,
  }
end

-- Show what the last editor could not.
local function show_unseen()
  local file = io.open(notice_file(), "r")
  if not file then
    return
  end
  local names = {}
  for name in file:lines() do
    names[#names + 1] = name
  end
  file:close()
  -- A notice that cannot be removed would come back at every start.
  if os.remove(notice_file()) and #names > 0 then
    notify(names)
  end
end

local function finish_on_exit()
  -- An interrupted save leaves its formatter running.
  for _, job in pairs(running) do
    stop(job)
  end
  if next(unseen) then
    local file = io.open(notice_file(), "a")
    if file then
      for path in pairs(unseen) do
        file:write((vim.fs.basename(path):gsub("\n", " ")), "\n")
      end
      file:close()
      unseen = {}
    end
  end
end

function M.setup()
  local group = vim.api.nvim_create_augroup("config.format-limit", {})
  vim.api.nvim_create_autocmd("VimLeavePre", { group = group, callback = finish_on_exit })
  vim.api.nvim_create_autocmd("User", {
    group = group,
    pattern = "VeryLazy",
    once = true,
    callback = function()
      -- A headless editor has nobody to tell.
      if #vim.api.nvim_list_uis() > 0 then
        show_unseen()
      end
    end,
  })
end

return M
