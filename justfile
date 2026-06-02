project := "Ibudo.xcodeproj"
scheme := "Ibudo"
destination := "platform=macOS,arch=arm64"
app_path := shell(
    "xcodebuild -project \"$1\" -scheme \"$2\" -destination \"$3\" -showBuildSettings | sed -n 's/^[[:space:]]*TARGET_BUILD_DIR = //p' | head -n 1",
    project,
    scheme,
    destination,
) + "/" + shell(
    "xcodebuild -project \"$1\" -scheme \"$2\" -destination \"$3\" -showBuildSettings | sed -n 's/^[[:space:]]*FULL_PRODUCT_NAME = //p' | head -n 1",
    project,
    scheme,
    destination,
)

default:
    @just --list

format:
    swift-format format --recursive --in-place Ibudo IbudoTests
    swiftlint --fix --no-cache

lint:
    swiftlint lint --no-cache

build:
    xcodebuild build -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES

open-app:
    open '{{app_path}}'

run: build open-app

test:
    xcodebuild test -project {{project}} -scheme {{scheme}} -destination '{{destination}}' CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES

check: format lint

verify: check build test
