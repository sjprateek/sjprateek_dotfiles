-- Neovim config: LazyVim, all in this one file, shared between several PCs.
-- Follows the Omarchy theme where there is one. Nothing else belongs in
-- ~/.config/nvim: downloaded plugins live in ~/.local/share/nvim, and the lazy
-- lockfile and LazyVim's own state live in ~/.local/state/nvim.
--
-- Layout: globals, remote clipboard, options, theme, transparency, bottom bars,
-- network, plugins, theme reload.
--
-- Where GitHub cannot be reached nothing is downloaded, only installed plugins
-- and tools on PATH are used, and the status line says so. NVIM_OFFLINE=1
-- forces that, =0 forces online, =git allows plugin downloads through git only.

-- LazyVim needs 0.11.2, and distro packages can be much older. Stop before the
-- first newer API, leaving a plain but working Neovim.
if vim.fn.has("nvim-0.11.2") == 0 then
  vim.api.nvim_echo({ { "Neovim 0.11.2 or newer is needed for this config; starting without it.", "WarningMsg" } }, true, {})
  return
end

-- 1. Globals LazyVim reads while it loads -------------------------------------

-- LazyVim writes this file (:LazyExtras, news bookkeeping), by default into the
-- config directory.
vim.g.lazyvim_json = vim.fn.stdpath("state") .. "/lazyvim.json"

-- Needed besides the neo-tree import below: LazyVim picks its default explorer
-- before it sees that import, and would add the snacks explorer as well.
vim.g.lazyvim_explorer = "neo-tree"

-- 2. Remote clipboard (from Omarchy) ------------------------------------------

-- In tmux, SSH or herdr, copies reach the local system clipboard and attached
-- terminals. Reads use the system clipboard or tmux's buffer, falling back to
-- this Neovim's last copy. Never query the terminal with OSC 52: support for writes does not
-- imply permission to read, and an unanswered query blocks ordinary paste for
-- ten seconds. To insert new text from the host when no readable clipboard
-- exists, use terminal paste.
local function proc_lines(pid, file)
  local ok, lines = pcall(vim.fn.readfile, "/proc/" .. pid .. "/" .. file)
  return ok and lines or {}
end

local function proc_ppid(pid)
  for _, line in ipairs(proc_lines(pid, "status")) do
    local ppid = line:match("^PPid:%s+(%d+)")
    if ppid then
      return tonumber(ppid)
    end
  end
end

local function ancestor_process_named(name)
  local pid = vim.fn.getpid()

  for _ = 1, 16 do
    local ppid = proc_ppid(pid)
    if not ppid or ppid <= 1 then
      return false
    end

    local comm = proc_lines(ppid, "comm")[1] or ""
    if comm:find(name, 1, true) then
      return true
    end

    pid = ppid
  end

  return false
end

-- Copy and paste commands for this machine's graphical clipboard, if any.
local function system_clipboard(in_ssh)
  local function has(a, b)
    return vim.fn.executable(a) == 1 and vim.fn.executable(b or a) == 1
  end
  local function selection(register)
    return register == "*" and "primary" or "clipboard"
  end

  if vim.env.WAYLAND_DISPLAY ~= nil and has("wl-copy", "wl-paste") then
    local function primary(cmd, register)
      if register == "*" then
        cmd[#cmd + 1] = "--primary"
      end
      return cmd
    end
    return {
      copy = function(register)
        return primary({ "wl-copy", "--sensitive", "--type", "text/plain" }, register)
      end,
      paste = function(register)
        return primary({ "wl-paste", "--no-newline" }, register)
      end,
    }
  end

  -- Over SSH these would reach the remote machine's own, unrelated clipboard.
  if in_ssh then
    return
  end

  if has("pbcopy", "pbpaste") then
    return {
      copy = function()
        return { "pbcopy" }
      end,
      paste = function()
        return { "pbpaste" }
      end,
    }
  end

  if (vim.env.DISPLAY or "") == "" then
    return
  end

  if has("xclip") then
    return {
      copy = function(register)
        return { "xclip", "-i", "-selection", selection(register) }
      end,
      paste = function(register)
        return { "xclip", "-o", "-selection", selection(register) }
      end,
    }
  end

  if has("xsel") then
    return {
      copy = function(register)
        return { "xsel", "--input", "--" .. selection(register) }
      end,
      paste = function(register)
        return { "xsel", "--output", "--" .. selection(register) }
      end,
    }
  end
end

local function setup_remote_clipboard()
  local in_tmux = vim.env.TMUX ~= nil
  local in_ssh = vim.env.SSH_TTY ~= nil or vim.env.SSH_CONNECTION ~= nil
  local in_herdr = vim.env.HERDR_PANE_ID ~= nil or ancestor_process_named("herdr")

  if not (in_tmux or in_ssh or in_herdr) then
    return
  end

  local osc52 = require("vim.ui.clipboard.osc52")
  local system = system_clipboard(in_ssh)

  local has_tmux = in_tmux and vim.fn.executable("tmux") == 1
  local last_copy = {}

  local function tmux_export_enabled()
    local setting = vim.fn.systemlist({ "tmux", "show-options", "-sv", "set-clipboard" })
    return vim.v.shell_error == 0 and (setting[1] == "on" or setting[1] == "external")
  end

  local function copy(register)
    local emit = osc52.copy(register)

    return function(lines, regtype)
      last_copy[register] = { vim.deepcopy(lines), regtype }

      if system then
        -- No output pipes: xclip stays running to serve the selection, and
        -- would keep them open, hanging Neovim.
        local input = table.concat(lines, "\n")
        vim.system(system.copy(register), { stdin = input, stdout = false, stderr = false }):wait()
      end

      if vim.g.omarchy_remote_clipboard_osc52 ~= false then
        if has_tmux and register == "+" then
          -- tmux ignores zero-byte loads. Record the current buffer's identity
          -- instead: all Neovim instances see empty until a new buffer arrives,
          -- without deleting the user's shared tmux clipboard history.
          if #lines == 0 or (#lines == 1 and lines[1] == "") then
            vim.fn.system({ "tmux", "set-option", "-sF", "@omarchy-nvim-cleared-buffer", "#{buffer_name}" })
            return
          end
          -- Let tmux emit OSC 52, avoiding its input parser's payload size limit.
          -- Explicit -w bypasses set-clipboard, so honor the user's policy first.
          local cmd = { "tmux", "load-buffer" }
          if tmux_export_enabled() then
            cmd[#cmd + 1] = "-w"
          end
          cmd[#cmd + 1] = "-"
          vim.fn.system(cmd, lines)
          if vim.v.shell_error == 0 then
            return
          end
        end
        emit(lines)
      end
    end
  end

  local function paste(register)
    return function()
      local cmd
      -- tmux's buffer is shared between Neovim instances on the server. Over
      -- SSH, prefer it to the remote machine's unrelated graphical clipboard.
      if
        has_tmux
        and register == "+"
        and (in_ssh or not system)
        and vim.g.omarchy_remote_clipboard_osc52 ~= false
      then
        local buffers = vim.fn.systemlist({
          "tmux",
          "display-message",
          "-p",
          "#{buffer_name}\n#{@omarchy-nvim-cleared-buffer}",
        })
        if vim.v.shell_error ~= 0 then
          return vim.deepcopy(last_copy[register] or { {}, "v" })
        end
        if not buffers[1] or buffers[1] == "" or buffers[1] == buffers[2] then
          return { {}, "v" }
        end
        -- Pin the buffer selected above: a concurrent copy must not change
        -- which payload we read after checking its identity against the marker.
        cmd = { "tmux", "save-buffer", "-b", buffers[1], "-" }
      elseif system then
        cmd = system.paste(register)
      end

      if cmd then
        local lines = vim.fn.systemlist(cmd, "", 1)
        if vim.v.shell_error == 0 then
          -- An empty clipboard is valid; only failed reads use the fallback.
          if last_copy[register] and vim.deep_equal(lines, last_copy[register][1]) then
            return vim.deepcopy(last_copy[register])
          end
          return lines
        end
      end

      return vim.deepcopy(last_copy[register] or { {}, "v" })
    end
  end

  vim.g.clipboard = {
    name = "OmarchyRemoteClipboard",
    copy = { ["+"] = copy("+"), ["*"] = copy("*") },
    paste = { ["+"] = paste("+"), ["*"] = paste("*") },
    cache_enabled = 0,
  }

  -- LazyVim leaves this empty over SSH.
  if vim.g.omarchy_remote_clipboard_sync ~= false then
    vim.opt.clipboard:append("unnamedplus")
  end
end

-- 3. Options ------------------------------------------------------------------

-- LazyVim sets its own defaults while lazy.nvim loads, then fires this event.
-- Anything set before that would be overwritten.
local function apply_options()
  setup_remote_clipboard()

  vim.opt.relativenumber = false
  vim.g.autoformat = false -- no format on save

  -- Classic bottom command line. The status line stays LazyVim's single
  -- global one (laststatus=3).
  vim.opt.cmdheight = 1
end

vim.api.nvim_create_autocmd("User", { pattern = "LazyVimOptions", once = true, callback = apply_options })

-- 4. Theme --------------------------------------------------------------------

-- Omarchy rewrites this plugin spec on every theme change.
local omarchy_theme = vim.env.HOME .. "/.local/state/omarchy/current/theme/neovim.lua"

-- The theme file's plugin spec, or nil while it is missing, half-written or
-- broken.
local function read_theme()
  local chunk = loadfile(omarchy_theme)
  if chunk then
    local ok, spec = pcall(chunk)
    if ok and type(spec) == "table" and next(spec) ~= nil then
      return spec
    end
  end
end

-- The last theme that read cleanly, or Tokyo Night on a PC without Omarchy.
local last_theme = {
  { "folke/tokyonight.nvim", priority = 1000 },
  { "LazyVim/LazyVim", opts = { colorscheme = "tokyonight-night" } },
}

local function theme_spec()
  last_theme = read_theme() or last_theme
  return vim.deepcopy(last_theme)
end

-- 5. Transparency -------------------------------------------------------------

-- Let the terminal background show through, keeping each group's other colours.
local function apply_transparency()
  local groups = {
    "Normal",
    "NormalNC",
    "NormalFloat",
    "FloatBorder",
    "Pmenu",
    "Terminal",
    "EndOfBuffer",
    "FoldColumn",
    "Folded",
    "SignColumn",
    "LineNr",
    "CursorLineNr",
    "CursorLine",
    "StatusLine",
    "StatusLineNC",
    "WhichKeyFloat",
    "TelescopeBorder",
    "TelescopeNormal",
    "TelescopePromptBorder",
    "TelescopePromptTitle",
    "NeoTreeNormal",
    "NeoTreeNormalNC",
    "NeoTreeVertSplit",
    "NeoTreeWinSeparator",
    "NeoTreeEndOfBuffer",
    "NvimTreeNormal",
    "NvimTreeVertSplit",
    "NvimTreeEndOfBuffer",
  }
  for _, level in ipairs({ "INFO", "ERROR", "WARN", "TRACE", "DEBUG" }) do
    for _, part in ipairs({ "Body", "Title", "Border" }) do
      groups[#groups + 1] = "Notify" .. level .. part
    end
  end

  -- The current line goes see-through too, leaving its number to mark it. The
  -- file tree marks its selection with that line alone, so it keeps the colour
  -- (read before CursorLine is cleared below).
  local cursorline = vim.api.nvim_get_hl(0, { name = "CursorLine", link = false })
  if cursorline.bg then
    vim.api.nvim_set_hl(0, "NeoTreeCursorLine", { bg = cursorline.bg })
  end

  for _, name in ipairs(groups) do
    local ok, hl = pcall(vim.api.nvim_get_hl, 0, { name = name, link = false })
    if ok then
      hl.bg = nil
      vim.api.nvim_set_hl(0, name, hl)
    end
  end
end

-- 6. Bottom bars --------------------------------------------------------------

-- The status and command lines look like the tmux status bar whatever the
-- theme: no backgrounds, grey for secondary text, yellow for the current item,
-- red for alerts. The theme's terminal colours are the ones tmux gets from the
-- terminal; the fallbacks cover themes that set none.
local bar_grey = "#666666"

local function bar_yellow()
  return vim.g.terminal_color_3 or "#d7af5f"
end

local function bar_red()
  return vim.g.terminal_color_1 or "#d75f5f"
end

local function apply_bar_highlights()
  local groups = {
    StatusLine = {},
    StatusLineNC = { fg = bar_grey, ctermfg = 241 },
    StatusLineModified = { fg = bar_yellow(), ctermfg = 3 },
    MsgArea = {},
    ModeMsg = { fg = bar_grey, ctermfg = 241 },
    MoreMsg = {},
    Question = {},
    WarningMsg = { fg = bar_red(), ctermfg = 1 },
    ErrorMsg = { fg = bar_red(), ctermfg = 1 },
  }
  for name, hl in pairs(groups) do
    vim.api.nvim_set_hl(0, name, hl)
  end
end

-- Registered before lualine loads, so the colours are in place when it rebuilds.
vim.api.nvim_create_autocmd("ColorScheme", {
  group = vim.api.nvim_create_augroup("bottom_bars", { clear = true }),
  callback = apply_bar_highlights,
})

local function lualine_theme()
  local function mode(a, b, c)
    return { a = { fg = a, bg = "None" }, b = { fg = b, bg = "None" }, c = { fg = c, bg = "None" } }
  end
  local theme = { inactive = mode(bar_grey, bar_grey, bar_grey) }
  for _, name in ipairs({ "normal", "insert", "visual", "replace", "command", "terminal" }) do
    theme[name] = mode(bar_yellow(), bar_grey, "None")
  end
  return theme
end

-- 7. Network ------------------------------------------------------------------

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

local function have(program)
  return vim.fn.executable(program) == 1
end

local lazy_root = vim.fn.stdpath("data") .. "/lazy"
local lazypath = lazy_root .. "/lazy.nvim"

-- 0 online, 2 git works but other downloads do not, anything else offline. git
-- and curl are asked themselves, so their proxy and mirror settings apply.
local function network_status()
  local forced = ({ ["0"] = 0, ["1"] = 1, git = 2 })[vim.env.NVIM_OFFLINE]
  if forced then
    return forced
  end

  local cache = vim.fn.stdpath("state") .. "/network"
  local stat = vim.uv.fs_stat(cache)
  local last = stat and tonumber(vim.fn.readfile(cache)[1])
  if last and os.time() - stat.mtime.sec < 600 then
    return last
  end

  vim.fn.mkdir(vim.fn.stdpath("state"), "p")
  local limit = have("timeout") and "timeout 5 " or ""
  local script = limit .. "git ls-remote https://github.com/folke/lazy.nvim.git HEAD || exit 1\n"
    .. limit .. "curl -sfI https://github.com/mason-org/mason-registry/releases/latest || exit 2"
  local probe = vim.system(
    { "sh", "-c", script },
    -- detached, so that nothing can stop to ask for a password
    { stdout = false, stderr = false, detach = true, env = { GIT_TERMINAL_PROMPT = "0" } },
    function(result)
      local file = io.open(cache, "w")
      if file then
        file:write(result.code)
        file:close()
      end
    end
  )
  -- Only the very first start waits. Later ones use the last answer while the
  -- probe runs, so a firewall that drops packets does not delay them.
  return last or probe:wait(3000).code
end

local status = network_status()

-- Without the plugins there is only Neovim itself, with the system's clangd.
local function plain_neovim()
  vim.g.loaded_spellfile_plugin = true -- would offer to download dictionaries
  apply_options()
  apply_transparency()
  apply_bar_highlights()
  vim.o.statusline = "%<%f %h%m%r%=offline mode (no internet), plugins not installed  %l,%c  %P"
  if have("clangd") then
    vim.lsp.config("clangd", {
      cmd = { "clangd" },
      filetypes = { "c", "cpp", "objc", "objcpp", "cuda" },
      root_markers = { ".clangd", "compile_commands.json", "compile_flags.txt", ".git" },
    })
    vim.lsp.enable("clangd")
  end
end

-- Plugin changes when nothing but git may download.
local function no_download_spec()
  return {
    -- cond rather than enabled, so that :Lazy clean does not delete them.
    { "mason-org/mason.nvim", cond = false },
    { "mason-org/mason-lspconfig.nvim", cond = false },
    {
      "nvim-treesitter/nvim-treesitter",
      optional = true,
      opts = function(_, opts)
        opts.ensure_installed = {} -- copied parsers still work
      end,
    },
    { "saghen/blink.cmp", optional = true, opts = { fuzzy = { implementation = "lua" } } }, -- no prebuilt binary
    {
      "neovim/nvim-lspconfig",
      opts = function(_, opts)
        -- Use the language servers on PATH; starting a missing one is an error.
        for name, program in pairs({
          bashls = "bash-language-server",
          clangd = "clangd",
          gopls = "gopls",
          lua_ls = "lua-language-server",
          marksman = "marksman",
          pyright = "pyright-langserver",
          ruff = "ruff",
          rust_analyzer = "rust-analyzer",
        }) do
          opts.servers[name] = have(program) and (opts.servers[name] or {}) or { enabled = false }
        end
      end,
    },
    {
      "stevearc/conform.nvim",
      opts = { formatters_by_ft = { python = { "ruff_format", "black", stop_after_first = true } } },
    },
    {
      "mfussenegger/nvim-lint",
      opts = function(_, opts)
        -- A missing linter is an error too. bash-language-server runs shellcheck
        -- itself.
        local linters = { fish = "fish", markdown = "markdownlint-cli2", python = "flake8", sh = "shellcheck" }
        for ft, name in pairs(linters) do
          local wanted = have(name) and not (ft == "sh" and have("bash-language-server"))
          opts.linters_by_ft[ft] = wanted and { name } or nil
        end
      end,
    },
    {
      "nvim-lualine/lualine.nvim",
      opts = function(_, opts)
        local note = status == 2 and "limited mode (git only, no downloads)" or "offline mode (no internet)"
        table.insert(opts.sections.lualine_x, 1, {
          function()
            return note
          end,
          color = function()
            return { fg = bar_yellow() }
          end,
        })
      end,
    },
    -- The theme's plugin may not be installed.
    {
      "LazyVim/LazyVim",
      opts = function(_, opts)
        local colorscheme = opts.colorscheme
        opts.colorscheme = function()
          if not pcall(vim.cmd.colorscheme, colorscheme) then
            vim.cmd.colorscheme("habamax")
          end
        end
      end,
    },
  }
end

-- 8. Plugins ------------------------------------------------------------------

-- Install lazy.nvim, the plugin manager, on first start.
if (status == 0 or status == 2) and not exists(lazypath) then
  local lazyrepo = "https://github.com/folke/lazy.nvim.git"
  local out = vim.fn.system({ "git", "clone", "--filter=blob:none", "--branch=stable", lazyrepo, lazypath })
  if vim.v.shell_error ~= 0 then
    vim.api.nvim_echo({ { "Failed to clone lazy.nvim:\n", "ErrorMsg" }, { out, "WarningMsg" } }, true, {})
    status = 1
  end
end

local offline = status ~= 0 and status ~= 2 -- no git either
if offline and not (exists(lazypath) and exists(lazy_root .. "/LazyVim") and exists(lazy_root .. "/snacks.nvim")) then
  return plain_neovim()
end
if status ~= 0 then
  vim.g.loaded_spellfile_plugin = true
  -- Tools copied over in Mason's directory; the system's own come first.
  vim.env.PATH = vim.env.PATH .. ":" .. vim.fn.stdpath("data") .. "/mason/bin"
end
vim.opt.rtp:prepend(lazypath)

-- Installed but not loaded, so that a theme change can switch to any of them
-- without a download.
local function colorscheme_plugin(repo, extra)
  return vim.tbl_extend("force", { repo, lazy = true, priority = 1000 }, extra or {})
end

require("lazy").setup({
  spec = {
    -- LazyVim first, then its extras, then our own changes.
    {
      "LazyVim/LazyVim",
      import = "lazyvim.plugins",
    },
    { import = "lazyvim.plugins.extras.editor.neo-tree" }, -- file tree

    { "LazyVim/LazyVim", opts = { news = { lazyvim = false, neovim = false } } },

    -- No floating command line or message popups from noice.
    { "folke/noice.nvim", enabled = false },

    -- Signature help while typing arguments, which noice used to provide.
    -- optional, here and in no_download_spec, where LazyVim pins the plugin: on a
    -- first install lazy.nvim fetches our own specs before LazyVim's are there.
    { "saghen/blink.cmp", optional = true, opts = { signature = { enabled = true } } },

    -- No animated scrolling, and no start menu: plain `nvim` is an empty buffer.
    { "folke/snacks.nvim", opts = { scroll = { enabled = false }, dashboard = { enabled = false } } },

    -- A plain, see-through status line: text only, no separators or clock.
    {
      "nvim-lualine/lualine.nvim",
      opts = function(_, opts)
        opts.options.icons_enabled = false
        opts.options.section_separators = ""
        opts.options.component_separators = ""
        -- A function, so that lualine calls it again on every theme change.
        opts.options.theme = lualine_theme

        local function grey()
          return { fg = bar_grey }
        end
        local function yellow()
          return { fg = bar_yellow() }
        end
        local function red()
          return { fg = bar_red() }
        end

        opts.sections = {
          lualine_a = { "mode" },
          lualine_b = { "branch" },
          lualine_c = {
            { LazyVim.lualine.pretty_path({ modified_hl = "StatusLineModified", filename_hl = "" }) },
            { "diagnostics", diagnostics_color = { error = red, warn = yellow, info = grey, hint = grey } },
          },
          lualine_x = {
            -- number of plugin updates waiting
            { require("lazy.status").updates, cond = require("lazy.status").has_updates, color = grey },
            { "diff", diff_color = { added = grey, modified = grey, removed = grey } },
            { "filetype", color = grey },
          },
          lualine_y = { "progress" },
          -- section z takes the mode's yellow unless told otherwise
          lualine_z = { { "location", color = grey } },
        }
      end,
    },

    -- Every colorscheme an Omarchy theme can ask for.
    colorscheme_plugin("ribru17/bamboo.nvim"),
    -- Name and branch must match Omarchy 4's generated theme spec, or lazy puts
    -- the plugin in a second directory and downloads it again on first launch.
    colorscheme_plugin("bjarneo/aether.nvim", { branch = "v3", name = "aether" }),
    colorscheme_plugin("bjarneo/ethereal.nvim"),
    colorscheme_plugin("bjarneo/hackerman.nvim"),
    colorscheme_plugin("bjarneo/vantablack.nvim"),
    colorscheme_plugin("bjarneo/white.nvim"),
    colorscheme_plugin("catppuccin/nvim", { name = "catppuccin" }),
    colorscheme_plugin("neanias/everforest-nvim"),
    colorscheme_plugin("kepano/flexoki-neovim"),
    colorscheme_plugin("ellisonleao/gruvbox.nvim"),
    colorscheme_plugin("rebelot/kanagawa.nvim"),
    colorscheme_plugin("tahayvr/matteblack.nvim"),
    colorscheme_plugin("loctvl842/monokai-pro.nvim"),
    colorscheme_plugin("EdenEast/nightfox.nvim"),
    colorscheme_plugin("rose-pine/neovim", { name = "rose-pine" }),
    colorscheme_plugin("ficcdaf/ashen.nvim"),
    colorscheme_plugin("folke/tokyonight.nvim"),
    colorscheme_plugin("OldJobobo/miasma.nvim"),
    colorscheme_plugin("OldJobobo/retro-82.nvim"),
    colorscheme_plugin("omacom-io/lumon.nvim"),

    -- The active theme, last so it wins. A function, so that a reload reads the
    -- new theme.
    { name = "omarchy-theme", import = theme_spec },

    status ~= 0 and { name = "no-downloads", import = no_download_spec } or nil,
  },
  defaults = {
    lazy = false, -- our own plugins load at startup
    version = false, -- latest commit; many plugins' releases are outdated
    -- Offline, a plugin that is not installed is left out, not an error.
    cond = offline and function(plugin)
      return exists(plugin.dir)
    end or nil,
  },
  lockfile = vim.fn.stdpath("state") .. "/lazy-lock.json",
  install = { missing = not offline, colorscheme = { "tokyonight", "habamax" } },
  checker = { enabled = not offline, notify = false }, -- look for updates quietly
  rocks = { enabled = status == 0 },
  performance = {
    rtp = {
      disabled_plugins = { "gzip", "tarPlugin", "tohtml", "tutor", "zipPlugin" },
    },
  },
})

apply_transparency()
apply_bar_highlights()

-- 9. Theme reload -------------------------------------------------------------

-- Re-apply the theme in a running Neovim. lazy.nvim fires LazyReload after it
-- has re-read the plugin specs.
vim.api.nvim_create_autocmd("User", {
  group = vim.api.nvim_create_augroup("omarchy_theme_reload", { clear = true }),
  pattern = "LazyReload",
  callback = function()
    vim.schedule(function()
      local spec = theme_spec()

      local theme, colorscheme
      for _, plugin in ipairs(spec) do
        if plugin[1] == "LazyVim/LazyVim" then
          colorscheme = plugin.opts and plugin.opts.colorscheme
        elseif plugin[1] then
          theme = theme or plugin
        end
      end
      if not colorscheme then
        return
      end

      vim.cmd("highlight clear")
      vim.cmd("syntax reset")
      vim.o.background = "dark" -- light themes set "light" themselves

      -- lazy keys plugins by a short name, which the spec may not give.
      local theme_plugin
      for name, plugin in pairs(require("lazy.core.config").plugins) do
        if theme and (name == theme.name or (not theme.name and plugin[1] == theme[1])) then
          theme_plugin = plugin
        end
      end
      if theme_plugin then
        require("lazy.core.util").walkmods(theme_plugin.dir .. "/lua", function(modname)
          package.loaded[modname] = nil
          package.preload[modname] = nil
        end)
      end

      -- A loaded plugin keeps its old options (two Omarchy themes can share
      -- aether), so reload it to run setup() again.
      if theme_plugin and theme_plugin._.loaded then
        require("lazy.core.loader").reload(theme_plugin)
      else
        require("lazy.core.loader").colorscheme(colorscheme)
      end

      vim.defer_fn(function()
        pcall(vim.cmd.colorscheme, colorscheme)
        vim.cmd("redraw!")

        vim.defer_fn(function()
          apply_transparency()
          -- lets plugins rebuild colours they derive from the theme
          vim.api.nvim_exec_autocmds("ColorScheme", { modeline = false })
          vim.api.nvim_exec_autocmds("VimEnter", { modeline = false })
          vim.cmd("redraw!")
        end, 5)
      end, 5)
    end)
  end,
})

-- lazy.nvim only watches spec files under lua/, so watch Omarchy's theme here.
local theme_stat = vim.uv.fs_stat(omarchy_theme)
if theme_stat then
  local reloader = require("lazy.manage.reloader")
  -- Kept in a global so that sourcing this file again restarts the same timer.
  _G.omarchy_theme_timer = _G.omarchy_theme_timer or vim.uv.new_timer()
  _G.omarchy_theme_timer:start(
    2000,
    2000,
    vim.schedule_wrap(function()
      local stat = vim.uv.fs_stat(omarchy_theme)
      -- A missing or unreadable file is a theme switch in progress; wait for
      -- the new one.
      if stat and not reloader.eq(theme_stat, stat) and read_theme() then
        theme_stat = stat
        reloader.reload({ { file = omarchy_theme, what = "changed" } })
      end
    end)
  )
end
