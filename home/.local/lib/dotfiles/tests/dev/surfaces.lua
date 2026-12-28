-- Open files in the user's Neovim, note what it reports, save them, and quit.
--
-- SURFACES_TASK is a JSON file with the `files`, each with its `path` and the
-- `expected` findings, and `out`, where the result goes.

local task = vim.json.decode(table.concat(vim.fn.readfile(vim.env.SURFACES_TASK), "\n"))
local limit_ms = 30000
-- A linter starts 100 ms after its file opens, and a server can report again later.
local start_ms, quiet_ms = 400, 3000

-- The setup stops a formatter after 2.5 seconds, and the file then stays as it was.
-- This compares what the formatter writes, not how fast, and a busy host can need
-- longer for every file. So the setup's own formatter gets more time here, and
-- nvim-dev-test checks the limit itself.
local format_ms = 20000
local format_limit = require("config.format-limit")
local wrap = format_limit.wrap
format_limit.wrap = function(spec)
  return wrap(spec, format_ms)
end

local result = { files = {} }

-- Run `callback` later. An error in it would otherwise end in a wait for nothing.
local function later(ms, callback)
  vim.defer_fn(function()
    local ok, err = xpcall(callback, debug.traceback)
    if not ok then
      vim.fn.writefile({ err }, task.out .. ".error")
      vim.cmd("cquit 1")
    end
  end, ms)
end

-- The rule of a finding, as `checkrun lint --json` names it.
local function key(line, source, code)
  return table.concat({ line, (source or "?"):lower(), tostring(code or "?") }, "\t")
end

local function findings(buf)
  local found = {}
  for _, item in ipairs(vim.diagnostic.get(buf)) do
    -- A hint is an offer, not a fault.
    if item.severity < vim.diagnostic.severity.HINT then
      found[#found + 1] = key(item.lnum + 1, item.source, item.code)
    end
  end
  table.sort(found)
  return found
end

-- Whether a linter runs, or a language server still starts or loads the project. A
-- server that is late is no less wrong. Neovim lists one that starts only on request.
local function is_busy()
  local loaded, lint = pcall(require, "lint")
  if loaded and #lint.get_running() > 0 then
    return true
  end
  for _, client in ipairs(vim.lsp.get_clients({ _uninitialized = true })) do
    if not client.initialized or next(client.progress.pending or {}) then
      return true
    end
  end
  return false
end

-- Call back when `state` returns the same text for `quiet` ms, or at the limit.
-- Without a text, there is something to wait for.
local function settle(quiet, state, callback)
  local start, last, before = vim.uv.now(), vim.uv.now(), nil
  local function look()
    local now, text = vim.uv.now(), not is_busy() and state() or nil
    if text == nil or text ~= before then
      before, last = text, now
    end
    if (text and now - last >= quiet) or now - start > limit_ms then
      callback()
    else
      later(100, look)
    end
  end
  look()
end

local function has_expected(file)
  local found = findings(file.buf)
  return vim.iter(file.expected):all(function(expected)
    return vim.tbl_contains(found, expected)
  end)
end

-- Save as the user does. Returns how long it took, and an error.
local function save(buf)
  vim.cmd.buffer(buf)
  local start = vim.uv.now()
  local ok, err = pcall(vim.cmd.write)
  local took = vim.uv.now() - start
  if not ok then
    return took, tostring(err)
  end
  return took, took >= format_ms and "the formatter was too slow" or nil
end

local function finish()
  for index, file in ipairs(task.files) do
    result.files[index] = {
      path = file.path,
      found = findings(file.buf),
      filetype = vim.bo[file.buf].filetype,
      servers = #vim.lsp.get_clients({ bufnr = file.buf }),
    }
  end
  -- conform.nvim's own limit has to be the later one, as in the setup.
  require("conform").default_format_opts.timeout_ms = format_ms + 1000
  for index, file in ipairs(task.files) do
    result.files[index].write_ms, result.files[index].write_error = save(file.buf)
  end
  vim.fn.writefile({ vim.json.encode(result) }, task.out)
  -- As the user does. From inside a callback, Neovim can end up waiting for a key when
  -- a server reports an error at that moment.
  vim.api.nvim_input("<Esc>:qall!<CR>")
end

-- Open one file after the other: only the linter of the current one starts. What
-- they show counts at the end, when every server had its time.
local function open(index)
  local file = task.files[index]
  if not file then
    return settle(quiet_ms, function()
      return vim.json.encode(vim.tbl_map(function(each)
        return findings(each.buf)
      end, task.files))
    end, finish)
  end
  vim.cmd.edit(vim.fn.fnameescape(file.path))
  file.buf = vim.api.nvim_get_current_buf()
  settle(start_ms, function()
    return has_expected(file) and "ready" or nil
  end, function()
    open(index + 1)
  end)
end

-- This server keeps its log and cache beside its program, one more for each folder.
local server_state = vim.fn.stdpath("log") .. "/lua_ls"
vim.lsp.config("lua_ls", {
  cmd = {
    "lua-language-server",
    "--logpath=" .. server_state .. "/log",
    "--metapath=" .. server_state .. "/meta",
  },
})

vim.api.nvim_create_autocmd("User", {
  pattern = "VeryLazy",
  once = true,
  callback = function()
    later(200, function()
      open(1)
    end)
  end,
})
