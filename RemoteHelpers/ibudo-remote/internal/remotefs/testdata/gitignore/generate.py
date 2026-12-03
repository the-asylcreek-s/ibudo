#!/usr/bin/env python3
"""Regenerates cases.json for the Swift and Go gitignore scanner tests.

Run: python3 -I generate.py   (needs git on PATH)

`expected` is what real git shows as untracked and not ignored
(`git ls-files -o --exclude-standard`), minus dotfiles, because the scanners
skip those before ignore rules matter. Outside any repository nothing is
ignored: .gitignore only applies inside a repo. Nested repos are listed by git
as `dir/`, so each one is listed from its own directory.
"""
import json
import os
import subprocess
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))

CASES = [
    {
        "name": "patterns, anchoring and directory-only",
        "repos": [""],
        "files": {
            ".gitignore": "*.log\nbuild-out/\n/anchored.txt\ndoc/frotz\nfoo/\n",
            "a.log": "", "keep.txt": "", "sub/b.log": "",
            "build-out/x.txt": "", "sub/build-out/y.txt": "",
            "anchored.txt": "", "sub/anchored.txt": "",
            "doc/frotz": "", "a/doc/frotz": "",
            "foo/inside.txt": "", "x/foo": "", "x/foo-bar.txt": "",
        },
    },
    {
        "name": "negation, and no re-include under an ignored directory",
        "repos": [""],
        "files": {
            ".gitignore": "*.log\n!keep.log\nout/\n!out/keep.txt\n",
            "a/keep.log": "", "a/x.log": "", "out/keep.txt": "", "out/other.txt": "", "z.txt": "",
        },
    },
    {
        "name": "nested gitignore files override parents",
        "repos": [""],
        "files": {
            ".gitignore": "*.tmp\n",
            "a/.gitignore": "!keep.tmp\n/local.txt\n*.dat\n",
            "a/keep.tmp": "", "a/x.tmp": "", "a/local.txt": "", "a/b/local.txt": "",
            "a/b/z.dat": "", "local.txt": "", "top.dat": "", "top.tmp": "",
        },
    },
    {
        "name": "double asterisks",
        "repos": [""],
        "files": {
            ".gitignore": "**/gen\nlogs/**\na/**/b.txt\n",
            "gen": "", "x/gen": "", "x/y/gen/z.txt": "", "logs/a": "", "logs/b/c": "", "logs.txt": "",
            "a/b.txt": "", "a/x/b.txt": "", "a/x/y/b.txt": "", "a/c.txt": "",
        },
    },
    {
        "name": "wildcards, escapes, comments and trailing spaces",
        "repos": [""],
        "files": {
            ".gitignore": "?.txt\n[a-c]x\nf*e\n\\#hash\n\\!bang\n# comment\nspaced  \nesc\\ \n",
            "a.txt": "", "ab.txt": "", "ax": "", "dx": "", "fe": "", "foe": "", "fx": "",
            "#hash": "", "!bang": "", "# comment": "", "spaced": "", "esc ": "", "esc": "",
        },
    },
    {
        "name": "whitelist everything but chosen files",
        "repos": [""],
        "files": {
            ".gitignore": "*\n!*/\n!keep.txt\n",
            "keep.txt": "", "other.txt": "", "a/keep.txt": "", "a/other.txt": "", "a/b/keep.txt": "",
        },
    },
    {
        "name": "documented exclude-all-but-one-directory example",
        "repos": [""],
        "files": {
            ".gitignore": "/*\n!/foo\n/foo/*\n!/foo/bar\n",
            "top.txt": "", "foo/x.txt": "", "foo/bar/y.txt": "", "foo/baz/z.txt": "", "other/q.txt": "",
        },
    },
    {
        "name": "info/exclude",
        "repos": [""],
        "files": {
            ".git/info/exclude": "secret.txt\n/only-top.txt\n",
            "secret.txt": "", "sub/secret.txt": "", "only-top.txt": "", "sub/only-top.txt": "", "ok.txt": "",
        },
    },
    {
        "name": "global excludes are overridden by gitignore",
        "repos": [""],
        "globalIgnore": "*.swp\n*.bak\n",
        "files": {
            ".gitignore": "!keep.bak\n",
            "a.swp": "", "a.bak": "", "keep.bak": "", "sub/keep.bak": "", "sub/b.bak": "", "c.txt": "",
        },
    },
    {
        "name": "root below the repository top",
        "repos": [""],
        "root": "sub/deep",
        "files": {
            ".gitignore": "*.log\n/sub/skipme.txt\ndeep/ignored/\n",
            "sub/.gitignore": "*.gen\n",
            "sub/deep/.gitignore": "local\n",
            "sub/deep/a.log": "", "sub/deep/x.gen": "", "sub/deep/keep.txt": "", "sub/deep/local": "",
            "sub/deep/ignored/q.txt": "", "sub/deep/deep/ignored/r.txt": "", "sub/skipme.txt": "",
        },
    },
    {
        "name": "root above several repositories only honors each repository",
        "repos": ["one", "two"],
        "files": {
            ".gitignore": "*.md\n",
            "readme.md": "", "loose.log": "",
            "one/.gitignore": "*.log\n", "one/a.log": "", "one/a.txt": "",
            "two/.gitignore": "*.txt\n", "two/a.txt": "", "two/a.log": "",
            "plain/.gitignore": "*.txt\n", "plain/a.txt": "",
        },
    },
    {
        "name": "nested repository resets the rules",
        "repos": ["", "inner"],
        "files": {
            ".gitignore": "*.log\n",
            "a.log": "", "b.txt": "",
            "inner/.gitignore": "*.txt\n", "inner/a.log": "", "inner/b.txt": "", "inner/c.md": "",
        },
    },
]

ENV = {
    "PATH": os.environ["PATH"],
    "GIT_CONFIG_NOSYSTEM": "1",
    "GIT_CONFIG_GLOBAL": "/dev/null",
}


def untracked(directory, global_file):
    result = subprocess.run(
        ["git", "-c", "core.ignorecase=false", "-c", f"core.excludesFile={global_file}",
         "ls-files", "-o", "--exclude-standard", "-z"],
        cwd=directory, env=ENV, check=True, capture_output=True,
    )
    return [name for name in result.stdout.decode().split("\0") if name]


def visible(directory, repos, global_file):
    inside_repo = any(directory == r or directory.startswith(r + os.sep) for r in repos)
    found = []
    if inside_repo:
        for name in untracked(directory, global_file):
            if name.endswith("/"):  # nested repository
                found += [name + sub for sub in visible(os.path.join(directory, name[:-1]), repos, global_file)]
            else:
                found.append(name)
    else:
        for name in sorted(os.listdir(directory)):
            path = os.path.join(directory, name)
            if os.path.isdir(path):
                found += [name + "/" + sub for sub in visible(path, repos, global_file)]
            else:
                found.append(name)
    return found


def expected(case):
    with tempfile.TemporaryDirectory() as tmp:
        repo_dir = os.path.join(tmp, "work")
        repos = [os.path.join(repo_dir, r).rstrip(os.sep) for r in case["repos"]]
        for repo in repos:
            os.makedirs(repo, exist_ok=True)
            subprocess.run(["git", "init", "-q"], cwd=repo, env=ENV, check=True)
        for path, content in case["files"].items():
            absolute = os.path.join(repo_dir, path)
            os.makedirs(os.path.dirname(absolute), exist_ok=True)
            with open(absolute, "w") as handle:
                handle.write(content)
        global_file = os.path.join(tmp, "global-ignore")
        if case.get("globalIgnore") is not None:
            with open(global_file, "w") as handle:
                handle.write(case["globalIgnore"])
        root = os.path.join(repo_dir, case.get("root", "")).rstrip(os.sep)
        paths = visible(root, repos, global_file)
        return sorted(p for p in paths if not any(part.startswith(".") for part in p.split("/")))


def main():
    cases = [{**case, "expected": expected(case)} for case in CASES]
    with open(os.path.join(HERE, "cases.json"), "w") as handle:
        json.dump({"cases": cases}, handle, indent=2, sort_keys=True)
        handle.write("\n")


if __name__ == "__main__":
    main()
