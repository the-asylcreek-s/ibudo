import { cleanup, render, screen, waitFor, within } from '@testing-library/svelte';
import userEvent from '@testing-library/user-event';
import { tick } from 'svelte';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import {
	fixtureChangesPaneProjection,
	fixtureMetadata,
	fixtureRequest,
	fixtureRuntimeConfiguration,
	normalFixture,
	rendererFixtures
} from '$lib/fixtures';
import Page from './+page.svelte';

const changesPaneRows = (count: number) =>
	Array.from({ length: count }, (_, index) => ({
		rowID: `row-${index}`,
		path: `Sources/File-${index}.swift`,
		status: 'modified' as const,
		stagedState: 'unstaged' as const,
		additions: 1,
		deletions: 1,
		isConflicted: false,
		isPending: false,
		contentState: 'current' as const,
		stageActionID: null,
		unstageActionID: null
	}));

const changesPaneItems = (count: number) =>
	changesPaneRows(count).map((row, index) => ({
		...rendererFixtures.rawFallback,
		fileID: `file-${index}`,
		displayPath: row.path
	}));

const configureBridge = async () =>
	window.ibudoDiffRenderer?.configure({
		protocolVersion: 1,
		buildIdentity: 'build-123',
		runtime: fixtureRuntimeConfiguration()
	});

describe('diff renderer semantics', () => {
	beforeEach(() => {
		class TestWorker {
			private listeners = new Map<string, Array<(event: { data: unknown }) => void>>();

			addEventListener(type: string, listener: (event: { data: unknown }) => void) {
				const listeners = this.listeners.get(type) ?? [];
				listeners.push(listener);
				this.listeners.set(type, listeners);
			}

			postMessage(request: { id: string; type: string }) {
				if (request.type !== 'initialize' && request.type !== 'set-render-options') return;
				queueMicrotask(() => {
					for (const listener of this.listeners.get('message') ?? [])
						listener({
							data: {
								type: 'success',
								id: request.id,
								requestType: request.type
							}
						});
				});
			}

			terminate() {}
		}

		vi.stubGlobal(
			'ResizeObserver',
			class {
				observe() {}
				unobserve() {}
				disconnect() {}
			}
		);
		vi.stubGlobal('Worker', TestWorker);
		vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockReturnValue({
			x: 0,
			y: 0,
			width: 1200,
			height: 800,
			top: 0,
			right: 1200,
			bottom: 800,
			left: 0,
			toJSON: () => ({})
		});
		vi.spyOn(HTMLElement.prototype, 'clientHeight', 'get').mockReturnValue(800);
		vi.spyOn(HTMLElement.prototype, 'clientWidth', 'get').mockReturnValue(1200);
		Object.defineProperty(HTMLElement.prototype, 'scrollTo', {
			configurable: true,
			value: vi.fn()
		});
	});

	afterEach(() => {
		cleanup();
		Reflect.deleteProperty(HTMLElement.prototype, 'scrollTo');
		vi.restoreAllMocks();
		vi.unstubAllGlobals();
		Reflect.deleteProperty(window, 'webkit');
	});

	it('reports the exact shell-ready identity after installing the bridge', async () => {
		const postMessage = vi.fn(() => {
			expect(window.ibudoDiffRenderer).toBeDefined();
		});
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 3,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);

		await waitFor(() =>
			expect(postMessage).toHaveBeenCalledWith({
				kind: 'shellReady',
				protocolVersion: 3,
				buildIdentity: 'build-123',
				shell: 'ready'
			})
		);
	});

	it('echoes the structured renderer identity and returns exact acknowledgements', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);

		await waitFor(() =>
			expect(postMessage).toHaveBeenCalledWith({
				protocolVersion: 1,
				requestID: 'request-1',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 1,
				eventID: 'renderer-1',
				event: 'ready'
			})
		);
		const request = fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() });
		expect(await window.ibudoDiffRenderer?.dispatch(request)).toEqual({
			protocolVersion: 1,
			requestID: request.requestID,
			paneID: request.paneID,
			documentID: request.documentID,
			generation: request.generation,
			sequence: request.sequence
		});
	});

	it('saturates event diagnostics and resets the count on renderer remount', async () => {
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);
		expect(
			await window.ibudoDiffRenderer?.dispatch(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() })
			)
		).not.toBeNull();

		for (let sequence = 1; sequence <= 20_000; sequence += 1)
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, sequence)
			);

		expect(window.ibudoDiffRenderer?.lifecycleSnapshot()).toEqual({
			workerPoolReleaseCount: 0,
			treeCleanupCount: 0,
			treeMountCount: 0,
			pierreMountCount: 1,
			treeFocusCount: 0,
			pierreFocusCount: 0,
			incrementalUpdateCount: 0,
			emittedEventCount: 10_000
		});
		expect(document.querySelector('file-tree-container')).toBeNull();

		cleanup();
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(window.ibudoDiffRenderer?.lifecycleSnapshot().emittedEventCount).toBe(0);
	});

	it('does not report readiness without a valid native bootstrap', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);

		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1.5,
				buildIdentity: 'build-123'
			})
		).toBe(false);
		expect(postMessage).not.toHaveBeenCalled();
	});

	it('announces state without redundant renderer actions', async () => {
		render(Page);
		expect(screen.getByRole('main', { name: 'Diff renderer' })).toBeTruthy();
		expect(screen.getByRole('status').textContent).toMatch(/Loading|Receiving|Ready/);
		expect(screen.getByLabelText('Change summary').textContent?.replaceAll(/\s/g, '')).toBe(
			'0files|+0−0'
		);
		for (const name of [
			'Previous file',
			'Next file',
			'Previous hunk',
			'Next hunk',
			'Find',
			'Next match',
			'Copy selection'
		])
			expect(screen.queryByRole('button', { name })).toBeNull();
		expect(screen.queryByRole('searchbox', { name: 'Find in diff' })).toBeNull();
	});

	it('requests an unloaded file diff once when its accordion opens', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await window.ibudoDiffRenderer?.configure({
			protocolVersion: 1,
			buildIdentity: 'build-123',
			runtime: fixtureRuntimeConfiguration()
		});
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() })
			)
		).toBe(true);
		const unloaded = {
			...normalFixture(),
			fileID: 'lazy-file',
			displayPath: 'Sources/App.swift',
			hunks: null,
			loadState: 'unloaded' as const
		};
		expect(
			window.ibudoDiffRenderer?.receive(fixtureRequest('appendItems', { items: [unloaded] }, 1))
		).toBe(true);

		const expand = await within(page.container).findByRole('button', {
			name: 'Expand diff for Sources/App.swift'
		});
		expand.click();
		await waitFor(() => expect(within(page.container).getByText('Loading diff…')).toBeTruthy());
		const loading = within(page.container).getByRole('button', {
			name: 'Loading diff for Sources/App.swift'
		}) as HTMLButtonElement;
		expect(loading.disabled).toBe(true);
		const requests = postMessage.mock.calls
			.map(([message]) => message)
			.filter(
				(message) =>
					message?.event === 'actionRequested' && message.payload.intent.type === 'requestFileDiff'
			);
		expect(requests).toHaveLength(1);
		expect(requests[0].payload.intent).toEqual({
			type: 'requestFileDiff',
			path: 'Sources/App.swift'
		});
		const loaded = {
			...normalFixture(),
			fileID: 'lazy-file',
			displayPath: 'Sources/App.swift',
			loadState: null
		};
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginFileUpdate', { fileID: 'lazy-file' }, 2)
			)
		).toBe(true);
		expect(within(page.container).queryByText('Waiting for diff content')).toBeNull();
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendFileUpdate', { fileID: 'lazy-file', items: [loaded] }, 3)
			)
		).toBe(true);
		expect(within(page.container).getByText('Loading diff…')).toBeTruthy();
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('completeFileUpdate', { fileID: 'lazy-file' }, 4)
			)
		).toBe(true);
		await waitFor(() => expect(within(page.container).queryByText('Loading diff…')).toBeNull());
		expect(within(page.container).queryByText('Waiting for diff content')).toBeNull();
	});

	it('requests every unloaded file when expanding all accordions', async () => {
		const user = userEvent.setup();
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection()
					})
				})
			)
		).toBe(true);
		const unloadedFiles = ['One.swift', 'Two.swift'].map((name, index) => ({
			...normalFixture(),
			fileID: `lazy-file-${index}`,
			displayPath: `Sources/${name}`,
			hunks: null,
			loadState: 'unloaded' as const
		}));
		expect(
			window.ibudoDiffRenderer?.receive(fixtureRequest('appendItems', { items: unloadedFiles }, 1))
		).toBe(true);

		await user.click(await within(page.container).findByRole('button', { name: 'Expand all' }));

		await waitFor(() =>
			expect(within(page.container).getAllByText('Loading diff…')).toHaveLength(2)
		);
		const requestedPaths = postMessage.mock.calls
			.map(([message]) => message)
			.filter(
				(message) =>
					message?.event === 'actionRequested' && message.payload.intent.type === 'requestFileDiff'
			)
			.map((message) => message.payload.intent.path);
		expect(requestedPaths).toEqual(['Sources/One.swift', 'Sources/Two.swift']);
	});

	it('renders native-owned pane controls and emits typed current-identity intents', async () => {
		const user = userEvent.setup();
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await window.ibudoDiffRenderer?.configure({
			protocolVersion: 1,
			buildIdentity: 'build-123',
			runtime: fixtureRuntimeConfiguration()
		});
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection()
					})
				})
			)
		).toBe(true);

		expect(await within(page.container).findByText('ibudo')).toBeTruthy();
		const expandAll = within(page.container).getByRole('button', { name: 'Expand all' });
		const unwrapLines = within(page.container).getByRole('button', { name: 'Unwrap lines' });
		const useSplitDiff = within(page.container).getByRole('button', { name: 'Use split diff' });
		const refresh = within(page.container).getByRole('button', { name: 'Refresh' });
		const hideFiles = within(page.container).getByRole('button', { name: 'Hide files' });
		expect(expandAll.querySelector('.lucide-chevrons-up-down')).toBeTruthy();
		expect(unwrapLines.querySelector('.lucide-text-wrap')).toBeTruthy();
		expect(unwrapLines.getAttribute('aria-pressed')).toBe('true');
		expect(useSplitDiff.querySelector('.lucide-columns-2')).toBeTruthy();
		expect(useSplitDiff.getAttribute('aria-pressed')).toBe('false');
		expect(refresh.querySelector('.lucide-refresh-cw')).toBeTruthy();
		expect(hideFiles.querySelector('.lucide-panel-right-close')).toBeTruthy();
		await user.selectOptions(within(page.container).getByLabelText('Source'), 'staged');
		await user.click(unwrapLines);
		expect(
			within(page.container)
				.getByRole('button', { name: 'Wrap lines' })
				.getAttribute('aria-pressed')
		).toBe('false');
		await user.click(useSplitDiff);
		expect(
			within(page.container)
				.getByRole('button', { name: 'Use unified diff' })
				.getAttribute('aria-pressed')
		).toBe('true');
		await user.click(refresh);
		await user.click(hideFiles);
		expect(
			within(page.container)
				.getByRole('button', { name: 'Show files' })
				.querySelector('.lucide-panel-right-open')
		).toBeTruthy();

		const intents = postMessage.mock.calls
			.map(([message]) => message)
			.filter((message) => message?.event === 'actionRequested')
			.map((message) => message.payload.intent)
			.filter((intent) => intent.type.includes('ChangesPane'));
		expect(intents).toEqual([
			{ type: 'selectChangesPaneSourceMode', mode: 'staged', revision: 1 },
			{ type: 'refreshChangesPane' },
			{ type: 'setChangesPaneFileRailVisibility', isVisible: false, revision: 1 }
		]);
		for (const [message] of postMessage.mock.calls.filter(
			([candidate]) =>
				candidate?.event === 'actionRequested' &&
				candidate.payload.intent.type.includes('ChangesPane')
		))
			expect(message).toMatchObject({
				requestID: 'request-1',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 1
			});
	});

	it('accepts native loading projections with omitted optional values', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await window.ibudoDiffRenderer?.configure({
			protocolVersion: 1,
			buildIdentity: 'build-123',
			runtime: fixtureRuntimeConfiguration()
		});
		const loadingProjection = fixtureChangesPaneProjection({
			phase: 'loading',
			contentState: 'stale',
			summary: { filesChanged: 0, additions: 0, deletions: 0 },
			capabilities: {
				availableSourceModes: ['working_tree', 'staged'],
				canRefresh: false,
				canRetry: false,
				canToggleFileRail: true
			}
		});
		for (const field of ['selectedRelativeFile', 'fileRail', 'pendingOperation', 'failure'])
			Reflect.deleteProperty(loadingProjection, field);

		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('stale', { changesPane: loadingProjection })
				})
			)
		).toBe(true);
		expect(await within(page.container).findByText('Loading changes…')).toBeTruthy();
		expect(within(page.container).getByText('Waiting for diff content')).toBeTruthy();
		expect(within(page.container).queryByText('No changes to display')).toBeNull();
	});

	it('keeps retained refresh feedback in the fixed toolbar control', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await window.ibudoDiffRenderer?.configure({
			protocolVersion: 1,
			buildIdentity: 'build-123',
			runtime: fixtureRuntimeConfiguration()
		});
		const hiddenFileRail = { rows: [], isVisible: false, filterText: '', selectedPath: null };
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({ fileRail: hiddenFileRail }),
						fileRail: hiddenFileRail
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: [normalFixture()] }, 1)
			)
		).toBe(true);
		expect(window.ibudoDiffRenderer?.receive(fixtureRequest('completeDocument', null, 2))).toBe(
			true
		);
		expect(await within(page.container).findByText('1 file')).toBeTruthy();
		expect(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).toBeTruthy();

		const refreshingProjection = fixtureChangesPaneProjection({
			phase: 'refreshing',
			contentState: 'stale',
			summary: { filesChanged: 0, additions: 0, deletions: 0 },
			fileRail: undefined,
			capabilities: {
				availableSourceModes: ['working_tree', 'staged'],
				canRefresh: true,
				canRetry: false,
				canToggleFileRail: true
			}
		});
		const staleDocumentFileRail = { ...hiddenFileRail, isVisible: true };

		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('updateChangesPane', { changesPane: refreshingProjection }, 3)
			)
		).toBe(true);
		const refreshButton = await within(page.container).findByRole('button', {
			name: 'Refreshing changes'
		});
		expect((refreshButton as HTMLButtonElement).disabled).toBe(true);
		expect(refreshButton.getAttribute('aria-busy')).toBe('true');
		expect(refreshButton.querySelector('[data-refresh-spinner]')).toBeTruthy();
		expect(page.container.querySelector('.changes-status')).toBeNull();
		expect(within(page.container).getByRole('status').textContent).toContain('Refreshing changes…');
		expect(within(page.container).getByRole('button', { name: 'Show files' })).toBeTruthy();
		expect(within(page.container).getByText('1 file')).toBeTruthy();
		expect(within(page.container).queryByText('0 files')).toBeNull();
		expect(
			within(page.container).getByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).toBeTruthy();
		expect(within(page.container).queryByText('No changes to display')).toBeNull();
		expect(within(page.container).queryByText('Waiting for diff content')).toBeNull();
		expect(
			within(page.container).queryByText('Stale content; stage and unstage actions are disabled')
		).toBeNull();

		expect(window.ibudoDiffRenderer?.receive(fixtureRequest('cancelRequest', null, 4))).toBe(true);
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration({
					identity: {
						requestID: 'request-2',
						paneID: 'pane-1',
						documentID: 'document-1',
						generation: 2
					}
				})
			})
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest(
					'beginDocument',
					{
						documentMetadata: fixtureMetadata('current', {
							generation: 2,
							changesPane: fixtureChangesPaneProjection({
								requestID: 'request-2',
								generation: 2,
								fileRail: undefined,
								summary: { filesChanged: 2, additions: 2, deletions: 2 }
							}),
							fileRail: staleDocumentFileRail
						})
					},
					0,
					{ requestID: 'request-2', generation: 2 }
				)
			)
		).toBe(true);
		expect(
			within(page.container).getByRole('button', {
				name: 'Refreshing changes'
			})
		).toBeTruthy();
		expect(within(page.container).getByText('1 file')).toBeTruthy();
		expect(within(page.container).queryByText('2 files')).toBeNull();
		expect(
			within(page.container).getByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).toBeTruthy();
		expect(within(page.container).queryByText('No changes to display')).toBeNull();

		const otherFile = {
			...rendererFixtures.rawFallback,
			displayPath: 'Sources/Other.swift'
		};
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: [otherFile] }, 1, {
					requestID: 'request-2',
					generation: 2
				})
			)
		).toBe(true);
		expect(
			within(page.container).getByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).toBeTruthy();
		expect(
			within(page.container).queryByRole('button', {
				name: 'Expand diff for Sources/Other.swift'
			})
		).toBeNull();

		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: [normalFixture()] }, 2, {
					requestID: 'request-2',
					generation: 2
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('completeDocument', null, 3, {
					requestID: 'request-2',
					generation: 2
				})
			)
		).toBe(true);
		expect(await within(page.container).findByText('2 files')).toBeTruthy();
		expect(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/Other.swift'
			})
		).toBeTruthy();
	});

	it('does not refocus an activated diff during same-source document refresh', async () => {
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await configureBridge();
		const bridge = window.ibudoDiffRenderer!;
		const file = normalFixture();
		bridge.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }));
		bridge.receive(fixtureRequest('appendItems', { items: [file] }, 1));
		bridge.receive(fixtureRequest('completeDocument', null, 2));
		await waitFor(() => expect(bridge.lifecycleSnapshot().pierreFocusCount).toBeGreaterThan(0));
		const beforeActivation = bridge.lifecycleSnapshot().pierreFocusCount;
		bridge.receive(fixtureRequest('activateFile', { fileID: file.fileID }, 3));
		await waitFor(() =>
			expect(bridge.lifecycleSnapshot().pierreFocusCount).toBeGreaterThan(beforeActivation)
		);
		const focusCount = bridge.lifecycleSnapshot().pierreFocusCount;
		bridge.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, 4));
		await tick();
		expect(bridge.lifecycleSnapshot().pierreFocusCount).toBe(focusCount);
		bridge.receive(
			fixtureRequest(
				'appendItems',
				{
					items: [
						{ ...file, hunks: null, loadState: 'unloaded', stats: { additions: 0, deletions: 0 } }
					]
				},
				5
			)
		);
		bridge.receive(fixtureRequest('completeDocument', null, 6));
		await tick();
		expect(bridge.lifecycleSnapshot().pierreFocusCount).toBe(focusCount);
		bridge.receive(
			fixtureRequest(
				'restoreHints',
				{
					restoreHints: {
						focusedTarget: { fileID: file.fileID, hunkID: null, lineID: 'added-line' },
						selection: null
					}
				},
				7
			)
		);
		await tick();
		expect(bridge.lifecycleSnapshot().pierreFocusCount).toBe(focusCount);
		bridge.receive(fixtureRequest('activateFile', { fileID: file.fileID }, 8));
		await waitFor(() => expect(bridge.lifecycleSnapshot().pierreFocusCount).toBe(focusCount + 1));
	});

	it('rejects the removed Combined source mode', async () => {
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							sourceMode: 'working_tree_combined'
						})
					})
				})
			)
		).toBe(false);
	});

	it('opens the selected drawer file when native confirms activation above 20 files', async () => {
		const user = userEvent.setup();
		let sequence = 2;
		const postMessage = vi.fn((event) => {
			if (event.payload?.intent?.type === 'selectFile') {
				window.ibudoDiffRenderer?.receive(
					fixtureRequest(
						'activateFile',
						{ fileID: `file-${event.payload.intent.path.match(/File-(\d+)/)[1]}` },
						sequence++
					)
				);
			}
		});
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		const rows = changesPaneRows(21);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							sourceMode: 'working_tree',
							selectedRelativeFile: 'Sources/File-5.swift',
							fileRail: {
								rows,
								isVisible: false,
								filterText: '',
								selectedPath: 'Sources/File-5.swift'
							}
						})
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: changesPaneItems(21) }, 1)
			)
		).toBe(true);

		const toggles = await within(page.container).findAllByRole('button', {
			name: /diff for Sources\/File-/
		});
		expect(toggles).toHaveLength(1);
		expect(toggles[0].getAttribute('aria-label')).toBe('Expand diff for Sources/File-5.swift');
		expect(toggles[0].getAttribute('aria-expanded')).toBe('false');

		await waitFor(() => expect(document.querySelector('file-tree-container')).toBeTruthy());
		const fileTree = document.querySelector('file-tree-container') as HTMLElement;
		const selectedFile = await waitFor(() => {
			const element = fileTree.shadowRoot?.querySelector<HTMLElement>(
				'[data-item-path="Sources/File-5.swift"]'
			);
			expect(element?.getAttribute('aria-selected')).toBe('true');
			return element!;
		});
		await user.click(selectedFile);
		const expanded = await within(page.container).findByRole('button', {
			name: 'Collapse diff for Sources/File-5.swift'
		});
		expanded.click();
		await within(page.container).findByRole('button', {
			name: 'Expand diff for Sources/File-5.swift'
		});
		await user.click(selectedFile);
		await within(page.container).findByRole('button', {
			name: 'Collapse diff for Sources/File-5.swift'
		});
		expect(
			postMessage.mock.calls.filter(([event]) => event.payload?.intent?.type === 'selectFile')
		).toHaveLength(2);
		const nextFile = await waitFor(() => {
			const element = fileTree.shadowRoot?.querySelector<HTMLElement>(
				'[data-item-path="Sources/File-8.swift"]'
			);
			expect(element).toBeTruthy();
			return element!;
		});
		await user.click(nextFile);
		await waitFor(() =>
			expect(
				within(page.container).getByRole('button', {
					name: 'Collapse diff for Sources/File-8.swift'
				})
			).toBeTruthy()
		);
		expect(
			within(page.container).queryByRole('button', {
				name: 'Expand diff for Sources/File-5.swift'
			})
		).toBeNull();
		expect(postMessage).toHaveBeenCalledWith(
			expect.objectContaining({
				event: 'actionRequested',
				payload: {
					intent: {
						type: 'selectFile',
						path: 'Sources/File-8.swift',
						origin: 'tree',
						revision: 3
					}
				}
			})
		);
	});

	it('falls back to the first file-rail path above 20 files', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		const rows = changesPaneRows(21);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							selectedRelativeFile: 'Sources/Missing.swift',
							fileRail: {
								rows,
								isVisible: true,
								filterText: '',
								selectedPath: null
							}
						})
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: changesPaneItems(21) }, 1)
			)
		).toBe(true);

		expect(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/File-0.swift'
			})
		).toBeTruthy();
		expect(
			within(page.container).queryByRole('button', {
				name: 'Expand diff for Sources/Missing.swift'
			})
		).toBeNull();
	});

	it('keeps all 20 file accordions collapsed at the threshold', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							fileRail: {
								rows: changesPaneRows(20),
								isVisible: false,
								filterText: '',
								selectedPath: null
							}
						})
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: changesPaneItems(20) }, 1)
			)
		).toBe(true);

		const toggles = await within(page.container).findAllByRole('button', {
			name: /Expand diff for Sources\/File-/
		});
		expect(toggles).toHaveLength(20);
		expect(toggles.every((toggle) => toggle.getAttribute('aria-expanded') === 'false')).toBe(true);
	});

	it('activates the matching accordion from a native file row at the threshold', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							fileRail: {
								rows: changesPaneRows(20),
								isVisible: false,
								filterText: '',
								selectedPath: null
							}
						})
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('appendItems', { items: changesPaneItems(20) }, 1)
			)
		).toBe(true);

		expect(
			window.ibudoDiffRenderer?.receive(fixtureRequest('activateFile', { fileID: 'file-5' }, 2))
		).toBe(true);

		expect(
			await within(page.container).findByRole('button', {
				name: 'Collapse diff for Sources/File-5.swift'
			})
		).toBeTruthy();
		expect(
			within(page.container).getByRole('button', {
				name: 'Expand diff for Sources/File-6.swift'
			})
		).toBeTruthy();
	});

	it('switches to and lazily loads the activated native file above the threshold', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(await configureBridge()).toBe(true);
		const rows = changesPaneRows(21);
		const files = changesPaneItems(21).map((file) => ({
			...file,
			hunks: null,
			loadState: 'unloaded' as const
		}));
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							selectedRelativeFile: rows[0].path,
							fileRail: {
								rows,
								isVisible: true,
								filterText: '',
								selectedPath: rows[0].path
							}
						})
					})
				})
			)
		).toBe(true);
		expect(
			window.ibudoDiffRenderer?.receive(fixtureRequest('appendItems', { items: files }, 1))
		).toBe(true);

		expect(
			window.ibudoDiffRenderer?.receive(fixtureRequest('activateFile', { fileID: 'file-8' }, 2))
		).toBe(true);

		await waitFor(() => expect(within(page.container).getByText('Loading diff…')).toBeTruthy());
		expect(
			within(page.container).getByRole('button', {
				name: 'Loading diff for Sources/File-8.swift'
			})
		).toBeTruthy();
		expect(
			within(page.container).queryByRole('button', {
				name: /diff for Sources\/File-0.swift/
			})
		).toBeNull();
		expect(postMessage).toHaveBeenCalledWith(
			expect.objectContaining({
				event: 'actionRequested',
				payload: {
					intent: {
						type: 'requestFileDiff',
						path: 'Sources/File-8.swift'
					}
				}
			})
		);
	});

	it('renders changes as the main view with the file rail on the right', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(
			await bridge?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						fileRail: {
							isVisible: true,
							rows: [
								{
									rowID: 'app',
									path: 'Sources/App.swift',
									status: 'modified',
									stagedState: 'unstaged',
									additions: 1,
									deletions: 1,
									isConflicted: false,
									isPending: false,
									contentState: 'current',
									stageActionID: null,
									unstageActionID: null
								}
							]
						}
					})
				})
			)
		).toBe(true);
		expect(bridge?.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 1))).toBe(
			true
		);

		const summary = await within(page.container).findByLabelText('Change summary');
		const changes = page.container.querySelector<HTMLElement>('[data-changes-main]');
		const files = page.container.querySelector<HTMLElement>('[data-files-sidebar]');
		expect(summary.textContent?.replaceAll(/\s/g, '')).toBe('1file|+1−1');
		expect(changes).toBeTruthy();
		expect(files).toBeTruthy();
		expect(
			changes!.compareDocumentPosition(files!) & Node.DOCUMENT_POSITION_FOLLOWING
		).toBeTruthy();
		expect(within(page.container).queryByText('Unified diff')).toBeNull();
	});

	it('renders structured diffs through Pierre without standalone cards', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata('current') })
			)
		).toBe(true);
		expect(
			bridge?.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1))
		).toBe(true);

		await waitFor(() => expect(within(page.container).getByText('Rendering 1 files')).toBeTruthy());
		expect(within(page.container).queryByRole('button', { name: /fallback/i })).toBeNull();
		expect(page.container.querySelector('.fallback-card')).toBeNull();
	});

	it('resizes the visible Files rail from its left edge', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		await window.ibudoDiffRenderer?.configure({
			protocolVersion: 1,
			buildIdentity: 'build-123',
			runtime: fixtureRuntimeConfiguration()
		});
		expect(
			window.ibudoDiffRenderer?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							fileRail: {
								isVisible: true,
								rows: [
									{
										rowID: 'app',
										path: 'Sources/App.swift',
										status: 'modified',
										stagedState: 'unstaged',
										additions: 1,
										deletions: 1,
										isConflicted: false,
										isPending: false,
										contentState: 'current',
										stageActionID: null,
										unstageActionID: null
									}
								]
							}
						})
					})
				})
			)
		).toBe(true);

		const sidebar = await waitFor(() => {
			const element = page.container.querySelector<HTMLElement>('[data-files-sidebar]');
			expect(element).toBeTruthy();
			return element;
		});
		const handle = within(page.container).getByRole('separator', { name: 'Resize Files sidebar' });
		expect(sidebar?.style.width).toBe('384px');

		handle.dispatchEvent(new MouseEvent('mousedown', { bubbles: true, clientX: 600 }));
		window.dispatchEvent(new MouseEvent('mousemove', { clientX: 500 }));
		window.dispatchEvent(new MouseEvent('mouseup'));

		await waitFor(() => expect(sidebar?.style.width).toBe('484px'));
	});

	it('rejects duplicate file keys before Svelte renders them', async () => {
		const previousBridge = (
			window as unknown as { ibudoDiffRenderer?: { receive(request: unknown): boolean } }
		).ibudoDiffRenderer;
		const page = render(Page);
		await waitFor(() => {
			const currentBridge = (
				window as unknown as { ibudoDiffRenderer?: { receive(request: unknown): boolean } }
			).ibudoDiffRenderer;
			expect(currentBridge).toBeDefined();
			expect(currentBridge).not.toBe(previousBridge);
		});
		const bridge = (
			window as unknown as { ibudoDiffRenderer: { receive(request: unknown): boolean } }
		).ibudoDiffRenderer;
		expect(
			bridge.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(
			bridge.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [normalFixture(), normalFixture({ displayPath: 'Duplicate.swift' })]
					},
					1
				)
			)
		).toBe(false);
		expect(within(page.container).getByText('Waiting for diff content')).toBeTruthy();
	});

	it('shows a completed empty state after an empty document delivery', async () => {
		const previousBridge = window.ibudoDiffRenderer;
		const page = render(Page);
		await waitFor(() => {
			expect(window.ibudoDiffRenderer).toBeDefined();
			expect(window.ibudoDiffRenderer).not.toBe(previousBridge);
		});
		const bridge = window.ibudoDiffRenderer;
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection({
							phase: 'clean',
							summary: { filesChanged: 0, additions: 0, deletions: 0 }
						})
					})
				})
			)
		).toBe(true);
		expect(bridge?.receive(fixtureRequest('completeDocument', null, 1))).toBe(true);

		await waitFor(() =>
			expect(within(page.container).getByText('No changes to display')).toBeTruthy()
		);
		expect(page.container.querySelector('.changes-status')).toBeNull();
		expect(within(page.container).queryByText('Waiting for diff content')).toBeNull();
	});

	it('keeps bounded fallback content inside the Pierre item', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(await configureBridge()).toBe(true);
		expect(
			bridge?.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(
			bridge?.receive(fixtureRequest('appendItems', { items: [rendererFixtures.rawFallback] }, 1))
		).toBe(true);

		const toggle = await screen.findByRole('button', {
			name: 'Expand diff for Sources/App.swift'
		});
		expect(toggle.getAttribute('aria-expanded')).toBe('false');
		expect(within(page.container).queryByText('bounded')).toBeNull();

		toggle.click();
		const collapse = await screen.findByRole('button', {
			name: 'Collapse diff for Sources/App.swift'
		});
		expect(collapse.getAttribute('aria-expanded')).toBe('true');
		expect(await within(page.container).findByText('bounded')).toBeTruthy();

		collapse.click();
		expect(
			(
				await screen.findByRole('button', { name: 'Expand diff for Sources/App.swift' })
			).getAttribute('aria-expanded')
		).toBe('false');
		await waitFor(() => expect(within(page.container).queryByText('bounded')).toBeNull());
	});

	it('offers collapse all whenever any file is expanded', async () => {
		const user = userEvent.setup();
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(await configureBridge()).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', {
						changesPane: fixtureChangesPaneProjection()
					})
				})
			)
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [
							rendererFixtures.rawFallback,
							{
								...rendererFixtures.rawFallback,
								fileID: 'second-file',
								displayPath: 'Sources/Second.swift'
							}
						]
					},
					1
				)
			)
		).toBe(true);

		expect(await within(page.container).findByRole('button', { name: 'Expand all' })).toBeTruthy();
		(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).click();

		const collapseAll = await within(page.container).findByRole('button', {
			name: 'Collapse all'
		});
		expect(collapseAll.querySelector('.lucide-chevrons-down-up')).toBeTruthy();
		await user.click(collapseAll);

		expect(within(page.container).getByRole('button', { name: 'Expand all' })).toBeTruthy();
		expect(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/App.swift'
			})
		).toBeTruthy();
		expect(
			await within(page.container).findByRole('button', {
				name: 'Expand diff for Sources/Second.swift'
			})
		).toBeTruthy();
	});

	it('orders metadata-only Pierre items by filename and colors their badges', async () => {
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(await configureBridge()).toBe(true);
		expect(
			bridge?.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [
							{
								...rendererFixtures.rawFallback,
								fileID: 'zeta',
								displayPath: 'Sources/Zeta.swift',
								status: 'deleted'
							},
							{
								...rendererFixtures.rawFallback,
								fileID: 'alpha',
								displayPath: 'Sources/Alpha.swift',
								status: 'added'
							}
						]
					},
					1
				)
			)
		).toBe(true);

		const toggles = await within(page.container).findAllByRole('button', {
			name: /diff for Sources\//
		});
		expect(toggles.map((toggle) => toggle.textContent?.replaceAll(/\s/g, ''))).toEqual([
			'›ASources/Alpha.swift+1−1',
			'›DSources/Zeta.swift+1−1'
		]);
		expect(toggles[0].querySelector('.status-badge-added')).toBeTruthy();
		expect(toggles[1].querySelector('.status-badge-deleted')).toBeTruthy();
	});

	it('newer native restore replaces local tree selection without echoing it', async () => {
		const user = userEvent.setup();
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };
		const fileRail = {
			isVisible: true,
			filterText: '',
			selectedPath: 'Sources/App.swift',
			rows: ['App', 'Other'].map((name) => ({
				rowID: name.toLowerCase(),
				path: `Sources/${name}.swift`,
				status: 'modified',
				stagedState: 'unstaged',
				additions: 1,
				deletions: 0,
				isConflicted: false,
				isPending: false,
				contentState: 'current',
				stageActionID: null,
				unstageActionID: null
			}))
		};
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(
			await bridge?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', { fileRail })
				})
			)
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [normalFixture({ fileID: 'aggregate-file', displayPath: 'Aggregate fallback' })]
					},
					1
				)
			)
		).toBe(true);
		await waitFor(() => expect(document.querySelector('file-tree-container')).toBeTruthy());
		const tree = document.querySelector('file-tree-container') as HTMLElement;
		const row = (path: string) =>
			tree.shadowRoot?.querySelector<HTMLElement>(`[data-item-path="${path}"]`) ?? null;
		const otherRow = await waitFor(() => {
			const value = row('Sources/Other.swift');
			expect(value).toBeTruthy();
			return value!;
		});
		await user.click(otherRow);
		await waitFor(() =>
			expect(row('Sources/Other.swift')?.getAttribute('aria-selected')).toBe('true')
		);
		const localSelectionCount = postMessage.mock.calls.filter(
			([event]) => event.event === 'actionRequested' && event.intent?.type === 'selectFile'
		).length;
		const diffButton = screen.getByRole('button', {
			name: 'Expand diff for Aggregate fallback'
		});
		diffButton.focus();
		expect(document.activeElement).toBe(diffButton);
		const treeFocusCount = bridge?.lifecycleSnapshot().treeFocusCount;

		expect(
			bridge?.receive(
				fixtureRequest(
					'restoreHints',
					{
						restoreHints: {
							focusedTarget: { fileID: 'aggregate-file', hunkID: null, lineID: null },
							selection: null
						}
					},
					2
				)
			)
		).toBe(true);
		await waitFor(() =>
			expect(row('Sources/App.swift')?.getAttribute('aria-selected')).toBe('true')
		);
		expect(row('Sources/Other.swift')?.getAttribute('aria-selected')).toBe('false');
		expect(
			postMessage.mock.calls.filter(
				([event]) => event.event === 'actionRequested' && event.intent?.type === 'selectFile'
			).length
		).toBe(localSelectionCount);
		expect(document.activeElement).toBe(diffButton);
		expect(bridge?.lifecycleSnapshot().treeFocusCount).toBe(treeFocusCount);
	});

	it('keeps both renderer adapters alive across ordinary generations and releases once', async () => {
		const fileRail = {
			rows: [
				{
					rowID: 'app',
					path: 'Sources/App.swift',
					status: 'modified',
					stagedState: 'unstaged',
					additions: 1,
					deletions: 1,
					isConflicted: false,
					isPending: false,
					contentState: 'current',
					stageActionID: null,
					unstageActionID: null
				}
			]
		};
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(
			await bridge?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);
		expect(
			bridge?.receive(
				fixtureRequest('beginDocument', {
					documentMetadata: fixtureMetadata('current', { fileRail })
				})
			)
		).toBe(true);
		expect(bridge?.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 1))).toBe(
			true
		);
		await waitFor(() => expect(document.querySelector('file-tree-container')).toBeTruthy());
		const firstTree = document.querySelector('file-tree-container');
		const firstPierre = screen.getByRole('region', { name: 'Highlighted diff interactions' });

		expect(
			bridge?.receive(
				fixtureRequest(
					'beginDocument',
					{
						documentMetadata: fixtureMetadata('current', {
							generation: 2,
							fileRail: { ...fileRail, isVisible: false, filterText: '' }
						})
					},
					0,
					{ requestID: 'request-rail', generation: 2 }
				)
			)
		).toBe(true);
		await waitFor(() =>
			expect(screen.queryByRole('complementary', { name: 'Changed files' })).toBeNull()
		);
		expect(document.querySelector('file-tree-container')).toBe(firstTree);
		expect(screen.getByRole('region', { name: 'Highlighted diff interactions' })).toBe(firstPierre);

		expect(
			bridge?.receive(
				fixtureRequest(
					'beginDocument',
					{
						documentMetadata: fixtureMetadata('current', {
							documentID: 'document-2',
							generation: 3,
							fileRail
						})
					},
					0,
					{
						requestID: 'request-2',
						documentID: 'document-2',
						generation: 3
					}
				)
			)
		).toBe(true);
		await waitFor(() => {
			expect(document.querySelector('file-tree-container')).toBe(firstTree);
			expect(screen.getByRole('region', { name: 'Highlighted diff interactions' })).toBe(
				firstPierre
			);
		});
		await waitFor(() =>
			expect(bridge?.lifecycleSnapshot()).toEqual(
				expect.objectContaining({
					workerPoolReleaseCount: 0,
					treeCleanupCount: 0,
					treeMountCount: 1,
					pierreMountCount: 1
				})
			)
		);

		expect(
			bridge?.receive(
				fixtureRequest('release', null, 1, {
					requestID: 'request-2',
					documentID: 'document-2',
					generation: 3
				})
			)
		).toBe(true);
		await waitFor(() =>
			expect(bridge?.lifecycleSnapshot()).toEqual(
				expect.objectContaining({
					workerPoolReleaseCount: 1,
					treeCleanupCount: 1,
					treeMountCount: 1,
					pierreMountCount: 1
				})
			)
		);
	});
});
