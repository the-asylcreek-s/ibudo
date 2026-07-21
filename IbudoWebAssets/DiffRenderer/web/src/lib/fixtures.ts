import type { DiffFile } from './renderer';

export const fixtureLine = (
	lineID: string,
	kind: 'context' | 'addition' | 'deletion' | 'noNewline' = 'context',
	content = lineID,
	oldLineNumber: number | null = 1,
	newLineNumber: number | null = 1
) => ({ lineID, kind, oldLineNumber, newLineNumber, content });

export const normalFixture = (overrides: Partial<DiffFile> = {}): DiffFile => ({
	fileID: 'normal-file',
	displayPath: 'Sources/App.swift',
	oldDisplayPath: null,
	status: 'modified',
	stats: { additions: 1, deletions: 1 },
	language: 'swift',
	isBinary: false,
	isGenerated: false,
	sizeClass: 'normal',
	sizeReasons: [],
	hunks: [
		{
			hunkID: 'normal-hunk',
			header: '@@ -1,2 +1,2 @@',
			oldRange: { start: 1, count: 2 },
			newRange: { start: 1, count: 2 },
			lines: [
				fixtureLine('deleted-line', 'deletion', 'old', 1, null),
				fixtureLine('added-line', 'addition', 'new', null, 1),
				fixtureLine('context-line', 'context', 'shared', 2, 2)
			]
		}
	],
	fallback: null,
	...overrides
});

export const rendererFixtures = {
	normal: normalFixture(),
	multiFile: [
		normalFixture(),
		normalFixture({ fileID: 'second-file', displayPath: 'Second.swift' })
	],
	renamed: normalFixture({ status: 'renamed', oldDisplayPath: 'Old.swift' }),
	binary: normalFixture({
		fileID: 'binary',
		isBinary: true,
		sizeClass: 'unrenderable',
		sizeReasons: ['binary'],
		hunks: null,
		fallback: { type: 'metadataOnly', reason: 'Binary file' }
	}),
	generated: normalFixture({ fileID: 'generated', isGenerated: true, sizeReasons: ['generated'] }),
	large: normalFixture({ fileID: 'large', sizeClass: 'large', sizeReasons: ['sourceBytes'] }),
	longLine: normalFixture({
		fileID: 'long-line',
		sizeClass: 'unrenderable',
		sizeReasons: ['maximumLineBytes'],
		hunks: null,
		fallback: {
			type: 'boundedRawPatch',
			content: 'bounded',
			availableBytes: 7,
			totalBytes: 9,
			isTruncated: true
		}
	}),
	deletionHeavy: normalFixture({
		fileID: 'deletion-heavy',
		sizeClass: 'large',
		sizeReasons: ['deletionHeavy']
	}),
	malformed: { fileID: '' },
	stale: { contentState: 'stale' as const },
	parseFailed: normalFixture({
		fileID: 'parse-failed',
		hunks: null,
		fallback: { type: 'unavailable', reason: 'Parse failed' }
	}),
	noNewline: normalFixture({
		fileID: 'no-newline',
		hunks: [
			{
				hunkID: 'no-newline-hunk',
				header: '@@ -1 +1 @@',
				oldRange: { start: 1, count: 1 },
				newRange: { start: 1, count: 1 },
				lines: [
					fixtureLine('no-newline-line', 'noNewline', 'No newline at end of file', null, null)
				]
			}
		]
	}),
	workerFailure: new Error('Worker failed')
} as const;

export const fixtureRenderPolicy = {
	budget: {
		normalSourceBytes: 10,
		normalFileCount: 1,
		normalLineCount: 10,
		normalMaximumLineBytes: 10,
		highlightSourceBytes: 8,
		hardSourceBytes: 20,
		hardFileCount: 2,
		hardLineCount: 20,
		hardMaximumLineBytes: 20
	},
	boundedFallbackBytes: 5
};

export const fixtureCapabilities = {
	navigation: true,
	copy: true,
	fileAction: true,
	discardHunk: true,
	commentChip: true
};

export const fixtureOptions = (contentState: 'current' | 'stale' = 'current') => ({
	renderPolicy: fixtureRenderPolicy,
	capabilities: fixtureCapabilities,
	contentState
});

export const fixtureRuntimeConfiguration = (overrides: Record<string, unknown> = {}) => ({
	identity: {
		requestID: 'request-1',
		paneID: 'pane-1',
		documentID: 'document-1',
		generation: 1
	},
	workerPoolSize: 2,
	highlightCacheEntries: 32,
	renderPolicy: fixtureRenderPolicy,
	...overrides
});

export const fixtureChangesPaneProjection = (overrides: Record<string, unknown> = {}) => ({
	protocolVersion: 1,
	paneContentID: 'pane-1',
	repositoryID: 'repository-opaque-1',
	repositoryDisplayLabel: 'ibudo',
	revision: 1,
	requestID: 'request-1',
	documentID: 'document-1',
	generation: 1,
	sourceMode: 'working_tree_combined',
	selectedRelativeFile: null,
	phase: 'ready',
	contentState: 'current',
	summary: { filesChanged: 1, additions: 1, deletions: 1 },
	fileRail: { rows: [], isVisible: true, filterText: '', selectedPath: null },
	capabilities: {
		availableSourceModes: ['working_tree_combined', 'working_tree', 'staged'],
		canRefresh: true,
		canRetry: false,
		canToggleFileRail: true
	},
	pendingOperation: null,
	failure: null,
	restoreValues: {},
	...overrides
});

export const fixtureMetadata = (
	contentState: 'current' | 'stale' = 'current',
	overrides: Record<string, unknown> = {}
) => ({
	documentID: 'document-1',
	sourceKey: 'source-1',
	generation: 1,
	summary: { filesChanged: 1, additions: 1, deletions: 1 },
	options: fixtureOptions(contentState),
	fallback: null,
	...overrides
});

export const fixtureRequest = (
	operation: string,
	payload: unknown,
	sequence = 0,
	overrides: Record<string, unknown> = {}
) => ({
	protocolVersion: 1,
	requestID: 'request-1',
	paneID: 'pane-1',
	documentID: 'document-1',
	generation: 1,
	sequence,
	operation,
	payload,
	...overrides
});

export const nativeWireJSON = {
	beginCurrent:
		'{"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":0,"operation":"beginDocument","payload":{"documentMetadata":{"documentID":"document-1","sourceKey":"source-1","generation":1,"summary":{"filesChanged":1,"additions":1,"deletions":1},"options":{"renderPolicy":{"budget":{"normalSourceBytes":10,"normalFileCount":1,"normalLineCount":10,"normalMaximumLineBytes":10,"highlightSourceBytes":8,"hardSourceBytes":20,"hardFileCount":2,"hardLineCount":20,"hardMaximumLineBytes":20},"boundedFallbackBytes":5},"capabilities":{"navigation":true,"copy":true,"fileAction":true,"discardHunk":true,"commentChip":true},"contentState":"current"},"fallback":null}}}',
	beginStale:
		'{"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":0,"operation":"beginDocument","payload":{"documentMetadata":{"documentID":"document-1","sourceKey":"source-1","generation":1,"summary":{"filesChanged":1,"additions":1,"deletions":1},"options":{"renderPolicy":{"budget":{"normalSourceBytes":10,"normalFileCount":1,"normalLineCount":10,"normalMaximumLineBytes":10,"highlightSourceBytes":8,"hardSourceBytes":20,"hardFileCount":2,"hardLineCount":20,"hardMaximumLineBytes":20},"boundedFallbackBytes":5},"capabilities":{"navigation":true,"copy":true,"fileAction":true,"discardHunk":true,"commentChip":true},"contentState":"stale"},"fallback":null}}}',
	updateCurrent:
		'{"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":1,"operation":"updateOptions","payload":{"options":{"renderPolicy":{"budget":{"normalSourceBytes":10,"normalFileCount":1,"normalLineCount":10,"normalMaximumLineBytes":10,"highlightSourceBytes":8,"hardSourceBytes":20,"hardFileCount":2,"hardLineCount":20,"hardMaximumLineBytes":20},"boundedFallbackBytes":5},"capabilities":{"navigation":true,"copy":true,"fileAction":true,"discardHunk":true,"commentChip":true},"contentState":"current"}}}',
	updateStale:
		'{"protocolVersion":1,"requestID":"request-1","paneID":"pane-1","documentID":"document-1","generation":1,"sequence":1,"operation":"updateOptions","payload":{"options":{"renderPolicy":{"budget":{"normalSourceBytes":10,"normalFileCount":1,"normalLineCount":10,"normalMaximumLineBytes":10,"highlightSourceBytes":8,"hardSourceBytes":20,"hardFileCount":2,"hardLineCount":20,"hardMaximumLineBytes":20},"boundedFallbackBytes":5},"capabilities":{"navigation":true,"copy":true,"fileAction":true,"discardHunk":true,"commentChip":true},"contentState":"stale"}}}'
} as const;
