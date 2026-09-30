export type DiffLineSide = 'old' | 'new';

export interface DiffLineAnchor {
	fileID: string;
	lineID: string;
	side: DiffLineSide;
	offset: number;
}

export interface DiffSelectionAnchor {
	start: DiffLineAnchor;
	end: DiffLineAnchor;
}

export interface DiffFocusedTargetAnchor {
	fileID: string;
	hunkID: string | null;
	lineID: string | null;
}

export interface DiffRestoreHints {
	focusedTarget: DiffFocusedTargetAnchor | null;
	selection: DiffSelectionAnchor | null;
}

export interface DiffLine {
	lineID: string;
	kind: 'context' | 'addition' | 'deletion' | 'noNewline';
	oldLineNumber: number | null;
	newLineNumber: number | null;
	content: string;
}

export interface DiffHunk {
	hunkID: string;
	header: string;
	oldRange: { start: number; count: number };
	newRange: { start: number; count: number };
	lines: DiffLine[];
}

export type DiffFallback =
	| { type: 'metadataOnly'; reason: string }
	| {
			type: 'boundedRawPatch';
			content: string;
			availableBytes: number;
			totalBytes: number;
			isTruncated: boolean;
	  }
	| { type: 'unavailable'; reason: string };

export interface DiffFile {
	fileID: string;
	displayPath: string;
	oldDisplayPath: string | null;
	status:
		| 'added'
		| 'modified'
		| 'deleted'
		| 'renamed'
		| 'copied'
		| 'typeChanged'
		| 'unmerged'
		| 'unknown';
	stats: { additions: number; deletions: number };
	language: string | null;
	isBinary: boolean;
	isGenerated: boolean;
	sizeClass: 'renderable' | 'unrenderable';
	sizeReasons: Array<'binary'>;
	hunks: DiffHunk[] | null;
	fallback: DiffFallback | null;
	lane?: 'staged' | 'unstaged' | null;
	loadState?: 'unloaded' | 'loading' | null;
}

export interface DiffRendererCapabilities {
	navigation: boolean;
	copy: boolean;
	fileAction: boolean;
	discardHunk: boolean;
	commentChip: boolean;
}

export type DiffFileRailSelectionOrigin = 'native' | 'tree';

export interface DiffFileRailRow {
	rowID: string;
	path: string;
	status: DiffFile['status'];
	stagedState: 'unstaged' | 'staged' | 'partial';
	additions: number;
	deletions: number;
	isConflicted: boolean;
	isPending: boolean;
	contentState: 'current' | 'stale' | 'fallback';
	stageActionID: string | null;
	unstageActionID: string | null;
}

export interface DiffFileRailSnapshot {
	rows: DiffFileRailRow[];
	isVisible?: boolean;
	filterText?: string;
	selectedPath?: string | null;
}

interface DocumentMetadata {
	documentID: string;
	sourceKey: string;
	generation: number;
	summary: { filesChanged: number; additions: number; deletions: number };
	options: DiffRendererOptions;
	fallback: DiffFallback | null;
	fileRail: DiffFileRailSnapshot | null;
	changesPane?: ChangesPaneProjection | null;
}

export type ChangesPaneSourceMode = 'working_tree' | 'staged';
export type ChangesPanePhase =
	'loading' | 'clean' | 'ready' | 'refreshing' | 'pending' | 'unavailable' | 'failure' | 'degraded';

export interface DiffComment {
	commentID: string;
	fileID: string;
	side: 'old' | 'new';
	startLine: number;
	endLine: number;
	commentText: string;
}
export interface CommentMutationResult {
	mutationID: string;
	succeeded: boolean;
}

export interface ChangesPaneProjection {
	comments?: DiffComment[];
	commentMutationResult?: CommentMutationResult | null;
	protocolVersion: 1;
	paneContentID: string;
	repositoryID: string;
	repositoryDisplayLabel: string;
	revision: number;
	requestID: string;
	documentID: string;
	generation: number;
	sourceMode: ChangesPaneSourceMode;
	selectedRelativeFile?: string | null;
	phase: ChangesPanePhase;
	contentState: 'current' | 'stale';
	summary: { filesChanged: number; additions: number; deletions: number };
	fileRail?: DiffFileRailSnapshot | null;
	capabilities: {
		availableSourceModes: ChangesPaneSourceMode[];
		canRefresh: boolean;
		canRetry: boolean;
		canToggleFileRail: boolean;
	};
	pendingOperation?: { operationID: string; family: string } | null;
	failure?: { message: string; diagnosticCode: string } | null;
	restoreValues: Record<string, string>;
}

export interface DiffRenderPolicy {
	boundedFallbackBytes: number;
}

interface DiffRendererOptions {
	renderPolicy: DiffRenderPolicy;
	capabilities: DiffRendererCapabilities;
	contentState: 'current' | 'stale';
}

export interface RendererRuntimeConfiguration {
	identity: {
		requestID: string;
		paneID: string;
		documentID: string;
		generation: number;
	};
	workerPoolSize: number;
	highlightCacheEntries: number;
	renderPolicy: DiffRenderPolicy;
}

interface RendererRequest {
	protocolVersion: number;
	requestID: string;
	paneID: string;
	documentID: string;
	generation: number;
	sequence: number;
	operation:
		| 'beginDocument'
		| 'appendItems'
		| 'completeDocument'
		| 'updateChangesPane'
		| 'beginFileUpdate'
		| 'appendFileUpdate'
		| 'completeFileUpdate'
		| 'activateFile'
		| 'updateOptions'
		| 'restoreHints'
		| 'cancelRequest'
		| 'release';
	payload: Record<string, unknown> | null;
}

export type DiffRendererIntent =
	| { type: 'navigate'; target: 'previousFile' | 'nextFile' | 'previousHunk' | 'nextHunk' }
	| { type: 'copy'; range?: DiffSelectionAnchor | null }
	| { type: 'selectFile'; path: string; origin: DiffFileRailSelectionOrigin; revision?: number }
	| {
			type: 'changeFileRailFilter';
			filterText: string;
			origin: DiffFileRailSelectionOrigin;
			revision?: number;
	  }
	| { type: 'invokeFileAction'; actionID: string }
	| { type: 'requestFileDiff'; path: string }
	| { type: 'discardHunk'; fileID: string; hunkID: string }
	| {
			type: 'requestCommentChip';
			mutationID: string;
			commentID: string;
			range: DiffSelectionAnchor;
			commentText: string;
	  }
	| { type: 'updateCommentChip'; mutationID: string; commentID: string; commentText: string }
	| { type: 'removeCommentChip'; mutationID: string; commentID: string }
	| { type: 'setCommentEditorFocus'; isFocused: boolean }
	| { type: 'refreshChangesPane' }
	| { type: 'selectChangesPaneSourceMode'; mode: ChangesPaneSourceMode; revision?: number }
	| { type: 'setChangesPaneFileRailVisibility'; isVisible: boolean; revision?: number }
	| { type: 'retryChangesPane' };

export interface RendererEvent {
	protocolVersion: 1;
	requestID: string;
	paneID: string;
	documentID: string;
	generation: number;
	eventID: string;
	event:
		| 'ready'
		| 'renderProgress'
		| 'renderCompleted'
		| 'renderFailed'
		| 'restoreHintsChanged'
		| 'selectionChanged'
		| 'focusedTargetChanged'
		| 'actionRequested';
	payload?: Record<string, unknown>;
}

type ParseResult = { ok: true; value: RendererRequest } | { ok: false; error: string };
type EventParseResult = { ok: true; value: RendererEvent } | { ok: false; error: string };

const object = (value: unknown): value is Record<string, unknown> =>
	typeof value === 'object' && value !== null && !Array.isArray(value);

const exactKeys = (value: Record<string, unknown>, required: string[], optional: string[] = []) => {
	const keys = Object.keys(value);
	return (
		required.every((key) => keys.includes(key)) &&
		keys.every((key) => required.includes(key) || optional.includes(key))
	);
};

const identifier = (value: unknown): value is string =>
	typeof value === 'string' && value.trim().length > 0;
const integer = (value: unknown): value is number =>
	Number.isInteger(value) && (value as number) >= 0;
const nullableInteger = (value: unknown) => value === null || integer(value);
const nullableText = (value: unknown) => value === null || typeof value === 'string';
const optionalInteger = (value: unknown) => value === undefined || nullableInteger(value);
const optionalText = (value: unknown) => value === undefined || nullableText(value);
const nullableIdentifier = (value: unknown) => value === null || identifier(value);
const optionalIdentifier = (value: unknown) => value === undefined || nullableIdentifier(value);
const hasControlCharacters = (value: string) =>
	[...value].some((character) => {
		const code = character.codePointAt(0) ?? 0;
		return code <= 31 || code === 127;
	});
const repositoryRelativePath = (value: unknown): value is string =>
	typeof value === 'string' &&
	value.length > 0 &&
	!value.startsWith('/') &&
	!value.includes('\\') &&
	!hasControlCharacters(value) &&
	value.split('/').every((part) => part.length > 0 && part !== '.' && part !== '..');

const parseFallback = (value: unknown): value is DiffFallback => {
	if (!object(value) || typeof value.type !== 'string') return false;
	switch (value.type) {
		case 'metadataOnly':
		case 'unavailable':
			return exactKeys(value, ['type', 'reason']) && typeof value.reason === 'string';
		case 'boundedRawPatch':
			return (
				exactKeys(value, ['type', 'content', 'availableBytes', 'totalBytes', 'isTruncated']) &&
				typeof value.content === 'string' &&
				integer(value.availableBytes) &&
				integer(value.totalBytes) &&
				typeof value.isTruncated === 'boolean'
			);
		default:
			return false;
	}
};

const enumValue = <T extends string>(value: unknown, values: readonly T[]): value is T =>
	typeof value === 'string' && values.includes(value as T);

const parseRange = (value: unknown) =>
	object(value) &&
	exactKeys(value, ['start', 'count']) &&
	integer(value.start) &&
	integer(value.count);

const parseLine = (value: unknown): value is DiffLine =>
	object(value) &&
	exactKeys(value, ['lineID', 'kind', 'content'], ['oldLineNumber', 'newLineNumber']) &&
	typeof value.lineID === 'string' &&
	enumValue(value.kind, ['context', 'addition', 'deletion', 'noNewline']) &&
	optionalInteger(value.oldLineNumber) &&
	optionalInteger(value.newLineNumber) &&
	typeof value.content === 'string';

const parseHunk = (value: unknown): value is DiffHunk =>
	object(value) &&
	exactKeys(value, ['hunkID', 'header', 'oldRange', 'newRange', 'lines']) &&
	typeof value.hunkID === 'string' &&
	typeof value.header === 'string' &&
	parseRange(value.oldRange) &&
	parseRange(value.newRange) &&
	Array.isArray(value.lines) &&
	value.lines.every(parseLine);

const parseFile = (value: unknown): value is DiffFile =>
	object(value) &&
	exactKeys(
		value,
		[
			'fileID',
			'displayPath',
			'status',
			'stats',
			'isBinary',
			'isGenerated',
			'sizeClass',
			'sizeReasons'
		],
		['oldDisplayPath', 'language', 'hunks', 'fallback', 'lane', 'loadState']
	) &&
	typeof value.fileID === 'string' &&
	typeof value.displayPath === 'string' &&
	optionalText(value.oldDisplayPath) &&
	enumValue(value.status, [
		'added',
		'modified',
		'deleted',
		'renamed',
		'copied',
		'typeChanged',
		'unmerged',
		'unknown'
	]) &&
	object(value.stats) &&
	exactKeys(value.stats, ['additions', 'deletions']) &&
	integer(value.stats.additions) &&
	integer(value.stats.deletions) &&
	optionalText(value.language) &&
	typeof value.isBinary === 'boolean' &&
	typeof value.isGenerated === 'boolean' &&
	enumValue(value.sizeClass, ['renderable', 'unrenderable']) &&
	Array.isArray(value.sizeReasons) &&
	value.sizeReasons.every((reason) => enumValue(reason, ['binary'])) &&
	(value.lane === undefined ||
		value.lane === null ||
		enumValue(value.lane, ['staged', 'unstaged'])) &&
	(value.loadState === undefined ||
		value.loadState === null ||
		enumValue(value.loadState, ['unloaded', 'loading'])) &&
	(value.hunks === undefined ||
		value.hunks === null ||
		(Array.isArray(value.hunks) && value.hunks.every(parseHunk))) &&
	(value.fallback === undefined || value.fallback === null || parseFallback(value.fallback));

const parseCapabilities = (value: unknown): value is DiffRendererCapabilities =>
	object(value) &&
	exactKeys(value, ['navigation', 'copy', 'fileAction', 'discardHunk', 'commentChip']) &&
	Object.values(value).every((item) => typeof item === 'boolean');

const parseFileRailRow = (value: unknown): value is DiffFileRailRow =>
	object(value) &&
	exactKeys(
		value,
		[
			'rowID',
			'path',
			'status',
			'stagedState',
			'additions',
			'deletions',
			'isConflicted',
			'isPending',
			'contentState'
		],
		['stageActionID', 'unstageActionID']
	) &&
	identifier(value.rowID) &&
	repositoryRelativePath(value.path) &&
	enumValue(value.status, [
		'added',
		'modified',
		'deleted',
		'renamed',
		'copied',
		'typeChanged',
		'unmerged',
		'unknown'
	]) &&
	enumValue(value.stagedState, ['unstaged', 'staged', 'partial']) &&
	integer(value.additions) &&
	integer(value.deletions) &&
	typeof value.isConflicted === 'boolean' &&
	typeof value.isPending === 'boolean' &&
	enumValue(value.contentState, ['current', 'stale', 'fallback']) &&
	(value.stageActionID === undefined || nullableIdentifier(value.stageActionID)) &&
	(value.unstageActionID === undefined || nullableIdentifier(value.unstageActionID));

const uniqueFileActionIDs = (rows: readonly DiffFileRailRow[]) => {
	const actionIDs = rows.flatMap((row) =>
		[row.stageActionID, row.unstageActionID].filter((value): value is string => value != null)
	);
	return new Set(actionIDs).size === actionIDs.length;
};

const parseFileRail = (value: unknown): value is DiffFileRailSnapshot =>
	object(value) &&
	exactKeys(value, ['rows'], ['isVisible', 'filterText', 'selectedPath']) &&
	Array.isArray(value.rows) &&
	value.rows.every(parseFileRailRow) &&
	new Set(value.rows.map((row) => row.rowID)).size === value.rows.length &&
	uniqueFileActionIDs(value.rows) &&
	(value.isVisible === undefined || typeof value.isVisible === 'boolean') &&
	(value.filterText === undefined ||
		(typeof value.filterText === 'string' && value.filterText.length <= 256)) &&
	(value.selectedPath === undefined ||
		value.selectedPath === null ||
		(repositoryRelativePath(value.selectedPath) &&
			value.rows.some((row) => row.path === value.selectedPath)));

const parseMetadata = (value: unknown): value is DocumentMetadata =>
	object(value) &&
	exactKeys(
		value,
		['documentID', 'sourceKey', 'generation', 'summary', 'options'],
		['fallback', 'fileRail', 'changesPane']
	) &&
	identifier(value.documentID) &&
	typeof value.sourceKey === 'string' &&
	integer(value.generation) &&
	object(value.summary) &&
	exactKeys(value.summary, ['filesChanged', 'additions', 'deletions']) &&
	Object.values(value.summary).every(integer) &&
	parseOptions(value.options) &&
	(value.fallback === undefined || value.fallback === null || parseFallback(value.fallback)) &&
	(value.fileRail === undefined || value.fileRail === null || parseFileRail(value.fileRail)) &&
	(value.changesPane === undefined ||
		value.changesPane === null ||
		parseChangesPane(value.changesPane));

function parseComment(value: unknown): value is DiffComment {
	return (
		object(value) &&
		exactKeys(value, ['commentID', 'fileID', 'side', 'startLine', 'endLine', 'commentText']) &&
		identifier(value.commentID) &&
		identifier(value.fileID) &&
		enumValue(value.side, ['old', 'new']) &&
		integer(value.startLine) &&
		value.startLine > 0 &&
		integer(value.endLine) &&
		value.endLine >= value.startLine &&
		typeof value.commentText === 'string' &&
		value.commentText.trim().length > 0
	);
}

function parseChangesPane(value: unknown): value is ChangesPaneProjection {
	if (
		!object(value) ||
		!exactKeys(
			value,
			[
				'protocolVersion',
				'paneContentID',
				'repositoryID',
				'repositoryDisplayLabel',
				'revision',
				'requestID',
				'documentID',
				'generation',
				'sourceMode',
				'phase',
				'contentState',
				'summary',
				'capabilities',
				'restoreValues'
			],
			[
				'selectedRelativeFile',
				'fileRail',
				'pendingOperation',
				'failure',
				'comments',
				'commentMutationResult'
			]
		) ||
		(value.comments !== undefined &&
			(!Array.isArray(value.comments) || !value.comments.every(parseComment))) ||
		(value.commentMutationResult !== undefined &&
			value.commentMutationResult !== null &&
			(!object(value.commentMutationResult) ||
				!exactKeys(value.commentMutationResult, ['mutationID', 'succeeded']) ||
				!identifier(value.commentMutationResult.mutationID) ||
				typeof value.commentMutationResult.succeeded !== 'boolean')) ||
		value.protocolVersion !== 1 ||
		!identifier(value.paneContentID) ||
		!identifier(value.repositoryID) ||
		typeof value.repositoryDisplayLabel !== 'string' ||
		!integer(value.revision) ||
		!identifier(value.requestID) ||
		!identifier(value.documentID) ||
		!integer(value.generation) ||
		!enumValue(value.sourceMode, ['working_tree', 'staged']) ||
		!(
			value.selectedRelativeFile === undefined ||
			value.selectedRelativeFile === null ||
			repositoryRelativePath(value.selectedRelativeFile)
		) ||
		!enumValue(value.phase, [
			'loading',
			'clean',
			'ready',
			'refreshing',
			'pending',
			'unavailable',
			'failure',
			'degraded'
		]) ||
		!enumValue(value.contentState, ['current', 'stale']) ||
		!object(value.summary) ||
		!exactKeys(value.summary, ['filesChanged', 'additions', 'deletions']) ||
		!Object.values(value.summary).every(integer) ||
		!(value.fileRail === undefined || value.fileRail === null || parseFileRail(value.fileRail)) ||
		!object(value.capabilities) ||
		!exactKeys(value.capabilities, [
			'availableSourceModes',
			'canRefresh',
			'canRetry',
			'canToggleFileRail'
		]) ||
		!Array.isArray(value.capabilities.availableSourceModes) ||
		!value.capabilities.availableSourceModes.every((mode) =>
			enumValue(mode, ['working_tree', 'staged'])
		) ||
		typeof value.capabilities.canRefresh !== 'boolean' ||
		typeof value.capabilities.canRetry !== 'boolean' ||
		typeof value.capabilities.canToggleFileRail !== 'boolean' ||
		!object(value.restoreValues) ||
		!Object.values(value.restoreValues).every((entry) => typeof entry === 'string')
	)
		return false;
	if (
		value.pendingOperation !== undefined &&
		value.pendingOperation !== null &&
		(!object(value.pendingOperation) ||
			!exactKeys(value.pendingOperation, ['operationID', 'family']) ||
			!identifier(value.pendingOperation.operationID) ||
			!identifier(value.pendingOperation.family))
	)
		return false;
	return (
		value.failure === undefined ||
		value.failure === null ||
		(object(value.failure) &&
			exactKeys(value.failure, ['message', 'diagnosticCode']) &&
			typeof value.failure.message === 'string' &&
			identifier(value.failure.diagnosticCode))
	);
}

const parseFocusedTarget = (value: unknown): value is DiffFocusedTargetAnchor =>
	object(value) &&
	exactKeys(value, ['fileID'], ['hunkID', 'lineID']) &&
	identifier(value.fileID) &&
	optionalIdentifier(value.hunkID) &&
	optionalIdentifier(value.lineID);

const parseLineAnchor = (value: unknown): value is DiffLineAnchor =>
	object(value) &&
	exactKeys(value, ['fileID', 'lineID', 'side', 'offset']) &&
	identifier(value.fileID) &&
	identifier(value.lineID) &&
	enumValue(value.side, ['old', 'new']) &&
	integer(value.offset);

const parseSelection = (value: unknown): value is DiffSelectionAnchor =>
	object(value) &&
	exactKeys(value, ['start', 'end']) &&
	parseLineAnchor(value.start) &&
	parseLineAnchor(value.end);

const parseRestoreHints = (value: unknown): value is DiffRestoreHints =>
	object(value) &&
	exactKeys(value, [], ['focusedTarget', 'selection']) &&
	(value.focusedTarget === undefined ||
		value.focusedTarget === null ||
		parseFocusedTarget(value.focusedTarget)) &&
	(value.selection === undefined || value.selection === null || parseSelection(value.selection));

const parseProgress = (value: unknown) =>
	object(value) &&
	exactKeys(value, ['phase', 'completedItems'], ['totalItems']) &&
	enumValue(value.phase, ['loading', 'receiving', 'rendering', 'ready', 'degraded', 'failed']) &&
	integer(value.completedItems) &&
	optionalInteger(value.totalItems);

const parseFailure = (value: unknown) =>
	object(value) &&
	exactKeys(value, ['code', 'message']) &&
	enumValue(value.code, [
		'incompatibleProtocol',
		'malformedMessage',
		'resourceUnavailable',
		'renderFailed',
		'workerFailed',
		'contentUnavailable',
		'recoveryExhausted'
	]) &&
	typeof value.message === 'string';

const parseSelectionChange = (value: unknown) =>
	object(value) &&
	enumValue(value.state, ['set', 'cleared']) &&
	(value.state === 'set'
		? exactKeys(value, ['state', 'selection']) && parseSelection(value.selection)
		: exactKeys(value, ['state']));

const parseFocusedTargetChange = (value: unknown) =>
	object(value) &&
	enumValue(value.state, ['set', 'cleared']) &&
	(value.state === 'set'
		? exactKeys(value, ['state', 'focusedTarget']) && parseFocusedTarget(value.focusedTarget)
		: exactKeys(value, ['state']));

const parseIntent = (value: unknown): value is DiffRendererIntent => {
	if (!object(value) || typeof value.type !== 'string') return false;
	switch (value.type) {
		case 'navigate':
			return (
				exactKeys(value, ['type', 'target']) &&
				enumValue(value.target, ['previousFile', 'nextFile', 'previousHunk', 'nextHunk'])
			);
		case 'copy':
			return (
				exactKeys(value, ['type'], ['range']) &&
				(value.range === undefined || value.range === null || parseSelection(value.range))
			);
		case 'discardHunk':
			return (
				exactKeys(value, ['type', 'fileID', 'hunkID']) &&
				identifier(value.fileID) &&
				identifier(value.hunkID)
			);
		case 'selectFile':
			return (
				exactKeys(value, ['type', 'path', 'origin', 'revision']) &&
				repositoryRelativePath(value.path) &&
				enumValue(value.origin, ['native', 'tree']) &&
				integer(value.revision) &&
				value.revision > 0
			);
		case 'changeFileRailFilter':
			return (
				exactKeys(value, ['type', 'filterText', 'origin', 'revision']) &&
				typeof value.filterText === 'string' &&
				value.filterText.length <= 256 &&
				!hasControlCharacters(value.filterText) &&
				enumValue(value.origin, ['native', 'tree']) &&
				integer(value.revision) &&
				value.revision > 0
			);
		case 'invokeFileAction':
			return exactKeys(value, ['type', 'actionID']) && identifier(value.actionID);
		case 'requestFileDiff':
			return exactKeys(value, ['type', 'path']) && repositoryRelativePath(value.path);
		case 'requestCommentChip':
			return (
				exactKeys(value, ['type', 'mutationID', 'commentID', 'range', 'commentText']) &&
				identifier(value.mutationID) &&
				identifier(value.commentID) &&
				typeof value.commentText === 'string' &&
				value.commentText.trim().length > 0 &&
				parseSelection(value.range) &&
				value.range.start.fileID === value.range.end.fileID &&
				value.range.start.side === value.range.end.side
			);
		case 'setCommentEditorFocus':
			return exactKeys(value, ['type', 'isFocused']) && typeof value.isFocused === 'boolean';
		case 'updateCommentChip':
			return (
				exactKeys(value, ['type', 'mutationID', 'commentID', 'commentText']) &&
				identifier(value.mutationID) &&
				identifier(value.commentID) &&
				typeof value.commentText === 'string' &&
				value.commentText.trim().length > 0
			);
		case 'removeCommentChip':
			return (
				exactKeys(value, ['type', 'mutationID', 'commentID']) &&
				identifier(value.mutationID) &&
				identifier(value.commentID)
			);
		case 'refreshChangesPane':
		case 'retryChangesPane':
			return exactKeys(value, ['type']);
		case 'selectChangesPaneSourceMode':
			return (
				exactKeys(value, ['type', 'mode', 'revision']) &&
				enumValue(value.mode, ['working_tree', 'staged']) &&
				integer(value.revision) &&
				value.revision > 0
			);
		case 'setChangesPaneFileRailVisibility':
			return (
				exactKeys(value, ['type', 'isVisible', 'revision']) &&
				typeof value.isVisible === 'boolean' &&
				integer(value.revision) &&
				value.revision > 0
			);
		default:
			return false;
	}
};

const parseEventPayload = (event: RendererEvent['event'], value: unknown) => {
	if (event === 'ready' || event === 'renderCompleted')
		return value === undefined || value === null;
	if (!object(value)) return false;
	switch (event) {
		case 'renderProgress':
			return (
				exactKeys(value, ['progress'], ['degradedCode']) &&
				parseProgress(value.progress) &&
				(value.degradedCode === undefined ||
					enumValue(value.degradedCode, [
						'boundedFallback',
						'highlightingUnavailable',
						'staleContent',
						'fileRailUnavailable'
					]))
			);
		case 'renderFailed':
			return exactKeys(value, ['failure']) && parseFailure(value.failure);
		case 'restoreHintsChanged':
			return exactKeys(value, ['restoreHints']) && parseRestoreHints(value.restoreHints);
		case 'selectionChanged':
			return exactKeys(value, ['selectionChange']) && parseSelectionChange(value.selectionChange);
		case 'focusedTargetChanged':
			return (
				exactKeys(value, ['focusedTargetChange']) &&
				parseFocusedTargetChange(value.focusedTargetChange)
			);
		case 'actionRequested':
			return exactKeys(value, ['intent']) && parseIntent(value.intent);
		default:
			return false;
	}
};

const parseRenderPolicy = (value: unknown) =>
	object(value) &&
	exactKeys(value, ['boundedFallbackBytes']) &&
	integer(value.boundedFallbackBytes);

const parseOptions = (value: unknown): value is DiffRendererOptions =>
	object(value) &&
	exactKeys(value, ['renderPolicy', 'capabilities', 'contentState']) &&
	parseRenderPolicy(value.renderPolicy) &&
	parseCapabilities(value.capabilities) &&
	enumValue(value.contentState, ['current', 'stale']);

const parseRuntimeConfiguration = (value: unknown): value is RendererRuntimeConfiguration =>
	object(value) &&
	exactKeys(value, ['identity', 'workerPoolSize', 'highlightCacheEntries', 'renderPolicy']) &&
	object(value.identity) &&
	exactKeys(value.identity, ['requestID', 'paneID', 'documentID', 'generation']) &&
	identifier(value.identity.requestID) &&
	identifier(value.identity.paneID) &&
	identifier(value.identity.documentID) &&
	integer(value.identity.generation) &&
	integer(value.workerPoolSize) &&
	value.workerPoolSize > 0 &&
	integer(value.highlightCacheEntries) &&
	value.highlightCacheEntries > 0 &&
	parseRenderPolicy(value.renderPolicy);

const parsePayload = (
	operation: RendererRequest['operation'],
	value: unknown
): value is Record<string, unknown> | null => {
	if (['completeDocument', 'cancelRequest', 'release'].includes(operation))
		return value === null || value === undefined;
	if (!object(value)) return false;
	switch (operation) {
		case 'beginDocument':
			return exactKeys(value, ['documentMetadata']) && parseMetadata(value.documentMetadata);
		case 'appendItems':
			return (
				exactKeys(value, ['items']) && Array.isArray(value.items) && value.items.every(parseFile)
			);
		case 'updateChangesPane':
			return exactKeys(value, ['changesPane']) && parseChangesPane(value.changesPane);
		case 'beginFileUpdate':
		case 'completeFileUpdate':
		case 'activateFile':
			return exactKeys(value, ['fileID']) && identifier(value.fileID);
		case 'appendFileUpdate':
			return (
				exactKeys(value, ['fileID', 'items']) &&
				identifier(value.fileID) &&
				Array.isArray(value.items) &&
				value.items.length > 0 &&
				value.items.every(parseFile) &&
				value.items.every((file) => file.fileID === value.fileID)
			);
		case 'updateOptions':
			return exactKeys(value, ['options']) && parseOptions(value.options);
		case 'restoreHints':
			return exactKeys(value, ['restoreHints']) && parseRestoreHints(value.restoreHints);
		default:
			return false;
	}
};

export const StrictRendererSchema = {
	parseRequest(value: unknown): ParseResult {
		if (
			!object(value) ||
			!exactKeys(
				value,
				[
					'protocolVersion',
					'requestID',
					'paneID',
					'documentID',
					'generation',
					'sequence',
					'operation'
				],
				['payload']
			)
		)
			return { ok: false, error: 'malformed envelope' };
		if (
			value.protocolVersion !== 1 ||
			!identifier(value.requestID) ||
			!identifier(value.paneID) ||
			!identifier(value.documentID) ||
			!integer(value.generation) ||
			!integer(value.sequence) ||
			!enumValue(value.operation, [
				'beginDocument',
				'appendItems',
				'completeDocument',
				'updateChangesPane',
				'beginFileUpdate',
				'appendFileUpdate',
				'completeFileUpdate',
				'activateFile',
				'updateOptions',
				'restoreHints',
				'cancelRequest',
				'release'
			])
		)
			return { ok: false, error: 'invalid envelope' };
		if (!parsePayload(value.operation, value.payload))
			return { ok: false, error: 'malformed payload' };
		return { ok: true, value: value as unknown as RendererRequest };
	},
	parseEvent(value: unknown): EventParseResult {
		if (
			!object(value) ||
			!exactKeys(
				value,
				['protocolVersion', 'requestID', 'paneID', 'documentID', 'generation', 'eventID', 'event'],
				['payload']
			) ||
			value.protocolVersion !== 1 ||
			!identifier(value.requestID) ||
			!identifier(value.paneID) ||
			!identifier(value.documentID) ||
			!integer(value.generation) ||
			!identifier(value.eventID) ||
			!enumValue(value.event, [
				'ready',
				'renderProgress',
				'renderCompleted',
				'renderFailed',
				'restoreHintsChanged',
				'selectionChanged',
				'focusedTargetChanged',
				'actionRequested'
			]) ||
			!parseEventPayload(value.event, value.payload)
		)
			return { ok: false, error: 'malformed event' };
		return { ok: true, value: value as unknown as RendererEvent };
	}
};

interface IndexedLine extends DiffLine {
	fileID: string;
	hunkID: string;
}

export const validatesUniqueDiffIDs = (
	existingFiles: readonly DiffFile[],
	candidateFiles: readonly DiffFile[]
) => mergeDiffFiles(existingFiles, candidateFiles) !== null;

const fallbackEqual = (left: DiffFallback | null, right: DiffFallback | null) => {
	if (left === null || right === null) return left === right;
	if (left.type !== right.type) return false;
	if (left.type === 'boundedRawPatch' && right.type === 'boundedRawPatch')
		return (
			left.content === right.content &&
			left.availableBytes === right.availableBytes &&
			left.totalBytes === right.totalBytes &&
			left.isTruncated === right.isTruncated
		);
	if (left.type === 'metadataOnly' && right.type === 'metadataOnly')
		return left.reason === right.reason;
	return (
		left.type === 'unavailable' && right.type === 'unavailable' && left.reason === right.reason
	);
};

const fileMetadataEqual = (left: DiffFile, right: DiffFile) =>
	left.fileID === right.fileID &&
	left.displayPath === right.displayPath &&
	(left.oldDisplayPath ?? null) === (right.oldDisplayPath ?? null) &&
	left.status === right.status &&
	left.stats.additions === right.stats.additions &&
	left.stats.deletions === right.stats.deletions &&
	(left.language ?? null) === (right.language ?? null) &&
	left.isBinary === right.isBinary &&
	left.isGenerated === right.isGenerated &&
	left.sizeClass === right.sizeClass &&
	left.sizeReasons.length === right.sizeReasons.length &&
	left.sizeReasons.every((reason, index) => reason === right.sizeReasons[index]) &&
	(left.lane ?? null) === (right.lane ?? null) &&
	fallbackEqual(left.fallback ?? null, right.fallback ?? null);

const hunkMetadataEqual = (left: DiffHunk, right: DiffHunk) =>
	left.hunkID === right.hunkID &&
	left.header === right.header &&
	left.oldRange.start === right.oldRange.start &&
	left.oldRange.count === right.oldRange.count &&
	left.newRange.start === right.newRange.start &&
	left.newRange.count === right.newRange.count;

const lineEqual = (left: DiffLine, right: DiffLine) =>
	left.lineID === right.lineID &&
	left.kind === right.kind &&
	left.oldLineNumber === right.oldLineNumber &&
	left.newLineNumber === right.newLineNumber &&
	left.content === right.content;

export const mergeDiffFiles = (
	existingFiles: readonly DiffFile[],
	candidateFiles: readonly DiffFile[]
): DiffFile[] | null => {
	const merged = structuredClone(existingFiles) as DiffFile[];
	for (const candidate of candidateFiles) {
		const existingIndex = merged.findIndex((file) => file.fileID === candidate.fileID);
		if (existingIndex < 0) {
			const hunkIDs = new Set<string>();
			const lineIDs = new Set<string>();
			for (const hunk of candidate.hunks ?? []) {
				if (hunkIDs.has(hunk.hunkID)) return null;
				hunkIDs.add(hunk.hunkID);
				for (const line of hunk.lines) {
					if (lineIDs.has(line.lineID)) return null;
					lineIDs.add(line.lineID);
				}
			}
			merged.push(structuredClone(candidate));
			continue;
		}
		const existing = merged[existingIndex];
		if (!fileMetadataEqual(existing, candidate)) return null;
		if (existing.hunks === null || candidate.hunks === null) return null;
		const hunks = structuredClone(existing.hunks);
		for (const candidateHunk of candidate.hunks) {
			const existingHunkIndex = hunks.findIndex((hunk) => hunk.hunkID === candidateHunk.hunkID);
			if (existingHunkIndex < 0) {
				const knownLineIDs = new Set(
					hunks.flatMap((hunk) => hunk.lines.map((line) => line.lineID))
				);
				if (candidateHunk.lines.some((line) => knownLineIDs.has(line.lineID))) return null;
				hunks.push(structuredClone(candidateHunk));
				continue;
			}
			if (existingHunkIndex !== hunks.length - 1) return null;
			const existingHunk = hunks[existingHunkIndex];
			if (!hunkMetadataEqual(existingHunk, candidateHunk)) return null;
			const lineIDs = new Set(hunks.flatMap((hunk) => hunk.lines.map((line) => line.lineID)));
			if (candidateHunk.lines.some((line) => lineIDs.has(line.lineID))) return null;
			existingHunk.lines.push(...structuredClone(candidateHunk.lines));
		}
		merged[existingIndex] = { ...existing, hunks };
	}
	return merged;
};

export const isMonotonicDiffGrowth = (
	existingFiles: readonly DiffFile[],
	currentFiles: readonly DiffFile[]
) => {
	if (currentFiles.length < existingFiles.length || mergeDiffFiles([], currentFiles) === null)
		return false;
	return existingFiles.every((existing, fileIndex) => {
		const current = currentFiles[fileIndex];
		if (!current || !fileMetadataEqual(existing, current)) return false;
		if (existing.hunks === null || current.hunks === null) return existing.hunks === current.hunks;
		if (current.hunks.length < existing.hunks.length) return false;
		return existing.hunks.every((hunk, hunkIndex) => {
			const currentHunk = current.hunks?.[hunkIndex];
			if (
				!currentHunk ||
				!hunkMetadataEqual(hunk, currentHunk) ||
				currentHunk.lines.length < hunk.lines.length
			)
				return false;
			return hunk.lines.every((line, lineIndex) => lineEqual(line, currentHunk.lines[lineIndex]));
		});
	});
};

export class NormalizedDiffModel {
	private files: DiffFile[] = [];
	private lines: IndexedLine[] = [];

	append(files: DiffFile[]) {
		const merged = mergeDiffFiles(this.files, files);
		if (!merged) return false;
		this.files = merged;
		this.lines = [];
		for (const file of this.files)
			for (const hunk of file.hunks ?? [])
				for (const item of hunk.lines)
					this.lines.push({ ...item, fileID: file.fileID, hunkID: hunk.hunkID });
		return true;
	}

	clear() {
		this.files = [];
		this.lines = [];
	}

	find(query: string) {
		if (!query) return [];
		const needle = query.toLocaleLowerCase();
		return this.lines.flatMap((line) => {
			const content = line.content.toLocaleLowerCase();
			const matches = [];
			for (
				let start = content.indexOf(needle);
				start >= 0;
				start = content.indexOf(needle, start + needle.length)
			)
				matches.push({
					fileID: line.fileID,
					lineID: line.lineID,
					start,
					end: start + query.length
				});
			return matches;
		});
	}

	copy(selection: DiffSelectionAnchor) {
		const start = this.lines.findIndex(
			(line) => line.fileID === selection.start.fileID && line.lineID === selection.start.lineID
		);
		const end = this.lines.findIndex(
			(line) => line.fileID === selection.end.fileID && line.lineID === selection.end.lineID
		);
		if (start < 0 || end < start) return '';
		return this.lines
			.slice(start, end + 1)
			.map((line, index, lines) =>
				line.content.slice(
					index === 0 ? selection.start.offset : 0,
					index === lines.length - 1 ? selection.end.offset : undefined
				)
			)
			.join('\n');
	}

	restore(hints: DiffRestoreHints) {
		const focused =
			hints.focusedTarget !== null &&
			hints.focusedTarget !== undefined &&
			this.lines.some(
				(line) =>
					line.fileID === hints.focusedTarget?.fileID &&
					(!hints.focusedTarget.lineID || line.lineID === hints.focusedTarget.lineID)
			);
		const selected =
			hints.selection !== null &&
			hints.selection !== undefined &&
			this.copy(hints.selection).length > 0;
		return { focused, selected };
	}
}

export interface RendererFileSnapshot extends DiffFile {
	collapsed: boolean;
	fallbackReason: string | null;
	isRevalidating?: boolean;
}

const collapseStateKey = (file: DiffFile, path = file.displayPath) =>
	JSON.stringify([file.lane ?? null, path]);

const captureCollapseState = (files: readonly RendererFileSnapshot[]) =>
	new Map(files.map((file) => [collapseStateKey(file), file.collapsed]));

const restoredCollapseState = (state: ReadonlyMap<string, boolean>, file: DiffFile) =>
	state.get(collapseStateKey(file)) ??
	(file.oldDisplayPath ? state.get(collapseStateKey(file, file.oldDisplayPath)) : undefined) ??
	true;

const capturePresentedFiles = (files: readonly RendererFileSnapshot[]) =>
	new Map(files.map((file) => [collapseStateKey(file), file]));

const restoredPresentedFile = (files: ReadonlyMap<string, RendererFileSnapshot>, file: DiffFile) =>
	files.get(collapseStateKey(file)) ??
	(file.oldDisplayPath ? files.get(collapseStateKey(file, file.oldDisplayPath)) : undefined);

export interface RendererSnapshot {
	sourceKey: string | null;
	requestID: string | null;
	documentID: string | null;
	generation: number;
	phase: 'loading' | 'receiving' | 'rendering' | 'ready' | 'degraded' | 'failed';
	announcement: string;
	files: RendererFileSnapshot[];
	fileRail: DiffFileRailSnapshot | null;
	changesPane: ChangesPaneProjection | null;
	capabilities: DiffRendererCapabilities;
	stale: boolean;
	restoreHints: DiffRestoreHints | null;
	activatedFileID: string | null;
	fileActivationRevision: number;
	runtimeConfiguration: RendererRuntimeConfiguration | null;
	renderRevision: number;
}

export interface RendererCommitRevision {
	requestID: string;
	documentID: string;
	generation: number;
	revision: number;
}

const disabledCapabilities: DiffRendererCapabilities = {
	navigation: false,
	copy: false,
	fileAction: false,
	discardHunk: false,
	commentChip: false
};

export const validCommentSelection = (
	range: DiffSelectionAnchor,
	files: readonly (DiffFile & { isRevalidating?: boolean })[]
) => {
	if (
		!parseSelection(range) ||
		range.start.fileID !== range.end.fileID ||
		range.start.side !== range.end.side
	)
		return false;
	const file = files.find((file) => file.fileID === range.start.fileID);
	if (
		!file ||
		file.isRevalidating ||
		file.isBinary ||
		file.fallback ||
		file.loadState ||
		file.sizeClass !== 'renderable'
	)
		return false;
	const side = range.start.side;
	if ((side === 'old' && file.status === 'added') || (side === 'new' && file.status === 'deleted'))
		return false;
	const lines = (file.hunks ?? [])
		.flatMap((hunk) => hunk.lines)
		.filter(
			(line) =>
				line.kind !== 'noNewline' &&
				(side === 'old' ? line.oldLineNumber : line.newLineNumber) != null
		);
	const start = lines.findIndex((line) => line.lineID === range.start.lineID);
	const end = lines.findIndex((line) => line.lineID === range.end.lineID);
	if (
		start < 0 ||
		end < start ||
		range.start.offset !== 0 ||
		range.end.offset !== lines[end].content.length
	)
		return false;
	const firstNumber = side === 'old' ? lines[start].oldLineNumber : lines[start].newLineNumber;
	return (
		firstNumber != null &&
		lines
			.slice(start, end + 1)
			.every(
				(line, index) =>
					(side === 'old' ? line.oldLineNumber : line.newLineNumber) === firstNumber + index
			)
	);
};

export class RendererController {
	readonly model = new NormalizedDiffModel();
	readonly snapshot: RendererSnapshot = {
		sourceKey: null,
		requestID: null,
		documentID: null,
		generation: 0,
		phase: 'loading',
		announcement: 'Loading diff',
		files: [],
		fileRail: null,
		changesPane: null,
		capabilities: disabledCapabilities,
		stale: false,
		restoreHints: null,
		activatedFileID: null,
		fileActivationRevision: 0,
		runtimeConfiguration: null,
		renderRevision: 0
	};
	private identity = { requestID: '', paneID: '', documentID: '', generation: 0 };
	private eventSequence = 0;
	private requestSequence = -1;
	private lifecycle: 'idle' | 'active' | 'cancelled' | 'released' = 'idle';
	private retiredRequestGenerations = new Map<string, number>();
	private committedRevision = -1;
	private completedDeliveryRevision: number | null = null;
	private didEmitCompletion = false;
	private preservedCollapseState = new Map<string, boolean>();
	private pendingRedeliveryFiles: DiffFile[] | null = null;
	private hasPresentedDocument = false;
	private retainsPresentation = false;
	private authoritativeComments: DiffComment[] = [];
	private fileUpdate: { fileID: string; fragments: DiffFile[] } | null = null;
	private interactionRevisions = { selection: 0, filter: 0, sourceMode: 0, visibility: 0 };

	constructor(private readonly emit: (event: RendererEvent) => void) {}

	private get hasVisibleContent() {
		return this.hasPresentedDocument || this.snapshot.files.length > 0;
	}

	private updateCommentPresentation(pane: ChangesPaneProjection | null, retain = true) {
		const previous = retain ? (this.snapshot.changesPane?.comments ?? []) : [];
		this.authoritativeComments = pane?.comments ?? [];
		this.snapshot.changesPane = pane ? { ...pane, comments: previous } : null;
		this.reconcileCommentPresentation();
	}

	private reconcileCommentPresentation() {
		const pane = this.snapshot.changesPane;
		if (!pane) return;
		const retained = (pane.comments ?? []).filter(
			(comment) =>
				!this.authoritativeComments.some((current) => current.commentID === comment.commentID) &&
				(this.pendingRedeliveryFiles !== null ||
					this.snapshot.files.some((file) => file.fileID === comment.fileID && file.isRevalidating))
		);
		const comments = new Map(
			[...this.authoritativeComments, ...retained].map((comment) => [comment.commentID, comment])
		);
		const previousIDs = new Set((pane.comments ?? []).map((comment) => comment.commentID));
		this.snapshot.changesPane = {
			...pane,
			comments: [
				...(pane.comments ?? []).flatMap((comment) => comments.get(comment.commentID) ?? []),
				...this.authoritativeComments.filter((comment) => !previousIDs.has(comment.commentID))
			]
		};
	}

	configure(runtimeConfiguration: unknown) {
		if (!parseRuntimeConfiguration(runtimeConfiguration)) return false;
		const retainsPresentation =
			this.hasVisibleContent &&
			this.identity.paneID === runtimeConfiguration.identity.paneID &&
			this.identity.documentID === runtimeConfiguration.identity.documentID;
		if (
			this.identity.requestID &&
			this.identity.requestID !== runtimeConfiguration.identity.requestID
		)
			this.retire(this.identity.requestID);
		if (!retainsPresentation) this.model.clear();
		this.preservedCollapseState.clear();
		this.pendingRedeliveryFiles = null;
		this.retainsPresentation = retainsPresentation;
		if (!retainsPresentation) this.hasPresentedDocument = false;
		this.fileUpdate = null;
		this.interactionRevisions = { selection: 0, filter: 0, sourceMode: 0, visibility: 0 };
		this.identity = { ...runtimeConfiguration.identity };
		this.requestSequence = -1;
		this.eventSequence = 0;
		this.lifecycle = 'idle';
		this.snapshot.requestID = runtimeConfiguration.identity.requestID;
		this.snapshot.documentID = runtimeConfiguration.identity.documentID;
		this.snapshot.generation = runtimeConfiguration.identity.generation;
		this.snapshot.phase = retainsPresentation ? 'receiving' : 'loading';
		this.snapshot.announcement = retainsPresentation
			? 'Preparing refreshed diff'
			: 'Renderer configured';
		if (!retainsPresentation) {
			this.snapshot.files = [];
			this.snapshot.sourceKey = null;
			this.authoritativeComments = [];
			this.snapshot.fileRail = null;
			this.snapshot.changesPane = null;
			this.snapshot.capabilities = disabledCapabilities;
			this.snapshot.stale = false;
			this.snapshot.restoreHints = null;
			this.snapshot.activatedFileID = null;
			this.snapshot.fileActivationRevision = 0;
			this.snapshot.renderRevision = 0;
		}
		this.snapshot.runtimeConfiguration = structuredClone(runtimeConfiguration);
		this.resetRenderHandshake();
		this.emitEvent('ready');
		return true;
	}

	receive(raw: unknown) {
		if (this.lifecycle === 'released') return false;
		const parsed = StrictRendererSchema.parseRequest(raw);
		if (!parsed.ok) {
			this.snapshot.phase = 'failed';
			this.snapshot.announcement = 'Diff data was rejected';
			return false;
		}
		const request = parsed.value;
		if (!this.accepts(request)) return false;
		const isCurrentDocumentRedelivery =
			request.operation === 'beginDocument' &&
			this.lifecycle === 'active' &&
			request.requestID === this.identity.requestID &&
			request.paneID === this.identity.paneID &&
			request.documentID === this.identity.documentID &&
			request.generation === this.identity.generation;
		const isPresentationRedelivery =
			request.operation === 'beginDocument' &&
			(isCurrentDocumentRedelivery || this.retainsPresentation) &&
			this.snapshot.sourceKey === (request.payload?.documentMetadata as DocumentMetadata).sourceKey;
		if (
			request.operation === 'appendItems' &&
			!mergeDiffFiles(
				this.pendingRedeliveryFiles ?? this.snapshot.files,
				request.payload?.items as unknown as DiffFile[]
			)
		)
			return false;
		if (
			request.operation === 'appendFileUpdate' &&
			(this.fileUpdate?.fileID !== request.payload?.fileID ||
				mergeDiffFiles(
					this.fileUpdate?.fragments ?? [],
					request.payload?.items as unknown as DiffFile[]
				) === null)
		)
			return false;
		if (
			request.operation === 'completeFileUpdate' &&
			(this.fileUpdate?.fileID !== request.payload?.fileID ||
				this.fileUpdate?.fragments.length !== 1)
		)
			return false;
		if (
			request.operation === 'activateFile' &&
			!this.snapshot.files.some((file) => file.fileID === request.payload?.fileID)
		)
			return false;
		if (
			request.operation === 'beginDocument' &&
			this.lifecycle === 'active' &&
			request.requestID !== this.identity.requestID
		)
			this.retire(this.identity.requestID);
		this.identity = {
			requestID: request.requestID,
			paneID: request.paneID,
			documentID: request.documentID,
			generation: request.generation
		};
		this.requestSequence = request.sequence;
		switch (request.operation) {
			case 'beginDocument': {
				const metadata = request.payload?.documentMetadata as DocumentMetadata;
				const currentFileRail = this.snapshot.fileRail;
				this.retainsPresentation = false;
				this.preservedCollapseState = isPresentationRedelivery
					? captureCollapseState(this.snapshot.files)
					: new Map();
				this.pendingRedeliveryFiles = isPresentationRedelivery ? [] : null;
				if (!isPresentationRedelivery) this.model.clear();
				this.fileUpdate = null;
				this.snapshot.requestID = request.requestID;
				this.snapshot.documentID = metadata.documentID;
				this.snapshot.generation = metadata.generation;
				if (!isPresentationRedelivery) this.snapshot.files = [];
				const sameSource = this.snapshot.sourceKey === metadata.sourceKey;
				this.snapshot.sourceKey = metadata.sourceKey;
				this.updateCommentPresentation(metadata.changesPane ?? null, sameSource);
				this.snapshot.fileRail =
					isPresentationRedelivery &&
					metadata.changesPane !== undefined &&
					metadata.changesPane !== null &&
					metadata.changesPane.fileRail === undefined
						? currentFileRail
						: (metadata.changesPane?.fileRail ?? metadata.fileRail ?? null);
				if (!isPresentationRedelivery) {
					this.snapshot.restoreHints = null;
					this.snapshot.activatedFileID = null;
					this.snapshot.fileActivationRevision = 0;
					this.snapshot.renderRevision = 0;
				}
				this.resetRenderHandshake();
				this.lifecycle = 'active';
				this.applyOptions(metadata.options);
				if (!this.snapshot.stale) {
					this.snapshot.phase = 'receiving';
					this.snapshot.announcement = 'Receiving diff';
					this.emitProgress('receiving', 0, metadata.summary.filesChanged);
				}
				break;
			}
			case 'appendItems': {
				const files = request.payload?.items as DiffFile[];
				if (this.pendingRedeliveryFiles !== null) {
					this.pendingRedeliveryFiles = mergeDiffFiles(this.pendingRedeliveryFiles, files)!;
					if (this.snapshot.stale) this.emitStaleProgress();
					else {
						this.snapshot.phase = 'receiving';
						this.snapshot.announcement = 'Receiving refreshed diff';
						this.emitProgress('receiving', this.pendingRedeliveryFiles.length, null);
					}
					break;
				}
				this.model.append(files);
				const merged = mergeDiffFiles(this.snapshot.files, files) ?? [];
				this.snapshot.files = merged.map((file) => {
					const normalized = {
						...file,
						oldDisplayPath: file.oldDisplayPath ?? null,
						language: file.language ?? null,
						hunks: file.hunks ?? null,
						fallback: file.fallback ?? null
					};
					return {
						...normalized,
						collapsed: restoredCollapseState(this.preservedCollapseState, file),
						fallbackReason: this.fallbackReason(normalized),
						isRevalidating: false
					};
				});
				this.snapshot.renderRevision += 1;
				if (this.snapshot.stale) this.emitStaleProgress();
				else {
					this.snapshot.phase = 'rendering';
					this.snapshot.announcement = `Rendering ${this.snapshot.files.length} files`;
					this.emitProgress('rendering', this.snapshot.files.length, null);
				}
				break;
			}
			case 'completeDocument': {
				let expandedUnloadedFileIDs: string[] = [];
				if (this.pendingRedeliveryFiles !== null) {
					const files = this.pendingRedeliveryFiles;
					const presentedFiles = capturePresentedFiles(this.snapshot.files);
					const activatedFileID = this.snapshot.activatedFileID;
					this.snapshot.activatedFileID = null;
					this.model.clear();
					this.model.append(files);
					this.snapshot.files = files.map((file) => {
						const presentedFile = restoredPresentedFile(presentedFiles, file);
						if (presentedFile?.fileID === activatedFileID)
							this.snapshot.activatedFileID = file.fileID;
						const retainsExpandedContent =
							file.loadState === 'unloaded' &&
							presentedFile?.collapsed === false &&
							(presentedFile.hunks !== null || presentedFile.fallback !== null);
						const normalized = {
							...file,
							oldDisplayPath: file.oldDisplayPath ?? null,
							stats: retainsExpandedContent ? presentedFile.stats : file.stats,
							language: retainsExpandedContent ? presentedFile.language : (file.language ?? null),
							isBinary: retainsExpandedContent ? presentedFile.isBinary : file.isBinary,
							isGenerated: retainsExpandedContent ? presentedFile.isGenerated : file.isGenerated,
							sizeClass: retainsExpandedContent ? presentedFile.sizeClass : file.sizeClass,
							sizeReasons: retainsExpandedContent ? presentedFile.sizeReasons : file.sizeReasons,
							hunks: retainsExpandedContent ? presentedFile.hunks : (file.hunks ?? null),
							fallback: retainsExpandedContent ? presentedFile.fallback : (file.fallback ?? null)
						};
						return {
							...normalized,
							collapsed: presentedFile?.collapsed ?? true,
							fallbackReason: this.fallbackReason(normalized),
							isRevalidating: retainsExpandedContent
						};
					});
					expandedUnloadedFileIDs = this.snapshot.files
						.filter((file) => file.loadState === 'unloaded' && !file.collapsed)
						.map((file) => file.fileID);
					this.pendingRedeliveryFiles = null;
					this.reconcileCommentPresentation();
					this.snapshot.renderRevision += 1;
					if (!this.snapshot.stale) {
						this.snapshot.phase = 'rendering';
						this.snapshot.announcement = `Rendering ${this.snapshot.files.length} files`;
					}
				}
				this.completedDeliveryRevision = this.snapshot.renderRevision;
				this.preservedCollapseState.clear();
				if (this.snapshot.files.length === 0)
					this.committedRevision = this.completedDeliveryRevision;
				this.finishCurrentRender();
				if (expandedUnloadedFileIDs.length > 0) this.requestExpandedFileDiffs();
				break;
			}
			case 'updateChangesPane': {
				const changesPane = request.payload?.changesPane as unknown as ChangesPaneProjection;
				if (
					changesPane.requestID !== request.requestID ||
					changesPane.paneContentID !== request.paneID ||
					changesPane.documentID !== request.documentID ||
					changesPane.generation !== request.generation
				)
					return false;
				const becameReady =
					this.snapshot.changesPane?.phase !== 'ready' && changesPane.phase === 'ready';
				this.updateCommentPresentation(changesPane);
				if (becameReady) this.requestExpandedFileDiffs();
				if (changesPane.fileRail !== undefined)
					this.snapshot.fileRail = changesPane.fileRail ?? null;
				break;
			}
			case 'beginFileUpdate': {
				const fileID = request.payload?.fileID as string;
				if (!this.snapshot.files.some((file) => file.fileID === fileID)) return false;
				this.fileUpdate = { fileID, fragments: [] };
				break;
			}
			case 'appendFileUpdate':
				this.fileUpdate!.fragments = mergeDiffFiles(
					this.fileUpdate!.fragments,
					request.payload?.items as unknown as DiffFile[]
				)!;
				break;
			case 'completeFileUpdate': {
				const update = this.fileUpdate!;
				const index = this.snapshot.files.findIndex((file) => file.fileID === update.fileID);
				if (index < 0) return false;
				const current = this.snapshot.files[index];
				const replacement = update.fragments[0];
				if (current.isRevalidating && replacement.fallback?.type === 'unavailable') {
					current.loadState = null;
					this.snapshot.phase = 'degraded';
					this.snapshot.announcement = 'Diff refresh failed; showing previous content';
					this.fileUpdate = null;
					break;
				}
				const files = [...this.snapshot.files];
				files[index] = {
					...replacement,
					oldDisplayPath: replacement.oldDisplayPath ?? null,
					language: replacement.language ?? null,
					hunks: replacement.hunks ?? null,
					fallback: replacement.fallback ?? null,
					collapsed: current.collapsed,
					fallbackReason: this.fallbackReason(replacement),
					isRevalidating: false
				};
				this.model.clear();
				if (!this.model.append(files)) return false;
				this.snapshot.files = files;
				this.reconcileCommentPresentation();
				this.snapshot.renderRevision += 1;
				this.fileUpdate = null;
				break;
			}
			case 'activateFile': {
				const fileID = request.payload?.fileID as string;
				const file = this.snapshot.files.find((candidate) => candidate.fileID === fileID)!;
				const selectedPath = file.displayPath;
				this.snapshot.activatedFileID = fileID;
				this.snapshot.fileActivationRevision += 1;
				if (this.snapshot.fileRail)
					this.snapshot.fileRail = { ...this.snapshot.fileRail, selectedPath };
				if (this.snapshot.changesPane) {
					const fileRail = this.snapshot.changesPane.fileRail
						? { ...this.snapshot.changesPane.fileRail, selectedPath }
						: this.snapshot.changesPane.fileRail;
					this.snapshot.changesPane = {
						...this.snapshot.changesPane,
						selectedRelativeFile: selectedPath,
						fileRail
					};
				}
				if (file.loadState === 'unloaded') this.requestFileDiff(fileID);
				else file.collapsed = false;
				break;
			}
			case 'restoreHints':
				this.snapshot.restoreHints = request.payload?.restoreHints as unknown as DiffRestoreHints;
				this.model.restore(this.snapshot.restoreHints);
				break;
			case 'updateOptions':
				this.applyOptions(request.payload?.options as unknown as DiffRendererOptions);
				break;
			case 'cancelRequest':
				this.retire(this.identity.requestID);
				this.preservedCollapseState.clear();
				this.pendingRedeliveryFiles = null;
				this.retainsPresentation = false;
				this.fileUpdate = null;
				if (this.hasVisibleContent) {
					this.snapshot.phase = 'receiving';
					this.snapshot.announcement = 'Preparing refreshed diff';
				} else {
					this.model.clear();
					this.snapshot.files = [];
					this.snapshot.fileRail = null;
					this.snapshot.changesPane = null;
					this.snapshot.activatedFileID = null;
					this.snapshot.fileActivationRevision = 0;
					this.snapshot.phase = 'loading';
					this.snapshot.announcement = 'Loading diff';
				}
				this.lifecycle = 'cancelled';
				this.resetRenderHandshake();
				break;
			case 'release':
				this.model.clear();
				this.preservedCollapseState.clear();
				this.pendingRedeliveryFiles = null;
				this.hasPresentedDocument = false;
				this.retainsPresentation = false;
				this.fileUpdate = null;
				this.snapshot.requestID = null;
				this.snapshot.documentID = null;
				this.snapshot.files = [];
				this.snapshot.fileRail = null;
				this.snapshot.changesPane = null;
				this.snapshot.activatedFileID = null;
				this.snapshot.fileActivationRevision = 0;
				this.snapshot.phase = 'loading';
				this.snapshot.announcement = 'Loading diff';
				this.snapshot.stale = false;
				this.snapshot.capabilities = disabledCapabilities;
				this.snapshot.runtimeConfiguration = null;
				this.snapshot.renderRevision = 0;
				this.lifecycle = 'released';
				this.requestSequence = -1;
				this.retiredRequestGenerations.clear();
				this.resetRenderHandshake();
				break;
		}
		return true;
	}

	rendererDidCommit(commit: RendererCommitRevision) {
		if (!this.acceptsRenderCallback(commit)) return false;
		this.committedRevision = commit.revision;
		this.finishCurrentRender();
		return true;
	}

	rendererDidProgress(commit: RendererCommitRevision, completedItems: number) {
		if (!this.acceptsRenderCallback(commit) || !Number.isInteger(completedItems)) return false;
		this.emitProgress(
			'rendering',
			Math.min(Math.max(0, completedItems), this.snapshot.files.length),
			this.snapshot.files.length
		);
		return true;
	}

	markRenderFailed(message: string) {
		if (this.lifecycle !== 'active') return false;
		this.snapshot.phase = 'degraded';
		this.snapshot.announcement = `Highlighting failed: ${message}`;
		this.emitEvent('renderFailed', { failure: { code: 'workerFailed', message } });
		return true;
	}

	markFileRailDegraded() {
		if (this.lifecycle !== 'active') return false;
		this.emitEvent('renderProgress', {
			progress: { phase: 'degraded', completedItems: 0, totalItems: null },
			degradedCode: 'fileRailUnavailable'
		});
		return true;
	}

	expandAll() {
		for (const file of this.snapshot.files) file.collapsed = false;
	}

	collapseAll() {
		for (const file of this.snapshot.files) file.collapsed = true;
	}

	setFileCollapsed(fileID: string, collapsed: boolean) {
		const file = this.snapshot.files.find((candidate) => candidate.fileID === fileID);
		if (!file) return false;
		file.collapsed = collapsed;
		return true;
	}

	requestCommentChip(intent: unknown) {
		if (
			!parseIntent(intent) ||
			![
				'requestCommentChip',
				'updateCommentChip',
				'removeCommentChip',
				'setCommentEditorFocus'
			].includes(intent.type)
		)
			return false;
		return this.requestAction(intent);
	}

	requestAction(intent: DiffRendererIntent) {
		if (this.lifecycle !== 'active') return false;
		if (intent.type === 'setCommentEditorFocus') {
			this.emitEvent('actionRequested', { intent });
			return true;
		}
		if (
			intent.type === 'requestCommentChip' &&
			!validCommentSelection(intent.range, this.snapshot.files)
		)
			return false;
		if (intent.type === 'requestFileDiff') {
			const file = this.snapshot.files.find((candidate) => candidate.displayPath === intent.path);
			if (!file || this.snapshot.stale || file.loadState !== 'loading') return false;
			this.emitEvent('actionRequested', { intent });
			return true;
		}
		if (
			intent.type === 'refreshChangesPane' ||
			intent.type === 'retryChangesPane' ||
			intent.type === 'selectChangesPaneSourceMode' ||
			intent.type === 'setChangesPaneFileRailVisibility'
		) {
			const pane = this.snapshot.changesPane;
			if (!pane) return false;
			const permitted =
				intent.type === 'refreshChangesPane'
					? pane.capabilities.canRefresh
					: intent.type === 'retryChangesPane'
						? pane.capabilities.canRetry
						: intent.type === 'setChangesPaneFileRailVisibility'
							? pane.capabilities.canToggleFileRail
							: pane.capabilities.availableSourceModes.includes(intent.mode);
			if (!permitted) return false;
			if (intent.type === 'selectChangesPaneSourceMode')
				this.snapshot.changesPane = { ...pane, sourceMode: intent.mode };
			if (intent.type === 'setChangesPaneFileRailVisibility') {
				if (this.snapshot.fileRail)
					this.snapshot.fileRail = { ...this.snapshot.fileRail, isVisible: intent.isVisible };
				this.snapshot.changesPane = {
					...pane,
					fileRail: pane.fileRail
						? { ...pane.fileRail, isVisible: intent.isVisible }
						: pane.fileRail
				};
			}
			this.emitEvent('actionRequested', { intent: this.revisioned(intent) });
			return true;
		}
		const capability: keyof DiffRendererCapabilities =
			intent.type === 'navigate'
				? 'navigation'
				: intent.type === 'selectFile' || intent.type === 'changeFileRailFilter'
					? 'navigation'
					: intent.type === 'invokeFileAction'
						? 'fileAction'
						: intent.type === 'requestCommentChip' ||
							  intent.type === 'updateCommentChip' ||
							  intent.type === 'removeCommentChip'
							? 'commentChip'
							: intent.type;
		if (
			!this.snapshot.capabilities[capability] ||
			(this.snapshot.stale && ['fileAction', 'discardHunk', 'commentChip'].includes(capability))
		)
			return false;
		if (intent.type === 'selectFile' && this.snapshot.changesPane)
			this.snapshot.changesPane = {
				...this.snapshot.changesPane,
				selectedRelativeFile: intent.path
			};
		this.emitEvent('actionRequested', { intent: this.revisioned(intent) });
		return true;
	}

	private revisioned(intent: DiffRendererIntent): DiffRendererIntent {
		switch (intent.type) {
			case 'selectFile':
				return { ...intent, revision: ++this.interactionRevisions.selection };
			case 'changeFileRailFilter':
				return { ...intent, revision: ++this.interactionRevisions.filter };
			case 'selectChangesPaneSourceMode':
				return { ...intent, revision: ++this.interactionRevisions.sourceMode };
			case 'setChangesPaneFileRailVisibility':
				return { ...intent, revision: ++this.interactionRevisions.visibility };
			default:
				return intent;
		}
	}

	private requestExpandedFileDiffs() {
		const requestID = this.identity.requestID;
		setTimeout(() => {
			if (this.lifecycle !== 'active' || this.identity.requestID !== requestID) return;
			for (const file of this.snapshot.files)
				if (file.loadState === 'unloaded' && !file.collapsed) this.requestFileDiff(file.fileID);
		});
	}
	requestFileDiff(fileID: string) {
		if (this.snapshot.changesPane && this.snapshot.changesPane.phase !== 'ready') return false;
		const file = this.snapshot.files.find((candidate) => candidate.fileID === fileID);
		if (!file || file.loadState !== 'unloaded') return false;
		const wasCollapsed = file.collapsed;
		file.loadState = 'loading';
		file.collapsed = false;
		if (this.requestAction({ type: 'requestFileDiff', path: file.displayPath })) return true;
		file.loadState = 'unloaded';
		file.collapsed = wasCollapsed;
		file.isRevalidating = false;
		return false;
	}

	setSelection(selection: DiffSelectionAnchor | null) {
		if (this.lifecycle !== 'active') return false;
		this.emitEvent('selectionChanged', {
			selectionChange: selection ? { state: 'set', selection } : { state: 'cleared' }
		});
		return true;
	}

	setFocusedTarget(focusedTarget: DiffFocusedTargetAnchor | null) {
		if (this.lifecycle !== 'active') return false;
		this.emitEvent('focusedTargetChanged', {
			focusedTargetChange: focusedTarget ? { state: 'set', focusedTarget } : { state: 'cleared' }
		});
		return true;
	}

	restore(hints: DiffRestoreHints) {
		if (this.lifecycle !== 'active') return { focused: false, selected: false };
		const result = this.model.restore(hints);
		if (result.selected) this.setSelection(hints.selection);
		if (result.focused) this.setFocusedTarget(hints.focusedTarget);
		this.emitEvent('restoreHintsChanged', { restoreHints: hints });
		return result;
	}

	private fallbackReason(file: DiffFile) {
		if (file.fallback?.type === 'metadataOnly' || file.fallback?.type === 'unavailable')
			return file.fallback.reason;
		if (file.fallback?.type === 'boundedRawPatch')
			return file.fallback.isTruncated ? 'Showing bounded plain text' : 'Showing plain text';
		return file.sizeReasons.length > 0 ? file.sizeReasons.join(', ') : null;
	}

	private accepts(request: RendererRequest) {
		if (this.lifecycle === 'released') return false;
		if (request.operation === 'release' && this.lifecycle === 'cancelled')
			return (
				request.requestID === this.identity.requestID &&
				request.paneID === this.identity.paneID &&
				request.documentID === this.identity.documentID &&
				request.generation === this.identity.generation &&
				request.sequence > this.requestSequence
			);
		if (request.operation === 'beginDocument') {
			const metadata = request.payload?.documentMetadata as DocumentMetadata;
			if (metadata.documentID !== request.documentID || metadata.generation !== request.generation)
				return false;
			const retiredGeneration = this.retiredRequestGenerations.get(request.requestID);
			if (retiredGeneration !== undefined && request.generation <= retiredGeneration) return false;
			if (this.lifecycle === 'idle') return true;
			if (this.lifecycle === 'cancelled') return request.generation >= this.identity.generation;
			const currentIdentity =
				request.requestID === this.identity.requestID &&
				request.paneID === this.identity.paneID &&
				request.documentID === this.identity.documentID &&
				request.generation === this.identity.generation;
			if (currentIdentity) return request.sequence > this.requestSequence;
			return (
				request.requestID !== this.identity.requestID &&
				request.generation > this.identity.generation
			);
		}
		return (
			(this.lifecycle === 'active' ||
				(this.lifecycle === 'idle' && request.operation === 'cancelRequest')) &&
			request.requestID === this.identity.requestID &&
			request.paneID === this.identity.paneID &&
			request.documentID === this.identity.documentID &&
			request.generation === this.identity.generation &&
			request.sequence > this.requestSequence
		);
	}

	private retire(requestID: string) {
		const retiredGeneration = this.retiredRequestGenerations.get(requestID) ?? -1;
		this.retiredRequestGenerations.set(
			requestID,
			Math.max(retiredGeneration, this.identity.generation)
		);
		while (this.retiredRequestGenerations.size > 32) {
			const oldest = this.retiredRequestGenerations.keys().next().value;
			if (typeof oldest !== 'string') break;
			this.retiredRequestGenerations.delete(oldest);
		}
	}

	private applyOptions(options: DiffRendererOptions) {
		const wasStale = this.snapshot.stale;
		this.snapshot.capabilities = options.capabilities;
		this.snapshot.stale = options.contentState === 'stale';
		if (this.snapshot.stale) this.emitStaleProgress();
		else if (wasStale) {
			this.snapshot.phase = this.snapshot.files.length > 0 ? 'rendering' : 'receiving';
			this.snapshot.announcement =
				this.snapshot.files.length > 0
					? `Rendering ${this.snapshot.files.length} files`
					: 'Receiving diff';
		}
	}

	private emitStaleProgress() {
		this.snapshot.phase = 'degraded';
		this.snapshot.announcement = 'Stale content; stage and unstage actions are disabled';
		this.emitEvent('renderProgress', {
			progress: {
				phase: 'degraded',
				completedItems: this.snapshot.files.length,
				totalItems: this.snapshot.files.length
			},
			degradedCode: 'staleContent'
		});
	}

	private emitProgress(
		phase: RendererSnapshot['phase'],
		completedItems: number,
		totalItems: number | null
	) {
		this.emitEvent('renderProgress', { progress: { phase, completedItems, totalItems } });
	}

	private acceptsRenderCallback(commit: RendererCommitRevision) {
		return (
			this.lifecycle === 'active' &&
			commit.requestID === this.identity.requestID &&
			commit.documentID === this.identity.documentID &&
			commit.generation === this.identity.generation &&
			commit.revision === this.snapshot.renderRevision
		);
	}

	private resetRenderHandshake() {
		this.committedRevision = -1;
		this.completedDeliveryRevision = null;
		this.didEmitCompletion = false;
	}

	private finishCurrentRender() {
		if (
			this.didEmitCompletion ||
			this.completedDeliveryRevision === null ||
			this.committedRevision !== this.completedDeliveryRevision
		)
			return;
		if (this.snapshot.stale) this.emitStaleProgress();
		else {
			if (this.snapshot.phase !== 'degraded') {
				this.snapshot.phase = this.snapshot.files.some((file) => file.fallback !== null)
					? 'degraded'
					: 'ready';
				this.snapshot.announcement = `Ready: ${this.snapshot.files.length} files`;
			}
			this.emitProgress(
				this.snapshot.phase,
				this.snapshot.files.length,
				this.snapshot.files.length
			);
		}
		this.hasPresentedDocument = true;
		this.didEmitCompletion = true;
		this.emitEvent('renderCompleted');
	}

	private emitEvent(event: RendererEvent['event'], payload?: Record<string, unknown>) {
		this.emit({
			protocolVersion: 1,
			...this.identity,
			eventID: `renderer-${++this.eventSequence}`,
			event,
			...(payload ? { payload } : {})
		});
	}
}
