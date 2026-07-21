<script lang="ts">
	import { onMount } from 'svelte';

	import {
		PierreRendererAdapter,
		type PierreRendererAdapterOptions,
		type PierreRendererPort
	} from './pierre-adapter';
	import type {
		DiffRestoreHints,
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

<section aria-label="Highlighted diff interactions" class="diff-interactions">
	{#if fallback}
		<section aria-label="Highlighting fallback" class="highlight-fallback">
			<h3>Plain-text highlighting fallback</h3>
			<pre>{fallback}</pre>
		</section>
	{/if}
	<div class="diff-host" aria-label="Highlighted unified diff" bind:this={host}></div>
</section>
