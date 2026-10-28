# Production appearance in the isolated lab

The copied production terminal appearance works with the server-owned PTY and survives native renderer reconstruction. This copy is a compatibility experiment. Production will load and reload configuration through Ibudo's existing configuration path; the bundled JSON is not the proposed production configuration system.

The snapshot comes from the current Ghostty config, its Gruvbox theme, and Ibudo's appearance settings:

- Maple Mono, 13 pt, including the configured italic and bold-italic faces.
- Gruvbox foreground, background, selection and 16 ANSI colors.
- Blinking bar cursor defaults.
- Transparent Ghostty rendering over regular `NSGlassEffectView`, tinted with the theme background at 0.3 opacity.

The renderer uses `TerminalTheme()` like production Ibudo, so the embedding library does not override the imported colors with its own default theme. The server loads the same copied resource for canonical color and cursor defaults. OSC resets return to those configured colors. The launcher copies the built app's resource into the lab runtime directory and includes it in the server's build identity check.

The local server was restarted as PID **75143**. The appearance test used app **76391**, shell **75181**, and recreated the native surface. All 14 checks passed. A subsequent manual reconnect through the lab UI advanced native generation 4 to 5 while retaining the same server and shell.

- [Appearance verification](evidence/appearance-2026-10-27/appearance-verification.json)
- [Exact pixel comparison](evidence/appearance-2026-10-27/pixel-comparison.json)
- [Native terminal before](evidence/appearance-2026-10-27/appearance-before.png) and [after reconnect](evidence/appearance-2026-10-27/appearance-after.png)
- [Full lab window before](evidence/appearance-2026-10-27/appearance-window-before.png) and [after manual reconnect](evidence/appearance-2026-10-27/appearance-window-after.png)

The paired native images are byte-identical in RGBA at 2930×3034. They contain the expected opaque `#ebdbb2` foreground and a transparent terminal background. The fixture covers the ANSI palette, normal/bold/italic text, Unicode and ligatures. It hides the cursor during paired captures to avoid blink differences and restores it afterward. Server foreground/background/cursor/red-palette query replies match before and after reconnect.

Full-window captures include the host glass layer and were visually inspected. They are not pixel-identical because the status text, pointer feedback and compositor can change. The lab's controls and isolated shell remain in place; this experiment concerns terminal appearance rather than reproducing all production window chrome.

The Xcode build, Go suite including configured-color reset coverage, shell/Python syntax checks, and repository file-length lint passed. Lint reported 66 warnings and no errors. The quality reviewer found no blocking issues in this slice or its evidence. Production files/configuration were not modified, and no commits were made.

To repeat:

```sh
just terminal-prototype --verify-appearance
```

The **Appearance** button runs the same check in the open lab. Results are written under `~/Library/Application Support/IbudoTerminalLab/evidence`. If a changed server binary or appearance resource requires restarting, stop only the lab with `just terminal-prototype --stop`, then launch again.
