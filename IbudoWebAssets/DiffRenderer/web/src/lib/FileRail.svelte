<script lang="ts">
	import { onMount } from 'svelte';

	import type { DiffFileRailRow, DiffFileRailSelectionOrigin } from './renderer';
	import { TreesRailAdapter, type TreesRailAdapterOptions } from './trees-adapter';

	interface FileRailPort {
		mount(host: HTMLElement, rows: readonly DiffFileRailRow[]): void;
		update(rows: readonly DiffFileRailRow[]): void;
		select(path: string, origin: DiffFileRailSelectionOrigin): void;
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
		onRelease?: () => void;
		onDegraded?: (code: 'fileRailUnavailable') => void;
		createAdapter?: (options: TreesRailAdapterOptions) => FileRailPort;
	} = $props();
	let host: HTMLElement;
	let adapter: FileRailPort | null = null;
	let mounted = false;
	let released = false;
	let protectedFocus: HTMLElement | null = null;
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

	const focusedElement = () => {
		let focused = document.activeElement;
		while (focused?.shadowRoot?.activeElement) focused = focused.shadowRoot.activeElement;
		if (!(focused instanceof HTMLElement)) return null;
		return focused === document.body || focused === document.documentElement ? null : focused;
	};

	const safelyPreservingFocus = (operation: () => void) => {
		if (!mounted) return;
		protectedFocus = focusedElement();
		safely(operation);
		keepProtectedFocus();
	};

	const keepProtectedFocus = () => {
		if (!protectedFocus) return;
		if (!protectedFocus.isConnected) {
			protectedFocus = null;
			return;
		}
		if (focusedElement() === protectedFocus) return;
		const focus = protectedFocus;
		protectedFocus = null;
		focus.focus({ preventScroll: true });
	};

	const allowFocusChange = () => {
		protectedFocus = null;
	};

	const acceptExternalFocus = (event: FocusEvent) => {
		if (event.target instanceof Node && !host.contains(event.target)) allowFocusChange();
	};

	onMount(() => {
		adapter = createAdapter({ initialFilter: filter, onSelectFile, onFilterChange, onFileAction });
		document.addEventListener('pointerdown', allowFocusChange, true);
		document.addEventListener('keydown', allowFocusChange, true);
		document.addEventListener('focusin', acceptExternalFocus);
		try {
			adapter.mount(host, $state.snapshot(rows));
			mounted = true;
			onAdapterMount();
		} catch {
			degradeRail();
		}
		return () => {
			document.removeEventListener('pointerdown', allowFocusChange, true);
			document.removeEventListener('keydown', allowFocusChange, true);
			document.removeEventListener('focusin', acceptExternalFocus);
			releaseRail();
		};
	});

	$effect(() => {
		safelyPreservingFocus(() => adapter?.update($state.snapshot(rows)));
	});

	$effect(() => {
		if (selectedPath)
			safelyPreservingFocus(() => {
				adapter?.select(selectedPath, 'native');
			});
	});

	$effect(() => {
		safelyPreservingFocus(() => adapter?.setFilter(filter, 'native'));
	});
</script>

<aside
	aria-label="Changed files"
	class="min-h-0 min-w-0"
	data-file-rail-slot
	bind:this={host}
	onfocusin={keepProtectedFocus}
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
