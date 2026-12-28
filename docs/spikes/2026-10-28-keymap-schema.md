# Keymap schema research

Date: 2026-10-28

Status: research and recommendation; application changes are not implemented.

> Update, December 2026: a Settings page that edits `keymap.jsonc` was built after all, next to the schema. See [the keymap decision](../architecture-decisions/12-keymaps-and-shortcut-routing-architecture.md).

## Recommendation

Replace the proposed Settings keybinding editor with an IDE-assisted `keymap.jsonc` workflow. Generate a self-contained JSON Schema Draft-07 document from Ibudo's action metadata, bundle it with each app build, and document explicit editor associations. Keep the existing array-root file format.

The schema should provide context names, action names and titles, action-specific payload fields, required fields, primitive types, and diagnostics for unknown actions or payload keys. Runtime validation remains necessary for shortcut syntax, conflicts, action availability, and identifiers referring to live objects.

Do not hand-maintain a second action catalog or add an editor extension for the first version. Do not restore the stashed GUI implementation wholesale.

## Existing contract and integration points

| Finding | Evidence and consequence |
| --- | --- |
| The root is an array of groups with `context` and `bindings`. | `IbudoStorage/Configuration/IbudoKeymapLoader.swift` rejects other root shapes. Adding a root `$schema` property requires a format change. |
| Values are action strings, `[action, payload]` tuples, or `null`. | The loader accepts exactly two tuple elements and scalar payload values. A string is semantically valid only when the action has no required payload fields. |
| Context names already have one source. | Generate the 13 values from `KeymapContext.allCases` in `IbudoCore/Keymaps/KeymapContracts.swift`. |
| Action metadata is largely sufficient. | `IbudoCommands/ActionDescriptor.swift` exposes ID, title, payload field types, required flags, and `allowsUnknownFields`. Generate from descriptors, without evaluating availability closures. |
| The convenience registry is incomplete for this purpose. | `ActionRegistry.builtIns()` omits `RemoteToolActions`; production adds them in `Ibudo/RuntimeComposition/CommandRoutingLaunchBootstrap+Registry.swift`. Include those descriptors with an inert handler. |
| Some registered actions cannot be bound. | `ShortcutKeymapEligibility` in `IbudoCommands/ShortcutResolution.swift` excludes `diagnostics.reset_session_restore`. Reuse that policy through a narrow shared API; do not duplicate the exclusion list in the generator. |
| Descriptor context does not restrict binding placement. | Shortcut resolution validates the action and payload but does not require the group's context to equal the descriptor context. Do not filter completion options using that equality. |
| Unknown group fields are intentionally accepted. | `unknownGroupFieldsAreIgnored` in `SwiftPMTests/IbudoConfigurationSwiftPMTests/IbudoKeymapLoaderSwiftPMTests.swift` covers this. Preserve that behavior; payload unknown-field rules are separate. |
| A keymap is the complete user map. | The loader returns the file's entries; `[]` is an empty map. Schema work must not introduce defaults merging. |

Metadata does not currently express payload field descriptions, examples, enums, numeric ranges, integer-only values, or cross-field conditions. For example, `pane.focus_in_slot.index` is declared as a number, and remote-tool handlers impose constraints beyond their shared primitive payload schema. The first version must describe that limit honestly. Add richer metadata later only with corresponding runtime validation; do not silently invent stricter schema rules. When unknown payload fields are allowed, their values must still be scalar because the keymap loader rejects nested objects and arrays.

Shortcut strings should have documentation and examples, including `<leader>` sequences. Avoid a separately maintained regular expression that tries to reproduce the Swift shortcut parser. The schema cannot prove that a syntactically shaped binding can execute in the current app state.

## Editor compatibility and association

Draft-07 is the recommended compatibility target: VS Code documents full support through Draft-07 and partial support for newer drafts. Use its tuple form, `items: [actionSchema, payloadSchema]`, with two items required and no additional items. Newer `prefixItems` is unnecessary. [VS Code JSON documentation](https://code.visualstudio.com/docs/languages/json), [JSON Schema array reference](https://json-schema.org/understanding-json-schema/reference/array).

Because the file's root is an array, use the editor's schema mapping. A comment containing `$schema` is not a documented portable association mechanism. An object wrapper would make an in-file `$schema` possible but would require loader changes; that is not needed for this first version.

| Editor | Documented setup | Verification in this research |
| --- | --- | --- |
| VS Code | User `json.schemas` mapping and JSONC file association; local files or schema URLs. | Primary docs plus direct Microsoft JSON language-service completion and validation probes. |
| Zed | `lsp.json-language-server.settings.json.schemas` mapping. | Primary docs; GUI not tested. |
| Neovim | `jsonls` configuration with `settings.json.schemas`, an installed server, and completion/snippet support. | Official nvim-lspconfig configuration; GUI not tested. |
| JetBrains | JSON Schema Mappings for a local schema or URL and the target file. | Primary docs; product-specific JSONC behavior and completion not tested. |

Sources: [Zed JSON](https://zed.dev/docs/languages/json), [nvim-lspconfig jsonls](https://github.com/neovim/nvim-lspconfig/blob/master/lsp/jsonls.lua), [Microsoft JSON language server](https://github.com/microsoft/vscode/blob/main/extensions/json-language-features/server/README.md), [JetBrains JSON](https://www.jetbrains.com/help/idea/json.html).

Use the actual absolute keymap path when configuring an editor. Avoid a global `**/keymap.jsonc` mapping, which can match another application's configuration. Debug and custom configuration roots need their own mappings.

Example VS Code user settings, assuming the proposed resource has been shipped:

```jsonc
{
  "files.associations": {
    "/Users/YOU/.config/ibudo/keymap.jsonc": "jsonc"
  },
  "json.schemas": [{
    "fileMatch": ["/Users/YOU/.config/ibudo/keymap.jsonc"],
    "url": "file:///Applications/Ibudo.app/Contents/Resources/schemas/keymap.schema.json"
  }]
}
```

## Completion experiment

The reproducible [probe](keymap-schema/probe.mjs) uses three representative actions: `command_palette.open`, `pane.rename`, and `pane.focus_in_slot`. It calls the actual `vscode-json-languageservice` APIs with a JSONC document and an explicit local schema association. This is a small contract experiment, not a generated full-registry schema or a GUI acceptance test. [Language-service project](https://github.com/microsoft/vscode-json-languageservice).

Tested versions: **5.7.2** and **6.0.0-next.3**. Both passed 13 expected validation outcomes and assertions at seven completion positions: context names, a simple action, tuple action names with and without the payload slot, an empty tuple, and the exact payload properties for rename and focus-in-slot.

The first structure used a separate tuple branch for every action. It validated correctly but, at `["", {}]`, suggested only the payload-free action. This is a reason to test completions explicitly rather than treating schema validation as sufficient.

The successful structure is:

1. A binding `oneOf` ordered as string, tuple, then null.
2. The string branch lists only actions without required payload fields, with per-action descriptions.
3. The tuple branch declares every eligible action in its first item's `oneOf` of constants and descriptions.
4. Tuple `allOf` conditions inspect the first item and apply the selected action's payload schema through Draft-07 `if`/`then`.
5. Tuple length is exactly two; payload properties, required keys, and unknown-field policy come from the selected descriptor.

This produced both action discovery and narrowed payload suggestions. Putting null first produced an unhelpful unknown-action error; string first produced a valid-values diagnostic in the sample. Putting the entire union behind type conditions improved diagnostics but lost simple-action completion, so that structure was rejected.

Validation cases cover empty maps, comments, disabled bindings, valid tuples, leader bindings, ignored group fields, unknown action/context, missing required payload, required-payload action used as a string, wrong payload type, unknown payload field, and excess tuple items. JSONC trailing-comma compatibility was not established and should not be implied by this experiment.

To reproduce from the repository root:

```sh
mkdir -p .build/keymap-schema-research
npm install --prefix .build/keymap-schema-research --no-audit --no-fund --ignore-scripts \
  vscode-json-languageservice@5.7.2 \
  jsonls-next@npm:vscode-json-languageservice@6.0.0-next.3 \
  vscode-languageserver-textdocument@1.0.16
cp docs/spikes/keymap-schema/probe.mjs .build/keymap-schema-research/probe.mjs
node .build/keymap-schema-research/probe.mjs
```

The probe writes its sample schema and results beside the copied script. Dependencies and outputs stay under ignored `.build`; no application dependency is introduced.

## Proposed delivery and acceptance

Use a small build-time SwiftPM executable depending on `IbudoCommands` and `IbudoCore`. Generate deterministic output into `Ibudo/schemas/keymap.schema.json`, and package that directory through the existing shared app template in `project.yml` for both Ibudo and IbudoDebug. A generation/check recipe should detect drift after action metadata changes. These paths and tools are proposed, not implemented.

Bundle-local association is the simplest initial distribution: offline, no hosting requirement, and matched to the app bundle selected by the user. Document the actual Debug bundle path separately. Replacing a bundle at the same path may require an editor schema reload. If remote distribution is added later, use immutable release-specific URLs instead of a moving main-branch URL; no hosting service is required for the initial implementation.

Implementation acceptance should cover:

- Catalog parity, including remote-tool actions and exclusion policy; no filtering by current availability or descriptor context.
- Schema validation against generated defaults and representative real payload contracts, including `allowsUnknownFields` when present.
- Completion tests against the full generated schema, including incomplete tuples and action-specific fields; the three-action probe alone is insufficient.
- The schema resource present in both built app bundles and an offline editor association that resolves it.
- A real editor check for contexts, actions, payload completion, hover titles, and diagnostics. Prioritize the user's Neovim workflow, then VS Code; other editors remain documented but unverified until tested.

The stashed Settings editor remains preserved as `settings-keymaps-03-implementation-2026-10-26`. Its live reload, accepted-map diagnostics, and shared shortcut hints can be considered separately; neither the recorder nor its source-mutation writer is needed for schema delivery. Schemas improve authoring but do not replace application-side reload validation or error reporting.
