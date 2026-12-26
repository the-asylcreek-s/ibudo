# Packaging And Distribution Architecture

Status: agreed.

Signing update, 2026-12-22:

- `just release-app` builds the distributable app: signed inside-out with Developer ID, hardened
  runtime and secure timestamps, then notarized, stapled and packaged in `.build/release`.
- The Developer ID provisioning profile in `signing/` authorizes the keychain access group.
  SSH credentials saved by the development-signed app stay readable, because both use the same
  Team ID. Saving and reading credentials was checked in the notarized app.
- `IbudoServer.app` is signed with `TerminalServer/TerminalServer.entitlements`. macOS holds it
  responsible for the programs in its terminals, so they can ask for the microphone, camera and
  similar only if the server has the entitlement and a usage description.
- The macOS `ibudo-remote` is signed before its checksum is written to the helper manifest.
- Install it with `python3 scripts/install-app.py .build/release/Ibudo.app /Applications/Ibudo.app`.
  There is no separate development-signed install.

Release update, 2026-12-22:

- `.github/workflows/release.yml` publishes releases to this repository. Pushing `vX.Y.Z` publishes
  the app, and its server when that server version is not published yet. Pushing `server-vX.Y.Z` publishes only
  the server. Running it by hand signs and notarizes what a release would, and publishes nothing.
- An app release embeds the published `IbudoServer.app` of its server version, unchanged. Signing the server
  again would change its signature, and every Mac that updates would be asked to restart its server.
- The signing key and the notarization key are secrets of the `release` environment, which only `main` and
  the release tags can use. They are loaded after the build, so build scripts never run beside them.
- The app is published as a signed and notarized `Ibudo.dmg`, made with `hdiutil` so that no third-party packager
  runs beside the signing key. `scripts/dmg-window.DS_Store` holds the size of its Finder window, the icon
  positions and the link to its background, `scripts/dmg-window.png`, an animated PNG that plays once. Both come
  from `design/build-dmg-window.sh`. The server stays a zip, because only the workflow uses it.
- People see the name `ibùdó`. Files, bundles and storage paths stay `Ibudo`, and Finder shows the accented name
  through `Ibudo/Localization/en.lproj/InfoPlist.strings`.
- `just release-app` is the local fallback. It signs its own server, so installing that app asks for a restart.

Update feed, 2026-12-22:

- The repository is public, so its releases are the downloads and the update feed. Every app release carries
  `appcast.xml`, and Ibudo reads `releases/latest/download/appcast.xml`. That address follows the latest
  release, so server releases must never be marked as latest.
- Ibudo uses Sparkle and its standard windows. It checks once a day and asks before it installs. Only the
  Release build of Ibudo is built with Sparkle; the Debug app has no updater.
- The feed and the DMG are signed with an EdDSA key, and the app refuses them if the signature is wrong. The
  private key is the secret `SPARKLE_PRIVATE_KEY` of the `release` environment, loaded only for the step that
  writes the feed. The owner keeps a copy.
- If that key is lost, a release with a new one still reaches installed apps, because the DMG also carries the
  Developer ID signature. Sparkle accepts that about 20 days after an app first sees a feed it cannot verify.
  Never change the key and the Developer ID certificate in the same release.
- Sparkle's `generate_appcast`, pinned with the framework, is the one third-party tool that runs beside the
  signing key. So `scripts/update-notes.py` turns the changelog into HTML itself, without a Markdown tool.
- The update window shows the notes of every version since the installed one. The feed carries them all, and
  Sparkle finds the installed version by its build number, which is the commit count of its tag.
- Updates replace the app, not the running server. If a release brings a new server, Ibudo offers the
  usual restart after it relaunches.

- Ibudo's first package target is a local macOS `.app` bundle.
- The first package builds only for the host architecture.
- The `.app` bundle is the first stable distribution checkpoint.
- Helper binaries are embedded in the app bundle.
- Local helpers execute from the app bundle.
- Remote helpers are copied from the app bundle only when SSH bootstrap uploads them to a remote host.
- Helper lookup uses a manifest, not hardcoded paths.
- The package is signed inside-out with Developer ID.
- Packaging verification must prove real bundle behavior before distribution wrapping is added.

Package scope:

| Area | Decision |
| --- | --- |
| Initial artifact | `Ibudo.app` |
| Architecture | Host architecture only |
| Signing | Developer ID |
| Distribution wrapper | `.dmg` |
| Release | GitHub workflow, public downloads |
| Auto-update | Sparkle, from GitHub releases |
| Notarization | GitHub workflow, or `just release-app` |

App bundle layout:

```text
Ibudo.app
  Contents
    Info.plist
    MacOS
      Ibudo
    Resources
      helper-manifest.json
      bin
        ibudo-local
        ibudo-remote/<os>-<arch>/ibudo-remote
      web
        bundled web surfaces when needed
```

Helper manifest:

```json
{
  "version": 1,
  "helpers": [
    {
      "name": "ibudo-remote",
      "version": "0.1.0",
      "os": "linux",
      "arch": "arm64",
      "path": "bin/ibudo-remote/linux-arm64/ibudo-remote",
      "sha256": "0000000000000000000000000000000000000000000000000000000000000000",
      "capabilities": ["fs.home", "fs.list", "fs.stat", "fs.read"]
    }
  ]
}
```

Manifest rules:

- Paths are relative to `Contents/Resources`.
- Every helper entry includes `name`, `version`, `os`, `arch`, `path`, `sha256`, and `capabilities`.
- The manifest is generated or validated during packaging.
- The app treats the manifest as the source of truth for helper availability.
- Checksum mismatch is a hard refusal for execution and upload.
- Capability mismatch disables only the helper-backed feature.

Packaging flow:

```text
1. Build Ibudo for the host architecture.
2. Build or collect local and remote helper binaries.
3. Create Ibudo.app/Contents structure.
4. Copy the main executable, helpers, Info.plist, and bundled resources.
5. Set helper permissions to 0755.
6. Compute helper SHA-256 values.
7. Generate or validate helper-manifest.json.
8. Sign nested Mach-O files and helpers.
9. Sign Ibudo.app.
10. Verify bundle layout, manifest integrity, executable permissions, and codesign.
```

Component boundaries:

| Component | Responsibility |
| --- | --- |
| `PackageApp` | Build the host-arch `.app`, copy resources, generate manifest, sign, and verify. |
| `HelperManifest` | Decode and validate helper metadata from bundled JSON. |
| `BundleHelperLocator` | Resolve helpers by name, platform, architecture, version, and capability. |
| `HelperIntegrityVerifier` | Verify executable permissions and SHA-256 before execution or upload. |
| `PackageSmokeCheck` | Prove the packaged artifact can be inspected and launched far enough to initialize helper lookup. |

Runtime helper behavior:

| Situation | Behavior |
| --- | --- |
| Local helper requested | Select host `darwin` entry, verify checksum, execute bundled path. |
| Remote helper requested | Select remote OS/arch entry, verify checksum, hand path to SSH bootstrap for upload. |
| Manifest missing | Helper-backed features are unavailable and diagnostics record the failure. |
| Platform unsupported | Remote helper-backed features are unavailable for that host. |
| Checksum mismatch | Refuse to execute or upload the helper. |
| Capability missing | Keep the pane/session usable and disable the specific helper-backed action. |
| Helper launch/upload failure | Preserve base local terminal or SSH terminal behavior and record diagnostics. |

Signing rules:

- Sign nested binaries before signing the app bundle.
- Sign every Mach-O helper in `Contents/Resources`.

Permission rules:

- Bundled helpers must be executable.
- Remote upload sets the installed helper to `0755`.
- Remote relay token and metadata files keep the `0600` behavior defined by SSH architecture.
- Local helper execution should not create app-owned helper copies unless runtime evidence shows bundle execution is insufficient.

Failure behavior:

| Failure | Behavior |
| --- | --- |
| Missing main executable | Packaging fails. |
| Missing required helper | Packaging fails. |
| Unsupported host architecture | Packaging fails. |
| Invalid `Info.plist` | Packaging fails. |
| Manifest checksum mismatch | Packaging fails. |
| Helper not executable | Packaging fails. |
| `codesign --verify` failure | Packaging fails. |
| Runtime manifest failure | Helper-backed features degrade. |
| Runtime helper integrity failure | Helper execution/upload is refused. |

Testing:

| Area | Coverage |
| --- | --- |
| Package smoke | `build/Ibudo.app` is produced. |
| Bundle layout | Required `Contents` paths exist. |
| Manifest parsing | JSON parses and required helper fields are present. |
| Manifest integrity | Every manifest checksum matches its bundled file. |
| Permissions | Helper files are executable. |
| Signing | `codesign --verify --deep --strict build/Ibudo.app` passes. |
| Helper locator | Host helper selection works and unsupported/mismatched entries are rejected. |
| Launch smoke | Packaged app launches far enough to initialize helper lookup when an app target exists. |

Deferred work:

- Universal binary or per-architecture release matrix.
- Full SSH upload/install acceptance test against a remote host.

Reference lessons:

- Muxy shows a simple SwiftPM app bundle flow with copied resources, helper executables, inside-out signing, and deferred distribution wrapping.
- cmux shows that helper binaries need versioned metadata, checksums, supported platform entries, and runtime status commands.
- Warp keeps helper version/channel rules explicit and separates remote helper setup from terminal usability.
- T3 Code validates unsigned or optionally signed artifacts before requiring platform signing secrets.
- Zed keeps remote server versions tied to the client version and verifies compatibility before enabling remote features.
