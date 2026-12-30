local language_policy = require("config.language-policy")
local live_lint = require("config.live-lint")
local schema_policy = require("config.schema-policy")

language_policy.add_filetypes()

-- Checkrun's rules for a linter, for where a project has none of its own.
local function fallback(policy)
  return require("config.checkrun-nvim").config_fallback(policy)
end

return {
  -- Loaded with empty sources because overlay plugins depend on null-ls modules
  -- at init time. Empty sources keeps it inert (conform + nvim-lint handle formatting).
  { "nvimtools/none-ls.nvim", opts = { sources = {} } },

  {
    "nvim-treesitter/nvim-treesitter",
    opts = {
      -- LazyVim and language extras supply many parsers already, but this
      -- local policy names the parser set our dotfiles expect everywhere.
      ensure_installed = language_policy.critical_treesitter_parsers(),
    },
  },

  {
    "saghen/blink.cmp",
    -- LazyVim's current blink integration targets the stable v1 API. Keep
    -- the plugin off its moving v2 main branch, which requires blink.lib.
    version = "1.*",
    opts = {
      keymap = {
        ["<Tab>"] = { "select_and_accept", "snippet_forward", "fallback" },
      },
    },
  },

  {
    "neovim/nvim-lspconfig",
    opts = {
      servers = {
        bashls = live_lint.server({
          before_init = function(params, config)
            require("nvim_workspace.shell").before_init(params, config)
            -- The server gives ShellCheck the text without its place, so that it
            -- would look for the project's rules in Neovim's working directory.
            local project = vim.fs.root(config.root_dir or vim.uv.cwd(), ".shellcheckrc")
            local rules = project and project .. "/.shellcheckrc" or fallback("shellcheck")
            config.settings.bashIde.shellcheckArguments = rules and { "--rcfile=" .. rules }
          end,
          root_dir = function(...)
            return require("nvim_workspace.shell").root_dir(...)
          end,
          root_markers = nil,
        }),
        ruff = live_lint.server({
          before_init = function(params)
            local settings = {
              configuration = fallback("ruff-lint"),
              configurationPreference = "filesystemFirst",
            }
            params.initializationOptions = vim.tbl_deep_extend(
              "force",
              params.initializationOptions or {},
              { settings = settings }
            )
          end,
        }),
        pyright = require("config.pyright").config(),
        -- Biome's upstream root detector only attaches inside projects with a
        -- Biome config, so enabling it here improves JS/TS/CSS/JSON projects
        -- that opt in without competing with generic language servers.
        biome = {},
        cssls = {},
        superhtml = {},
        -- The CMake server often hangs when Neovim asks it to end, and stays behind when the
        -- editor is gone. It has nothing to save, so end it at once.
        neocmake = { exit_timeout = true },
        -- This keeps the default, `docker-langserver`. Docker's own server,
        -- `docker-language-server`, does not know the stages of a Dockerfile, so it finds
        -- no definitions there.
        dockerls = {},
        -- It starts only for a file type that nothing sets. The YAML server takes Compose
        -- files, with their schema.
        docker_compose_language_service = { enabled = false },
        -- Otherwise a second process answers while the project loads. It knows one file only,
        -- and takes an imported name to its `import` line.
        vtsls = {
          settings = { typescript = { tsserver = { useSyntaxServer = "never" } } },
        },
        jsonls = {
          settings = {
            json = {
              schemas = schema_policy.json_schemas(),
            },
          },
        },
        yamlls = {
          before_init = schema_policy.yaml_before_init,
          settings = {
            yaml = {
              schemas = schema_policy.yaml_schemas(),
              -- Docker Compose has these two, as Checkrun knows. The server cannot
              -- take them for some files only.
              customTags = {
                "!override mapping",
                "!override sequence",
                "!reset mapping",
                "!reset scalar",
                "!reset sequence",
              },
            },
          },
        },
        taplo = {
          settings = {
            evenBetterToml = {
              schema = {
                associations = schema_policy.toml_schema_associations(),
              },
            },
          },
        },
      },
      setup = {
        bashls = require("config.bash-server").setup,
        jsonls = function(name, config)
          schema_policy.serve_schemas("json", name, config)
        end,
        yamlls = function(name, config)
          schema_policy.serve_schemas("yaml", name, config)
        end,
      },
    },
  },
}
