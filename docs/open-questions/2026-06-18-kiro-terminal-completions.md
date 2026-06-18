# Kiro terminal completions in Ibudo

Kiro CLI completions worked in Ibudo after temporarily spoofing the Debug app bundle identifier to `com.mitchellh.ghostty`.

Observed working state:

- `front_bundle=com.mitchellh.ghostty`
- `shell_bundle=com.mitchellh.ghostty`
- `Q_TERM=2.8.1`
- Kiro completions became visible in the embedded terminal.

Observed failing state:

- `front_bundle=com.ibudo.app` or `com.ibudo.app.debug`
- `shell_bundle=com.ibudo.app` or `com.ibudo.app.debug`
- `Q_TERM=2.8.1`
- Kiro's figterm session reported `figterm_terminal=Ghostty`, but completions did not appear.

Diagnosis:

Kiro's shell/figterm side can identify the session as Ghostty, but the desktop autocomplete layer gates support on the frontmost macOS app bundle identifier. Ibudo's bundle identifiers are not in Kiro's supported terminal allowlist, so the desktop layer disables autocomplete for the focused Ibudo window.

Temporary workaround:

Set the Debug-only `PRODUCT_BUNDLE_IDENTIFIER` for `Ibudo` and `IbudoDebug` to `com.mitchellh.ghostty`, run `just generate`, clean/rebuild, and launch the Debug app. Do not ship this in Release because it collides with real Ghostty's macOS identity.

Preferred fix:

Ask Kiro/AWS to add Ibudo bundle identifiers as a supported macOS terminal with input-method positioning:

- `com.ibudo.app`
- `com.ibudo.app.debug`

Request path:

- Run `kiro-cli issue "Autocomplete does not work in Ibudo terminal because com.ibudo.app is not in the supported macOS terminal bundle allowlist."`
- Or file an issue in `aws/amazon-q-developer-cli`.

Include:

- `front_bundle=com.ibudo.app` or `com.ibudo.app.debug`
- `shell_bundle=com.ibudo.app` or `com.ibudo.app.debug`
- `Q_TERM=2.8.1`
- `figterm_terminal=Ghostty`
- Confirmation that spoofing Debug to `com.mitchellh.ghostty` makes completions appear.

