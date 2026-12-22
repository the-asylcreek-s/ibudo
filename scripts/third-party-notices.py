#!/usr/bin/env python3
"""Writes the licences of the libraries inside the app and the server into their THIRD-PARTY-NOTICES.txt.

Run it after `just ghosttykit-build terminal-server-build` when a library is added or updated.
With --check it only compares the listed libraries and versions, which a release build does.
licenses/ holds the texts that no library folder has.
"""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
GHOSTTY = ROOT / ".build/ghosttykit/ghostty"
HEADLESS_GHOSTTY = ROOT / ".build/terminal-server/ghostty"
CHECKOUTS = Path.home() / "Library/Developer/Xcode/DerivedData/ibudo-dev/SourcePackages/checkouts"
LICENCE_FILE = re.compile(r"(licen[sc]e|copying|notice|ofl)([._-].*)?", re.IGNORECASE)

# Every download in Ghostty's build.zig.zon files has to be in one of these two lists.
IN_GHOSTTY = [
    "freetype", "highway", "jetbrains_mono", "libpng", "libxev", "nerd_fonts_symbols_only", "oniguruma",
    "translate_c", "uucode", "vaxis", "wuffs", "z2d", "zf", "zig_objc", "zigimg", "zlib",
]
NOT_IN_GHOSTTY = {
    "build tools and test data": ["aro", "pixels"],
    "Linux and web only": [
        "breakpad", "fontconfig", "gobject", "gtk4_layer_shell", "libxml2", "plasma_wayland_protocols",
        "wayland", "wayland_protocols", "zig_js", "zig_wayland",
    ],
    "text shaping that macOS does itself": ["harfbuzz"],
    "switched off in vendor/libghostty-spm/Script/build-ghostty.sh": [
        "bindings", "gettext", "glslang", "imgui", "sentry", "spirv_cross",
    ],
    "the colour schemes, listed separately": ["iterm2_themes"],
    "other copies of libraries listed above": ["zf_vaxis", "zf_vaxis_uucode", "zf_vaxis_zigimg"],
}
IN_HEADLESS_GHOSTTY = ["highway", "translate_c", "uucode", "wuffs"]
# Code and data that Ghostty and uucode copied in without the licence text.
COPIED_INTO_GHOSTTY = {
    "Unicode data": "unicode.txt",
    "Bjoern Hoehrmann's UTF-8 decoder": "utf-8-decoder.txt",
    "X11 colour names": "x11-colors.txt",
}


def fail(message):
    sys.exit(f"third-party-notices: {message}")


def output(*command, cwd=ROOT, **environment):
    environment = {**os.environ, **environment}
    return subprocess.run(command, cwd=cwd, env=environment, check=True, capture_output=True, text=True).stdout


def licence_files(directory):
    directory = Path(directory)
    if not directory.is_dir():
        fail(f"{directory} is missing. Build the app and the server first.")
    found = sorted(path for path in directory.iterdir() if path.is_file() and LICENCE_FILE.fullmatch(path.name))
    if not found:
        fail(f"{directory} has no licence file. Add its licence before shipping it.")
    return "\n\n".join(path.read_text(encoding="utf-8", errors="replace").strip() for path in found)


def swift_packages():
    pins = json.loads((ROOT / "Ibudo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"]
    for pin in pins:
        name = pin["location"].rsplit("/", 1)[1].removesuffix(".git")
        yield f"{name} {pin['state'].get('version', pin['state']['revision'])}", lambda name=name: licence_files(CHECKOUTS / name)
    for path in re.findall(r"^    path: (vendor/\S+)$", (ROOT / "project.yml").read_text(), re.M):
        yield path.removeprefix("vendor/"), lambda path=path: licence_files(ROOT / path)


def assets():
    folder = ROOT / "licenses"
    yield "Maple Mono", lambda: (folder / "maple-mono.txt").read_text().strip()
    yield "Gruvbox theme (jdinhlife)", lambda: (folder / "gruvbox-theme.txt").read_text().strip()
    yield "iTerm2 color schemes", lambda: licence_files(ROOT / "vendor/libghostty-spm/Sources/GhosttyTheme")
    # NativeSyntax/build.mjs writes this one, with a heading for each package.
    sections = re.split(r"^===== (.*) =====\n", (folder / "syntax-highlighter.txt").read_text(), flags=re.M)[1:]
    for title, licence in zip(sections[::2], sections[1::2]):
        yield title, lambda licence=licence: licence.strip()


def go_modules():
    modules = set()
    for module, packages in (("TerminalServer", "./..."), ("RemoteHelpers/ibudo-remote", "./cmd/...")):
        listing = output(
            "go", "list", "-deps", "-f", "{{with .Module}}{{if not (or .Main .Replace)}}{{.Path}} {{.Version}}\t{{.Dir}}{{end}}{{end}}", packages,
            cwd=ROOT / module)
        modules |= {tuple(line.split("\t")) for line in listing.splitlines() if line}
    # The licence of the Go version that builds the server; Homebrew's own Go keeps it elsewhere.
    toolchain = re.search(r"^toolchain (\S+)$", (ROOT / "TerminalServer/go.mod").read_text(), re.M)[1]
    yield f"Go {toolchain.removeprefix('go')}", lambda: licence_files(output("go", "env", "GOROOT", GOTOOLCHAIN=toolchain).strip())
    for title, directory in sorted(modules):
        yield title, lambda directory=directory: licence_files(directory)


def pinned_revision(script):
    return re.search(r"^REV=(\w+)", (ROOT / "scripts" / script).read_text(), re.M)[1]


def ghostty_downloads(source):
    downloads = {}
    for manifest in [source / "build.zig.zon", *source.glob("pkg/*/build.zig.zon")]:
        for name, body in re.findall(r"\.(\w+)\s*=\s*\.\{([^{}]*)\}", manifest.read_text()):
            if digest := re.search(r'\.hash\s*=\s*"([^"]+)"', body):
                downloads.setdefault(name, (digest[1], re.search(r'\.url\s*=\s*"([^"]+)"', body)[1]))
    undecided = downloads.keys() - set(IN_GHOSTTY) - {name for names in NOT_IN_GHOSTTY.values() for name in names}
    if undecided:
        fail(f"Ghostty now downloads {', '.join(sorted(undecided))}. Add each to a list in {Path(__file__).name}.")
    return downloads


def ghostty(source, script, packages, included):
    revision = pinned_revision(script)
    zig = re.search(r'^VERSION="\$\{1:-(.+)\}"$', (ROOT / "scripts/zig-toolchain.sh").read_text(), re.M)[1]

    def package(name):
        digest, url = ghostty_downloads(source)[name]
        folder = source / packages / digest
        if name == "freetype":  # Its LICENSE.TXT only offers a choice of two; this is the one we use.
            return (folder / "docs/FTL.TXT").read_text(errors="replace").strip()
        if name == "z2d":  # The Mozilla licence asks us to say where the source is.
            return f"Source code: {url}\n\n{licence_files(folder)}"
        return licence_files(folder)

    def ghostty_itself():
        if not (source / ".git").exists() or output("git", "rev-parse", "HEAD", cwd=source).strip() != revision:
            fail(f"{source} is not at {revision}. Build the app and the server first.")
        return licence_files(source)

    yield f"Ghostty {revision[:12]}", ghostty_itself
    yield f"Zig {zig}, in Ghostty", lambda: licence_files(ROOT / ".build/zig" / zig)
    yield "simdutf, in Ghostty", lambda: licence_files(source / "pkg/simdutf/vendor")
    if source == GHOSTTY:
        yield "stb, in Ghostty", lambda: (source / "src/stb/stb_image.h").read_text().split("This software is available under 2 licenses")[1].strip("-*/\n ")
    for title, name in COPIED_INTO_GHOSTTY.items():
        yield f"{title}, in Ghostty", lambda name=name: (ROOT / "licenses" / name).read_text().strip()
    for name in included:
        yield f"{name}, in Ghostty", lambda name=name: package(name)


FILES = {
    "Ibudo/THIRD-PARTY-NOTICES.txt": lambda: [
        *swift_packages(), *assets(), *ghostty(GHOSTTY, "build-ghosttykit.sh", "zig-pkg", IN_GHOSTTY)],
    "TerminalServer/THIRD-PARTY-NOTICES.txt": lambda: [
        *go_modules(), *ghostty(HEADLESS_GHOSTTY, "build-terminal-server.sh", "../vt-packages/p", IN_HEADLESS_GHOSTTY)],
}


def main():
    check = sys.argv[1:] == ["--check"]
    if sys.argv[1:] and not check:
        fail("the only option is --check")
    for name, components in FILES.items():
        path = ROOT / name
        if check:
            listed = re.findall(r"^===== (.*) =====$", path.read_text() if path.exists() else "", re.M)
            expected = [title for title, _ in components()]
            if listed != expected:
                fail(f"{name} is out of date: {', '.join(sorted(set(listed) ^ set(expected)))}. Run just third-party-notices.")
        else:
            path.write_text("\n\n\n".join(f"===== {title} =====\n\n{licence()}" for title, licence in components()) + "\n")
            print(f"Wrote {name}")


if __name__ == "__main__":
    main()
