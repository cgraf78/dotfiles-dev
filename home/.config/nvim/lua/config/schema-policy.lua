local M = {}

local function checkrun()
  return require("config.checkrun-nvim")
end

local function adapter()
  return checkrun().module()
end

function M.json_schemas()
  local mod = adapter()
  return mod and mod.json_schemas(checkrun().schema_opts()) or {}
end

function M.yaml_schemas()
  local mod = adapter()
  return mod and mod.yaml_schemas(checkrun().schema_opts()) or {}
end

function M.yaml_before_init(_, new_config)
  local mod = adapter()
  if not mod then
    return
  end
  return mod.yaml_before_init(checkrun().schema_opts())(_, new_config)
end

function M.toml_schema_associations()
  local mod = adapter()
  return mod and mod.toml_schema_associations(checkrun().schema_opts()) or {}
end

--- Let a JSON or YAML language server read the schemas that `checkrun lint` reads,
--- instead of what their public addresses serve.
---
--- @param kind string "json" or "yaml".
--- @param name string Name of the server.
--- @param config table Its settings, which are changed.
function M.serve_schemas(kind, name, config)
  local mod = adapter()
  -- A Checkrun from before 2026-12-26 cannot do this.
  if not (mod and mod.serve_schemas) then
    return
  end
  -- A new list would replace what nvim-lspconfig does when this server starts.
  config.on_init = config.on_init or vim.lsp.config[name].on_init
  mod.serve_schemas(kind, config)
end

return M
