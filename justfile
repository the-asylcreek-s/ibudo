project := "Ibudo.xcodeproj"
scheme := "Ibudo"
debug_scheme := "IbudoDebug"
destination := "platform=macOS,arch=arm64"
derived_data := "~/Library/Developer/Xcode/DerivedData/ibudo-dev"
# Fails a hung test instead of blocking the shared test lock; the slowest unit/component test takes about 3 s.
# Hosted runs (test, integration-test) keep XCTest's default allowance because their durations are unmeasured;
# focused-test and test-without-building apply test_timeouts even when given the hosted scheme.
test_timeouts := "-test-timeouts-enabled YES -default-test-execution-time-allowance 60 -maximum-test-execution-time-allowance 120"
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
    ./scripts/build-terminal-server.sh go test -race -count=1 -p 4 -parallel 8 ./internal/server ./...
    ./scripts/build-terminal-server.sh go test -race -count=1 -tags ibudo_debug -run 'Pause' ./internal/server ./internal/github

# Signs with the developer identity and needs network for the revocation check.
terminal-server-test-signed-owner:
    IBUDO_SIGNED_OWNER_ACCEPTANCE=1 ./scripts/build-terminal-server.sh go test -race -count=1 -v ./internal/server -run 'TestHostPeerSignedOwner$'

# Swift exports the native fixtures; the Go server must read them identically.
terminal-server-interop-test: terminal-server-build
    #!/usr/bin/env sh
    set -eu
    dir="$(pwd)/.build/storage-interop"
    rm -rf "$dir"
    mkdir -p "$dir"
    swift build --build-tests
    dev="${DEVELOPER_DIR:-$(xcode-select -p)}"
    helper="$dev/Toolchains/XcodeDefault.xctoolchain/usr/libexec/swift/pm/swiftpm-testing-helper"
    fw="$dev/Platforms/MacOSX.platform/Developer/Library/Frameworks"
    lib="$dev/Platforms/MacOSX.platform/Developer/usr/lib"
    bin="$(swift build --show-bin-path)"
    if [ -x "$helper" ] && [ -d "$bin/IbudoStorageSwiftPMTests.xctest" ] && [ -d "$bin/IbudoServicesSwiftPMTests.xctest" ]; then
      IBUDO_STORAGE_INTEROP_FIXTURE="$dir/server.sqlite" DYLD_FRAMEWORK_PATH="$fw" DYLD_LIBRARY_PATH="$lib" \
        "$helper" --test-bundle-path "$bin/IbudoStorageSwiftPMTests.xctest/Contents/MacOS/IbudoStorageSwiftPMTests" --testing-library swift-testing --filter 'DatabaseServerInteropSwiftPMTests/exportNativeFixture' &
      p1=$!
      IBUDO_SSH_IMPORT_FIXTURE="$dir/ssh-import" DYLD_FRAMEWORK_PATH="$fw" DYLD_LIBRARY_PATH="$lib" \
        "$helper" --test-bundle-path "$bin/IbudoServicesSwiftPMTests.xctest/Contents/MacOS/IbudoServicesSwiftPMTests" --testing-library swift-testing --filter 'OpenSSHServerInteropSwiftPMTests/exportNativePreviews' &
      p2=$!
      wait "$p1"
      wait "$p2"
    else
      IBUDO_STORAGE_INTEROP_FIXTURE="$dir/server.sqlite" IBUDO_SSH_IMPORT_FIXTURE="$dir/ssh-import" swift test --skip-build --filter 'DatabaseServerInteropSwiftPMTests/exportNativeFixture|OpenSSHServerInteropSwiftPMTests/exportNativePreviews'
    fi
    IBUDO_STORAGE_INTEROP_FIXTURE="$dir/server.sqlite" IBUDO_SSH_IMPORT_FIXTURE="$dir/ssh-import" ./scripts/build-terminal-server.sh go test -count=1 -v -run '^(TestSSH(Exchange|Import|Profile|Credential|Arguments|Favorite|Recovery|InvalidProfile|UUID|Individual|Slave)|TestSessionNativeInterop$|TestHostStorage(AdoptsNative|Refuses|FreshSchema)|TestStorageNativeSchemaInterop$)' ./internal/server ./internal/sshprofile > "$dir/go-test.log" 2>&1 || { cat "$dir/go-test.log"; exit 1; }
    if grep -E 'requires native|not exported' "$dir/go-test.log"; then exit 1; fi
    grep -cE '^--- PASS' "$dir/go-test.log"
    if [ -x "$helper" ] && [ -d "$bin/IbudoStorageSwiftPMTests.xctest" ]; then
      IBUDO_SESSION_INTEROP_RESULT="$dir/server.sqlite.session.json" IBUDO_SESSION_INTEROP_DATABASE="$dir/server.sqlite.session.sqlite" DYLD_FRAMEWORK_PATH="$fw" DYLD_LIBRARY_PATH="$lib" \
        "$helper" --test-bundle-path "$bin/IbudoStorageSwiftPMTests.xctest/Contents/MacOS/IbudoStorageSwiftPMTests" --testing-library swift-testing --filter 'SessionServerInteropSwiftPMTests'
    else
      IBUDO_SESSION_INTEROP_RESULT="$dir/server.sqlite.session.json" IBUDO_SESSION_INTEROP_DATABASE="$dir/server.sqlite.session.sqlite" swift test --skip-build --filter 'SessionServerInteropSwiftPMTests'
    fi

# Standalone public-API checks; binary snapshots are not the native client's wire format.
terminal-server-vt1-probe: terminal-server-build
    ./TerminalServer/Experiments/run-vt1-probe.sh

terminal-server-verify-fresh:
    ./scripts/build-terminal-server.sh --check

terminal-server-verify-startup helper=".build/terminal-server/IbudoTerminalServer.app/Contents/MacOS/terminal-server": terminal-server-build
    python3 TerminalServer/verify-startup.py "{{helper}}"

# Ghostty 4344d66f with Ibudo patches 0024–0028, built into vendor/libghostty-spm/BinaryTarget.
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
    app="$(product_path "{{scheme}}")"
    debug_app="$(product_path "{{debug_scheme}}")"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$app/Contents/Resources/remote-helpers"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$debug_app/Contents/Resources/remote-helpers"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$app/Contents/Helpers/$(basename "$app" .app)Server.app/Contents/Resources/remote-helpers"
    ./scripts/verify-ibudo-remote-bundle.sh --compare-shipping "$debug_app/Contents/Helpers/$(basename "$debug_app" .app)Server.app/Contents/Resources/remote-helpers"

keymap-schema-generate:
    swift run ibudo-keymap-schema --write Ibudo/schemas/keymap.schema.json

keymap-schema-check:
    swift run ibudo-keymap-schema --check Ibudo/schemas/keymap.schema.json

keymap-schema-test: keymap-schema-check
    swift test --filter KeymapJSONSchemaSwiftPMTests
    nvim --headless -u NONE -i NONE -n -l scripts/verify-keymap-schema.lua Ibudo/schemas/keymap.schema.json

# Every app build embeds the terminal server and links the patched GhosttyKit, so build both first.
generate: keymap-schema-check ghosttykit-build terminal-server-build
    #!/usr/bin/env sh
    set -eu
    test -d "{{project}}" || rm -f .build/xcodegen.cache
    xcodegen generate --spec project.yml --use-cache --cache-path .build/xcodegen.cache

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
    xcodebuild test -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -test-timeouts-enabled YES

unit-test: generate
    xcodebuild test -project {{project}} -scheme IbudoUnitTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} {{test_timeouts}}

swiftpm-test:
    ./scripts/run-swiftpm-tests.sh

bonsplit-test:
    swift test --package-path vendor/bonsplit

component-test: generate
    xcodebuild test -project {{project}} -scheme IbudoComponentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage NO -parallel-testing-enabled YES -parallel-testing-worker-count 8 -derivedDataPath {{derived_data}} {{test_timeouts}}

environment-test: generate
    xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

ssh-remote-capability-acceptance-test: generate
    IBUDO_SSH_REMOTE_CAPABILITY_ACCEPTANCE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SSHRemoteCapabilityOpenSSHAcceptanceTests -only-testing:IbudoEnvironmentTests/SSHRemoteCapabilityRegistryOpenSSHAcceptanceTests

ssh-remote-cwd-acceptance-test: generate
    IBUDO_SSH_REMOTE_CWD_ACCEPTANCE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/SSHRemoteCWDOpenSSHAcceptanceTests

file-watch-smoke-test: generate
    IBUDO_REAL_FILE_WATCHER_SMOKE=1 xcodebuild test -project {{project}} -scheme IbudoEnvironmentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoEnvironmentTests/FileWatchProductionSmokeTests

integration-test: generate
    xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -test-timeouts-enabled YES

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
    xcodebuild test-without-building -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} {{test_timeouts}}

focused-test test_scheme test_selector: generate
    xcodebuild test -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:{{test_selector}} {{test_timeouts}}

# Runs the suites as a stock Mac would: empty HOME, system PATH plus Go, no user tools or dotfiles.
# Builds use the normal environment; only the test runs are clean. Integration tests need the app host,
# so they run only when named: `just fresh-mac-test "IbudoIntegrationTests"`.
fresh-mac-test schemes="IbudoUnitTests IbudoComponentTests": generate
    #!/usr/bin/env bash
    set -euo pipefail
    # A real home has no symlinks; under /tmp or $TMPDIR, Foundation reports /private paths without the
    # prefix and repository root comparisons fail. It must also sit outside any git repository.
    home="$(mktemp -d "$HOME/Library/Caches/ibudo-fresh-mac.XXXXXX")"
    # Go module caches are read-only, so make everything writable before removing it.
    trap 'chmod -R u+w "$home"; rm -rf -- "$home"' EXIT
    mkdir -p "$home/Documents"
    # The stock per-user temp dir; a longer one overflows the 104-byte unix socket path limit.
    tmp="$(getconf DARWIN_USER_TEMP_DIR)"
    clean_path="/usr/bin:/bin:/usr/sbin:/sbin:$(go env GOROOT)/bin"
    # Foundation resolves the home directory from the account, not HOME; CFFIXED_USER_HOME overrides it.
    clean=(env -i HOME="$home" CFFIXED_USER_HOME="$home" TMPDIR="$tmp" PATH="$clean_path" DEVELOPER_DIR="$(xcode-select -p)" GOCACHE="$(go env GOCACHE)" GOMODCACHE="$(go env GOMODCACHE)" USER="$USER" LOGNAME="$LOGNAME" TERM=dumb LANG=en_US.UTF-8)
    swift build --build-tests
    "${clean[@]}" ./scripts/run-swiftpm-tests.sh --skip-build
    "${clean[@]}" ./scripts/build-terminal-server.sh go test -race -count=1 -p 4 -parallel 8 ./internal/server ./...
    (cd RemoteHelpers/ibudo-remote && "${clean[@]}" go test -count=1 ./...)
    for scheme in {{schemes}}; do
      parallel_flags="-parallel-testing-enabled NO"
      if [ "$scheme" = "IbudoComponentTests" ]; then
        parallel_flags="-parallel-testing-enabled YES -parallel-testing-worker-count 8"
      fi
      xcodebuild build-for-testing -project {{project}} -scheme "$scheme" -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage NO $parallel_flags -derivedDataPath {{derived_data}}
      TEST_RUNNER_HOME="$home" TEST_RUNNER_CFFIXED_USER_HOME="$home" TEST_RUNNER_TMPDIR="$tmp" TEST_RUNNER_PATH="$clean_path" TEST_RUNNER_GOCACHE="$(go env GOCACHE)" TEST_RUNNER_GOMODCACHE="$(go env GOMODCACHE)" \
        xcodebuild test-without-building -project {{project}} -scheme "$scheme" -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES COMPILER_INDEX_STORE_ENABLE=NO -enableCodeCoverage NO $parallel_flags -derivedDataPath {{derived_data}} {{test_timeouts}}
    done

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
