# Settings & Appearance

Open Settings with **`⌘,`** (or `⌘K` → **Open Settings**). Every setting in the UI is backed by **`~/.config/ibudo/config.toml`**, which you can also edit directly. Most changes apply immediately; a few (like Ghostty reload or cache TTL) apply on reload or restart.

Settings includes search across all sections, font previews, and per-setting undo buttons.

---

## Highlights worth knowing

### Floating bottom bar

By default, the bottom bar sits **docked** below your panes. Switch **Settings → Appearance → Bottom bar** to **Floating** (`bottom_bar = "floating"`) for glass controls overlaid over the bottom of your panes:

- **Pinned sidebar (`bottom_bar_pinned_sidebar`):** chooses which sidebar button stays visible next to the collapsed floating menu (defaults to `git`; set to `none` to hide it).
- **Faded bar opacity (`bottom_bar_faded_opacity`):** controls how visible the floating bar's side groups stay when the pointer moves away (`0` hides them completely; default `0.2`).

### Themes & window glass

- **Theme picker:** in **Settings → Appearance**, pick from installed/bundled themes, Ghostty themes, or search and download VS Code themes from Open VSX. By default (`theme_source = "default"`), ibùdó inherits your Ghostty colors or falls back to a bundled theme following macOS light/dark mode.
- **Window transparency & glass:** adjust **Background opacity** (`background_opacity`, default `0.5`) and **Background glass** (`off`, `regular`, `clear`).
- **Pane chrome:** choose between **Glass** (default) and **Classic** (underline) pane header tabs (`pane_tabs`), and adjust **Dim unfocused splits** (`unfocused_split_dimming`, default `0.6`; `0` turns dimming off).
- **Floating pane:** adjust **Floating pane blur** (`floating_pane_blur`, default `0.5`), which blurs the window behind the [floating pane](panes-and-layouts.md#floating-pane), and **Floating pane shadow** (`floating_pane_shadow`, default `1`). Both go from `0` (off) to `1`. Light themes use a softer shadow.
- **Fonts:** set separate interface (`ui_font*`) and monospace (`mono_font*`, including variable font weight) fonts. Unset monospace fonts fall back to your Ghostty config, then the system monospaced font.

### Ghostty config integration

By default (`ghostty.read_user_config = true`), ibùdó reads your Ghostty configuration from `~/.config/ghostty/config` (configurable via `ghostty.config_path`) so your terminal appearance carries over automatically.

### Custom noise filters

In **Settings → Files & Git** (or `[files].noise` in `config.toml`), customize the exact file and folder names hidden by default in the **Files** sidebar and **`⌘P`** file search. Changes apply immediately across local directories and SSH hosts.

---

## `config.toml` reference

| Section | Key settings |
| --- | --- |
| `[appearance]` | `theme_source`, `theme`, `background_opacity`, `background_glass`, `bottom_bar` (`docked` / `floating`), `bottom_bar_pinned_sidebar`, `bottom_bar_faded_opacity`, `pane_tabs` (`glass` / `classic`), `unfocused_split_dimming`, `floating_pane_blur`, `floating_pane_shadow`, `sidebar_width` (`320`–`1200`), `ui_font*`, `mono_font*` |
| `[terminal]` | `when_last_pane_exits`, `new_pane_position`, `new_tab_position`, `pane_resize_step`, `nvim_discovery`, `tmux_discovery` |
| `[terminal.profile.global]` | `shell_integration` |
| `[terminal.programs.<id>]` | `name`, `command`, `folder`, `open_in` (`pane` / `split_right` / `split_down` / `tab` / `floating`), `close_on_quit` (`true`). See [Programs](panes-and-layouts.md#programs) |
| `[ghostty]` | `config_path`, `read_user_config` |
| `[browser]` | `default_search_engine`, `pull_request_open_destination`, `terminal_link_destination` |
| `[files]` | `preview_wrap_lines`, `preview_markdown` (`source` / `rendered`), `show_dotfiles`, `show_noise`, `noise` |
| `[git]` | `show_author_photos` |
| `[keymap]` | `leader` (default `"ctrl-,"`), `leader_timeout_ms` (`500`), `palette_number_hint_delay_ms` (`200`) |
| `[notifications]` | `macos_enabled`, `sound_enabled`, `dock_badge_enabled` |
| `[session]` | `restore_on_startup` (`last_session` / `empty`) |
| `[storage]` | `github_cache_ttl_minutes` (`10`), `runtime_log_retention_days` (`7`) |
| `[downloads]` | `directory` (unset asks where to save each remote file preview download) |

---

## Where ibùdó stores files

| Path | Purpose |
| --- | --- |
| `~/.config/ibudo/config.toml` | App preferences and appearance |
| `~/.config/ibudo/keymap.jsonc` | Layered keybinding changes (see [Command Palette & Keybindings](command-palette-and-shortcuts.md)) |
| `~/.ibudo/integrations/ibudo.nvim` | Bundled Neovim plugin refreshed automatically on launch |
| `~/Library/Application Support/Ibudo/` | Local database, terminal server socket, and runtime logs |
| `/tmp/ibudo-<uid>/Ibudo/` | App local control socket (`endpoint.json` / `c.sock`) |

You can also inspect config status, open config files, and view diagnostics from **Settings → Config & Diagnostics**.
