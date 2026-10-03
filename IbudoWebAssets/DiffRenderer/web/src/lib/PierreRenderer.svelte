<script lang="ts">
	import { onMount, untrack } from 'svelte';
	import { sameRendererValue } from './renderer-equality';

	import {
		PierreRendererAdapter,
		type PierreRendererAdapterOptions,
		type PierreRendererPort
	} from './pierre-adapter';
	import type {
		DiffRestoreHints,
		DiffComment,
		CommentMutationResult,
		RendererFileSnapshot,
		RendererRuntimeConfiguration
	} from './renderer';

	let {
		files,
		canComment = false,
		comments = [],
		commentScope = '',
		commentMutationResult = null,
		diffStyle = 'unified',
		overflow = 'scroll',
		retainOnEmpty = false,
		focusPath = null,
		focusRevision = 0,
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
		canComment?: boolean;
		comments?: DiffComment[];
		commentScope?: string;
		commentMutationResult?: CommentMutationResult | null;
		diffStyle?: 'unified' | 'split';
		overflow?: 'scroll' | 'wrap';
		retainOnEmpty?: boolean;
		focusPath?: string | null;
		focusRevision?: number;
		runtimeConfiguration: RendererRuntimeConfiguration;
		renderRevision?: number;
		restoreHints?: DiffRestoreHints | null;
		onEvent?: (type: string, payload?: unknown) => boolean | void;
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
	let focusedFile: { path: string; revision: number } | null = null;
	let fallback = $state<string | null>(null);

	const mountAdapter = () => {
		focusedFile = null;
		adapter = createAdapter({
			canComment: () => canComment,
			poolSize: runtimeConfiguration.workerPoolSize,
			totalASTLRUCacheSize: runtimeConfiguration.highlightCacheEntries,
			emit: (type, payload) => {
				if (type === 'renderFailed') fallback = adapter?.fallback?.text ?? 'Highlighting failed';
				return onEvent(type, payload);
			}
		});
		adapter.mount(host);
		onAdapterMount();
	};

	const releaseAdapter = () => {
		adapter?.release();
		adapter = null;
		onRelease();
	};

	const deliver = (currentFiles: RendererFileSnapshot[]) => {
		if (!adapter) return;
		const nextFiles = $state.snapshot(currentFiles);
		if (retainOnEmpty && nextFiles.length === 0 && deliveredFiles.length > 0) return;
		const keepsExactPrefix = deliveredFiles.every((file, index) =>
			sameRendererValue(nextFiles[index], file)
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
			if (adapter.update(nextFiles)) onIncrementalUpdate();
			else if (!adapter.replace(nextFiles)) return;
			onRenderCommitted(renderRevision);
		} else {
			if (!adapter.replace(nextFiles)) return;
			onRenderCommitted(renderRevision);
		}
		deliveredFiles = structuredClone(nextFiles);
		deliveredRevision = renderRevision;
	};

	onMount(() => {
		mountAdapter();
		deliver(files);
		return () => {
			releaseAdapter();
		};
	});

	$effect(() => {
		deliver(files);
	});

	$effect(() => {
		adapter?.setCommentScope?.(commentScope);
		adapter?.setComments?.(comments, commentMutationResult);
	});

	$effect(() => {
		adapter?.setCommentEnabled?.(canComment);
	});

	$effect(() => {
		adapter?.setDiffStyle?.(diffStyle);
	});

	$effect(() => {
		adapter?.setOverflow?.(overflow);
	});

	$effect(() => {
		if (restoreHints) adapter?.restore(restoreHints);
	});

	$effect(() => {
		const path = focusPath;
		const revision = focusRevision;
		if (revision >= 0 && path) {
			untrack(() => {
				if (focusedFile?.path === path && focusedFile.revision === revision) return;
				if (adapter?.focusFile?.(path)) {
					focusedFile = { path, revision };
					onFocus();
				}
			});
		}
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
