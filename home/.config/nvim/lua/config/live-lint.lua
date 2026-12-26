-- Let language servers report a linter's findings while the user types.
--
-- Sley lints a saved file with every linter, by the rules of Checkrun. Some
-- language servers run one of the same linters on the unsaved text and offer
-- fixes. A finding of Sley that such a server reports too is hidden, and comes
-- back when the server is gone. What only Sley finds always shows, so nothing
-- depends on a server that is missing, slow, or broken.

local M = {}

-- By buffer, for the last run of Sley: what it `found`, how many of that are
-- `shown`, what servers have `reported` since it started, and the `tick` of the
-- text that it read.
local runs = {}
local updating = false

local function namespace()
  return require("lint").get_namespace("sley")
end

-- The same finding has the same key, whoever reports it.
local function key(finding, anywhere)
  local source, line = (finding.source or ""):lower(), anywhere and "" or finding.lnum
  return finding.code and table.concat({ source, finding.code, line }, "\0")
end

local function update(buf)
  local run = runs[buf]
  if not run then
    return
  end
  -- A server drops a finding as soon as the user fixes it. Sley's must not
  -- come back then, so what was reported once stays hidden until the next run.
  for _, finding in ipairs(vim.diagnostic.get(buf)) do
    if finding.namespace ~= namespace() and key(finding) then
      run.reported[key(finding)] = true
      run.reported[key(finding, true)] = true
    end
  end
  -- Once the user types, the lines of a server no longer match those of Sley.
  local moved = vim.api.nvim_buf_get_changedtick(buf) ~= run.tick
  local shown = vim.tbl_filter(function(finding)
    return not run.reported[key(finding, moved)]
  end, run.found)
  if #shown ~= run.shown then
    run.shown = #shown
    updating = true
    vim.diagnostic.set(namespace(), buf, shown)
    updating = false
  end
end

--- Hide each finding of a linter that a language server reports too.
---
--- @param linter table Sley's nvim-lint linter, with a `condition`.
--- @return table linter
function M.behind_servers(linter)
  local condition = linter.condition
  linter.condition = function(...)
    local start = condition(...)
    if start then
      -- Forget the last run now: one without findings does not say so.
      local buf = vim.api.nvim_get_current_buf()
      local tick = vim.api.nvim_buf_get_changedtick(buf)
      runs[buf] = { found = {}, shown = 0, reported = {}, tick = tick }
      update(buf)
    end
    return start
  end

  local group = vim.api.nvim_create_augroup("LiveLint", { clear = true })
  vim.api.nvim_create_autocmd("DiagnosticChanged", {
    group = group,
    callback = function(args)
      if updating then
        return
      end
      local found = args.data.diagnostics
      local run = runs[args.buf]
      if run and found[1] and found[1].namespace == namespace() then
        run.found, run.shown = found, #found
      end
      update(args.buf)
    end,
  })
  vim.api.nvim_create_autocmd("LspDetach", {
    group = group,
    callback = function(args)
      -- Neovim removes the messages of the server after this event.
      vim.schedule(function()
        if runs[args.buf] then
          runs[args.buf].reported = {}
          update(args.buf)
        end
      end)
    end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    group = group,
    callback = function(args)
      runs[args.buf] = nil
    end,
  })
  return linter
end

-- Neovim 0.13 renamed this, and a later version drops the old name.
local uri_to_buf = vim.uri and vim.uri.to_buf or vim.uri_to_bufnr

--- Keep a language server that lints silent where another tool owns linting.
---
--- @param config table LSP configuration of the server.
--- @return table config
function M.server(config)
  config.handlers = config.handlers or {}
  for method, field in pairs({
    ["textDocument/publishDiagnostics"] = "diagnostics",
    ["textDocument/diagnostic"] = "items",
  }) do
    config.handlers[method] = function(err, result, ctx)
      if result and #(result[field] or {}) > 0 then
        local buf = ctx.bufnr or uri_to_buf(result.uri)
        if vim.api.nvim_buf_is_valid(buf) and vim.b[buf].autolint_disabled then
          result[field] = {}
        end
      end
      return vim.lsp.handlers[method](err, result, ctx)
    end
  end
  return config
end

return M
