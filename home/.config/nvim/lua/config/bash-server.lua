-- Helps the Bash language server over its start.
--
-- On node 16: its parser is WebAssembly that node 16 reads only with an option, which
-- later versions refuse. Without it the server ends at once.
--
-- With several open files: until it has its settings, the server keeps only the file that
-- came last. It would know nothing about the others, so no definitions, symbols and
-- warnings, until somebody changes them.

local M = {}

-- $@ is the server with its arguments.
local start = [[
case $(node --version) in
  v16.*) exec node --experimental-wasm-reftypes "$@" ;;
esac
exec "$@"
]]

local settings_method = "workspace/configuration"

local function full_text(buf)
  local ending = ({ dos = "\r\n", mac = "\r" })[vim.bo[buf].fileformat] or "\n"
  local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), ending)
  return vim.bo[buf].endofline and text .. ending or text
end

-- Send the open files once more, as a change that changes nothing.
local function send_files_again(client)
  local buffers = vim.tbl_filter(vim.api.nvim_buf_is_loaded, vim.tbl_keys(client.attached_buffers))
  -- The server has read a single one.
  if #buffers < 2 then
    return
  end
  for _, buf in ipairs(buffers) do
    local document = vim.lsp.util.make_text_document_params(buf)
    document.version = vim.lsp.util.buf_versions[buf]
    client:notify("textDocument/didChange", {
      textDocument = document,
      -- The server takes only whole files.
      contentChanges = { { text = full_text(buf) } },
    })
  end
end

-- The server asks for its settings once, at the end of its start.
local function answer_settings(err, params, ctx)
  -- After the answer, which Neovim sends when this returns.
  vim.schedule(function()
    local client = vim.lsp.get_client_by_id(ctx.client_id)
    if client then
      send_files_again(client)
    end
  end)
  return vim.lsp.handlers[settings_method](err, params, ctx)
end

--- LazyVim's setup of the server, which runs when Mason's folder is in PATH.
---
--- The start of a server that is no script for node stays as it is, because another
--- launcher can have solved this already.
---
--- @param _name string
--- @param config table Settings of the server, which are changed.
function M.setup(_name, config)
  config.handlers = config.handlers or {}
  config.handlers[settings_method] = answer_settings
  local server = vim.fn.exepath("bash-language-server")
  local file = server ~= "" and io.open(server) or nil
  if not file then
    return
  end
  local first = file:read("*l") or ""
  file:close()
  if first:find("^#!.*node") then
    config.cmd = { "sh", "-c", start, "sh", server, "start" }
  end
end

return M
