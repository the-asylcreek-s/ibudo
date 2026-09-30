import { describe, expect, it, vi } from 'vitest';

import {
	fixtureChangesPaneProjection,
	fixtureMetadata,
	fixtureRequest,
	fixtureRuntimeConfiguration,
	normalFixture
} from './fixtures';
import {
	MAX_RETAINED_FIND_RESULTS,
	type PierreCodeViewItem,
	PierreRendererAdapter,
	type PierreViewPort
} from './pierre-adapter';
import { RendererController } from './renderer';

const setup = (
	limits: { poolSize?: number; totalASTLRUCacheSize?: number; canComment?: boolean } = {}
) => {
	const calls: Array<{ kind: string; value?: unknown }> = [];
	const updateItem = vi.fn<(item: PierreCodeViewItem) => boolean>(() => true);
	const view = {
		setup: vi.fn(),
		addItems: vi.fn((items: readonly PierreCodeViewItem[]) =>
			calls.push({ kind: 'add', value: items.map((item) => item.id) })
		),
		updateItem,
		setItems: vi.fn((items: readonly PierreCodeViewItem[]) =>
			calls.push({ kind: 'set', value: items.map((item) => item.id) })
		),
		setOptions: vi.fn((value) => calls.push({ kind: 'options', value })),
		scrollTo: vi.fn((target) => calls.push({ kind: 'scroll', value: target })),
		setSelectedLines: vi.fn(),
		cleanUp: vi.fn()
	} satisfies PierreViewPort;
	const terminate = vi.fn();
	const events: Array<{ type: string; payload?: unknown }> = [];
	let options: Record<string, unknown> = {};
	const adapter = new PierreRendererAdapter({
		poolSize: limits.poolSize ?? 2,
		canComment: () => limits.canComment ?? false,
		totalASTLRUCacheSize: limits.totalASTLRUCacheSize ?? 32,
		createPool: (configuration) => {
			calls.push({ kind: 'pool', value: configuration });
			return { terminate };
		},
		createView: (value) => {
			options = value as Record<string, unknown>;
			return view;
		},
		emit: (type, payload) => {
			events.push({ type, payload });
		}
	});
	adapter.mount(document.createElement('div'));
	return { adapter, calls, events, options, terminate, updateItem, view };
};

describe('production Pierre adapter', () => {
	it('retains an expanded item when native file and hunk property order changes', () => {
		const { adapter, updateItem } = setup();
		const first = { ...normalFixture(), collapsed: false };
		adapter.append([first]);
		const reorder = (value: unknown): unknown => {
			if (Array.isArray(value)) return value.map(reorder);
			if (value && typeof value === 'object')
				return Object.fromEntries(
					Object.entries(value)
						.reverse()
						.map(([key, child]) => [key, reorder(child)])
				);
			return value;
		};
		expect(adapter.update([reorder(first) as typeof first])).toBe(true);
		expect(updateItem).not.toHaveBeenCalled();
	});

	it('feeds controlled selections back to Pierre without recursive notifications', () => {
		const { adapter, options, view } = setup();
		adapter.append([normalFixture()]);
		const selection = { id: 'normal-file', range: { start: 1, end: 2, side: 'deletions' } };
		const change = options.onSelectedLinesChange as (selection: unknown) => void;
		change(selection);
		expect(view.setSelectedLines).toHaveBeenLastCalledWith(selection, { notify: false });
		change(null);
		expect(view.setSelectedLines).toHaveBeenLastCalledWith(null, { notify: false });
	});

	it('incrementally adds ordered items while preserving native file, hunk, and line mappings', () => {
		const { adapter, calls, events, options } = setup();
		const first = normalFixture();
		const second = normalFixture({ fileID: 'second-file', displayPath: 'Second.swift' });
		adapter.append([first]);
		adapter.append([second]);
		expect(calls.filter((call) => call.kind === 'add').map((call) => call.value)).toEqual([
			['normal-file'],
			['second-file']
		]);
		(options.onSelectedLinesChange as (selection: unknown) => void)({
			id: 'normal-file',
			range: { start: 1, side: 'deletions', end: 2, endSide: 'additions' }
		});
		expect(adapter.selection).toEqual({
			start: { fileID: 'normal-file', lineID: 'deleted-line', side: 'old', offset: 0 },
			end: { fileID: 'normal-file', lineID: 'context-line', side: 'new', offset: 6 }
		});
		expect(events.at(-1)).toEqual({
			type: 'selectionChanged',
			payload: adapter.selection
		});
		expect(adapter.focus({ fileID: 'normal-file', lineNumber: 1, side: 'additions' })).toEqual({
			fileID: 'normal-file',
			hunkID: 'normal-hunk',
			lineID: 'added-line'
		});
	});

	it('renders the approved controlled header and requests expansion', () => {
		const { adapter, events, options, updateItem, view } = setup();
		const file = { ...normalFixture(), collapsed: true, fallbackReason: null };
		adapter.append([file]);
		const item = vi.mocked(view.addItems).mock.calls[0][0][0];
		if (item.type !== 'diff') throw new Error('Expected a diff item');
		expect(item.collapsed).toBe(true);
		expect(item.version).toEqual(expect.any(Number));

		const renderHeader = options.renderCustomHeader as (
			metadata: unknown,
			context: { item: PierreCodeViewItem }
		) => Element;
		const header = renderHeader(item.fileDiff, { item }) as HTMLButtonElement;

		expect(header.className).toBe('diff-file-header');
		expect(header.getAttribute('aria-label')).toBe('Expand diff for Sources/App.swift');
		expect(header.getAttribute('aria-expanded')).toBe('false');
		expect(header.textContent?.replaceAll(/\s/g, '')).toBe('›MSources/App.swift+1−1');

		header.click();

		expect(updateItem).toHaveBeenCalledWith(
			expect.objectContaining({ id: 'normal-file', collapsed: false })
		);
		expect(events.at(-1)).toEqual({
			type: 'fileCollapsedChanged',
			payload: { fileID: 'normal-file', collapsed: false }
		});
	});

	it('keeps one Pierre item while an unloaded file loads', () => {
		const { adapter, events, options, updateItem, view } = setup();
		const unloaded = {
			...normalFixture(),
			hunks: null,
			loadState: 'unloaded' as const,
			collapsed: true,
			fallback: null
		};

		expect(adapter.append([unloaded])).toBe(true);
		const item = vi.mocked(view.addItems).mock.calls[0][0][0];
		if (item.type !== 'diff') throw new Error('Expected a diff item');
		expect(item).toMatchObject({
			id: 'normal-file',
			collapsed: true,
			fileDiff: {
				name: 'Sources/App.swift',
				hunks: [],
				additionLines: [],
				deletionLines: [],
				unifiedLineCount: 0,
				splitLineCount: 0
			}
		});

		const renderHeader = options.renderCustomHeader as (
			metadata: unknown,
			context: { item: PierreCodeViewItem }
		) => Element;
		const header = renderHeader(item.fileDiff, { item }) as HTMLButtonElement;
		header.click();
		expect(events.at(-1)).toEqual({
			type: 'requestFileDiff',
			payload: { fileID: 'normal-file' }
		});

		const loading = { ...unloaded, loadState: 'loading' as const, collapsed: false };
		expect(adapter.update([loading])).toBe(true);
		expect(updateItem).toHaveBeenLastCalledWith(
			expect.objectContaining({
				id: 'normal-file',
				collapsed: false,
				annotations: [
					{
						side: 'additions',
						lineNumber: 0,
						metadata: { kind: 'loading', message: 'Loading diff…', content: null }
					}
				]
			})
		);
		header.click();
		expect(events.filter((event) => event.type === 'requestFileDiff')).toHaveLength(1);

		const loaded = { ...normalFixture(), collapsed: false, loadState: null };
		expect(adapter.update([loaded])).toBe(true);
		expect(updateItem).toHaveBeenLastCalledWith(
			expect.objectContaining({
				id: 'normal-file',
				collapsed: false,
				annotations: undefined,
				fileDiff: expect.objectContaining({ hunks: expect.arrayContaining([expect.anything()]) })
			})
		);
		expect(view.setItems).not.toHaveBeenCalled();
		expect(view.scrollTo).not.toHaveBeenCalled();
	});

	it('keeps rendered content while an expanded file refreshes', () => {
		const { adapter, updateItem } = setup();
		const loaded = { ...normalFixture(), collapsed: false, loadState: null };

		expect(adapter.append([loaded])).toBe(true);
		expect(
			adapter.update([{ ...loaded, loadState: 'loading' as const, isRevalidating: true }])
		).toBe(true);
		expect(updateItem).not.toHaveBeenCalled();
	});

	it('renders a file-level Pierre annotation for non-renderable content', () => {
		const { adapter, options, view } = setup();
		const failed = {
			...normalFixture(),
			hunks: null,
			fallback: { type: 'unavailable' as const, reason: 'Diff unavailable' },
			collapsed: false
		};

		expect(adapter.append([failed])).toBe(true);
		const item = vi.mocked(view.addItems).mock.calls[0][0][0];
		if (item.type !== 'diff') throw new Error('Expected a diff item');
		expect(item.annotations).toEqual([
			{
				side: 'additions',
				lineNumber: 0,
				metadata: { kind: 'fallback', message: 'Diff unavailable', content: null }
			}
		]);

		const renderAnnotation = options.renderAnnotation as (annotation: {
			metadata: { kind: string; message: string; content: string | null };
		}) => HTMLElement;
		const fileAnnotation = item.annotations?.[0];
		if (!fileAnnotation) throw new Error('Expected a file annotation');
		const annotation = renderAnnotation(fileAnnotation as never);
		expect(annotation.className).toBe('fallback-content');
		expect(annotation.textContent).toBe('Diff unavailable');
	});

	it('updates a growing file through updateItem without recreating its view or worker pool', () => {
		const { adapter, options, terminate, updateItem, view } = setup();
		const first = { ...normalFixture(), collapsed: false };
		adapter.append([first]);
		(options.onSelectedLinesChange as (selection: unknown) => void)({
			id: first.fileID,
			range: { start: 1, side: 'deletions', end: 1, endSide: 'additions' }
		});
		const selection = adapter.selection;
		const hunk = first.hunks?.[0];
		if (!hunk) throw new Error('Expected a structured fixture hunk');
		const grown = {
			...first,
			hunks: [
				{
					...hunk,
					lines: [
						...hunk.lines,
						{
							lineID: 'later-fragment-line',
							kind: 'addition' as const,
							oldLineNumber: null,
							newLineNumber: 3,
							content: 'later fragment'
						}
					]
				}
			]
		};

		const initialItem = vi.mocked(view.addItems).mock.calls[0][0][0];
		adapter.update([grown]);
		const updatedItem = updateItem.mock.calls[0]?.[0];

		expect(updateItem).toHaveBeenCalledOnce();
		expect(view.setItems).not.toHaveBeenCalled();
		if (initialItem.type !== 'diff' || updatedItem?.type !== 'diff')
			throw new Error('Expected diff items');
		expect(updatedItem.fileDiff.cacheKey).not.toBe(initialItem.fileDiff.cacheKey);
		expect(updatedItem.version).toBeGreaterThan(initialItem.version ?? -1);
		expect(view.cleanUp).not.toHaveBeenCalled();
		expect(terminate).not.toHaveBeenCalled();
		expect(adapter.selection).toEqual(selection);
		expect(adapter.index.lineByID(first.fileID, 'later-fragment-line')).toBeDefined();
		expect(adapter.find('later fragment')).toHaveLength(1);
	});

	it('retains a collapsed item during a body-only refresh and applies it on expansion', () => {
		const { adapter, options, updateItem, view } = setup();
		const first = { ...normalFixture(), collapsed: true };
		adapter.append([first]);
		const item = vi.mocked(view.addItems).mock.calls[0][0][0];
		if (item.type !== 'diff') throw new Error('Expected a diff item');
		const hunk = first.hunks?.[0];
		if (!hunk) throw new Error('Expected a structured fixture hunk');
		const grown = {
			...first,
			hunks: [
				{
					...hunk,
					lines: [
						...hunk.lines,
						{
							lineID: 'later-fragment-line',
							kind: 'addition' as const,
							oldLineNumber: null,
							newLineNumber: 3,
							content: 'later fragment'
						}
					]
				}
			]
		};

		expect(adapter.update([grown])).toBe(true);
		expect(updateItem).not.toHaveBeenCalled();
		expect(adapter.index.lineByID(first.fileID, 'later-fragment-line')).toBeDefined();

		const renderHeader = options.renderCustomHeader as (
			metadata: unknown,
			context: { item: PierreCodeViewItem }
		) => Element;
		const header = renderHeader(item.fileDiff, { item }) as HTMLButtonElement;
		header.click();

		const expandedItem = updateItem.mock.calls[0]?.[0];
		expect(expandedItem).toMatchObject({ id: first.fileID, collapsed: false });
		if (expandedItem?.type !== 'diff') throw new Error('Expected a diff item');
		expect(expandedItem.fileDiff.cacheKey).not.toBe(item.fileDiff.cacheKey);
	});

	it('reports failed layout commits and bounded current highlight progress', () => {
		const failed = setup();
		vi.mocked(failed.view.addItems).mockImplementation(() => {
			throw new Error('layout failed');
		});
		expect(failed.adapter.append([normalFixture()])).toBe(false);

		let observedInstance: { onHighlightSuccess(): void } | undefined;
		const events: Array<{ type: string; payload?: unknown }> = [];
		const current = new PierreRendererAdapter({
			poolSize: 2,
			totalASTLRUCacheSize: 32,
			createPool: () => ({
				terminate: vi.fn(),
				highlightDiffAST(instance: { onHighlightSuccess(): void }) {
					observedInstance = instance;
				}
			}),
			createView: (_options, pool) => ({
				setup: vi.fn(),
				addItems: () =>
					(
						pool as unknown as { highlightDiffAST(instance: { onHighlightSuccess(): void }): void }
					).highlightDiffAST({ onHighlightSuccess: vi.fn() }),
				setItems: vi.fn(),
				scrollTo: vi.fn(),
				setSelectedLines: vi.fn(),
				cleanUp: vi.fn()
			}),
			emit: (type, payload) => {
				events.push({ type, payload });
			}
		});
		current.mount(document.createElement('div'));
		current.append([normalFixture()]);
		observedInstance?.onHighlightSuccess();
		observedInstance?.onHighlightSuccess();
		expect(events.filter((event) => event.type === 'renderProgress')).toEqual([
			{ type: 'renderProgress', payload: { completedItems: 1 } },
			{ type: 'renderProgress', payload: { phase: 'rendering', completedItems: 1 } },
			{ type: 'renderProgress', payload: { phase: 'rendering', completedItems: 1 } }
		]);
	});

	it('rejects an invalid append batch before mutating Pierre or its native index', () => {
		const { adapter, calls, events } = setup();
		adapter.append([normalFixture()]);
		const addCalls = calls.filter((call) => call.kind === 'add').length;
		const eventCount = events.length;

		adapter.append([
			normalFixture({ fileID: 'candidate-file' }),
			normalFixture({ fileID: 'candidate-file', displayPath: 'Duplicate.swift' })
		]);

		expect(calls.filter((call) => call.kind === 'add')).toHaveLength(addCalls);
		expect(events).toHaveLength(eventCount);
		expect(adapter.index.lineByID('candidate-file', 'added-line')).toBeUndefined();
		expect(adapter.index.lineByID('normal-file', 'added-line')).toBeDefined();
	});

	it('replaces files in the existing view and terminates on failure and release', () => {
		const first = setup();
		expect(first.calls.find((call) => call.kind === 'pool')?.value).toMatchObject({
			poolSize: 2,
			totalASTLRUCacheSize: 32
		});
		expect(first.options.disableErrorHandling).toBe(true);
		first.adapter.setOverflow('wrap');
		expect(first.view.setOptions).toHaveBeenCalledWith(
			expect.objectContaining({
				overflow: 'wrap',
				onSelectedLinesChange: first.options.onSelectedLinesChange
			})
		);
		first.adapter.setDiffStyle('split');
		expect(first.view.setOptions).toHaveBeenLastCalledWith(
			expect.objectContaining({
				diffStyle: 'split',
				overflow: 'wrap',
				onSelectedLinesChange: first.options.onSelectedLinesChange
			})
		);
		expect(first.view.cleanUp).not.toHaveBeenCalled();
		const replacement = normalFixture({ fileID: 'replacement', displayPath: 'Replacement.swift' });
		first.adapter.replace([replacement]);
		expect(first.view.setItems).toHaveBeenCalledWith([
			expect.objectContaining({ id: 'replacement' })
		]);
		expect(first.adapter.index.lineByID('replacement', 'added-line')).toBeDefined();
		expect(first.view.cleanUp).not.toHaveBeenCalled();
		expect(first.terminate).not.toHaveBeenCalled();
		first.adapter.fail(new Error('highlight failed'));
		expect(first.terminate).toHaveBeenCalledOnce();
		expect(first.events.at(-1)).toMatchObject({ type: 'renderFailed' });
		expect(first.adapter.fallback).toMatchObject({ code: 'workerFailed', phase: 'degraded' });
		first.adapter.release();
		expect(first.view.cleanUp).toHaveBeenCalled();
	});

	it('routes Pierre onHighlightError through exact native failure and suppresses late success', () => {
		const nativeEvents: Array<{ event: string; payload?: Record<string, unknown> }> = [];
		const controller = new RendererController((event) => nativeEvents.push(event));
		controller.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }));
		const terminate = vi.fn();
		const lateSuccess = vi.fn();
		let observedInstance: { onHighlightSuccess(...arguments_: unknown[]): unknown } | undefined;
		const pool = {
			terminate,
			highlightDiffAST(instance: {
				onHighlightSuccess(...arguments_: unknown[]): unknown;
				onHighlightError(error: unknown): unknown;
			}) {
				observedInstance = instance;
				instance.onHighlightError({
					type: 'error',
					id: 'worker-request-1',
					error: 'Shiki grammar failed'
				});
			}
		};
		const adapter = new PierreRendererAdapter({
			poolSize: 2,
			totalASTLRUCacheSize: 32,
			createPool: () => pool,
			createView: (_options, observedPool) => ({
				setup: () => undefined,
				addItems: () => {
					(
						observedPool as unknown as {
							highlightDiffAST(instance: {
								onHighlightSuccess(...arguments_: unknown[]): unknown;
								onHighlightError(error: unknown): unknown;
							}): void;
						}
					).highlightDiffAST({ onHighlightSuccess: lateSuccess, onHighlightError: vi.fn() });
				},
				setItems: () => undefined,
				scrollTo: () => undefined,
				setSelectedLines: () => undefined,
				cleanUp: () => undefined
			}),
			emit: (type, payload) => {
				if (type === 'renderFailed')
					controller.markRenderFailed((payload as { message: string }).message);
			}
		});
		adapter.mount(document.createElement('div'));
		adapter.append([normalFixture()]);
		expect(nativeEvents.at(-1)).toMatchObject({
			event: 'renderFailed',
			payload: { failure: { code: 'workerFailed', message: 'Shiki grammar failed' } }
		});
		expect(adapter.fallback?.text).toContain('Shiki grammar failed');
		expect(adapter.fallback?.text).toContain('diff --git');
		expect(terminate).toHaveBeenCalledOnce();
		observedInstance?.onHighlightSuccess('late');
		expect(lateSuccess).not.toHaveBeenCalled();
	});

	it('passes injected pool and cache limits to the WorkerPoolManager factory seam', () => {
		const configured = setup({ poolSize: 4, totalASTLRUCacheSize: 11 });
		expect(configured.calls.find((call) => call.kind === 'pool')?.value).toMatchObject({
			poolSize: 4,
			totalASTLRUCacheSize: 11
		});
	});

	it('leaves syntax-language decisions to CodeView', () => {
		const { adapter, view } = setup();
		adapter.append([normalFixture()]);
		const item = vi.mocked(view.addItems).mock.calls[0][0][0];
		expect(item).toMatchObject({ type: 'diff' });
		expect(item).not.toMatchObject({ fileDiff: { lang: 'text' } });
	});

	it('restores and finds through the sidecar without scraping shadow DOM', () => {
		const { adapter, calls, events, view } = setup();
		adapter.append([normalFixture()]);
		expect(adapter.find('shared')).toHaveLength(1);
		expect(adapter.findNext()).toMatchObject({ fileID: 'normal-file', lineID: 'context-line' });
		expect(calls.at(-1)).toMatchObject({ kind: 'scroll' });
		expect(events.at(-1)).toEqual({
			type: 'focusedTargetChanged',
			payload: { fileID: 'normal-file', hunkID: 'normal-hunk', lineID: 'context-line' }
		});
		adapter.restore({
			focusedTarget: { fileID: 'normal-file', hunkID: 'normal-hunk', lineID: 'added-line' },
			selection: {
				start: { fileID: 'normal-file', lineID: 'added-line', side: 'new', offset: 0 },
				end: { fileID: 'normal-file', lineID: 'added-line', side: 'new', offset: 3 }
			}
		});
		expect(view.setSelectedLines).toHaveBeenCalled();
		expect(view.scrollTo).toHaveBeenCalled();
	});

	it('finds every occurrence and wraps next traversal in stable order', () => {
		const { adapter, calls } = setup();
		adapter.append([
			normalFixture({
				hunks: [
					{
						hunkID: 'repeated',
						header: '@@ -1,2 +1,2 @@',
						oldRange: { start: 1, count: 2 },
						newRange: { start: 1, count: 2 },
						lines: [
							{
								lineID: 'first',
								kind: 'context',
								oldLineNumber: 1,
								newLineNumber: 1,
								content: 'same same same'
							},
							{
								lineID: 'second',
								kind: 'context',
								oldLineNumber: 2,
								newLineNumber: 2,
								content: 'same'
							}
						]
					}
				]
			})
		]);
		expect(adapter.find('same').map(({ lineID, offset }) => [lineID, offset])).toEqual([
			['first', 0],
			['first', 5],
			['first', 10],
			['second', 0]
		]);
		for (let index = 0; index < 5; index += 1) adapter.findNext();
		expect(calls.filter((call) => call.kind === 'scroll')).toHaveLength(5);
		expect(adapter.findNext()).toMatchObject({ lineID: 'first', offset: 5 });
		expect(adapter.find('')).toEqual([]);
	});

	it('bounds retained full-document matches and reports additional results', () => {
		const { adapter } = setup();
		adapter.append([
			normalFixture({
				hunks: [
					{
						hunkID: 'dense',
						header: '@@ -1 +1 @@',
						oldRange: { start: 1, count: 1 },
						newRange: { start: 1, count: 1 },
						lines: [
							{
								lineID: 'dense-line',
								kind: 'context',
								oldLineNumber: 1,
								newLineNumber: 1,
								content: 'x'.repeat(MAX_RETAINED_FIND_RESULTS + 1)
							}
						]
					}
				]
			})
		]);

		const matches = adapter.find('x');

		expect(matches).toHaveLength(MAX_RETAINED_FIND_RESULTS);
		expect(matches[0]).toMatchObject({ lineID: 'dense-line', offset: 0 });
		expect(matches.at(-1)).toMatchObject({
			lineID: 'dense-line',
			offset: MAX_RETAINED_FIND_RESULTS - 1
		});
		expect(adapter.findHasMore).toBe(true);
		let target = adapter.findNext();
		for (let index = 0; index < MAX_RETAINED_FIND_RESULTS; index += 1) target = adapter.findNext();
		expect(target).toMatchObject({
			lineID: 'dense-line',
			offset: MAX_RETAINED_FIND_RESULTS
		});
		expect(adapter.findNext()).toMatchObject({ lineID: 'dense-line', offset: 0 });
	});

	it('suppresses late selection and focus events after release', () => {
		const { adapter, events, options } = setup();
		adapter.append([normalFixture()]);
		const selectionCallback = options.onSelectedLinesChange as (selection: unknown) => void;
		const lineCallback = options.onLineClick as (props: unknown, context: unknown) => void;
		adapter.release();
		selectionCallback({ id: 'normal-file', range: { start: 1, end: 1 } });
		lineCallback(
			{ type: 'diff-line', lineNumber: 1, annotationSide: 'additions' },
			{ item: { id: 'normal-file' } }
		);
		expect(events.filter((event) => event.type === 'selectionChanged')).toHaveLength(0);
		expect(events.filter((event) => event.type === 'focusedTargetChanged')).toHaveLength(0);
	});
});

describe('comment annotation collapse lifecycle', () => {
	it('retains annotation identity while focusing, cancelling and updating saved comments', () => {
		const { adapter, options, updateItem } = setup();
		const file = { ...normalFixture(), collapsed: false };
		adapter.append([file]);
		const comments = [2, 3].map((line) => ({
			commentID: 'comment-' + line,
			fileID: file.fileID,
			side: 'new' as const,
			startLine: line,
			endLine: line,
			commentText: 'Saved ' + line
		}));
		adapter.setComments(comments);
		const annotations = updateItem.mock.lastCall?.[0].annotations;
		if (!annotations) throw Error('Missing annotations');
		const render = options.renderAnnotation as (
			annotation: NonNullable<typeof annotations>[number]
		) => HTMLElement;
		const nodes = annotations.map(render);
		document.body.append(...nodes);
		for (const node of [...nodes].reverse()) {
			const input = node.querySelector('textarea');
			if (!input) throw Error('Missing input');
			input.focus();
			expect(input.readOnly).toBe(false);
			expect(updateItem.mock.lastCall?.[0].annotations).toBe(annotations);
			[...node.querySelectorAll('button')]
				.find((button) => button.textContent === 'Cancel')
				?.click();
			expect(input.readOnly).toBe(true);
			expect(updateItem.mock.lastCall?.[0].annotations).toBe(annotations);
		}
		adapter.setComments(comments.map((comment) => ({ ...comment, commentText: 'Updated' })));
		expect(updateItem.mock.lastCall?.[0].annotations).toBe(annotations);
		expect(nodes[0].querySelector('textarea')?.value).toBe('Updated');
		adapter.setComments(comments.slice(1));
		expect(updateItem.mock.lastCall?.[0].annotations).not.toBe(annotations);
		expect(updateItem.mock.lastCall?.[0].annotations).toHaveLength(1);
	});

	it('retains saved anchors through header collapse, reopen and file replacement', () => {
		const { adapter, options, view, updateItem } = setup();
		const file = { ...normalFixture(), collapsed: false };
		adapter.append([file]);
		adapter.setComments([
			{
				commentID: 'comment',
				fileID: file.fileID,
				side: 'new',
				startLine: 1,
				endLine: 2,
				commentText: 'Review range'
			}
		]);
		const initial = updateItem.mock.lastCall?.[0];
		if (!initial || initial.type !== 'diff') throw Error('Missing item');
		const renderHeader = options.renderCustomHeader as (
			metadata: unknown,
			context: { item: PierreCodeViewItem }
		) => HTMLButtonElement;
		renderHeader(initial.fileDiff, { item: initial }).click();
		const collapsed = updateItem.mock.lastCall?.[0];
		expect(collapsed).toMatchObject({
			collapsed: true,
			annotations: [{ side: 'additions', lineNumber: 2, metadata: { kind: 'comments' } }]
		});
		if (!collapsed || collapsed.type !== 'diff') throw Error('Missing collapsed item');
		renderHeader(collapsed.fileDiff, { item: collapsed }).click();
		expect(updateItem.mock.lastCall?.[0]).toMatchObject({
			collapsed: false,
			annotations: initial.annotations
		});
		adapter.replace([file]);
		expect(view.setItems.mock.lastCall?.[0][0]).toMatchObject({ annotations: initial.annotations });
	});
});

describe('comment annotations across document generations', () => {
	it('restores authoritative comments when the same file survives a generation refresh', () => {
		const { adapter, options, updateItem } = setup();
		const file = { ...normalFixture(), collapsed: false };
		const comments = [
			{
				commentID: 'comment',
				fileID: file.fileID,
				side: 'new' as const,
				startLine: 1,
				endLine: 2,
				commentText: 'Keep anchor'
			}
		];
		adapter.setCommentScope('doc:1');
		adapter.append([file]);
		adapter.setComments(comments);
		const renderAnnotation = options.renderAnnotation as (
			annotation: NonNullable<PierreCodeViewItem['annotations']>[number]
		) => HTMLElement;
		const initial = updateItem.mock.lastCall?.[0].annotations?.[0];
		if (!initial) throw Error('Missing annotation');
		const oldNode = renderAnnotation(initial);
		expect(oldNode.querySelector('textarea')?.value).toBe('Keep anchor');
		adapter.update([file]);
		adapter.setCommentScope('doc:2');
		adapter.setComments(comments);
		const renewed = updateItem.mock.lastCall?.[0].annotations?.[0];
		if (!renewed) throw Error('Missing renewed annotation');
		expect(renewed.metadata).not.toBe(initial.metadata);
		expect(renderAnnotation(renewed).querySelector('textarea')?.value).toBe('Keep anchor');
		expect(oldNode.childNodes).toHaveLength(0);
		adapter.setCommentScope('doc:3');
		adapter.setComments([]);
		adapter.update([file]);
		adapter.setComments(comments);
		const loaded = updateItem.mock.lastCall?.[0].annotations?.[0];
		if (!loaded) throw Error('Missing loaded annotation');
		expect(renderAnnotation(loaded).querySelector('textarea')?.value).toBe('Keep anchor');
	});
});

describe('drafts in focused file presentation', () => {
	it('opens a draft after file replacement and restores the other file draft', () => {
		const { adapter, options, updateItem } = setup({ canComment: true });
		const first = { ...normalFixture(), collapsed: false };
		const second = {
			...normalFixture(),
			fileID: 'other-file',
			displayPath: 'Other.swift',
			collapsed: false
		};
		const gutter = options.onGutterUtilityClick as (
			range: { start: number; end: number; side: 'additions' },
			context: { item: { id: string } }
		) => void;
		const render = options.renderAnnotation as (
			annotation: NonNullable<PierreCodeViewItem['annotations']>[number]
		) => HTMLElement;
		const open = (fileID: string) => {
			gutter({ start: 1, end: 1, side: 'additions' }, { item: { id: fileID } });
			const annotation = updateItem.mock.lastCall?.[0].annotations?.[0];
			if (!annotation) throw Error('Missing annotation');
			return render(annotation);
		};
		adapter.append([first]);
		const a = open(first.fileID);
		const inputA = a.querySelector('textarea');
		if (!inputA) throw Error('Missing A');
		inputA.value = 'Retain A';
		inputA.dispatchEvent(new Event('input'));
		a.remove();
		adapter.replace([second]);
		const b = open(second.fileID);
		expect(b.querySelector('textarea')).not.toBeNull();
		const inputB = b.querySelector('textarea');
		if (!inputB) throw Error('Missing B');
		inputB.value = 'Retain B';
		inputB.dispatchEvent(new Event('input'));
		adapter.replace([first]);
		expect(open(first.fileID).querySelector('textarea')?.value).toBe('Retain A');
		adapter.replace([second]);
		expect(open(second.fileID).querySelector('textarea')?.value).toBe('Retain B');
	});
});

describe('comment editors during background refresh', () => {
	it.each([false, true])(
		'preserves editor DOM, text and focus across metadata reload (saved=%s)',
		(saved) => {
			const { adapter, options, updateItem, view } = setup({ canComment: true });
			const controller = new RendererController(() => undefined);
			const file = normalFixture();
			const comment = {
				commentID: 'saved',
				fileID: file.fileID,
				side: 'new' as const,
				startLine: 1,
				endLine: 1,
				commentText: 'Saved text'
			};
			const initialComments = saved ? [comment] : [];
			controller.receive(
				fixtureRequest(
					'beginDocument',
					{
						documentMetadata: fixtureMetadata('current', {
							changesPane: fixtureChangesPaneProjection({ comments: initialComments })
						})
					},
					0
				)
			);
			controller.receive(fixtureRequest('appendItems', { items: [file] }, 1));
			controller.receive(fixtureRequest('completeDocument', null, 2));
			controller.setFileCollapsed(file.fileID, false);
			adapter.append(controller.snapshot.files);
			const sync = () => {
				adapter.update(controller.snapshot.files);
				adapter.setCommentScope(
					`${controller.snapshot.documentID}:${controller.snapshot.sourceKey}`
				);
				adapter.setComments(controller.snapshot.changesPane?.comments ?? []);
				adapter.setCommentEnabled(
					controller.snapshot.capabilities.commentChip &&
						controller.snapshot.changesPane?.phase === 'ready'
				);
			};
			sync();
			if (!saved) {
				const gutter = options.onGutterUtilityClick as (
					range: { start: number; end: number; side: 'additions' },
					context: { item: { id: string } }
				) => void;
				gutter({ start: 1, end: 1, side: 'additions' }, { item: { id: file.fileID } });
			}
			const annotation = updateItem.mock.lastCall?.[0].annotations?.[0];
			if (!annotation) throw Error('Missing annotation');
			const render = options.renderAnnotation as (
				annotation: NonNullable<PierreCodeViewItem['annotations']>[number]
			) => HTMLElement;
			const node = render(annotation);
			document.body.append(node);
			const input = node.querySelector('textarea')!;
			input.focus();
			input.value = 'Unsaved edit';
			input.dispatchEvent(new Event('input'));
			input.setSelectionRange(3, 7);
			updateItem.mockClear();
			const assertEditor = () => {
				expect(node.querySelector('textarea')).toBe(input);
				expect(input.value).toBe('Unsaved edit');
				expect(input.readOnly).toBe(false);
				expect(document.activeElement).toBe(input);
				expect([input.selectionStart, input.selectionEnd]).toEqual([3, 7]);
				expect(updateItem).not.toHaveBeenCalled();
				expect(view.setItems).not.toHaveBeenCalled();
			};
			controller.receive(fixtureRequest('cancelRequest', null, 3));
			const identity = {
				requestID: 'request-2',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 2
			};
			controller.configure(fixtureRuntimeConfiguration({ identity }));
			sync();
			assertEditor();
			const refreshing = fixtureChangesPaneProjection({
				requestID: identity.requestID,
				generation: 2,
				comments: [],
				phase: 'refreshing'
			});
			controller.receive(
				fixtureRequest(
					'beginDocument',
					{
						documentMetadata: fixtureMetadata('current', { generation: 2, changesPane: refreshing })
					},
					0,
					identity
				)
			);
			sync();
			assertEditor();
			controller.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [
							{ ...file, hunks: null, stats: { additions: 0, deletions: 0 }, loadState: 'unloaded' }
						]
					},
					1,
					identity
				)
			);
			controller.receive(fixtureRequest('completeDocument', null, 2, identity));
			sync();
			assertEditor();
			controller.receive(
				fixtureRequest(
					'updateChangesPane',
					{ changesPane: { ...refreshing, phase: 'ready', revision: 2 } },
					3,
					identity
				)
			);
			sync();
			assertEditor();
			controller.receive(
				fixtureRequest(
					'updateChangesPane',
					{
						changesPane: { ...refreshing, phase: 'ready', revision: 3, comments: initialComments }
					},
					4,
					identity
				)
			);
			controller.receive(fixtureRequest('beginFileUpdate', { fileID: file.fileID }, 5, identity));
			controller.receive(
				fixtureRequest(
					'appendFileUpdate',
					{
						fileID: file.fileID,
						items: [
							{
								...file,
								hunks: null,
								fallback: { type: 'unavailable', reason: 'Diff unavailable' }
							}
						]
					},
					6,
					identity
				)
			);
			controller.receive(
				fixtureRequest('completeFileUpdate', { fileID: file.fileID }, 7, identity)
			);
			sync();
			assertEditor();
			controller.receive(fixtureRequest('beginFileUpdate', { fileID: file.fileID }, 8, identity));
			controller.receive(
				fixtureRequest('appendFileUpdate', { fileID: file.fileID, items: [file] }, 9, identity)
			);
			controller.receive(
				fixtureRequest('completeFileUpdate', { fileID: file.fileID }, 10, identity)
			);
			sync();
			assertEditor();
			controller.receive(
				fixtureRequest(
					'updateChangesPane',
					{ changesPane: { ...refreshing, phase: 'ready', revision: 4, comments: [] } },
					11,
					identity
				)
			);
			sync();
			if (saved) expect(node.querySelector('textarea')).toBeNull();
			else {
				assertEditor();
				const nextIdentity = { ...identity, requestID: 'request-3', generation: 3 };
				controller.configure(fixtureRuntimeConfiguration({ identity: nextIdentity }));
				controller.receive(
					fixtureRequest(
						'beginDocument',
						{
							documentMetadata: fixtureMetadata('current', {
								sourceKey: 'different-source',
								generation: 3
							})
						},
						0,
						nextIdentity
					)
				);
				sync();
				expect(node.querySelector('textarea')).toBeNull();
			}
			adapter.release();
			node.remove();
		}
	);
});
