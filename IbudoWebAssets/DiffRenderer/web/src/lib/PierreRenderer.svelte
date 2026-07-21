<script lang="ts">
	import { onMount } from 'svelte';

	import {
		PierreRendererAdapter,
		type PierreRendererAdapterOptions,
		type PierreRendererPort
	} from './pierre-adapter';
	import type {
		DiffRestoreHints,
		DiffSelectionAnchor,
		RendererFileSnapshot,
		RendererRuntimeConfiguration
	} from './renderer';

	let {
		files,
		focusPath = null,
		runtimeConfiguration,
		renderRevision = 0,
		restoreHints = null,
		onEvent = () => undefined,
		onCopy = () => undefined,
		onAdapterMount = () => undefined,
		onFocus = () => undefined,
		onRelease = () => undefined,
		onIncrementalUpdate = () => undefined,
		onRenderCommitted = () => undefined,
		createAdapter = (options) => new PierreRendererAdapter(options)
	}: {
		files: RendererFileSnapshot[];
		focusPath?: string | null;
		runtimeConfiguration: RendererRuntimeConfiguration;
		renderRevision?: number;
		restoreHints?: DiffRestoreHints | null;
		onEvent?: (type: string, payload?: unknown) => void;
		onCopy?: (selection: DiffSelectionAnchor | null) => void;
		onAdapterMount?: () => void;
		onFocus?: () => void;
		onRelease?: () => void;
		onIncrementalUpdate?: () => void;
		onRenderCommitted?: (revision: number) => void;
		createAdapter?: (options: PierreRendererAdapterOptions) => PierreRendererPort;
	} = $props();
	let host: HTMLDivElement;
	let adapter: PierreRendererPort | null = null;
	let deliveredFiles: RendererFileSnapshot[] = [];
	let deliveredRevision = -1;
	let fallback = $state<string | null>(null);
	let query = $state('');
	let matches = $state(0);
	let matchesTruncated = $state(false);

	const deliver = (currentFiles: RendererFileSnapshot[]) => {
		if (!adapter) return;
		const nextFiles = $state.snapshot(currentFiles);
		const keepsExactPrefix = deliveredFiles.every(
			(file, index) => JSON.stringify(nextFiles[index]) === JSON.stringify(file)
		);
		if (keepsExactPrefix) {
			const additions = nextFiles.slice(deliveredFiles.length);
			if (additions.length === 0) {
				if (deliveredRevision !== renderRevision) {
					deliveredRevision = renderRevision;
					onRenderCommitted(renderRevision);
				}
				return;
			}
			if (!adapter.append(additions)) return;
			deliveredFiles = structuredClone(nextFiles);
			deliveredRevision = renderRevision;
			onRenderCommitted(renderRevision);
			return;
		}
		const growsExistingFiles = deliveredFiles.every(
			(file, index) => nextFiles[index]?.fileID === file.fileID
		);
		if (growsExistingFiles) {
			if (adapter.update(nextFiles)) {
				onIncrementalUpdate();
				onRenderCommitted(renderRevision);
			} else return;
		} else {
			if (!adapter.replace(nextFiles)) return;
			onRenderCommitted(renderRevision);
		}
		deliveredFiles = structuredClone(nextFiles);
		deliveredRevision = renderRevision;
	};

	const search = () => {
		matches = adapter?.find(query).length ?? 0;
		matchesTruncated = adapter?.findHasMore ?? false;
		adapter?.findNext();
	};

	const nextMatch = () => adapter?.findNext();

	const handleKeydown = (event: KeyboardEvent) => {
		if (event.key === 'F3' || (event.key === 'Enter' && event.target instanceof HTMLInputElement)) {
			event.preventDefault();
			nextMatch();
		}
	};

	onMount(() => {
		adapter = createAdapter({
			poolSize: runtimeConfiguration.workerPoolSize,
			totalASTLRUCacheSize: runtimeConfiguration.highlightCacheEntries,
			highlightSourceBytes: runtimeConfiguration.renderPolicy.budget.highlightSourceBytes,
			emit: (type, payload) => {
				if (type === 'renderFailed') fallback = adapter?.fallback?.text ?? 'Highlighting failed';
				onEvent(type, payload);
			}
		});
		adapter.mount(host);
		onAdapterMount();
		deliver(files);
		return () => {
			adapter?.release();
			onRelease();
		};
	});

	$effect(() => {
		deliver(files);
	});

	$effect(() => {
		if (restoreHints) adapter?.restore(restoreHints);
	});

	$effect(() => {
		if (focusPath && adapter?.focusFile?.(focusPath)) onFocus();
	});
</script>

<section aria-label="Highlighted diff interactions">
	<div class="mb-2 flex flex-wrap items-center gap-2">
		<label for="diff-find" class="text-sm">Find in diff</label>
		<input
			id="diff-find"
			type="search"
			bind:value={query}
			onkeydown={handleKeydown}
			class="rounded border border-zinc-600 bg-zinc-900 px-2 py-1"
		/>
		<button type="button" onclick={search}>Find</button>
		<button type="button" onclick={nextMatch} disabled={matches === 0}>Next match</button>
		<button type="button" onclick={() => onCopy(adapter?.selection ?? null)}>Copy selection</button>
		<span role="status" aria-live="polite">
			{matchesTruncated ? `At least ${matches}` : matches} matches
		</span>
	</div>
	{#if fallback}
		<section aria-label="Highlighting fallback" class="rounded border border-zinc-700 p-3">
			<h3>Plain-text highlighting fallback</h3>
			<pre class="max-h-80 overflow-auto whitespace-pre-wrap">{fallback}</pre>
		</section>
	{/if}
	<div class="min-h-8" aria-label="Highlighted unified diff" bind:this={host}></div>
</section>
