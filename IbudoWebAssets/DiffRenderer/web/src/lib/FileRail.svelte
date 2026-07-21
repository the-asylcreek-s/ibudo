<script lang="ts">
	import { onMount } from 'svelte';

	import type { DiffFileRailRow, DiffFileRailSelectionOrigin } from './renderer';
	import { TreesRailAdapter, type TreesRailAdapterOptions } from './trees-adapter';

	interface FileRailPort {
		mount(host: HTMLElement, rows: readonly DiffFileRailRow[]): void;
		update(rows: readonly DiffFileRailRow[]): void;
		select(path: string, origin: DiffFileRailSelectionOrigin): boolean;
		setFilter(filter: string, origin: DiffFileRailSelectionOrigin): void;
		release(): void;
	}

	let {
		rows,
		selectedPath,
		filter,
		onSelectFile = () => undefined,
		onFilterChange = () => undefined,
		onFileAction = () => undefined,
		onAdapterMount = () => undefined,
		onFocus = () => undefined,
		onRelease = () => undefined,
		onDegraded = () => undefined,
		createAdapter = (options) => new TreesRailAdapter(options)
	}: {
		rows: DiffFileRailRow[];
		selectedPath: string | null;
		filter: string;
		onSelectFile?: (selection: { path: string; origin: 'tree' }) => void;
		onFilterChange?: (state: { filterText: string; origin: 'tree' }) => void;
		onFileAction?: (actionID: string) => void;
		onAdapterMount?: () => void;
		onFocus?: () => void;
		onRelease?: () => void;
		onDegraded?: (code: 'fileRailUnavailable') => void;
		createAdapter?: (options: TreesRailAdapterOptions) => FileRailPort;
	} = $props();
	let host: HTMLElement;
	let adapter: FileRailPort | null = null;
	let mounted = false;
	let released = false;
	let degraded = $state(false);

	const releaseRail = () => {
		if (released) return;
		released = true;
		mounted = false;
		try {
			adapter?.release();
		} catch {
			adapter = null;
		}
		onRelease();
	};

	const degradeRail = () => {
		if (degraded) return;
		degraded = true;
		onDegraded('fileRailUnavailable');
		releaseRail();
	};

	const safely = (operation: () => void) => {
		if (!mounted) return;
		try {
			operation();
		} catch {
			degradeRail();
		}
	};

	onMount(() => {
		adapter = createAdapter({ onSelectFile, onFilterChange, onFileAction });
		try {
			adapter.mount(host, $state.snapshot(rows));
			mounted = true;
			onAdapterMount();
		} catch {
			degradeRail();
		}
		return releaseRail;
	});

	$effect(() => {
		safely(() => adapter?.update($state.snapshot(rows)));
	});

	$effect(() => {
		if (selectedPath)
			safely(() => {
				if (adapter?.select(selectedPath, 'native')) onFocus();
			});
	});

	$effect(() => {
		safely(() => adapter?.setFilter(filter, 'native'));
	});
</script>

<aside
	aria-label="Changed files"
	class="min-h-0 min-w-0"
	data-file-rail-slot
	bind:this={host}
></aside>
{#if degraded}<p role="status" class="p-3 text-sm text-amber-300">Changed files unavailable</p>{/if}

<style>
	aside {
		--trees-accent-override: var(--ibudo-diff-selection);
		--trees-bg-override: var(--ibudo-surface);
		--trees-bg-muted-override: var(--ibudo-surface-hover);
		--trees-input-bg-override: var(--ibudo-diff-background);
		--trees-fg-override: var(--ibudo-diff-foreground);
		--trees-fg-muted-override: var(--ibudo-muted);
		--trees-border-color-override: var(--ibudo-diff-border);
		--trees-indent-guide-bg-override: var(--ibudo-diff-border);
		--trees-focus-ring-color-override: var(--ibudo-diff-selection);
		--trees-search-bg-override: var(--ibudo-diff-background);
		--trees-search-fg-override: var(--ibudo-diff-foreground);
		--trees-selected-bg-override: var(--ibudo-diff-selection-background);
		--trees-selected-fg-override: var(--ibudo-diff-foreground);
		--trees-selected-focused-border-color-override: var(--ibudo-diff-selection);
		--trees-scrollbar-thumb-override: var(--ibudo-muted-subtle);
		--trees-status-added-override: var(--ibudo-diff-addition-bright);
		--trees-status-untracked-override: var(--ibudo-diff-addition);
		--trees-status-modified-override: var(--ibudo-diff-selection);
		--trees-status-renamed-override: var(--ibudo-diff-selection);
		--trees-status-deleted-override: var(--ibudo-diff-deletion);
		--trees-status-ignored-override: var(--ibudo-muted);
		--trees-file-icon-color: var(--ibudo-diff-gutter);
		--trees-font-family-override: var(--ibudo-font-family);
		box-sizing: border-box;
		min-height: 0;
		flex: 1;
		padding-block: 8px;
	}
</style>
