project := "Ibudo.xcodeproj"
scheme := "Ibudo"
debug_scheme := "IbudoDebug"
destination := "platform=macOS,arch=arm64"
derived_data := "~/Library/Developer/Xcode/DerivedData/ibudo-dev"
swift_sources := "Package.swift Ibudo IbudoAppShell IbudoBrowserRuntime IbudoCommands IbudoCore IbudoDiagnostics IbudoDiffRuntime IbudoPaneRuntime IbudoServices IbudoStorage IbudoTerminalRuntime IbudoTests IbudoWebAssets SwiftPMTests Tools"

default:
    @just --list

remote-helper-format:
    cd RemoteHelpers/ibudo-remote && go fmt ./...

remote-helper-lint:
    cd RemoteHelpers/ibudo-remote && go vet ./...

remote-helper-test:
    cd RemoteHelpers/ibudo-remote && go test ./...

remote-helper-sync:
    ./scripts/build-ibudo-remote.sh

remote-helper-verify:
    ./scripts/verify-ibudo-remote-bundle.sh

remote-helper-verify-fresh:
    ./scripts/build-ibudo-remote.sh --check

terminal-server-format:
    cd TerminalServer && go fmt ./...

terminal-server-build:
    ./scripts/build-terminal-server.sh

terminal-server-lint: terminal-server-build
    ./scripts/build-terminal-server.sh go vet ./...

terminal-server-test: terminal-server-build
    ./scripts/build-terminal-server.sh go test -race -count=1 ./...

# Swift exports the native fixtures; the Go server must read them identically.
terminal-server-interop-test: terminal-server-build
    #!/usr/bin/env sh
    set -eu
    dir="$(pwd)/.build/storage-interop"
    rm -rf "$dir"
    mkdir -p "$dir"
    IBUDO_STORAGE_INTEROP_FIXTURE="$dir/server.sqlite" swift test --no-parallel --filter 'DatabaseServerInteropSwiftPMTests/exportNativeFixture'
    IBUDO_SSH_IMPORT_FIXTURE="$dir/ssh-import" swift test --no-parallel --filter 'OpenSSHServerInteropSwiftPMTests/exportNativePreviews'
    IBUDO_STORAGE_INTEROP_FIXTURE="$dir/server.sqlite" IBUDO_SSH_IMPORT_FIXTURE="$dir/ssh-import" ./scripts/build-terminal-server.sh go test -count=1 -v -run '^(TestSSH|TestSessionNativeInterop$|TestHostStorage|TestStorageNativeSchemaInterop$)' . > "$dir/go-test.log" 2>&1 || { cat "$dir/go-test.log"; exit 1; }
    if grep -E 'requires native|not exported' "$dir/go-test.log"; then exit 1; fi
    grep -cE '^--- PASS' "$dir/go-test.log"
    ./scripts/build-terminal-server.sh go test -c -o "$dir/owner-fixture" .
    IBUDO_RESTART_TEST_HELPER="$dir/owner-fixture" swift test --no-parallel --filter LocalOwnerProcessReplacementTests
    IBUDO_SESSION_INTEROP_RESULT="$dir/server.sqlite.session.json" IBUDO_SESSION_INTEROP_DATABASE="$dir/server.sqlite.session.sqlite" swift test --no-parallel --filter 'SessionServerInteropSwiftPMTests'

# Standalone public-API checks; binary snapshots are not the native client's wire format.
terminal-server-vt1-probe: terminal-server-build
    ./TerminalServer/Experiments/run-vt1-probe.sh

terminal-server-verify-fresh:
    ./scripts/build-terminal-server.sh --check

terminal-server-verify-startup helper=".build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/terminal-server": terminal-server-build
    python3 TerminalServer/verify-startup.py "{{helper}}"

# Ghostty 5ebe501a with vendor patches 0023 and 0024, built into vendor/libghostty-spm/BinaryTarget.
ghosttykit-build:
    ./scripts/build-ghosttykit.sh

ghosttykit-verify-fresh:
    ./scripts/build-ghosttykit.sh --check

remote-helper-verify-app-bundles: build build-debug-app
    #!/usr/bin/env sh
    set -eu
    product_path() {
      scheme_name="$1"
      settings="$(xcodebuild -project "{{project}}" -scheme "$scheme_name" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings)"
      target_build_dir="$(printf '%s\n' "$settings" | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
      full_product_name="$(printf '%s\n' "$settings" | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
      test -n "$target_build_dir"
      test -n "$full_product_name"
      printf '%s/%s\n' "$target_build_dir" "$full_product_name"
    }
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$(product_path "{{scheme}}")/Contents/Resources/remote-helpers"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$(product_path "{{debug_scheme}}")/Contents/Resources/remote-helpers"

keymap-schema-generate:
    swift run ibudo-keymap-schema --write Ibudo/schemas/keymap.schema.json

keymap-schema-check:
    swift run ibudo-keymap-schema --check Ibudo/schemas/keymap.schema.json

keymap-schema-test: keymap-schema-check
    swift test --filter KeymapJSONSchemaSwiftPMTests
    nvim --headless -u NONE -i NONE -n -l scripts/verify-keymap-schema.lua Ibudo/schemas/keymap.schema.json

# Every app build embeds the terminal server and links the patched GhosttyKit, so build both first.
generate: keymap-schema-check ghosttykit-build terminal-server-build
    xcodegen generate --spec project.yml

format:
    swift-format format --recursive --in-place {{swift_sources}}
    swiftlint --fix --no-cache {{swift_sources}}

format-check:
    swift-format lint --recursive {{swift_sources}}

lint:
    swiftlint lint --no-cache

build: generate
    xcodebuild build -project {{project}} -scheme {{scheme}} -destination '{{destination}}' -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES -derivedDataPath {{derived_data}}

# Local Release build retains app_settings personal-team signing and provisioning.
build-release-app: generate
    xcodebuild build -project {{project}} -scheme {{scheme}} -configuration Release -destination '{{destination}}' -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES -derivedDataPath {{derived_data}}

build-debug-app: generate
    xcodebuild build -project {{project}} -scheme {{debug_scheme}} -destination '{{destination}}' -allowProvisioningUpdates ONLY_ACTIVE_ARCH=YES -derivedDataPath {{derived_data}}

open-app: generate
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
    open "$target_build_dir/$full_product_name"

run: build open-app

run-debug-app: build-debug-app
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{debug_scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    app_executable="$target_build_dir/IbudoDebug.app/Contents/MacOS/IbudoDebug"
    test -x "$app_executable"
    "$app_executable"

copy-app: build-release-app remote-helper-verify-fresh
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -configuration Release -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -configuration Release -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
    if [ -z "$target_build_dir" ] || [ -z "$full_product_name" ]; then
      echo "Unable to resolve built app path" >&2
      exit 1
    fi
    case "$full_product_name" in
      *.app) ;;
      *)
        echo "Expected an app bundle, got $full_product_name" >&2
        exit 1
        ;;
    esac
    app_path="$target_build_dir/$full_product_name"
    destination="/Applications/$full_product_name"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$app_path/Contents/Resources/remote-helpers"
    python3 scripts/install-app.py "$app_path" "$destination"

test: generate
    xcodebuild test -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

unit-test: generate
    xcodebuild test -project {{project}} -scheme IbudoUnitTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

swiftpm-test:
    swift test --no-parallel

bonsplit-test:
    swift test --package-path vendor/bonsplit

component-test: generate
    xcodebuild test -project {{project}} -scheme IbudoComponentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

environment-test: generate
    xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

ssh-remote-capability-acceptance-test: generate
    IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SSHRemoteCapabilityOpenSSHAcceptanceTests -only-testing:IbudoEnvironmentTests/SSHRemoteCapabilityRegistryOpenSSHAcceptanceTests

ssh-remote-cwd-acceptance-test: generate
    IBUDO_SSH_REMOTE_CWD_ACCEPTANCE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SSHRemoteCWDOpenSSHAcceptanceTests

file-watch-smoke-test: generate
    IBUDO_REAL_FILE_WATCHER_SMOKE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/FileWatchProductionSmokeTests

integration-test: generate
    xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

ssh-credential-keychain-protected-add: generate
    #!/usr/bin/env sh
    set -eu
    development_team="${IBUDO_SSH_CREDENTIAL_DEVELOPMENT_TEAM:-}"
    if [ -z "$development_team" ]; then
      echo "IBUDO_SSH_CREDENTIAL_DEVELOPMENT_TEAM is required" >&2
      exit 1
    fi
    acceptance_parent="${TMPDIR:-/private/tmp}"
    acceptance_root="$(mktemp -d "${acceptance_parent%/}/ibudo-ssh-credential-acceptance.XXXXXX")"
    case "$acceptance_root" in
      "${acceptance_parent%/}/ibudo-ssh-credential-acceptance."*) ;;
      *) echo "Refusing unsafe acceptance root" >&2; exit 1 ;;
    esac
    cleanup() {
      case "$acceptance_root" in
        "${acceptance_parent%/}/ibudo-ssh-credential-acceptance."*) rm -rf -- "$acceptance_root" ;;
        *) echo "Refusing unsafe acceptance cleanup" >&2; exit 1 ;;
      esac
    }
    trap cleanup EXIT HUP INT TERM
    IBUDO_SSH_CREDENTIAL_PROTECTED_ADD=1 IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT="$acceptance_root" IBUDO_SSH_CREDENTIAL_DEVELOPMENT_TEAM="$development_team" xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' -allowProvisioningUpdates DEVELOPMENT_TEAM="$development_team" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoIntegrationTests/SSHCredentialKeychainProtectedAddTests/testProtectedAddAndExactCleanupInSignedPrivateGroup
    cleanup
    trap - EXIT HUP INT TERM
    test ! -e "$acceptance_root"

ssh-secret-insertion-acceptance: generate
    #!/usr/bin/env sh
    set -eu
    development_team="${IBUDO_SSH_SECRET_INSERTION_DEVELOPMENT_TEAM:-}"
    if [ -z "$development_team" ]; then
      echo "IBUDO_SSH_SECRET_INSERTION_DEVELOPMENT_TEAM is required" >&2
      exit 1
    fi
    acceptance_parent="${TMPDIR:-/private/tmp}"
    acceptance_root="$(mktemp -d "${acceptance_parent%/}/ibudo-ssh-credential-acceptance.XXXXXX")"
    case "$acceptance_root" in
      "${acceptance_parent%/}/ibudo-ssh-credential-acceptance."*) ;;
      *) echo "Refusing unsafe acceptance root" >&2; exit 1 ;;
    esac
    cleanup() {
      case "$acceptance_root" in
        "${acceptance_parent%/}/ibudo-ssh-credential-acceptance."*) rm -rf -- "$acceptance_root" ;;
        *) echo "Refusing unsafe acceptance cleanup" >&2; exit 1 ;;
      esac
    }
    trap cleanup EXIT HUP INT TERM
    IBUDO_SSH_CREDENTIAL_PROTECTED_ADD=1 IBUDO_SSH_SECRET_INSERTION_SIGNED_ACCEPTANCE=1 IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT="$acceptance_root" IBUDO_SSH_SECRET_INSERTION_DEVELOPMENT_TEAM="$development_team" xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' -allowProvisioningUpdates DEVELOPMENT_TEAM="$development_team" CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development" CODE_SIGNING_ALLOWED=YES CODE_SIGNING_REQUIRED=YES ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoIntegrationTests/SSHSecretInsertionSignedHostAcceptanceTests/testProtectedRetrievalReachesProductionComposedProfilePTYAndRealRaceFailsClosed
    cleanup
    trap - EXIT HUP INT TERM
    test ! -e "$acceptance_root"

ssh-secret-insertion-ui-evidence: build-debug-app
    #!/usr/bin/env sh
    set -eu
    evidence_outcome="${IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_OUTCOME:-success}"
    case "$evidence_outcome" in
      success|unavailable|cancelled|denied|missing|locked|delayed_success|delivery_failed|delivery_partial) ;;
      *) echo "Unsupported IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_OUTCOME: $evidence_outcome" >&2; exit 1 ;;
    esac
    evidence_keymap="${IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_KEYMAP:-0}"
    case "$evidence_keymap" in
      0|1) ;;
      *) echo "IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_KEYMAP must be 0 or 1" >&2; exit 1 ;;
    esac
    evidence_parent="${TMPDIR:-/private/tmp}"
    evidence_root="$(mktemp -d "${evidence_parent%/}/ibudo-ssh-credential-acceptance.XXXXXX")"
    case "$evidence_root" in
      "${evidence_parent%/}/ibudo-ssh-credential-acceptance."*) ;;
      *) echo "Refusing unsafe evidence root" >&2; exit 1 ;;
    esac
    cleanup() {
      case "$evidence_root" in
        "${evidence_parent%/}/ibudo-ssh-credential-acceptance."*) rm -rf -- "$evidence_root" ;;
        *) echo "Refusing unsafe evidence cleanup" >&2; exit 1 ;;
      esac
    }
    trap cleanup EXIT HUP INT TERM
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{debug_scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    app_executable="$target_build_dir/IbudoDebug.app/Contents/MacOS/IbudoDebug"
    test -x "$app_executable"
    IBUDO_SSH_CREDENTIAL_PROTECTED_ADD=1 IBUDO_SSH_CREDENTIAL_ACCEPTANCE_STORAGE_ROOT="$evidence_root" IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE=1 IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_OUTCOME="$evidence_outcome" IBUDO_SSH_SECRET_INSERTION_UI_EVIDENCE_KEYMAP="$evidence_keymap" "$app_executable"
    cleanup
    trap - EXIT HUP INT TERM
    test ! -e "$evidence_root"

build-for-testing test_scheme="IbudoUnitTests": generate
    xcodebuild build-for-testing -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

test-without-building test_scheme="IbudoUnitTests":
    xcodebuild test-without-building -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

focused-test test_scheme test_selector: generate
    xcodebuild test -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:{{test_selector}}

session-restore-sqlite-inspection-test db_path="$HOME/Library/Caches/ibudo-session-restore-inspection.sqlite": generate
    #!/usr/bin/env sh
    set -eu
    db_path="{{db_path}}"
    rm -f "$db_path" "$db_path-shm" "$db_path-wal"
    IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL="$db_path" xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SessionRestoreSQLiteInspectionTests/testPreservesWorkspaceRowsAfterRuntimeRestore
    sqlite3 "$db_path" <<'SQL'
    .headers on
    .mode column
    select 'session_windows' as table_name, count(*) as row_count from session_windows;
    select 'session_workspaces' as table_name, count(*) as row_count from session_workspaces;
    select 'session_workspace_tabs' as table_name, count(*) as row_count from session_workspace_tabs;
    select 'session_pane_tabs' as table_name, count(*) as row_count from session_pane_tabs;
    select 'session_layout_snapshots' as table_name, count(*) as row_count from session_layout_snapshots;
    select id, selected_workspace_id, json_extract(payload, '$.selectedWorkspaceID') as payload_selected_workspace_id from session_windows order by id;
    select id, position, json_extract(payload, '$.name') as name, json_extract(payload, '$.selectedWorkspaceTabID') as selected_workspace_tab_id from session_workspaces order by position;
    select id, workspace_id, position, json_extract(payload, '$.workspaceID') as payload_workspace_id from session_workspace_tabs order by workspace_id, position;
    select id, workspace_tab_id, position, kind, json_extract(payload, '$.terminalContext.requestedCWD') as requested_cwd, json_extract(payload, '$.terminalContext.reportedCWD') as reported_cwd from session_pane_tabs order by workspace_tab_id, position;
    select workspace_tab_id, layout_version, json_extract(payload, '$.layoutState.root') as layout_root from session_layout_snapshots order by workspace_tab_id;
    SQL

session-persistence-sqlite-inspection-test db_path="$HOME/Library/Caches/ibudo-session-persistence-inspection.sqlite": generate
    #!/usr/bin/env sh
    set -eu
    db_path="{{db_path}}"
    rm -f "$db_path" "$db_path-shm" "$db_path-wal"
    IBUDO_SESSION_RESTORE_SQLITE_INSPECTION_DATABASE_URL="$db_path" xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SessionPersistenceSQLiteInspectionTests/testPersistsProductionDispatchSnapshot
    sqlite3 "$db_path" <<'SQL'
    .headers on
    .mode column
    select 'session_windows' as table_name, count(*) as row_count from session_windows;
    select 'session_workspaces' as table_name, count(*) as row_count from session_workspaces;
    select 'session_workspace_tabs' as table_name, count(*) as row_count from session_workspace_tabs;
    select 'session_pane_tabs' as table_name, count(*) as row_count from session_pane_tabs;
    select 'session_layout_snapshots' as table_name, count(*) as row_count from session_layout_snapshots;
    SQL

slow-test-audit test_scheme="IbudoIntegrationTests" result_bundle="$HOME/Desktop/ibudo-tests.xcresult": generate
    rm -rf "{{result_bundle}}"
    xcodebuild test -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -resultBundlePath "{{result_bundle}}"

check: format-check lint

install-app-test:
    python3 -B -m unittest discover -s scripts -p 'test_install_app.py'

verify: check swiftpm-test unit-test component-test integration-test remote-helper-lint remote-helper-test remote-helper-verify-fresh terminal-server-lint terminal-server-test terminal-server-interop-test install-app-test

verify-packaging: remote-helper-verify-fresh remote-helper-verify-app-bundles install-app-test

# Native syntax highlighting assets used by the SwiftUI/AppKit diff views.
native-syntax-install:
    cd NativeSyntax && mise exec -- pnpm install --frozen-lockfile

native-syntax-build:
    cd NativeSyntax && mise exec -- pnpm build
