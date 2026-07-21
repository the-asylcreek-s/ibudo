<script lang="ts">
	import { flushSync, onMount, tick } from 'svelte';

	import FileRail from '$lib/FileRail.svelte';
	import PierreRenderer from '$lib/PierreRenderer.svelte';
	import { RendererController } from '$lib/renderer';

	const maximumEmittedEventCount = 10_000;
	let emittedEventCount = 0;
	const controller = new RendererController((event) => {
		emittedEventCount = Math.min(emittedEventCount + 1, maximumEmittedEventCount);
		if (typeof window !== 'undefined') {
			window.dispatchEvent(new CustomEvent('ibudo-diff-renderer-event', { detail: event }));
			window.webkit?.messageHandlers.ibudoDiffRenderer?.postMessage(event);
		}
	});
	let snapshot = $state(controller.snapshot);
	let workerPoolReleaseCount = 0;
	let incrementalUpdateCount = 0;
	let treeCleanupCount = 0;
	let treeMountCount = 0;
	let pierreMountCount = 0;
	let treeFocusCount = 0;
	let pierreFocusCount = 0;
	let treeSelectedPath = $state<string | null>(null);
	let railFilter = $state('');
	let nativeRestorePath = $derived(
		snapshot.files.find(
			(file) =>
				file.fileID ===
				(snapshot.restoreHints?.focusedTarget?.fileID ??
					snapshot.restoreHints?.selection?.start.fileID)
		)?.displayPath ?? null
	);
	let nativeRailPath = $derived(snapshot.fileRail?.selectedPath ?? null);
	let railPath = $derived(treeSelectedPath ?? nativeRailPath ?? nativeRestorePath);
	let pierrePath = $derived(treeSelectedPath ?? nativeRestorePath ?? nativeRailPath);
	let nativeSelectionProjection = $derived(
		`${snapshot.renderRevision}:${nativeRailPath ?? ''}:${nativeRestorePath ?? ''}`
	);

	$effect(() => {
		if (nativeSelectionProjection) treeSelectedPath = null;
	});

	const refresh = () =>
		(snapshot = { ...controller.snapshot, files: [...controller.snapshot.files] });
	const receive = (request: unknown) => {
		const accepted = controller.receive(request);
		refresh();
		return accepted;
	};
	const dispatch = (request: unknown) => {
		if (!receive(request) || typeof request !== 'object' || request === null) return null;
		const envelope = request as Record<string, unknown>;
		return {
			protocolVersion: envelope.protocolVersion,
			requestID: envelope.requestID,
			paneID: envelope.paneID,
			documentID: envelope.documentID,
			generation: envelope.generation,
			sequence: envelope.sequence
		};
	};

	const navigate = (target: 'previousFile' | 'nextFile' | 'previousHunk' | 'nextHunk') => {
		controller.requestAction({ type: 'navigate', target });
	};
	const rendererEvent = (type: string, payload?: unknown) => {
		if (type === 'selectionChanged')
			controller.setSelection(payload as Parameters<RendererController['setSelection']>[0]);
		if (type === 'focusedTargetChanged') {
			const fileID = (payload as { fileID?: string } | undefined)?.fileID;
			treeSelectedPath = snapshot.files.find((file) => file.fileID === fileID)?.displayPath ?? null;
			controller.setFocusedTarget(payload as Parameters<RendererController['setFocusedTarget']>[0]);
		}
		if (type === 'renderFailed') {
			const message =
				(payload as { message?: string } | undefined)?.message ?? 'Highlighting failed';
			controller.markRenderFailed(message);
		}
		if (type === 'renderProgress') {
			const completedItems = (payload as { completedItems?: number } | undefined)?.completedItems;
			if (typeof completedItems === 'number')
				controller.rendererDidProgress(
					{
						requestID: snapshot.requestID ?? '',
						documentID: snapshot.documentID ?? '',
						generation: snapshot.generation,
						revision: snapshot.renderRevision
					},
					completedItems
				);
		}
		refresh();
	};
	const selectFile = (selection: { path: string; origin: 'tree' }) => {
		treeSelectedPath = selection.path;
		controller.requestAction({ type: 'selectFile', ...selection });
	};
	const changeRailFilter = (state: { filterText: string; origin: 'tree' }) => {
		railFilter = state.filterText;
		controller.requestAction({ type: 'changeFileRailFilter', ...state });
	};
	const invokeFileAction = (actionID: string) => {
		controller.requestAction({ type: 'invokeFileAction', actionID });
	};
	const fileRailDegraded = () => {
		controller.markFileRailDegraded();
	};
	const copySelection = (range: Parameters<RendererController['setSelection']>[0]) => {
		controller.requestAction({ type: 'copy', range });
	};
	const toggleFallback = (fileID: string) => {
		if (controller.toggleFallback(fileID)) refresh();
	};
	let shellAnnounced = false;
	const configure = async (configuration: unknown) => {
		if (
			typeof configuration !== 'object' ||
			configuration === null ||
			!('protocolVersion' in configuration) ||
			!Number.isInteger(configuration.protocolVersion) ||
			!('buildIdentity' in configuration) ||
			typeof configuration.buildIdentity !== 'string' ||
			!('runtime' in configuration)
		)
			return false;
		if (!shellAnnounced) {
			shellAnnounced = true;
			window.webkit?.messageHandlers.ibudoDiffRenderer?.postMessage({
				kind: 'shellReady',
				protocolVersion: configuration.protocolVersion,
				buildIdentity: configuration.buildIdentity,
				shell: 'ready'
			});
		}
		const accepted = controller.configure(configuration.runtime);
		flushSync(refresh);
		await tick();
		return accepted;
	};

	onMount(() => {
		const bridge = {
			receive,
			dispatch,
			release: receive,
			configure,
			lifecycleSnapshot: () => ({
				workerPoolReleaseCount,
				treeCleanupCount,
				treeMountCount,
				pierreMountCount,
				treeFocusCount,
				pierreFocusCount,
				incrementalUpdateCount,
				emittedEventCount
			})
		};
		Object.defineProperty(window, 'ibudoDiffRenderer', { value: bridge, configurable: true });
		return () => Reflect.deleteProperty(window, 'ibudoDiffRenderer');
	});
</script>

<svelte:head><title>Ibudo Diff Renderer</title></svelte:head>

<main aria-label="Diff renderer" class="min-h-screen bg-zinc-950 px-4 py-3 text-zinc-100">
	<header
		class="mb-3 flex flex-wrap items-center justify-between gap-3 border-b border-zinc-700 pb-3"
	>
		<div>
			<h1 class="text-base font-semibold">Unified diff</h1>
			{#if snapshot.stale}<p role="status" class="text-sm text-amber-300">
					Stale content; changes are disabled
				</p>{/if}
			<p class="text-sm text-zinc-300">
				{snapshot.files.length} files, {snapshot.files.reduce(
					(sum, file) => sum + file.stats.additions,
					0
				)} additions,
				{snapshot.files.reduce((sum, file) => sum + file.stats.deletions, 0)} deletions
			</p>
		</div>
		<nav aria-label="Diff traversal" class="flex gap-2">
			<button
				type="button"
				aria-label="Previous file"
				disabled={!snapshot.capabilities.navigation}
				onclick={() => navigate('previousFile')}>Previous</button
			>
			<button
				type="button"
				aria-label="Next file"
				disabled={!snapshot.capabilities.navigation}
				onclick={() => navigate('nextFile')}>Next</button
			>
			<button
				type="button"
				aria-label="Previous hunk"
				disabled={!snapshot.capabilities.navigation}
				onclick={() => navigate('previousHunk')}>Previous hunk</button
			>
			<button
				type="button"
				aria-label="Next hunk"
				disabled={!snapshot.capabilities.navigation}
				onclick={() => navigate('nextHunk')}>Next hunk</button
			>
		</nav>
	</header>

	<p role="status" aria-live="polite" class="sr-only">{snapshot.announcement}</p>

	<section aria-labelledby="diff-files-heading">
		<h2 id="diff-files-heading" class="sr-only">Changed files</h2>
		{#if snapshot.files.length === 0}
			<p class="rounded border border-zinc-700 p-6 text-center text-zinc-300">
				{snapshot.phase === 'ready' ? 'No changes to display' : 'Waiting for diff content'}
			</p>
		{:else}
			{#each snapshot.files as file (file.fileID)}
				<article
					id={`file-${file.fileID}`}
					aria-labelledby={`heading-${file.fileID}`}
					class="mb-3 rounded border border-zinc-700"
				>
					<header class="flex flex-wrap items-center justify-between gap-2 bg-zinc-900 px-3 py-2">
						<h3 id={`heading-${file.fileID}`} class="font-medium">{file.displayPath}</h3>
						<div class="flex flex-wrap items-center gap-2">
							<p class="text-sm">
								<span>{file.status}</span> · <span>{file.stats.additions} additions</span> ·
								<span>{file.stats.deletions} deletions</span>
							</p>
							{#if file.fallbackReason}
								<button
									type="button"
									aria-label={`${file.collapsed ? 'Expand' : 'Collapse'} fallback for ${file.displayPath}`}
									aria-expanded={!file.collapsed}
									onclick={() => toggleFallback(file.fileID)}
								>
									{file.collapsed ? 'Show fallback' : 'Hide fallback'}
								</button>
							{/if}
						</div>
					</header>
					{#if file.fallbackReason && !file.collapsed}
						<section aria-label={`Fallback for ${file.displayPath}`} class="p-3">
							<h4 class="font-medium">Plain-text fallback</h4>
							<p>{file.fallbackReason}</p>
							{#if file.fallback?.type === 'boundedRawPatch'}<pre
									class="max-h-80 overflow-auto whitespace-pre-wrap">{file.fallback
										.content}</pre>{/if}
						</section>
					{/if}
				</article>
			{/each}
		{/if}
	</section>
	{#if snapshot.runtimeConfiguration}
		<div
			class={`grid min-h-0 gap-3 ${snapshot.fileRail && snapshot.fileRail.isVisible !== false ? 'grid-cols-[minmax(12rem,18rem)_minmax(0,1fr)]' : 'grid-cols-1'}`}
		>
			{#if snapshot.fileRail}
				<div hidden={snapshot.fileRail.isVisible === false}>
					<FileRail
						rows={snapshot.fileRail.rows}
						selectedPath={railPath}
						filter={snapshot.fileRail.filterText ?? railFilter}
						onSelectFile={selectFile}
						onFilterChange={changeRailFilter}
						onFileAction={invokeFileAction}
						onAdapterMount={() => (treeMountCount += 1)}
						onFocus={() => (treeFocusCount += 1)}
						onRelease={() => (treeCleanupCount += 1)}
						onDegraded={fileRailDegraded}
					/>
				</div>
			{/if}
			<PierreRenderer
				files={snapshot.files}
				focusPath={pierrePath}
				renderRevision={snapshot.renderRevision}
				restoreHints={snapshot.restoreHints}
				runtimeConfiguration={snapshot.runtimeConfiguration}
				onEvent={rendererEvent}
				onCopy={copySelection}
				onAdapterMount={() => (pierreMountCount += 1)}
				onFocus={() => (pierreFocusCount += 1)}
				onRelease={() => (workerPoolReleaseCount += 1)}
				onIncrementalUpdate={() => (incrementalUpdateCount += 1)}
				onRenderCommitted={(revision) => {
					controller.rendererDidCommit({
						requestID: snapshot.requestID ?? '',
						documentID: snapshot.documentID ?? '',
						generation: snapshot.generation,
						revision
					});
					refresh();
				}}
			/>
		</div>
	{/if}
</main>
