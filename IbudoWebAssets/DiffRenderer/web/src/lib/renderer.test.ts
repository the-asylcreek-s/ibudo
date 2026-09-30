import { describe, expect, it } from 'vitest';

import {
	fixtureCapabilities,
	fixtureChangesPaneProjection,
	fixtureMetadata,
	fixtureOptions,
	fixtureRequest,
	fixtureRuntimeConfiguration,
	nativeWireJSON,
	normalFixture,
	rendererFixtures
} from './fixtures';
import {
	NormalizedDiffModel,
	RendererController,
	type RendererEvent,
	StrictRendererSchema
} from './renderer';

const begin = (
	state: 'current' | 'stale' = 'current',
	overrides: Record<string, unknown> = {},
	sequence = 0
) => {
	const generation = (overrides.generation as number | undefined) ?? 1;
	const documentID = (overrides.documentID as string | undefined) ?? 'document-1';
	return fixtureRequest(
		'beginDocument',
		{ documentMetadata: fixtureMetadata(state, { generation, documentID }) },
		sequence,
		overrides
	);
};

describe('strict native renderer wire', () => {
	it('accepts Swift-locked current and stale begin/update fixtures', () => {
		for (const fixture of Object.values(nativeWireJSON))
			expect(StrictRendererSchema.parseRequest(JSON.parse(fixture)).ok).toBe(true);
	});

	it('rejects missing, unknown, and nested future content state authority', () => {
		for (const fixture of [nativeWireJSON.beginCurrent, nativeWireJSON.updateCurrent]) {
			const missing = JSON.parse(fixture);
			const options =
				missing.operation === 'beginDocument'
					? missing.payload.documentMetadata.options
					: missing.payload.options;
			delete options.contentState;
			expect(StrictRendererSchema.parseRequest(missing).ok).toBe(false);
			options.contentState = 'future';
			expect(StrictRendererSchema.parseRequest(missing).ok).toBe(false);
			options.contentState = 'current';
			options.futureAuthority = true;
			expect(StrictRendererSchema.parseRequest(missing).ok).toBe(false);
		}
	});

	it('rejects malformed named fixture and unknown envelope fields', () => {
		expect(
			StrictRendererSchema.parseRequest(
				fixtureRequest('appendItems', { items: [rendererFixtures.malformed] }, 1)
			).ok
		).toBe(false);
		expect(
			StrictRendererSchema.parseRequest({
				...fixtureRequest('completeDocument', null),
				extra: true
			}).ok
		).toBe(false);
	});

	it('strictly parses file rail rows and rail/file action intents without retired hunk mutation fields', () => {
		const fileRail = {
			selectedPath: 'Sources/App.swift',
			rows: [
				{
					rowID: 'rail-app',
					path: 'Sources/App.swift',
					status: 'modified',
					stagedState: 'partial',
					additions: 3,
					deletions: 2,
					isConflicted: false,
					isPending: true,
					contentState: 'stale',
					stageActionID: 'stage-app',
					unstageActionID: 'unstage-app'
				}
			]
		};
		expect(
			StrictRendererSchema.parseRequest(
				begin('current', {
					payload: { documentMetadata: fixtureMetadata('current', { fileRail }) }
				})
			).ok
		).toBe(true);
		const duplicateActionRail = {
			rows: [
				...fileRail.rows,
				{
					...fileRail.rows[0],
					rowID: 'rail-other',
					path: 'Sources/Other.swift',
					stageActionID: null,
					unstageActionID: 'stage-app'
				}
			]
		};
		expect(
			StrictRendererSchema.parseRequest(
				begin('current', {
					payload: {
						documentMetadata: fixtureMetadata('current', { fileRail: duplicateActionRail })
					}
				})
			).ok
		).toBe(false);
		expect(
			StrictRendererSchema.parseRequest(
				begin('current', {
					payload: {
						documentMetadata: fixtureMetadata('current', {
							fileRail: { ...fileRail, selectedPath: 'Sources/Missing.swift' }
						})
					}
				})
			).ok
		).toBe(false);
		for (const intent of [
			{ type: 'selectFile', path: 'Sources/App.swift', origin: 'tree', revision: 1 },
			{ type: 'changeFileRailFilter', filterText: 'App', origin: 'tree', revision: 1 },
			{ type: 'invokeFileAction', actionID: 'stage-app' },
			{ type: 'navigate', target: 'nextHunk' }
		])
			expect(
				StrictRendererSchema.parseEvent({
					protocolVersion: 1,
					requestID: 'request-1',
					paneID: 'pane-1',
					documentID: 'document-1',
					generation: 1,
					eventID: `event-${intent.type}`,
					event: 'actionRequested',
					payload: { intent }
				}).ok
			).toBe(true);
		for (const retired of ['stageHunk', 'unstageHunk'])
			expect(
				StrictRendererSchema.parseEvent({
					protocolVersion: 1,
					requestID: 'request-1',
					paneID: 'pane-1',
					documentID: 'document-1',
					generation: 1,
					eventID: `event-${retired}`,
					event: 'actionRequested',
					payload: { intent: { type: retired, fileID: 'normal-file', hunkID: 'normal-hunk' } }
				}).ok
			).toBe(false);
		expect(
			StrictRendererSchema.parseRequest(
				begin('current', {
					payload: {
						documentMetadata: fixtureMetadata('current', {
							fileRail: { rows: [{ ...fileRail.rows[0], path: '../App.swift' }] }
						})
					}
				})
			).ok
		).toBe(false);
	});

	it('rejects whitespace-only envelope, nested anchor, and intent identifiers without mutation', () => {
		for (const malformed of [
			{ ...begin(), requestID: ' \t ' },
			fixtureRequest('restoreHints', {
				restoreHints: {
					focusedTarget: { fileID: '  ', hunkID: null, lineID: null },
					selection: null
				}
			}),
			{
				protocolVersion: 1,
				requestID: 'request-1',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 1,
				eventID: 'event-1',
				event: 'actionRequested',
				payload: { intent: { type: 'stageHunk', fileID: '\n', hunkID: 'hunk-1' } }
			}
		]) {
			const result =
				'operation' in malformed
					? StrictRendererSchema.parseRequest(malformed)
					: StrictRendererSchema.parseEvent(malformed);
			expect(result.ok).toBe(false);
		}
		const controller = new RendererController(() => {});
		expect(controller.receive({ ...begin(), documentID: '   ' })).toBe(false);
		expect(controller.snapshot.documentID).toBeNull();
	});

	it('accepts whitespace-only wire text that Swift does not validate as identity', () => {
		const whitespaceFile = normalFixture({
			fileID: ' ',
			displayPath: '\t',
			oldDisplayPath: '  ',
			language: '\n',
			hunks: [
				{
					hunkID: '  ',
					header: '\t',
					oldRange: { start: 1, count: 1 },
					newRange: { start: 1, count: 1 },
					lines: [
						{
							lineID: '\n',
							kind: 'context',
							oldLineNumber: 1,
							newLineNumber: 1,
							content: '   '
						}
					]
				}
			],
			fallback: { type: 'metadataOnly', reason: '   ' }
		});
		const request = fixtureRequest('beginDocument', {
			documentMetadata: fixtureMetadata('current', { sourceKey: '   ' })
		});
		expect(StrictRendererSchema.parseRequest(request).ok).toBe(true);
		expect(
			StrictRendererSchema.parseRequest(
				fixtureRequest('appendItems', { items: [whitespaceFile] }, 1)
			).ok
		).toBe(true);
		expect(
			StrictRendererSchema.parseEvent({
				protocolVersion: 1,
				requestID: 'request-1',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 1,
				eventID: 'event-1',
				event: 'renderFailed',
				payload: { failure: { code: 'workerFailed', message: '   ' } }
			}).ok
		).toBe(true);
	});
});

describe('normalized source model', () => {
	it('finds, copies, and restores native anchors from the normal fixture', () => {
		const model = new NormalizedDiffModel();
		model.append([rendererFixtures.normal]);
		expect(model.find('new')).toEqual([
			{ fileID: 'normal-file', lineID: 'added-line', start: 0, end: 3 }
		]);
		const selection = {
			start: { fileID: 'normal-file', lineID: 'deleted-line', side: 'old' as const, offset: 1 },
			end: { fileID: 'normal-file', lineID: 'added-line', side: 'new' as const, offset: 2 }
		};
		expect(model.copy(selection)).toBe('ld\nne');
		expect(
			model.restore({
				focusedTarget: {
					fileID: 'normal-file',
					hunkID: 'normal-hunk',
					lineID: 'added-line'
				},
				selection
			})
		).toEqual({ focused: true, selected: true });
	});

	it('enumerates every non-overlapping occurrence in document order', () => {
		const model = new NormalizedDiffModel();
		model.append([
			normalFixture({
				hunks: [
					{
						hunkID: 'repeated-hunk',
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
		expect(model.find('same').map(({ lineID, start }) => [lineID, start])).toEqual([
			['first', 0],
			['first', 5],
			['first', 10],
			['second', 0]
		]);
		expect(model.find('')).toEqual([]);
	});
});

describe('renderer request lifecycle', () => {
	it('applies native restoration without echoing selection, focus, or restore events', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 1));
		const emittedBeforeRestore = emitted.length;

		expect(
			controller.receive(
				fixtureRequest(
					'restoreHints',
					{
						restoreHints: {
							focusedTarget: {
								fileID: 'normal-file',
								hunkID: 'normal-hunk',
								lineID: 'added-line'
							},
							selection: null
						}
					},
					2
				)
			)
		).toBe(true);
		expect(emitted.slice(emittedBeforeRestore)).toEqual([]);
		expect(
			controller.receive(
				fixtureRequest(
					'restoreHints',
					{
						restoreHints: {
							focusedTarget: {
								fileID: 'normal-file',
								hunkID: 'normal-hunk',
								lineID: 'added-line'
							}
						}
					},
					3
				)
			)
		).toBe(true);
	});

	it('reconfigures one renderer lifetime with exact injected runtime values and a fresh ready', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		const first = fixtureRuntimeConfiguration({ workerPoolSize: 5, highlightCacheEntries: 7 });
		expect(controller.configure(first)).toBe(true);
		expect(controller.snapshot.runtimeConfiguration).toEqual(first);
		expect(emitted.at(-1)).toMatchObject({
			requestID: 'request-1',
			documentID: 'document-1',
			generation: 1,
			event: 'ready'
		});
		expect(controller.receive(begin())).toBe(true);
		expect(
			controller.configure(
				fixtureRuntimeConfiguration({
					identity: {
						requestID: 'request-2',
						paneID: 'pane-1',
						documentID: 'document-2',
						generation: 2
					}
				})
			)
		).toBe(true);
		expect(controller.snapshot.files).toEqual([]);
		expect(controller.receive(begin())).toBe(false);
	});
	it('rejects unsolicited same-generation replacement while allowing current-request recovery', () => {
		const controller = new RendererController(() => {});
		expect(controller.receive(begin())).toBe(true);
		expect(
			controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1))
		).toBe(true);
		expect(controller.snapshot.files).toHaveLength(1);
		expect(controller.receive(begin('current', { requestID: 'request-2' }))).toBe(false);
		expect(controller.snapshot.requestID).toBe('request-1');
		expect(controller.snapshot.files).toHaveLength(1);
		expect(controller.receive(begin('current', {}, 2))).toBe(true);
		expect(controller.snapshot.files).toHaveLength(1);
		expect(controller.receive(fixtureRequest('completeDocument', null, 3))).toBe(true);
		expect(controller.snapshot.files).toHaveLength(0);
	});

	it('cancels a configured renderer before its first document and accepts its successor', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		expect(controller.configure(fixtureRuntimeConfiguration())).toBe(true);
		expect(emitted.at(-1)?.event).toBe('ready');
		expect(
			controller.receive(fixtureRequest('cancelRequest', null, 0, { requestID: 'stale-request' }))
		).toBe(false);
		expect(controller.receive(fixtureRequest('completeDocument', null, 0))).toBe(false);
		expect(controller.receive(fixtureRequest('cancelRequest', null, 0))).toBe(true);
		expect(controller.receive(fixtureRequest('cancelRequest', null, 1))).toBe(false);
		expect(controller.receive(begin())).toBe(false);
		expect(
			controller.configure(
				fixtureRuntimeConfiguration({
					identity: {
						requestID: 'request-2',
						paneID: 'pane-1',
						documentID: 'document-1',
						generation: 1
					}
				})
			)
		).toBe(true);
		expect(controller.receive(begin('current', { requestID: 'request-2' }, 1))).toBe(true);
		expect(
			controller.receive(fixtureRequest('completeDocument', null, 2, { requestID: 'request-2' }))
		).toBe(true);
	});

	it('tombstones a cancelled request and permits one unseen same-generation successor', () => {
		const emitted: unknown[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		expect(controller.receive(fixtureRequest('cancelRequest', null, 1))).toBe(true);
		const eventCount = emitted.length;
		expect(
			controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 2))
		).toBe(false);
		expect(controller.markRenderFailed('late worker')).toBe(false);
		expect(controller.setSelection(null)).toBe(false);
		expect(emitted).toHaveLength(eventCount);
		expect(controller.receive(begin())).toBe(false);
		expect(controller.receive(begin('current', { requestID: 'request-2' }))).toBe(true);
		expect(controller.receive(begin('current', {}, 2))).toBe(false);
		expect(
			controller.receive(
				fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1, {
					requestID: 'request-2'
				})
			)
		).toBe(true);
	});

	it('allows only a strictly newer generation to reuse a cancelled request identity', () => {
		const controller = new RendererController(() => {});
		expect(controller.receive(begin())).toBe(true);
		expect(controller.receive(begin('current', { requestID: 'request-2', generation: 2 }))).toBe(
			true
		);
		expect(controller.receive(begin('current', {}, 2))).toBe(false);
		expect(
			controller.receive(
				fixtureRequest('cancelRequest', null, 1, { requestID: 'request-2', generation: 2 })
			)
		).toBe(true);
		expect(controller.receive(begin('current', {}, 3))).toBe(false);
		expect(controller.receive(begin('current', { requestID: 'request-2', generation: 1 }, 2))).toBe(
			false
		);
		expect(controller.receive(begin('current', { requestID: 'request-2', generation: 2 }, 2))).toBe(
			false
		);
		expect(
			controller.configure(
				fixtureRuntimeConfiguration({
					identity: {
						requestID: 'request-2',
						paneID: 'pane-1',
						documentID: 'document-1',
						generation: 3
					}
				})
			)
		).toBe(true);
		expect(controller.receive(begin('current', { requestID: 'request-2', generation: 3 }, 2))).toBe(
			true
		);
		expect(controller.receive(begin('current', { requestID: 'request-3', generation: 2 }))).toBe(
			false
		);
	});

	it('makes release terminal while a new controller instance can bootstrap', () => {
		const released = new RendererController(() => {});
		released.receive(begin());
		expect(released.receive(fixtureRequest('release', null, 1))).toBe(true);
		for (const request of [
			begin(),
			begin('current', { requestID: 'request-2', generation: 2 }),
			fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 2)
		])
			expect(released.receive(request)).toBe(false);
		const bootstrapped = new RendererController(() => {});
		expect(bootstrapped.receive(begin())).toBe(true);
		const cancelled = new RendererController(() => {});
		expect(cancelled.receive(begin())).toBe(true);
		expect(cancelled.receive(fixtureRequest('cancelRequest', null, 1))).toBe(true);
		expect(cancelled.receive(fixtureRequest('release', null, 2))).toBe(true);
	});

	it('rejects lower generations, duplicate sequence, and mismatched identity before mutation', () => {
		const controller = new RendererController(() => {});
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1));
		expect(controller.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 1))).toBe(
			false
		);
		expect(controller.receive(begin('current', { generation: 0 }))).toBe(false);
		expect(
			controller.receive(fixtureRequest('completeDocument', null, 2, { paneID: 'other-pane' }))
		).toBe(false);
		expect(controller.snapshot.files.map((file) => file.fileID)).toEqual(['normal-file']);
	});

	it('emits event envelopes without request-only fields', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		expect(controller.receive(begin())).toBe(true);
		expect(Object.keys(emitted[0]).sort()).toEqual([
			'documentID',
			'event',
			'eventID',
			'generation',
			'paneID',
			'payload',
			'protocolVersion',
			'requestID'
		]);
	});

	it.each([
		['file', [normalFixture(), normalFixture({ displayPath: 'Duplicate.swift' })]],
		[
			'hunk',
			[
				normalFixture({
					hunks: [...normalFixture().hunks!, { ...normalFixture().hunks![0], lines: [] }]
				})
			]
		],
		[
			'line',
			[
				normalFixture({
					hunks: [
						...normalFixture().hunks!,
						{
							...normalFixture().hunks![0],
							hunkID: 'second-hunk',
							lines: [{ ...normalFixture().hunks![0].lines[0] }]
						}
					]
				})
			]
		]
	])('rejects duplicate %s IDs atomically before consuming the sequence', (_kind, items) => {
		const emitted: unknown[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		const snapshot = structuredClone(controller.snapshot);
		const eventCount = emitted.length;
		expect(controller.receive(fixtureRequest('appendItems', { items }, 1))).toBe(false);
		expect(controller.snapshot).toEqual(snapshot);
		expect(controller.model.find('old')).toEqual([]);
		expect(emitted).toHaveLength(eventCount);
		expect(
			controller.receive(
				fixtureRequest('appendItems', { items: [normalFixture({ fileID: 'valid-file' })] }, 1)
			)
		).toBe(true);
	});

	it('merges ordered fragments for one file and hunk without losing lines', () => {
		const emitted: unknown[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		const file = normalFixture();
		const [first, ...remaining] = file.hunks![0].lines;
		expect(
			controller.receive(
				fixtureRequest(
					'appendItems',
					{ items: [{ ...file, hunks: [{ ...file.hunks![0], lines: [first] }] }] },
					1
				)
			)
		).toBe(true);
		expect(
			controller.receive(
				fixtureRequest(
					'appendItems',
					{ items: [{ ...file, hunks: [{ ...file.hunks![0], lines: remaining }] }] },
					2
				)
			)
		).toBe(true);
		expect(controller.snapshot.files).toHaveLength(1);
		expect(controller.snapshot.files[0].hunks?.[0].lines).toEqual(file.hunks![0].lines);
		expect(controller.model.find('old')).toHaveLength(1);
	});

	it('merges fragments when equivalent range keys arrive in a different order', () => {
		const controller = new RendererController(() => {});
		controller.receive(begin());
		const file = normalFixture({ oldDisplayPath: undefined, fallback: undefined });
		const hunk = file.hunks![0];
		const [first, ...remaining] = hunk.lines;
		const reorderedHunk = {
			...hunk,
			oldRange: { count: hunk.oldRange.count, start: hunk.oldRange.start },
			newRange: { count: hunk.newRange.count, start: hunk.newRange.start },
			lines: remaining
		};

		expect(
			controller.receive(
				fixtureRequest(
					'appendItems',
					{ items: [{ ...file, hunks: [{ ...hunk, lines: [first] }] }] },
					1
				)
			)
		).toBe(true);
		expect(
			controller.receive(
				fixtureRequest('appendItems', { items: [{ ...file, hunks: [reorderedHunk] }] }, 2)
			)
		).toBe(true);
		expect(controller.snapshot.files[0].hunks?.[0].lines).toEqual(hunk.lines);
	});
});

describe('renderer presentation and event parity', () => {
	it('updates Changes pane state without replacing files or unchanged rail rows', () => {
		const controller = new RendererController(() => {});
		const changesPane = fixtureChangesPaneProjection({
			fileRail: {
				rows: [
					{
						rowID: 'rail-app',
						path: 'Sources/App.swift',
						status: 'modified',
						stagedState: 'partial',
						additions: 1,
						deletions: 1,
						isConflicted: false,
						isPending: false,
						contentState: 'current',
						stageActionID: 'stage-app',
						unstageActionID: null
					}
				],
				isVisible: true,
				filterText: '',
				selectedPath: 'Sources/App.swift'
			}
		});
		controller.receive(
			fixtureRequest('beginDocument', {
				documentMetadata: fixtureMetadata('current', { changesPane })
			})
		);
		controller.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 1));
		const files = controller.snapshot.files;
		const rail = controller.snapshot.fileRail;
		const rows = rail?.rows;
		const paneWithoutRail: Record<string, unknown> = { ...changesPane };
		delete paneWithoutRail.fileRail;

		expect(
			controller.receive(
				fixtureRequest(
					'updateChangesPane',
					{
						changesPane: {
							...paneWithoutRail,
							revision: 2,
							selectedRelativeFile: 'Sources/App.swift',
							phase: 'refreshing'
						}
					},
					2
				)
			)
		).toBe(true);
		expect(controller.snapshot.files).toBe(files);
		expect(controller.snapshot.fileRail).toBe(rail);
		expect(controller.snapshot.fileRail?.rows).toBe(rows);
		expect(controller.snapshot.changesPane?.phase).toBe('refreshing');
	});

	it('replaces one file atomically after receiving all update fragments', () => {
		const controller = new RendererController(() => {});
		const second = normalFixture({ fileID: 'second-file', displayPath: 'Second.swift' });
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [normalFixture(), second] }, 1));
		const files = controller.snapshot.files;
		const secondSnapshot = files[1];
		const loaded = normalFixture({ loadState: null, stats: { additions: 2, deletions: 1 } });

		expect(
			controller.receive(fixtureRequest('beginFileUpdate', { fileID: 'normal-file' }, 2))
		).toBe(true);
		expect(
			controller.receive(
				fixtureRequest('appendFileUpdate', { fileID: 'normal-file', items: [loaded] }, 3)
			)
		).toBe(true);
		expect(controller.snapshot.files).toBe(files);
		expect(controller.snapshot.files[0].stats.additions).toBe(1);

		expect(
			controller.receive(fixtureRequest('completeFileUpdate', { fileID: 'normal-file' }, 4))
		).toBe(true);
		expect(controller.snapshot.files).not.toBe(files);
		expect(controller.snapshot.files[0].stats.additions).toBe(2);
		expect(controller.snapshot.files[1]).toBe(secondSnapshot);
	});

	it('keeps individual and toolbar collapse state controlled by the web renderer', () => {
		const controller = new RendererController(() => {});
		controller.receive(begin());
		controller.receive(
			fixtureRequest(
				'appendItems',
				{ items: [rendererFixtures.normal, rendererFixtures.rawFallback] },
				1
			)
		);

		expect(controller.setFileCollapsed('normal-file', false)).toBe(true);
		expect(controller.snapshot.files.find((file) => file.fileID === 'normal-file')?.collapsed).toBe(
			false
		);
		expect(controller.setFileCollapsed('missing-file', false)).toBe(false);

		controller.expandAll();
		expect(controller.snapshot.files.every((file) => !file.collapsed)).toBe(true);
		controller.collapseAll();
		expect(controller.snapshot.files.every((file) => file.collapsed)).toBe(true);
	});

	it('preserves interaction state when native redelivers the current document', async () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		const initialNormal = { ...rendererFixtures.normal, fileID: 'unstaged:1:0' };
		const initialFallback = {
			...rendererFixtures.rawFallback,
			fileID: 'unstaged:1:1',
			displayPath: 'Sources/Fallback.swift'
		};
		const refreshedNormal = {
			...rendererFixtures.normal,
			fileID: 'unstaged:2:0',
			language: null,
			hunks: null,
			fallback: null,
			loadState: 'unloaded' as const
		};
		const refreshedFallback = {
			...rendererFixtures.rawFallback,
			fileID: 'unstaged:2:1',
			displayPath: 'Sources/Fallback.swift'
		};
		const fileRail = {
			rows: [],
			isVisible: true,
			filterText: '',
			selectedPath: null
		};
		const changesPane = fixtureChangesPaneProjection({ fileRail });
		controller.receive(
			fixtureRequest('beginDocument', {
				documentMetadata: fixtureMetadata('current', { changesPane, fileRail })
			})
		);
		controller.receive(
			fixtureRequest('appendItems', { items: [initialNormal, initialFallback] }, 1)
		);
		controller.receive(fixtureRequest('completeDocument', null, 2));
		controller.rendererDidCommit({
			requestID: 'request-1',
			documentID: 'document-1',
			generation: 1,
			revision: controller.snapshot.renderRevision
		});
		controller.setFileCollapsed(initialNormal.fileID, false);
		controller.requestAction({
			type: 'setChangesPaneFileRailVisibility',
			isVisible: false
		});
		const retainedFiles = controller.snapshot.files;
		const retainedRevision = controller.snapshot.renderRevision;
		const retainedFileRail = controller.snapshot.fileRail;
		const changesPaneWithoutRail = { ...changesPane };
		Reflect.deleteProperty(changesPaneWithoutRail, 'fileRail');

		controller.receive(fixtureRequest('cancelRequest', null, 3));
		controller.configure(
			fixtureRuntimeConfiguration({
				identity: {
					requestID: 'request-2',
					paneID: 'pane-1',
					documentID: 'document-1',
					generation: 2
				}
			})
		);
		controller.receive(
			fixtureRequest(
				'beginDocument',
				{
					documentMetadata: fixtureMetadata('current', {
						generation: 2,
						changesPane: {
							...changesPaneWithoutRail,
							requestID: 'request-2',
							generation: 2
						},
						fileRail
					})
				},
				0,
				{ requestID: 'request-2', generation: 2 }
			)
		);
		expect(controller.snapshot.files).toBe(retainedFiles);
		expect(controller.snapshot.renderRevision).toBe(retainedRevision);
		controller.receive(
			fixtureRequest('appendItems', { items: [refreshedNormal] }, 1, {
				requestID: 'request-2',
				generation: 2
			})
		);
		expect(controller.snapshot.files).toBe(retainedFiles);
		expect(controller.snapshot.renderRevision).toBe(retainedRevision);
		controller.receive(
			fixtureRequest('appendItems', { items: [refreshedFallback] }, 2, {
				requestID: 'request-2',
				generation: 2
			})
		);
		expect(controller.snapshot.files).toBe(retainedFiles);
		expect(controller.snapshot.renderRevision).toBe(retainedRevision);
		controller.receive(
			fixtureRequest('completeDocument', null, 3, {
				requestID: 'request-2',
				generation: 2
			})
		);

		expect(controller.snapshot.files).not.toBe(retainedFiles);
		expect(controller.snapshot.files).toHaveLength(2);
		expect(controller.snapshot.renderRevision).toBe(retainedRevision + 1);
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)?.collapsed
		).toBe(false);
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)?.hunks
		).toEqual(initialNormal.hunks);
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)?.loadState
		).toBe('unloaded');
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)
				?.isRevalidating
		).toBe(true);
		await new Promise((resolve) => setTimeout(resolve));
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)?.loadState
		).toBe('loading');
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedNormal.fileID)
				?.isRevalidating
		).toBe(true);
		expect(emitted.at(-1)).toMatchObject({
			event: 'actionRequested',
			payload: {
				intent: {
					type: 'requestFileDiff',
					path: refreshedNormal.displayPath
				}
			}
		});
		expect(
			controller.snapshot.files.find((file) => file.fileID === refreshedFallback.fileID)?.collapsed
		).toBe(true);
		expect(controller.snapshot.fileRail).toBe(retainedFileRail);
		expect(controller.snapshot.fileRail?.isVisible).toBe(false);
	});

	it('retains visible files when refresh cancels before the renderer commits', () => {
		const controller = new RendererController(() => {});
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1));
		controller.receive(fixtureRequest('completeDocument', null, 2));
		const retainedFiles = controller.snapshot.files;

		controller.receive(fixtureRequest('cancelRequest', null, 3));

		expect(controller.snapshot.files).toBe(retainedFiles);
		expect(controller.snapshot.phase).toBe('receiving');

		controller.configure(
			fixtureRuntimeConfiguration({
				identity: {
					requestID: 'request-2',
					paneID: 'pane-1',
					documentID: 'document-1',
					generation: 2
				}
			})
		);

		expect(controller.snapshot.files).toBe(retainedFiles);
	});

	it('completes an empty delivered revision exactly once without a renderer commit', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());

		controller.receive(fixtureRequest('completeDocument', null, 1));
		controller.receive(fixtureRequest('completeDocument', null, 1));

		expect(controller.snapshot.phase).toBe('ready');
		expect(controller.snapshot.announcement).toBe('Ready: 0 files');
		expect(emitted.filter((event) => event.event === 'renderCompleted')).toHaveLength(1);
	});

	it('waits for the current render revision before completing exactly once', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1));
		const revision = controller.snapshot.renderRevision;

		expect(
			controller.rendererDidCommit({
				requestID: 'request-1',
				documentID: 'document-1',
				generation: 1,
				revision
			})
		).toBe(true);
		controller.receive(fixtureRequest('completeDocument', null, 2));
		expect(emitted.filter((event) => event.event === 'renderCompleted')).toHaveLength(1);
		expect(controller.snapshot.phase).toBe('ready');

		expect(
			controller.rendererDidCommit({
				requestID: 'request-1',
				documentID: 'document-1',
				generation: 1,
				revision
			})
		).toBe(true);
		expect(emitted.filter((event) => event.event === 'renderCompleted')).toHaveLength(1);
	});

	it('does not complete before a current commit and rejects stale commit callbacks', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [rendererFixtures.normal] }, 1));
		const revision = controller.snapshot.renderRevision;
		controller.receive(fixtureRequest('completeDocument', null, 2));

		expect(controller.snapshot.phase).toBe('rendering');
		expect(emitted.some((event) => event.event === 'renderCompleted')).toBe(false);
		expect(
			controller.rendererDidCommit({
				requestID: 'stale-request',
				documentID: 'document-1',
				generation: 1,
				revision
			})
		).toBe(false);
		expect(
			controller.rendererDidCommit({
				requestID: 'request-1',
				documentID: 'document-1',
				generation: 1,
				revision
			})
		).toBe(true);
		expect(emitted.filter((event) => event.event === 'renderCompleted')).toHaveLength(1);
	});

	it('accepts every exact native renderer event payload and rejects cross-kind payloads', () => {
		const envelope = (event: string, payload?: unknown) => ({
			protocolVersion: 1,
			requestID: 'request-1',
			paneID: 'pane-1',
			documentID: 'document-1',
			generation: 1,
			eventID: `event-${event}`,
			event,
			...(payload === undefined ? {} : { payload })
		});
		const anchor = { fileID: 'normal-file', lineID: 'added-line', side: 'new', offset: 0 };
		const events = [
			envelope('ready'),
			envelope('renderProgress', {
				progress: { phase: 'degraded', completedItems: 1, totalItems: 1 },
				degradedCode: 'staleContent'
			}),
			envelope('renderCompleted'),
			envelope('renderFailed', {
				failure: { code: 'workerFailed', message: 'Worker failed' }
			}),
			envelope('restoreHintsChanged', {
				restoreHints: { focusedTarget: null, selection: null }
			}),
			envelope('selectionChanged', {
				selectionChange: { state: 'set', selection: { start: anchor, end: anchor } }
			}),
			envelope('focusedTargetChanged', {
				focusedTargetChange: {
					state: 'set',
					focusedTarget: { fileID: 'normal-file', hunkID: null, lineID: null }
				}
			}),
			envelope('actionRequested', { intent: { type: 'navigate', target: 'nextFile' } })
		];
		for (const event of events) expect(StrictRendererSchema.parseEvent(event).ok).toBe(true);
		expect(
			StrictRendererSchema.parseEvent(
				envelope('renderFailed', { code: 'workerFailed', message: 'Worker failed' })
			).ok
		).toBe(false);
	});

	it('consumes production stale state visibly while preserving identity and read-only actions', () => {
		const emitted: Array<{ event: string; payload?: Record<string, unknown> }> = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin(rendererFixtures.stale.contentState));
		expect(controller.snapshot).toMatchObject({
			requestID: 'request-1',
			documentID: 'document-1',
			stale: true,
			phase: 'degraded',
			announcement: 'Stale content; stage and unstage actions are disabled'
		});
		expect(controller.requestAction({ type: 'navigate', target: 'nextFile' })).toBe(true);
		expect(controller.requestAction({ type: 'copy', range: null })).toBe(true);
		for (const intent of [
			{ type: 'invokeFileAction', actionID: 'stage-normal-file' },
			{ type: 'discardHunk', fileID: 'normal-file', hunkID: 'normal-hunk' },
			{
				type: 'requestCommentChip',
				mutationID: 'mutation-1',
				commentID: 'comment-1',
				commentText: 'Review',
				range: {
					start: { fileID: 'normal-file', lineID: 'added-line', side: 'new', offset: 0 },
					end: { fileID: 'normal-file', lineID: 'added-line', side: 'new', offset: 4 }
				}
			}
		] as const)
			expect(controller.requestAction(intent)).toBe(false);
		expect(emitted).toContainEqual(
			expect.objectContaining({
				event: 'renderProgress',
				payload: expect.objectContaining({ degradedCode: 'staleContent' })
			})
		);
		expect(
			emitted
				.filter((event) => event.event === 'renderProgress')
				.map((event) => (event.payload?.progress as { phase: string }).phase)
		).toEqual(['degraded']);
	});

	it('updates current/stale options without inferring stale from capabilities', () => {
		const controller = new RendererController(() => {});
		controller.receive(begin());
		controller.receive(
			fixtureRequest(
				'updateOptions',
				{ options: { ...fixtureOptions('current'), capabilities: { ...fixtureCapabilities } } },
				1
			)
		);
		expect(controller.snapshot.stale).toBe(false);
		controller.receive(fixtureRequest('updateOptions', { options: fixtureOptions('stale') }, 2));
		expect(controller.snapshot.stale).toBe(true);
	});

	it('emits the exact strict render failure payload', () => {
		const emitted: Array<{ event: string; payload?: Record<string, unknown> }> = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());
		controller.markRenderFailed('Worker failed');
		expect(emitted.at(-1)).toMatchObject({
			event: 'renderFailed',
			payload: { failure: { code: 'workerFailed', message: 'Worker failed' } }
		});
		expect(Object.keys(emitted.at(-1)?.payload ?? {})).toEqual(['failure']);
		expect(Object.keys((emitted.at(-1)?.payload?.failure as object) ?? {})).toEqual([
			'code',
			'message'
		]);
	});

	it('emits the exact bounded file rail degradation payload', () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(begin());

		expect(controller.markFileRailDegraded()).toBe(true);
		expect(emitted.at(-1)).toMatchObject({
			event: 'renderProgress',
			payload: {
				progress: { phase: 'degraded', completedItems: 0, totalItems: null },
				degradedCode: 'fileRailUnavailable'
			}
		});
		expect(Object.keys(emitted.at(-1)?.payload ?? {})).toEqual(['progress', 'degradedCode']);
	});
});

describe('retained file reload readiness', () => {
	it('defers expanded metadata reload until the native refreshed presentation is ready', async () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		const initial = { ...rendererFixtures.normal, fileID: 'unstaged:1:0' };
		controller.receive(
			fixtureRequest('beginDocument', {
				documentMetadata: fixtureMetadata('current', {
					changesPane: fixtureChangesPaneProjection()
				})
			})
		);
		controller.receive(fixtureRequest('appendItems', { items: [initial] }, 1));
		controller.receive(fixtureRequest('completeDocument', null, 2));
		controller.rendererDidCommit({
			requestID: 'request-1',
			documentID: 'document-1',
			generation: 1,
			revision: controller.snapshot.renderRevision
		});
		controller.setFileCollapsed(initial.fileID, false);
		controller.receive(fixtureRequest('cancelRequest', null, 3));
		const identity = {
			requestID: 'request-2',
			paneID: 'pane-1',
			documentID: 'document-1',
			generation: 2
		};
		controller.configure(fixtureRuntimeConfiguration({ identity }));
		const refreshing = fixtureChangesPaneProjection({
			requestID: identity.requestID,
			generation: 2,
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
		const refreshed = {
			...initial,
			fileID: 'unstaged:2:0',
			hunks: null,
			loadState: 'unloaded' as const
		};
		controller.receive(fixtureRequest('appendItems', { items: [refreshed] }, 1, identity));
		controller.receive(fixtureRequest('completeDocument', null, 2, identity));
		await new Promise((resolve) => setTimeout(resolve));
		const loads = () =>
			emitted.filter((event) => {
				const intent = event.payload?.intent;
				return (
					event.event === 'actionRequested' &&
					typeof intent === 'object' &&
					intent !== null &&
					'type' in intent &&
					intent.type === 'requestFileDiff'
				);
			});
		expect(controller.snapshot.stale).toBe(false);
		expect(loads()).toHaveLength(0);
		expect(controller.snapshot.files[0].loadState).toBe('unloaded');
		controller.receive(
			fixtureRequest(
				'updateChangesPane',
				{ changesPane: { ...refreshing, phase: 'ready', revision: 2 } },
				3,
				identity
			)
		);
		await new Promise((resolve) => setTimeout(resolve));
		expect(loads()).toHaveLength(1);
		expect(loads()[0]).toMatchObject({
			requestID: 'request-2',
			generation: 2,
			payload: { intent: { type: 'requestFileDiff', path: initial.displayPath } }
		});
		expect(controller.snapshot.files[0].loadState).toBe('loading');
		controller.receive(
			fixtureRequest(
				'updateChangesPane',
				{ changesPane: { ...refreshing, phase: 'ready', revision: 3 } },
				4,
				identity
			)
		);
		await new Promise((resolve) => setTimeout(resolve));
		expect(loads()).toHaveLength(1);
	});
});

it('preserves comment order while only one retained file finishes revalidation', () => {
	const controller = new RendererController(() => undefined);
	const comments = ['first', 'second'].map((fileID) => ({
		commentID: fileID,
		fileID,
		side: 'new' as const,
		startLine: 1,
		endLine: 1,
		commentText: fileID
	}));
	const pane = fixtureChangesPaneProjection({ comments });
	controller.receive(
		fixtureRequest(
			'beginDocument',
			{ documentMetadata: fixtureMetadata('current', { changesPane: pane }) },
			0
		)
	);
	controller.snapshot.files = comments.map((comment, index) => ({
		...normalFixture(),
		fileID: comment.fileID,
		collapsed: false,
		fallbackReason: null,
		isRevalidating: index === 0,
		loadState: index === 0 ? 'loading' : null
	}));
	controller.receive(
		fixtureRequest(
			'updateChangesPane',
			{ changesPane: { ...pane, revision: 2, comments: [comments[1]] } },
			1
		)
	);
	expect(controller.snapshot.changesPane?.comments).toEqual(comments);
});

describe('refresh presentation continuity', () => {
	const setup = () => {
		const emitted: RendererEvent[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		const file = normalFixture();
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [file] }, 1));
		controller.receive(fixtureRequest('completeDocument', null, 2));
		controller.receive(fixtureRequest('activateFile', { fileID: file.fileID }, 3));
		return { controller, file, emitted };
	};
	const refresh = (
		controller: RendererController,
		file: ReturnType<typeof normalFixture>,
		sourceKey = 'source-1'
	) => {
		controller.receive(
			fixtureRequest(
				'beginDocument',
				{ documentMetadata: fixtureMetadata('current', { sourceKey }) },
				4
			)
		);
		controller.receive(
			fixtureRequest(
				'appendItems',
				{
					items: [
						{
							...file,
							fileID: 'refreshed-file',
							hunks: null,
							stats: { additions: 0, deletions: 0 },
							loadState: 'unloaded'
						}
					]
				},
				5
			)
		);
		controller.receive(fixtureRequest('completeDocument', null, 6));
	};
	it('preserves activation and displayed stats while revalidating and honors explicit restore hints', () => {
		const { controller, file } = setup();
		const revision = controller.snapshot.fileActivationRevision;
		refresh(controller, file);
		expect(controller.snapshot.activatedFileID).toBe('refreshed-file');
		expect(controller.snapshot.fileActivationRevision).toBe(revision);
		expect(controller.snapshot.files[0].stats).toEqual(file.stats);
		controller.receive(
			fixtureRequest(
				'restoreHints',
				{
					restoreHints: {
						focusedTarget: { fileID: 'refreshed-file', hunkID: null, lineID: null },
						selection: null
					}
				},
				7
			)
		);
		expect(controller.snapshot.restoreHints?.focusedTarget?.fileID).toBe('refreshed-file');
	});
	it('discards retained content and activation when the source changes', () => {
		const { controller, file } = setup();
		refresh(controller, file, 'other-source');
		expect(controller.snapshot.activatedFileID).toBeNull();
		expect(controller.snapshot.files[0].hunks).toBeNull();
		expect(controller.snapshot.files[0].isRevalidating).toBe(false);
	});
	it('removes a disappeared file instead of keeping its content or activation', () => {
		const { controller } = setup();
		controller.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, 4));
		controller.receive(fixtureRequest('completeDocument', null, 5));
		expect(controller.snapshot.files).toEqual([]);
		expect(controller.snapshot.activatedFileID).toBeNull();
	});
	it('shows genuine initial acquisition failures when no content has been displayed', () => {
		const controller = new RendererController(() => undefined);
		const file = normalFixture({ hunks: null, loadState: 'unloaded' });
		controller.receive(begin());
		controller.receive(fixtureRequest('appendItems', { items: [file] }, 1));
		controller.receive(fixtureRequest('completeDocument', null, 2));
		controller.receive(fixtureRequest('beginFileUpdate', { fileID: file.fileID }, 4));
		controller.receive(
			fixtureRequest(
				'appendFileUpdate',
				{
					fileID: file.fileID,
					items: [
						{ ...file, hunks: null, fallback: { type: 'unavailable', reason: 'Diff unavailable' } }
					]
				},
				5
			)
		);
		controller.receive(fixtureRequest('completeFileUpdate', { fileID: file.fileID }, 6));
		expect(controller.snapshot.files[0].hunks).toBeNull();
		expect(controller.snapshot.files[0].fallback).toEqual({
			type: 'unavailable',
			reason: 'Diff unavailable'
		});
		expect(controller.snapshot.files[0].isRevalidating).toBe(false);
	});
	it('keeps previously displayed content on failed revalidation and replaces it on success', async () => {
		const { controller, file, emitted } = setup();
		refresh(controller, file);
		await new Promise((resolve) => setTimeout(resolve));
		const loads = () =>
			emitted.filter(
				(event) => (event.payload?.intent as { type?: string })?.type === 'requestFileDiff'
			).length;
		expect(loads()).toBe(1);
		const failed = {
			...file,
			fileID: 'refreshed-file',
			hunks: null,
			fallback: { type: 'unavailable' as const, reason: 'Diff unavailable' }
		};
		controller.receive(fixtureRequest('beginFileUpdate', { fileID: failed.fileID }, 7));
		controller.receive(
			fixtureRequest('appendFileUpdate', { fileID: failed.fileID, items: [failed] }, 8)
		);
		controller.receive(fixtureRequest('completeFileUpdate', { fileID: failed.fileID }, 9));
		expect(controller.snapshot.files[0].hunks).toEqual(file.hunks);
		expect(controller.snapshot.files[0].stats).toEqual(file.stats);
		expect(controller.snapshot.files[0].isRevalidating).toBe(true);
		expect(controller.snapshot.files[0].loadState).toBeNull();
		controller.rendererDidCommit({
			requestID: 'request-1',
			documentID: 'document-1',
			generation: 1,
			revision: controller.snapshot.renderRevision
		});
		expect(controller.snapshot.announcement).toContain('showing previous content');
		await new Promise((resolve) => setTimeout(resolve));
		expect(loads()).toBe(1);
		controller.setFileCollapsed(failed.fileID, true);
		expect(controller.requestFileDiff(failed.fileID)).toBe(false);
		controller.setFileCollapsed(failed.fileID, false);
		expect(controller.requestFileDiff(failed.fileID)).toBe(false);
		expect(loads()).toBe(1);
		controller.receive(
			fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, 10)
		);
		controller.receive(
			fixtureRequest(
				'appendItems',
				{ items: [{ ...file, fileID: failed.fileID, hunks: null, loadState: 'unloaded' }] },
				11
			)
		);
		controller.receive(fixtureRequest('completeDocument', null, 12));
		await new Promise((resolve) => setTimeout(resolve));
		expect(loads()).toBe(2);
		expect(controller.snapshot.files[0].stats).toEqual(file.stats);
		const loaded = { ...file, fileID: failed.fileID, stats: { additions: 7, deletions: 2 } };
		controller.receive(fixtureRequest('beginFileUpdate', { fileID: failed.fileID }, 13));
		controller.receive(
			fixtureRequest('appendFileUpdate', { fileID: failed.fileID, items: [loaded] }, 14)
		);
		controller.receive(fixtureRequest('completeFileUpdate', { fileID: failed.fileID }, 15));
		expect(controller.snapshot.files[0].stats).toEqual(loaded.stats);
		expect(controller.snapshot.files[0].isRevalidating).toBe(false);
	});
});
