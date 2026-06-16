project := "Ibudo.xcodeproj"
scheme := "Ibudo"
debug_scheme := "IbudoDebug"
destination := "platform=macOS,arch=arm64"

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
    xcodebuild build -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES

build-debug-app: generate
    xcodebuild build -project {{project}} -scheme {{debug_scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES

open-app: generate
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
    open "$target_build_dir/$full_product_name"

run: build open-app

copy-app: build
    #!/usr/bin/env sh
    set -eu
    target_build_dir="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1)"
    full_product_name="$(xcodebuild -project "{{project}}" -scheme "{{scheme}}" -destination "{{destination}}" -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1)"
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
    xcodebuild test -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO

unit-test: generate
    xcodebuild test -project {{project}} -scheme IbudoUnitTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO

component-test: generate
    xcodebuild test -project {{project}} -scheme IbudoComponentTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO

integration-test: generate
    xcodebuild test -project {{project}} -scheme IbudoIntegrationTests -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES -enableCodeCoverage NO -parallel-testing-enabled NO

check: format lint

verify: check build test
