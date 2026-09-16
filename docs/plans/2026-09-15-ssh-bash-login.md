# Preserve managed Bash login behavior

## Contract

Managed saved-profile Bash sessions should report `login_shell` during user startup and interactive commands, and let Bash run `.bash_logout` itself. Keep user profiles, SSH configuration, authenticated cwd, startup deadlines, exit status, and temporary-file cleanup intact.

Modern Bash can enter through a private `ENV` startup file while retaining its login-shell identity. The wrapper must leave temporary POSIX startup mode before loading normal profiles, restoring defaults and inherited settings that POSIX startup changes. It must preserve the first readable login profile, user prompt hooks, EXIT traps, history settings, and secret isolation.

The new route is restricted to Bash 5.x, verified locally on 5.3.9 and targeted at the live host's 5.2.21. Apple's Bash 3.2 ignores the private ENV file for a login shell, including with `--noprofile`; its [startup source](https://raw.githubusercontent.com/apple-oss-distributions/bash/main/bash-3.2/shell.c) contains the relevant POSIX-mode override. Older and unrecognized versions keep the existing managed rc-file path. Explicitly inherited POSIX mode also retains its previous behavior; it can bypass the managed rc file. No version upgrade, user rc edit, or terminal command injection is part of this change.

The launcher requires bootstrap version 3, so an existing version-2 script cannot serve the first post-upgrade session. Installation and channel acquisition still share the original deadline. GNU's [startup-file documentation](https://www.gnu.org/software/bash/manual/html_node/Bash-Startup-Files.html) describes the ENV entry point and native login logout behavior; real-shell comparisons verify the resulting settings.

## Ownership and verification

- Implementation worker: Go session rendering and real-shell regression tests.
- Root: bundled helper regeneration, Debug build, isolated OpenSSH and live mega-dev checks, and documentation.
- Independent specification and quality reviews after implementation.

Verify modern Bash startup and logout on explicit exit and EOF, user EXIT traps and exit status, inherited environment and shell options, Bash 3.2 and Zsh regressions, missing-helper fallback, authenticated cwd, channel isolation, and session cleanup. The isolated OpenSSH fixture has no AcceptEnv; the live host's existing configuration stays unchanged.

The preceding latency improvement was committed as `ad44913`. This implementation remains uncommitted for review.

## Results

- Native-versus-managed Bash 5.3 comparisons passed for startup login status, interactive login status, explicit exit and EOF, native logout, user EXIT traps and exit status, profile sourcing, shell options, inherited ENV/history/mail settings, and allexport with xtrace. The comparison exposed and corrected default history/mail settings being exported under inherited allexport.
- Bash 3.2 and Zsh authenticated-cwd regressions passed. All twelve startup-file write-failure cases preserve usable-shell fallback and cleanup. The full Go helper test suite passed.
- The launcher regression failed before the version change and passed afterward: it rejects an installed version-2 script, waits for version 3, and passes the remaining shared deadline through. Both launcher tests and the two warm-reuse suites passed.
- The isolated OpenSSH daemon had no AcceptEnv configuration. Two simultaneous sessions for each of Bash 5.3, Bash 3.2, and Zsh reported independent authenticated cwd changes without exposing channel material. Bash 5.3 profiles observed login status, and native logout ran once per session. Missing publication remained usable after the deadline; temporary homes, keys, daemon, and session files were cleaned up.
- A separate temporary-home fixture on mega-dev's Bash 5.2.21 confirmed profile and interactive login status, POSIX mode off, ordinary history/mail defaults, native logout exactly once, preserved exit status 7 and user EXIT trap, and session cleanup. Real user startup files were not changed.
- Debug build, repository file-length lint with zero errors, helper regeneration/reproducibility, packaged-helper comparison, scoped Go vet, and diff checking passed. Independent specification and quality reviews passed.
- Repository-wide Go vet reports pre-existing unreachable code at `internal/remotetool/actions.go:106`; the unchanged line is present in `ad44913`. It is outside this change.
- After the authorized Debug restart, the existing adapt-dev pane restored, upgraded its integration, reached Ready, and reported both authenticated cwd and genuine Bash 5.2 login status. A fresh mega-dev pane also upgraded successfully, confirmed login status, and reported `/etc` through authenticated remote cwd. A subsequent warm mega-dev connection skipped installation, reached authenticated cwd in approximately 7.6 seconds, confirmed login status, and reported `/usr`. Test panes were closed, the profile filter cleared, and the user's adapt-dev pane left selected and Ready. Mega-dev's `.bashrc`, `.profile`, and `.bash_logout` hashes match the pre-test baseline.

Evidence is under `.build/ssh-bash-login/` and `.build/bash-login-*.log`.
