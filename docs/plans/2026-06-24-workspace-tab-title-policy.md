# Workspace Tab Title Policy Implementation Plan

> **For agentic workers:** Execute this plan task-by-task. Keep each task passing before moving to the next one.

**Goal:** Keep visible workspace tab titles stable as `Tab 1`, `Tab 2`, and user-renamed labels, while preserving terminal title metadata for pane-level surfaces.

**Architecture:** The title policy changes at the workspace tab projection boundary. `WorkspaceTabStore` continues to record terminal program titles on pane records, while `WorkspaceTabStripModel` reads the workspace tab's stable title instead of the focused pane title.

**Tech Stack:** Swift 6, SwiftPM tests, XCTest component tests, XcodeGen `project.yml`, repo `just` recipes.

**Source Spec:** `docs/specs/2026-06-24-workspace-tab-title-policy-design.md`

---

## Ground Rules

- Do not commit unless the user explicitly asks.
- Run Swift/Xcode commands through repo `just` recipes, with this repo's required elevated execution mode.
- Keep `-enableCodeCoverage NO` on Xcode test commands by using the existing `just` recipes.
- Use the shared DerivedData path already defined in `justfile`.
- Do not add settings, shortcuts, schema changes, workspace switcher changes, or pane title behavior changes.
- Do not remove terminal title metadata recording or diagnostics access.
- Update `project.yml` only if target membership changes. This plan should not require new files in Xcode targets.

## File / Ownership Map

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`  
  Owns `WorkspaceTabStripModel` construction for the visible tab strip.
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`  
  Owns workspace tab and pane title value semantics. Keep pane title behavior unchanged.
- Test: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`  
  Proves terminal program titles update panes but not stable workspace tab titles.
- Test: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`  
  Proves runtime terminal metadata refresh does not replace visible tab-strip labels.
- Modify: `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md`  
  Updates workspace tab title priority.
- Modify: `docs/architecture-decisions/06-terminal-shell-integration.md`  
  Removes the obsolete focused-pane-to-workspace-tab title rule.
- Discovery: `rg -n "projectedTitle|focused pane title|Focused pane title|workspace tab title" Ibudo IbudoPaneRuntime SwiftPMTests IbudoTests docs/architecture-decisions`  
  Confirms no production/test/doc rule still expects terminal titles in visible workspace tabs.

## Task 1: Lock The Stable Title Contract

**Goal:** Tests describe the desired title policy before production behavior is changed.

**Files / Ownership:**

- Modify: `SwiftPMTests/IbudoPaneRuntimeSwiftPMTests/WorkspaceTabTerminalMetadataSwiftPMTests.swift`
- Modify: `IbudoTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests.swift`

**Contract Delta:**

- A terminal pane with `TerminalTitleMetadata(programTitle: "vim")` still has pane effective title `vim`.
- A workspace tab without a user override keeps visible title `Tab 1`.
- A workspace tab with a user override keeps the override.
- Runtime terminal metadata refresh still invalidates projection/surface state, but visible workspace tab labels remain stable.

**Required Evidence:**

- Before implementation, the adjusted focused tests should fail where current code still projects terminal titles into the visible tab strip.
- After implementation, run:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests/testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata
```

**Implementation Guidance:**

- Rename the SwiftPM test currently asserting focused pane projection so its name reflects stable visible tab titles.
- In the app projection test, keep assertions that pane/surface metadata updates still happen when they are true under the existing app surface contract. Only change assertions that require the workspace tab strip label itself to become `vim`.

**Allowed Freedom:**

- If the existing component test target name or selector differs, use the nearest focused `just focused-test` selector that contains `RuntimeLaunchBootstrapWorkspaceTabProjectionTests`.

**Do Not Change:**

- Do not change `PaneContentRecord.effectiveTitle`.
- Do not change terminal metadata coordinator behavior.
- Do not change workspace rename behavior.

**Replan If:**

- The runtime projection and Bonsplit surface share a single title object that cannot separate pane metadata from visible tab labels without a broader app-shell boundary change.

## Task 2: Change Visible Tab Projection

**Goal:** The visible tab-strip model reads stable workspace tab titles.

**Files / Ownership:**

- Modify: `Ibudo/WorkspaceTabActionContextProjection.swift`
- Modify: `IbudoPaneRuntime/WorkspaceTabs/WorkspaceTabModels.swift`

**Contract Delta:**

- `WorkspaceTabStripItem.title` uses `WorkspaceTabRecord.effectiveTitle`.
- Terminal program titles continue to update pane records.
- `WorkspaceTabRecord.projectedTitle` is removed, renamed, or narrowed if it no longer represents a valid product concept.
- Existing action context and pane context still expose focused pane title metadata.

**Required Evidence:**

- Run:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests/testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata
```

**Implementation Guidance:**

- Prefer the smallest code change: update `workspaceTabStripModel()` to use `effectiveTitle`.
- If `projectedTitle` becomes unused, remove it unless another non-visible context needs it.
- Keep title calculation self-documenting through property names rather than comments.

**Allowed Freedom:**

- If another production caller still needs pane-projected titles for a non-tab-strip surface, introduce a clearly named property for that surface only.

**Do Not Change:**

- Do not alter tab fallback title generation.
- Do not alter tab rename validation.
- Do not alter workspace switcher models.

**Replan If:**

- `projectedTitle` is used as serialized or persisted data instead of a pure display projection.

## Task 3: Update Architecture Docs

**Goal:** Docs match the new title policy and no longer describe terminal titles as visible workspace tab labels.

**Files / Ownership:**

- Modify: `docs/architecture-decisions/18-pane-identity-titles-indexes-and-terminal-metadata.md`
- Modify: `docs/architecture-decisions/06-terminal-shell-integration.md`
- Modify if needed: `docs/specs/2026-06-24-workspace-tab-title-policy-design.md`

**Contract Delta:**

- Workspace tab title priority is user override, then tab fallback title.
- Terminal title priority remains pane override, program title, fallback.
- Docs preserve the distinction between workspace, workspace tab, and pane.

**Required Evidence:**

- Run scoped scans:

```sh
rg -n "Focused pane title|focused pane title|focused pane effective title|Program-set pane title updates bubble|workspace tab title unless" docs/architecture-decisions docs/specs
rg -n "projectedTitle" Ibudo IbudoPaneRuntime SwiftPMTests IbudoTests
```

Expected result: no remaining production/test assertions or architecture rules require terminal titles to replace visible workspace tab labels. Mentions in historical completion docs are acceptable if they clearly describe past work rather than current policy.

**Implementation Guidance:**

- Keep doc edits narrow. Do not rewrite unrelated terminal metadata or workspace architecture sections.

**Allowed Freedom:**

- If a doc has a compact table, update the table instead of adding prose.

**Do Not Change:**

- Do not change ADR 26 workspace management rules.
- Do not add a settings/config policy.

**Replan If:**

- Current docs define a broader title model that must be split into separate pane title and workspace tab title ADRs before this change can be represented accurately.

## Final Verification

Run these checks after all tasks pass locally:

```sh
just swiftpm-test
just focused-test IbudoComponentTests IbudoComponentTests/RuntimeLaunchBootstrapWorkspaceTabProjectionTests/testRuntimeRefreshesWorkspaceTabProjectionAfterTerminalTitleMetadata
git diff --check
rg -n "Focused pane title|focused pane title|focused pane effective title|Program-set pane title updates bubble|workspace tab title unless" docs/architecture-decisions docs/specs
rg -n "projectedTitle" Ibudo IbudoPaneRuntime SwiftPMTests IbudoTests
```

Completion evidence:

- SwiftPM tests pass.
- Focused component projection test passes.
- Whitespace check passes.
- Scoped scans show no current policy requiring terminal titles to replace visible workspace tab labels.
