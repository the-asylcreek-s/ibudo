project := "Ibudo.xcodeproj"
scheme := "Ibudo"
debug_scheme := "IbudoDebug"
destination := "platform=macOS,arch=arm64"
derived_data := "~/Library/Developer/Xcode/DerivedData/ibudo-dev"

default:
    @just --list

generate:
    xcodegen generate --spec project.yml

format:
    swift-format format --recursive --in-place Ibudo IbudoAppShell IbudoCommands IbudoCore IbudoStorage IbudoTests
    swiftlint --fix --no-cache

lint:
    swiftlint lint --no-cache

build: generate
    xcodebuild build -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -derivedDataPath {{derived_data}}

build-debug-app: generate
    xcodebuild build -project {{project}} -scheme {{debug_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -derivedDataPath {{derived_data}}

open-app: generate
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
    open "$target_build_dir/$full_product_name"

run: build open-app

copy-app: build
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -derivedDataPath {{derived_data}} -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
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
    if [ -e "$destination" ]; then
      if [ ! -d "$destination" ] || [ "${destination#/Applications/}" != "$full_product_name" ]; then
        echo "Refusing to replace unexpected destination: $destination" >&2
        exit 1
      fi
      rm -rf "$destination"
    fi
    ditto "$app_path" "$destination"

test: generate
    xcodebuild test -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -derivedDataPath {{derived_data}}

unit-test: generate
    xcodebuild test -project {{project}} -scheme IbudoUnitTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

swiftpm-test:
    swift test

component-test: generate
    xcodebuild test -project {{project}} -scheme IbudoComponentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

integration-test: generate
    xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}}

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
    marker_path="$HOME/Library/Caches/ibudo-session-restore-inspection-db-path.txt"
    rm -f "$db_path" "$db_path-shm" "$db_path-wal"
    printf '%s\n' "$db_path" > "$marker_path"
    trap 'rm -f "$marker_path"' EXIT
    xcodebuild test -project {{project}} -scheme IbudoComponentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -only-testing:IbudoComponentTests/SessionPersistenceCoordinatorTests/testSQLiteInspectionHarnessPersistsProductionDispatchSnapshot
    sqlite3 "$db_path" <<'SQL'
    select count(*) from session_windows;
    select count(*) from session_workspaces;
    select count(*) from session_workspace_tabs;
    select count(*) from session_pane_tabs;
    select count(*) from session_layout_snapshots;
    select id, selected_workspace_id from session_windows order by id;
    select id, position, substr(payload, 1, 200) from session_workspaces order by position;
    select id, workspace_id, position from session_workspace_tabs order by workspace_id, position;
    SQL

slow-test-audit test_scheme="IbudoIntegrationTests" result_bundle="$HOME/Desktop/ibudo-tests.xcresult": generate
    rm -rf "{{result_bundle}}"
    xcodebuild test -project {{project}} -scheme {{test_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO -derivedDataPath {{derived_data}} -resultBundlePath "{{result_bundle}}"

check: format lint

verify: check build test
