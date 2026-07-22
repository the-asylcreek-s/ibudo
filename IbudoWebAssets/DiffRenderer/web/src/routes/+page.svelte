<script lang="ts">
	import { flushSync, onMount, tick, untrack } from 'svelte';

	import FileRail from '$lib/FileRail.svelte';
	import PierreRenderer from '$lib/PierreRenderer.svelte';
	import ResizeHandle from '$lib/ResizeHandle.svelte';
	import { isPierreRenderable } from '$lib/pierre-adapter';
	import { RendererController } from '$lib/renderer';

	const maximumEmittedEventCount = 10_000;
	const focusedFileThreshold = 20;
	const defaultFilesSidebarWidth = 384;
	const minimumFilesSidebarWidth = 300;
	const maximumFilesSidebarWidth = 1_500;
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
	let filesSidebarWidth = $state(defaultFilesSidebarWidth);
	let pane = $derived(snapshot.changesPane);
	let orderedFiles = $derived(
		[...snapshot.files].sort(
			(left, right) =>
				left.displayPath.localeCompare(right.displayPath, undefined, {
					numeric: true,
					sensitivity: 'base'
				}) || left.fileID.localeCompare(right.fileID)
		)
	);
	let summary = $derived(
		pane?.summary ?? {
			filesChanged: snapshot.files.length,
			additions: snapshot.files.reduce((sum, file) => sum + file.stats.additions, 0),
			deletions: snapshot.files.reduce((sum, file) => sum + file.stats.deletions, 0)
		}
	);
	let usesFocusedFilePresentation = $derived(
		(snapshot.fileRail?.rows.length ?? 0) > focusedFileThreshold
	);
	let nativeRestorePath = $derived(
		snapshot.files.find(
			(file) =>
				file.fileID ===
				(snapshot.restoreHints?.focusedTarget?.fileID ??
					snapshot.restoreHints?.selection?.start.fileID)
		)?.displayPath ?? null
	);
	let nativeRailPath = $derived(snapshot.fileRail?.selectedPath ?? null);
	let firstRailPath = $derived(snapshot.fileRail?.rows[0]?.path ?? null);
	let requestedPresentedPath = $derived(
		treeSelectedPath ?? pane?.selectedRelativeFile ?? nativeRailPath ?? nativeRestorePath ?? null
	);
	let presentedPath = $derived(
		usesFocusedFilePresentation
			? ([
					treeSelectedPath,
					pane?.selectedRelativeFile ?? null,
					nativeRailPath,
					nativeRestorePath
				].find(
					(candidate) =>
						candidate !== null && orderedFiles.some((file) => file.displayPath === candidate)
				) ??
					firstRailPath ??
					orderedFiles[0]?.displayPath ??
					null)
			: (requestedPresentedPath ?? orderedFiles[0]?.displayPath ?? null)
	);
	let presentedFiles = $derived(
		usesFocusedFilePresentation
			? orderedFiles.filter((file) => file.displayPath === presentedPath)
			: orderedFiles
	);
	let hasExpandedFiles = $derived(presentedFiles.some((file) => !file.collapsed));
	let railPath = $derived(presentedPath);
	let pierrePath = $derived(presentedPath);
	let nativeSelectedPath = $derived(
		pane?.selectedRelativeFile ?? nativeRailPath ?? nativeRestorePath ?? null
	);
	let nativeSelectionProjection = $derived(
		`${snapshot.renderRevision}:${nativeRailPath ?? ''}:${nativeRestorePath ?? ''}`
	);

	$effect(() => {
		if (usesFocusedFilePresentation) {
			const selectedPath = nativeSelectedPath;
			untrack(() => {
				if (selectedPath === treeSelectedPath) treeSelectedPath = null;
			});
			return;
		}
		if (nativeSelectionProjection) untrack(() => (treeSelectedPath = null));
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

	const rendererEvent = (type: string, payload?: unknown) => {
		if (type === 'selectionChanged')
			controller.setSelection(payload as Parameters<RendererController['setSelection']>[0]);
		if (type === 'focusedTargetChanged') {
			const fileID = (payload as { fileID?: string } | undefined)?.fileID;
			treeSelectedPath = snapshot.files.find((file) => file.fileID === fileID)?.displayPath ?? null;
			controller.setFocusedTarget(payload as Parameters<RendererController['setFocusedTarget']>[0]);
		}
		if (type === 'fileCollapsedChanged') {
			const change = payload as { fileID?: unknown; collapsed?: unknown } | undefined;
			if (typeof change?.fileID === 'string' && typeof change.collapsed === 'boolean')
				controller.setFileCollapsed(change.fileID, change.collapsed);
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
	const selectSourceMode = (mode: 'working_tree' | 'staged') =>
		controller.requestAction({ type: 'selectChangesPaneSourceMode', mode });
	const refreshChanges = () => controller.requestAction({ type: 'refreshChangesPane' });
	const retryChanges = () => controller.requestAction({ type: 'retryChangesPane' });
	const setFileRailVisible = (isVisible: boolean) =>
		controller.requestAction({ type: 'setChangesPaneFileRailVisibility', isVisible });
	const resizeFilesSidebar = (width: number) => {
		filesSidebarWidth = Math.min(
			maximumFilesSidebarWidth,
			Math.max(minimumFilesSidebarWidth, width)
		);
	};
	const toggleAllFiles = () => {
		for (const file of presentedFiles) controller.setFileCollapsed(file.fileID, hasExpandedFiles);
		refresh();
	};
	const sourceModeLabel = (mode: 'working_tree' | 'staged') =>
		mode === 'working_tree' ? 'Unstaged' : 'Staged';
	const phaseLabel = (phase: string) => {
		switch (phase) {
			case 'loading':
				return 'Loading changes…';
			case 'clean':
				return 'No changes';
			case 'refreshing':
				return 'Refreshing changes…';
			case 'pending':
				return 'Updating file…';
			case 'unavailable':
				return 'Repository unavailable';
			case 'failure':
				return 'Refresh failed';
			case 'degraded':
				return 'Renderer degraded';
			default:
				return '';
		}
	};
	const fileRailDegraded = () => {
		controller.markFileRailDegraded();
	};
	const toggleFallback = (fileID: string) => {
		if (controller.toggleFallback(fileID)) refresh();
	};
	const requestFileDiff = (fileID: string) => {
		if (controller.requestFileDiff(fileID)) refresh();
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

<main aria-label="Diff renderer" class="changes-shell">
	<header class="changes-toolbar">
		{#if pane}
			<strong class="repository-label">{pane.repositoryDisplayLabel}</strong>
			<label class="source-control">
				<span>Source</span>
				<select
					aria-label="Source"
					value={pane.sourceMode}
					onchange={(event) =>
						selectSourceMode(
							(event.currentTarget as HTMLSelectElement).value as 'working_tree' | 'staged'
						)}
				>
					{#each pane.capabilities.availableSourceModes as mode (mode)}
						<option value={mode}>{sourceModeLabel(mode)}</option>
					{/each}
				</select>
			</label>
		{/if}
		<div class="changes-summary-group">
			<p aria-label="Change summary" class="changes-summary">
				<span>{summary.filesChanged} {summary.filesChanged === 1 ? 'file' : 'files'}</span>
				<span class="summary-separator">|</span>
				<span class="summary-additions">+{summary.additions}</span>
				<span class="summary-deletions">−{summary.deletions}</span>
			</p>
			{#if snapshot.stale}<p role="status" class="stale-status">
					Stale content; changes are disabled
				</p>{/if}
		</div>
		{#if pane}
			<div class="changes-toolbar-actions">
				<button type="button" onclick={toggleAllFiles} disabled={snapshot.files.length === 0}>
					{hasExpandedFiles ? 'Collapse all' : 'Expand all'}
				</button>
				<button type="button" onclick={refreshChanges} disabled={!pane.capabilities.canRefresh}
					>Refresh</button
				>
				<button
					type="button"
					onclick={() => setFileRailVisible(pane.fileRail?.isVisible === false)}
					disabled={!pane.capabilities.canToggleFileRail}
				>
					{pane.fileRail?.isVisible === false ? 'Show files' : 'Hide files'}
				</button>
			</div>
		{/if}
	</header>

	{#if pane && (pane.failure || phaseLabel(pane.phase))}
		<div class="changes-status" role="status">
			<span>{pane.failure?.message ?? phaseLabel(pane.phase)}</span>
			{#if pane.capabilities.canRetry}
				<button type="button" onclick={retryChanges}>Retry</button>
			{/if}
		</div>
	{/if}

	<p role="status" aria-live="polite" class="sr-only">{snapshot.announcement}</p>

	<div class="changes-workspace">
		<section aria-labelledby="diff-files-heading" class="changes-main" data-changes-main>
			<h1 id="diff-files-heading" class="sr-only">Changed files</h1>
			{#if snapshot.files.length === 0}
				<p class="empty-state">
					{pane?.phase === 'clean' || (!pane && snapshot.phase === 'ready')
						? 'No changes to display'
						: 'Waiting for diff content'}
				</p>
			{/if}

			{#if snapshot.runtimeConfiguration}
				<PierreRenderer
					files={presentedFiles}
					retainOnEmpty={usesFocusedFilePresentation}
					focusPath={pierrePath}
					renderRevision={snapshot.renderRevision}
					restoreHints={snapshot.restoreHints}
					runtimeConfiguration={snapshot.runtimeConfiguration}
					onEvent={rendererEvent}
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
			{/if}

			{#each presentedFiles.filter((file) => file.loadState) as file (file.fileID)}
				<article class="fallback-card" aria-labelledby={`heading-${file.fileID}`}>
					<button
						type="button"
						class="diff-file-header"
						aria-label={`${file.loadState === 'loading' ? 'Loading' : 'Expand'} diff for ${file.displayPath}`}
						aria-expanded={file.loadState === 'loading'}
						disabled={file.loadState === 'loading'}
						onclick={() => requestFileDiff(file.fileID)}
					>
						<span class="diff-file-chevron" aria-hidden="true">›</span>
						<span
							class="status-badge"
							class:status-badge-added={file.status === 'added'}
							class:status-badge-deleted={file.status === 'deleted'}
							>{file.status.slice(0, 1).toUpperCase()}</span
						>
						<strong id={`heading-${file.fileID}`}>{file.displayPath}</strong>
						<span class="diff-file-delta">
							<span class="summary-additions">+{file.stats.additions}</span>
							<span class="summary-deletions">−{file.stats.deletions}</span>
						</span>
					</button>
					{#if file.loadState === 'loading'}
						<section aria-label={`Diff for ${file.displayPath}`} class="fallback-content">
							<p>Loading diff…</p>
						</section>
					{/if}
				</article>
			{/each}

			{#each presentedFiles.filter((file) => !isPierreRenderable(file) && file.fallbackReason) as file (file.fileID)}
				<article class="fallback-card" aria-labelledby={`heading-${file.fileID}`}>
					<button
						type="button"
						class="diff-file-header"
						aria-label={`${file.collapsed ? 'Expand' : 'Collapse'} fallback for ${file.displayPath}`}
						aria-expanded={!file.collapsed}
						onclick={() => toggleFallback(file.fileID)}
					>
						<span class="diff-file-chevron" aria-hidden="true">›</span>
						<span
							class="status-badge"
							class:status-badge-added={file.status === 'added'}
							class:status-badge-deleted={file.status === 'deleted'}
							>{file.status.slice(0, 1).toUpperCase()}</span
						>
						<strong id={`heading-${file.fileID}`}>{file.displayPath}</strong>
						<span class="diff-file-delta">
							<span class="summary-additions">+{file.stats.additions}</span>
							<span class="summary-deletions">−{file.stats.deletions}</span>
						</span>
					</button>
					{#if !file.collapsed}
						<section aria-label={`Fallback for ${file.displayPath}`} class="fallback-content">
							<p>{file.fallbackReason}</p>
							{#if file.fallback?.type === 'boundedRawPatch'}<pre>{file.fallback.content}</pre>{/if}
						</section>
					{/if}
				</article>
			{/each}
		</section>

		{#if snapshot.fileRail}
			{#if snapshot.fileRail.isVisible !== false}
				<ResizeHandle initialSize={filesSidebarWidth} onResize={resizeFilesSidebar} />
			{/if}
			<div
				class="files-sidebar"
				data-files-sidebar
				hidden={snapshot.fileRail.isVisible === false}
				style:width={`${filesSidebarWidth}px`}
			>
				<header class="files-sidebar-header">
					<h2>Files</h2>
					<span>{snapshot.fileRail.rows.length}</span>
				</header>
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
	</div>
</main>
