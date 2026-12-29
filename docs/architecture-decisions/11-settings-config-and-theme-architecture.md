# Settings, Config, And Theme Architecture

Status: agreed.

- Ibudo owns a TOML config file at `~/.config/ibudo/config.toml`.
- The settings GUI edits the same TOML-backed settings model.
- There is no hidden UserDefaults source of truth for app settings.
- Ibudo reads the user's Ghostty config by default from `~/.config/ghostty/config`.
- The Ghostty config path is configurable.
- Theme is app-wide, not workspace-specific.
- Ghostty-shaped settings stay Ghostty-owned where possible.
- Ibudo-shaped settings stay Ibudo-owned.
- Opacity and glass style are Ibudo-owned effective appearance settings.
- Opacity and glass style apply live and do not require a libghostty config reload.
- External edits to Ibudo TOML are hot-reloaded.
- External edits to the configured Ghostty config are hot-reloaded.

Config ownership:

| Setting family | Owner | Storage |
| --- | --- | --- |
| App layout | Ibudo | Ibudo TOML and SQLite where needed |
| Pane defaults | Ibudo | Ibudo TOML |
| Command palette | Ibudo | Ibudo TOML and SQLite search index |
| Composer | Ibudo | Ibudo TOML for settings, session memory for drafts |
| Activity log settings | Ibudo | Ibudo TOML |
| App shortcuts | Ibudo | Ibudo TOML |
| Window opacity | Ibudo | Ibudo TOML |
| Window glass style | Ibudo | Ibudo TOML |
| Terminal theme | Ghostty | Ghostty config |
| Interface font, style and size | Ibudo | Ibudo TOML (`appearance.ui_font`, `ui_font_style`, `ui_font_size`) |
| Monospace font, style, size and weight | Ghostty, overridable by Ibudo | Ghostty config, or Ibudo TOML (`appearance.mono_font`, `mono_font_style`, `mono_font_size`, `mono_font_weight`) |
| Terminal palette | Ghostty | Ghostty config |
| Terminal cursor | Ghostty | Ghostty config |
| Terminal shell integration | Ghostty/Ibudo integration layer | Ghostty config plus Ibudo overrides where required |
| Terminal keybinds | Ghostty unless conflicting with app actions | Ghostty config and Ibudo TOML |

Initial config shape:

```toml
[appearance]
theme_source = "ghostty"
theme = "gruvbox"
background_opacity = 0.5
background_glass = "regular"
sidebar_width = 400            # points when the app opens; 320 to 1200
bottom_bar = "docked"          # or "floating"
bottom_bar_pinned_sidebar = "git"  # stays beside the collapsed floating button; "none" for none
bottom_bar_faded_opacity = 0.2     # floating side groups while the pointer is away; 0 to 0.4
pane_tabs = "glass"            # or "classic"
unfocused_split_dimming = 0.6  # how much splits without focus fade; 0 to 0.8, 0 is off
floating_pane_blur = 0.5       # of the window behind the floating pane; 0 to 1, 0 is off
floating_pane_shadow = 1       # around the floating pane; 0 to 1, softer on light themes
# Optional: ui_font, ui_font_style, ui_font_size (12-20, default 13), mono_font,
# mono_font_style, mono_font_size (10-18), mono_font_weight (100-900)

[browser]
terminal_link_destination = "system_browser"  # or "embedded_browser"; web links clicked in a terminal

[files]
preview_wrap_lines = false
preview_markdown = "source"    # or "rendered"
show_dotfiles = false
show_noise = false             # build and dependency folders
noise = ["node_modules", "vendor"]  # replaces the default noise names; exact names, not globs

[git]
show_author_photos = true

[ghostty]
config_path = "~/.config/ghostty/config"
read_user_config = true

[terminal.profile.global]
shell_integration = true

[terminal]
new_pane_position = "end"   # or "after_current": a new pane opens right after the focused pane
new_tab_position = "end"    # or "after_current": a new workspace tab opens right after the current one
pane_resize_step = 30       # points a Resize Pane keybinding moves the border; 10 to 60 in steps of 10
```

The owner publishes both positions in its terminal policy, so forwarded viewers get the owner's placement. Split right and down are not affected.

Setting or resetting `mono_font` or `ui_font` to a different value removes the matching `*_font_style`, since a face name belongs to its family.

The legacy keys `terminal.profile.global.font_family` and `font_size` are still read as `appearance.mono_font` and `mono_font_size`. A new key wins over its legacy key. The settings editor removes the legacy key whenever it sets or resets the new one. Files are never rewritten otherwise.

Ghostty config pipeline:

```text
pre-recursive generated config
  -> Ibudo terminal defaults
  -> config-file = "/expanded/user/ghostty/config"
libghostty recursive config loading
  -> user ~/.config/ghostty/config
  -> nested Ghostty config-file imports
post-recursive generated config
  -> explicit Ibudo TOML terminal profile overrides
  -> pane overrides
  -> Ibudo runtime overrides
```

The post-recursive generated config must be loaded after libghostty follows recursive `config-file` imports. A single wrapper file with Ibudo overrides after the initial `config-file` line is insufficient because nested Ghostty imports can apply later and erase Ibudo-owned overrides.

Ibudo runtime override section:

```text
background-opacity = 0
background-blur = 0
```

The runtime override section prevents double opacity and double background effects. Ibudo lets libghostty parse the configured Ghostty file and its recursive imports, but applies effective window opacity and glass style itself at the native window/chrome layer.

Runtime components:

```text
ConfigWatcher
  watches Ibudo TOML
  watches configured Ghostty config path

AppearanceStore
  owns effective app appearance state
  derives app colors from Ghostty config
  emits appearance changes

WindowAppearanceController
  applies opacity to NSWindow and native chrome
  applies native macOS 26+ glass style
  syncs titlebar/chrome background

GhosttyConfigController
  loads pre-recursive generated config
  asks libghostty to recursively load Ghostty config-file imports
  loads post-recursive generated config
  reloads existing terminal surfaces
  exposes resolved terminal colors
```

Live update behavior:

| Trigger | Behavior |
| --- | --- |
| Opacity slider drag | Apply to native window and app chrome immediately |
| Glass style change | Apply native glass style immediately |
| Slider release | Commit final value to TOML immediately |
| GUI setting change | Update live model and write TOML |
| Ibudo TOML external edit | Reload, validate, and apply changed settings live |
| Ghostty config external edit | Reload libghostty config, refresh terminal surfaces, update derived colors, reapply Ibudo-owned opacity/glass |
| Config parse error | Keep current live settings, surface the error, and log activity |

Appearance rules:

- App chrome derives base colors from the resolved Ghostty theme.
- Background opacity scales chrome surfaces consistently.
- Glass is applied at the native window layer, not inside terminal cells.
- Fullscreen or platform states that cannot safely render transparency may force opacity to `1.0`.
- Terminal surfaces must be refreshed after Ghostty config reloads.
- Native panes and panels must observe `AppearanceStore`, not query Ghostty config independently.

Reference lessons:

- Warp stores opacity and window background effects as app/window settings and applies changes live.
- Warp watches `settings.toml`, reloads public settings from disk, and pushes changes into settings models.
- Warp applies background effects at the native window layer and renders workspace backgrounds from effective opacity.
- Macterm's wrapper config approach cleanly avoids double opacity/blur while preserving Ghostty config compatibility.
- Macterm derives app UI colors from Ghostty background, foreground, and palette values.
- cmux shows that config reload must refresh terminal surfaces, host backgrounds, and native chrome together to avoid stale theme state.
