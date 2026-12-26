---
name: release
description: Cut and publish a new ibudo release
---

# Release

Cut a new Ibudo release using `.github/workflows/release.yml` and the release recipes in `justfile`. Never use `just release-app` for a normal release; it signs a fresh server locally, so every updated app asks to restart its server, which ends open terminals.

## Stops and approvals

Stop at three points unless the user's reply explicitly covers more than one (for example, "approved, proceed" after a PR is approved):

1. After drafting the version and release notes.
2. After opening the release PR, waiting for review approval.
3. Before pushing the `vX.Y.Z` tag that publishes the release.

## Steps

Work in the main checkout, not a worktree. `gh` and `git push` need `GH_TOKEN` in every shell call that runs them. The user tells you where to get it; ask if they have not.

### 1. Inspect changes and versions

Start from the latest `main`, list what changed since the last `v*` tag, then check whether the server needs a bump:

```sh
git switch main && git fetch --tags origin && git merge --ff-only origin/main
LAST_TAG="$(git describe --tags --abbrev=0 --match 'v[0-9]*')"
git log "$LAST_TAG..HEAD" --first-parent --format='%h %s'
just server-version-check
```

- Check `MARKETING_VERSION` in `project.yml` and suggest the next app version (`0.X.0` for user-visible features, `0.X.Y` for fixes only).
- If `scripts/check-server-version.sh` fails, `ServerVersion` in `TerminalServer/internal/hostapi/version.go` must go up too.

### 2. Draft release notes and stop

Draft the `CHANGELOG.md` section using the rules below. Present the proposed app version, whether the server version goes up, and the draft notes, then wait for approval.

### 3. Prepare and open the PR

Create the branch with `git switch -c chore/release-X.Y.Z`, then:

1. Update `MARKETING_VERSION` in `project.yml`.
2. Update `ServerVersion` in `TerminalServer/internal/hostapi/version.go` if step 1 required it.
3. Add the approved section to the top of `CHANGELOG.md`.
4. Run the release preflight checks:

```sh
just server-version-check \
  && just release-notes-check \
  && just remote-helper-verify-fresh \
  && just third-party-notices-check
```

5. Commit as `chore(release): prepare vX.Y.Z`, push, and open the PR:

```sh
git -c credential.helper='!gh auth git-credential' push -u origin chore/release-X.Y.Z
gh pr create --title "chore(release): prepare vX.Y.Z" --body "" --assignee @me --label enhancement --base main
```

### 4. Wait for PR approval

Stop here. Pushing another commit after approval dismisses the review on `main`, so finish all commits before asking. Never pass `--admin`.

### 5. Merge

Merge with a merge commit, never squash:

```sh
gh pr merge <pr-number> --merge --delete-branch
```

### 6. Dry run only when needed

Run a dry run on `main` only if `.github/workflows/release.yml`, `scripts/release.sh`, `scripts/update-notes.py`, the `release-*` recipes in `justfile`, or signing configuration changed since the last `v*` tag:

```sh
gh workflow run release.yml --ref main
```

It builds, signs, notarizes, and runs the launch check without publishing. Wait for it to pass before step 7. Skip this step when release plumbing did not change.

### 7. Tag and publish

Only after the user explicitly says yes to publishing, tag the merged `main` and push it:

```sh
git fetch origin \
  && git tag vX.Y.Z origin/main \
  && git -c credential.helper='!gh auth git-credential' push origin vX.Y.Z
```

Pushing `vX.Y.Z` also publishes `server-v<ServerVersion>` when that server version is not published yet.

### 8. Follow the run and verify live output

The workflow takes roughly 15 to 25 minutes. Watch the run triggered by `vX.Y.Z`, and finish only when all checks pass:

```sh
gh run list --workflow release.yml --limit 3
gh release list --limit 3 --json tagName,isLatest,isDraft
curl -fsSL https://github.com/the-asylcreek-s/ibudo/releases/latest/download/appcast.xml | grep -m1 shortVersionString
```

Confirm all three:

1. `vX.Y.Z` is published (`isDraft: false`) and marked Latest (`isLatest: true`).
2. `appcast.xml` at `releases/latest/download/appcast.xml` lists `X.Y.Z`.
3. `server-v<ServerVersion>` exists (`gh release view server-v<ServerVersion>`) if the server version went up.

On failure, report the failing step and follow the rerun comments in `.github/workflows/release.yml` (for example, rerunning all jobs when `server-v*` was already published by another run, or pushing the `server-v*` tag by hand if GitHub refuses `--target`). Never move or delete a published tag.

## Release notes rules

`scripts/release-notes.sh` and `scripts/update-notes.py` read `CHANGELOG.md` directly:

- Start each release with `## X.Y.Z` (required by the scripts). Group bullets under `###` headings that fit the release (such as `### Features`, `### Fixes`, `### Improvements`), or omit subheadings for a tiny release.
- Format each bullet as `- **Short name:** one sentence`, about 20 words at most. At most 7 bullets total; fewer is fine.
- Include only changes users care about: something they can newly do, a removed limit, a clearly faster common task, or a fix they would have noticed. Leave out edge cases, tests, CI, refactors, large internal diffs, and bugs that only existed between two releases.
- Describe what ships at the end of the range in the words the app uses. No implementation details, hype, PR numbers, or em dashes.
- Plain Markdown only: `###` headings, bullets, bold, inline code, and `https` links. Keep each bullet on one line, with no nested bullets.
- If the top section was never tagged, rename it to the new version and add to it. Every section below the top one needs its `vX.Y.Z` tag, or `just release-notes-check` fails.
- Each section must make sense on its own, because users who skipped versions read several sections in a row.
