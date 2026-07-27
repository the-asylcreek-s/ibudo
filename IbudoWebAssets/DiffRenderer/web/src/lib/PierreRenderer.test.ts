import { render } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';

import PierreRenderer from './PierreRenderer.svelte';
import { fixtureRuntimeConfiguration, normalFixture } from './fixtures';
import type { PierreRendererPort } from './pierre-adapter';
import type { DiffFile } from './renderer';

describe('Pierre renderer component integration', () => {
	it('delivers ordered append-only updates without renderer-local action controls', async () => {
		const append = vi.fn<(files: readonly DiffFile[]) => boolean>(() => true);
		const setDiffStyle = vi.fn();
		const setOverflow = vi.fn();
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			setDiffStyle,
			setOverflow,
			append,
			update: vi.fn(() => true),
			replace: vi.fn(() => true),
			find: vi.fn(() => [{}]),
			findNext: vi.fn(),
			restore: vi.fn(),
			release: vi.fn()
		};
		const first = normalFixture();
		const second = normalFixture({ fileID: 'second-file', displayPath: 'Second.swift' });
		const runtimeConfiguration = fixtureRuntimeConfiguration({
			workerPoolSize: 5,
			highlightCacheEntries: 7
		});
		const createAdapter = vi.fn(() => adapter);
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...first, collapsed: false, fallbackReason: null }],
				overflow: 'scroll',
				runtimeConfiguration,
				createAdapter
			}
		});
		expect(createAdapter).toHaveBeenCalledWith(
			expect.objectContaining({
				poolSize: 5,
				totalASTLRUCacheSize: 7
			})
		);
		expect(
			append.mock.calls.some(([items]) => items.some((item) => item.fileID === 'normal-file'))
		).toBe(true);
		await result.rerender({
			files: [
				{ ...first, collapsed: false, fallbackReason: null },
				{ ...second, collapsed: false, fallbackReason: null }
			],
			diffStyle: 'split',
			overflow: 'wrap',
			runtimeConfiguration,
			createAdapter
		});
		expect(
			append.mock.calls.some(([items]) => items.some((item) => item.fileID === 'second-file'))
		).toBe(true);
		const appendCount = append.mock.calls.length;
		await result.rerender({
			files: [
				{ ...first, collapsed: false, fallbackReason: null },
				{ ...second, collapsed: false, fallbackReason: null }
			],
			diffStyle: 'split',
			overflow: 'wrap',
			runtimeConfiguration,
			createAdapter
		});
		expect(setDiffStyle).toHaveBeenLastCalledWith('split');
		expect(setOverflow).toHaveBeenLastCalledWith('wrap');
		expect(append).toHaveBeenCalledTimes(appendCount);
		expect(createAdapter).toHaveBeenCalledOnce();
		expect(adapter.release).not.toHaveBeenCalled();
		expect(result.container.querySelector('button')).toBeNull();
		expect(result.container.querySelector('input[type="search"]')).toBeNull();
	});

	it('reports only successfully committed current revisions', async () => {
		const onRenderCommitted = vi.fn();
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => false),
			update: vi.fn(() => false),
			replace: vi.fn(() => false),
			find: vi.fn(() => []),
			findNext: vi.fn(),
			restore: vi.fn(),
			release: vi.fn()
		};
		const runtimeConfiguration = fixtureRuntimeConfiguration();
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...normalFixture(), collapsed: false, fallbackReason: null }],
				renderRevision: 4,
				runtimeConfiguration,
				onRenderCommitted,
				createAdapter: () => adapter
			}
		});
		expect(onRenderCommitted).not.toHaveBeenCalled();

		vi.mocked(adapter.append).mockReturnValue(true);
		await result.rerender({
			files: [
				{ ...normalFixture(), collapsed: false, fallbackReason: null },
				{ ...normalFixture({ fileID: 'second-file' }), collapsed: false, fallbackReason: null }
			],
			renderRevision: 5,
			runtimeConfiguration,
			onRenderCommitted,
			createAdapter: () => adapter
		});
		expect(onRenderCommitted).toHaveBeenCalledOnce();
		expect(onRenderCommitted).toHaveBeenCalledWith(5);
	});

	it('reports worker-pool release when the hosted renderer unmounts', () => {
		const release = vi.fn();
		const onRelease = vi.fn();
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => true),
			update: vi.fn(() => true),
			replace: vi.fn(() => true),
			find: vi.fn(() => []),
			findNext: vi.fn(),
			restore: vi.fn(),
			release
		};
		const result = render(PierreRenderer, {
			props: {
				files: [],
				runtimeConfiguration: fixtureRuntimeConfiguration(),
				createAdapter: () => adapter,
				onRelease
			}
		});

		result.unmount();

		expect(release).toHaveBeenCalledOnce();
		expect(onRelease).toHaveBeenCalledOnce();
	});

	it('keeps the adapter alive when a later batch grows an existing file fragment', async () => {
		const replace = vi.fn(() => true);
		const update = vi.fn(() => true);
		const onIncrementalUpdate = vi.fn();
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => true),
			update,
			replace,
			find: vi.fn(() => []),
			findNext: vi.fn(),
			restore: vi.fn(),
			release: vi.fn()
		};
		const first = normalFixture();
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
		const runtimeConfiguration = fixtureRuntimeConfiguration();
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...first, collapsed: false, fallbackReason: null }],
				runtimeConfiguration,
				onIncrementalUpdate,
				createAdapter: () => adapter
			}
		});

		await result.rerender({
			files: [{ ...grown, collapsed: false, fallbackReason: null }],
			runtimeConfiguration,
			onIncrementalUpdate,
			createAdapter: () => adapter
		});

		expect(update).toHaveBeenCalledWith([
			expect.objectContaining({ fileID: first.fileID, hunks: grown.hunks })
		]);
		expect(onIncrementalUpdate).toHaveBeenCalledOnce();
		expect(replace).not.toHaveBeenCalled();
	});

	it('replaces a loaded file when incremental update rejects its unloaded placeholder', async () => {
		const replace = vi.fn(() => true);
		const update = vi.fn(() => false);
		const onRenderCommitted = vi.fn();
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => true),
			update,
			replace,
			find: vi.fn(() => []),
			findNext: vi.fn(),
			restore: vi.fn(),
			release: vi.fn()
		};
		const loaded = normalFixture();
		const unloaded = { ...loaded, hunks: null, loadState: 'unloaded' as const };
		const runtimeConfiguration = fixtureRuntimeConfiguration();
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...unloaded, collapsed: true, fallbackReason: null }],
				renderRevision: 1,
				runtimeConfiguration,
				onRenderCommitted,
				createAdapter: () => adapter
			}
		});
		onRenderCommitted.mockClear();

		await result.rerender({
			files: [{ ...loaded, collapsed: false, fallbackReason: null }],
			renderRevision: 2,
			runtimeConfiguration,
			onRenderCommitted,
			createAdapter: () => adapter
		});

		expect(update).toHaveBeenCalled();
		expect(replace).toHaveBeenCalledWith([
			expect.objectContaining({ fileID: loaded.fileID, hunks: loaded.hunks })
		]);
		expect(onRenderCommitted).toHaveBeenCalledWith(2);
	});

	it('retains a focused file across a transient empty delivery', async () => {
		const replace = vi.fn(() => true);
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => true),
			update: vi.fn(() => true),
			replace,
			find: vi.fn(() => []),
			findNext: vi.fn(),
			restore: vi.fn(),
			release: vi.fn()
		};
		const first = normalFixture();
		const second = normalFixture({ fileID: 'second-file', displayPath: 'Second.swift' });
		const runtimeConfiguration = fixtureRuntimeConfiguration();
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...first, collapsed: true, fallbackReason: null }],
				retainOnEmpty: true,
				runtimeConfiguration,
				createAdapter: () => adapter
			}
		});

		await result.rerender({
			files: [],
			retainOnEmpty: true,
			runtimeConfiguration,
			createAdapter: () => adapter
		});
		expect(replace).not.toHaveBeenCalled();

		await result.rerender({
			files: [{ ...second, collapsed: true, fallbackReason: null }],
			retainOnEmpty: true,
			runtimeConfiguration,
			createAdapter: () => adapter
		});
		expect(replace).toHaveBeenCalledWith([
			expect.objectContaining({ fileID: 'second-file', displayPath: 'Second.swift' })
		]);
	});

	it('focuses a tree-selected file through Pierre without emitting a native focus echo', async () => {
		const focusFile = vi.fn(() => true);
		const adapter: PierreRendererPort = {
			selection: null,
			fallback: null,
			findHasMore: false,
			mount: vi.fn(),
			append: vi.fn(() => true),
			update: vi.fn(() => true),
			replace: vi.fn(() => true),
			find: vi.fn(() => []),
			findNext: vi.fn(),
			focusFile,
			restore: vi.fn(),
			release: vi.fn()
		};
		const onEvent = vi.fn();
		const onFocus = vi.fn();
		const result = render(PierreRenderer, {
			props: {
				files: [{ ...normalFixture(), collapsed: false, fallbackReason: null }],
				focusPath: null,
				runtimeConfiguration: fixtureRuntimeConfiguration(),
				onEvent,
				onFocus,
				createAdapter: () => adapter
			}
		});

		await result.rerender({
			files: [{ ...normalFixture(), collapsed: false, fallbackReason: null }],
			focusPath: 'Sources/App.swift',
			runtimeConfiguration: fixtureRuntimeConfiguration(),
			onEvent,
			onFocus,
			createAdapter: () => adapter
		});

		expect(focusFile).toHaveBeenCalledWith('Sources/App.swift');
		expect(onFocus).toHaveBeenCalledOnce();
		focusFile.mockReturnValue(false);
		await result.rerender({
			files: [{ ...normalFixture(), collapsed: false, fallbackReason: null }],
			focusPath: 'Sources/Missing.swift',
			runtimeConfiguration: fixtureRuntimeConfiguration(),
			onEvent,
			onFocus,
			createAdapter: () => adapter
		});
		expect(onFocus).toHaveBeenCalledOnce();
		expect(onEvent).not.toHaveBeenCalledWith('focusedTargetChanged', expect.anything());
	});
});
