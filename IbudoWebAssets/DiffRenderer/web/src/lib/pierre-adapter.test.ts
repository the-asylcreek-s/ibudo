import { describe, expect, it, vi } from 'vitest';

import { fixtureMetadata, fixtureRequest, normalFixture } from './fixtures';
import {
	MAX_RETAINED_FIND_RESULTS,
	type PierreCodeViewItem,
	PierreRendererAdapter,
	type PierreViewPort
} from './pierre-adapter';
import { RendererController } from './renderer';

const setup = (limits: { poolSize?: number; totalASTLRUCacheSize?: number } = {}) => {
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
		totalASTLRUCacheSize: limits.totalASTLRUCacheSize ?? 32,
		createPool: (configuration) => {
			calls.push({ kind: 'pool', value: configuration });
			return { terminate };
		},
		createView: (value) => {
			options = value as Record<string, unknown>;
			return view;
		},
		emit: (type, payload) => events.push({ type, payload })
	});
	adapter.mount(document.createElement('div'));
	return { adapter, calls, events, options, terminate, updateItem, view };
};

describe('production Pierre adapter', () => {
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
		expect(updateItem).toHaveBeenLastCalledWith(
			expect.objectContaining({
				id: 'normal-file',
				collapsed: false,
				annotations: undefined,
				fileDiff: expect.objectContaining({ hunks: expect.arrayContaining([expect.anything()]) })
			})
		);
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
			emit: (type, payload) => events.push({ type, payload })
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
