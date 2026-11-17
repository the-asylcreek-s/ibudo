# Packaging And Distribution Architecture

Status: agreed.

Local signing update, 2026-11-17:

- Distribution is blocked until a Developer ID certificate is available.
- Local Release builds use personal-team Apple Development signing with hardened runtime,
  retaining the existing entitlements and provisioning profile for data-protection keychain access.
- Notarization, an ad-hoc variant, a keychain fallback, and signing `ibudo-remote` before
  computing its checksum are deferred.
- This update supersedes the ad-hoc signing decisions below for current local builds.

- Ibudo's first package target is a local macOS `.app` bundle.
- The first package builds only for the host architecture.
- The `.app` bundle is the first stable distribution checkpoint.
- `.dmg`, Sparkle, Developer ID signing, notarization, public releases, and auto-update are deferred.
- Helper binaries are embedded in the app bundle.
- Local helpers execute from the app bundle.
- Remote helpers are copied from the app bundle only when SSH bootstrap uploads them to a remote host.
- Helper lookup uses a manifest, not hardcoded paths.
- The package is ad-hoc signed inside-out.
- Packaging verification must prove real bundle behavior before distribution wrapping is added.

Package scope:

| Area | Decision |
| --- | --- |
| Initial artifact | `Ibudo.app` |
| Architecture | Host architecture only |
| Signing | Ad-hoc signing with `codesign --sign -` |
| Distribution wrapper | Deferred |
| Public release | Deferred |
| Auto-update | Deferred |
| Notarization | Deferred |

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
8. Ad-hoc sign nested Mach-O files and helpers.
9. Ad-hoc sign Ibudo.app.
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
- Use ad-hoc signing for the first local-only package.
- Keep the signing path close to the future Developer ID flow.
- Do not require Apple Developer credentials for the first package checkpoint.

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

- `.dmg` creation.
- Universal binary or per-architecture release matrix.
- Developer ID signing.
- Notarization and stapling.
- Sparkle or other auto-update metadata.
- Public release workflow.
- Full SSH upload/install acceptance test against a remote host.

Reference lessons:

- Muxy shows a simple SwiftPM app bundle flow with copied resources, helper executables, inside-out signing, and deferred distribution wrapping.
- cmux shows that helper binaries need versioned metadata, checksums, supported platform entries, and runtime status commands.
- Warp keeps helper version/channel rules explicit and separates remote helper setup from terminal usability.
- T3 Code validates unsigned or optionally signed artifacts before requiring platform signing secrets.
- Zed keeps remote server versions tied to the client version and verifies compatibility before enabling remote features.
