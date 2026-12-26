-- Starts the Bash language server also on node 16.
--
-- Its parser is WebAssembly that node 16 reads only with an option, which later
-- versions refuse. Without it the server ends at once.

local M = {}

-- $@ is the server with its arguments.
local start = [[
case $(node --version) in
  v16.*) exec node --experimental-wasm-reftypes "$@" ;;
esac
exec "$@"
]]

--- LazyVim's setup of the server, which runs when Mason's folder is in PATH.
---
--- A server that is no script for node stays as it is, because another launcher can
--- have solved this already.
---
--- @param _name string
--- @param config table Settings of the server, which are changed.
function M.setup(_name, config)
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
