import {
	CodeView,
	type CodeViewDiffItem,
	type CodeViewItem,
	type CodeViewOptions,
	type CodeViewScrollTarget,
	type FileDiffMetadata,
	type SelectedLineRange,
	parsePatchFiles
} from '@pierre/diffs';
import { WorkerPoolManager } from '@pierre/diffs/worker';
import pierreWorkerURL from '@pierre/diffs/worker/worker.js?worker&url';

import { type CommentAnnotation, DiffComments } from './diff-comments';
import { ibudoCodeViewOptions } from './pierre-theme';
import type { CommentMutationResult, DiffComment } from './renderer';
import {
	type DiffFile,
	type DiffFocusedTargetAnchor,
	type DiffRestoreHints,
	type DiffSelectionAnchor,
	mergeDiffFiles,
	validCommentSelection,
	validatesUniqueDiffIDs
} from './renderer';
import { sameRendererValue } from './renderer-equality';

type PierreFileAnnotation =
	| CommentAnnotation
	| {
			kind: 'loading' | 'fallback';
			message: string;
			content: string | null;
	  };

export type PierreCodeViewItem = CodeViewItem<PierreFileAnnotation>;

export interface PierreViewPort {
	setup(root: HTMLElement): void;
	addItems(items: readonly PierreCodeViewItem[]): void;
	updateItem?(item: PierreCodeViewItem): boolean;
	setItems(items: readonly PierreCodeViewItem[]): void;
	setOptions?(options: CodeViewOptions<PierreFileAnnotation>): void;
	scrollTo(target: CodeViewScrollTarget): void;
	setSelectedLines(
		selection: { id: string; range: SelectedLineRange } | null,
		options?: { notify?: boolean }
	): void;
	cleanUp(): void;
}

interface PoolPort {
	terminate(): void;
}

interface HighlightInstance {
	onHighlightSuccess(...arguments_: unknown[]): unknown;
	onHighlightError(error: unknown): unknown;
}

export type PierreRendererFile = DiffFile & {
	isRevalidating?: boolean;
};

type PierreFile = PierreRendererFile & {
	collapsed?: boolean;
	fallbackReason?: string | null;
};

const canRetainCollapsedItem = (current: PierreFile, next: PierreFile) =>
	current.fileID === next.fileID &&
	current.collapsed !== false &&
	next.collapsed !== false &&
	current.displayPath === next.displayPath &&
	current.status === next.status &&
	current.loadState === next.loadState &&
	current.stats.additions === next.stats.additions &&
	current.stats.deletions === next.stats.deletions;

const samePresentedFile = (current: PierreFile, next: PierreFile) => {
	if ((current.loadState && !current.isRevalidating) || (next.loadState && !next.isRevalidating))
		return false;
	const currentContent = { ...current };
	const nextContent = { ...next };
	delete currentContent.loadState;
	delete currentContent.isRevalidating;
	delete nextContent.loadState;
	delete nextContent.isRevalidating;
	return sameRendererValue(currentContent, nextContent);
};

export interface PoolConfiguration {
	workerFactory: () => Worker;
	poolSize: number;
	totalASTLRUCacheSize: number;
}

export interface PierreRendererAdapterOptions {
	poolSize: number;
	totalASTLRUCacheSize: number;
	canComment?: () => boolean;
	createPool?: (configuration: PoolConfiguration) => PoolPort;
	createView?: (options: CodeViewOptions<PierreFileAnnotation>, pool: PoolPort) => PierreViewPort;
	emit?: (
		type:
			| 'renderProgress'
			| 'renderFailed'
			| 'selectionChanged'
			| 'focusedTargetChanged'
			| 'fileCollapsedChanged'
			| 'requestFileDiff'
			| 'requestCommentChip'
			| 'updateCommentChip'
			| 'removeCommentChip'
			| 'setCommentEditorFocus',
		payload?: unknown
	) => boolean | void;
}

export interface PierreRendererPort {
	readonly selection: DiffSelectionAnchor | null;
	readonly fallback: { text: string; code: 'workerFailed'; phase: 'degraded' } | null;
	readonly findHasMore: boolean;
	mount(host: HTMLElement): void;
	setDiffStyle?(diffStyle: 'unified' | 'split'): void;
	setCommentEnabled?(enabled: boolean): void;
	setCommentScope?(scope: string): void;
	setComments?(comments: readonly DiffComment[], result?: CommentMutationResult | null): void;
	setOverflow?(overflow: 'scroll' | 'wrap'): void;
	append(files: readonly PierreRendererFile[]): boolean;
	update(files: readonly PierreRendererFile[]): boolean;
	replace(files: readonly PierreRendererFile[]): boolean;
	find(query: string): unknown[];
	findNext(): unknown;
	focusFile?(path: string): boolean;
	restore(hints: DiffRestoreHints): void;
	release(): void;
}

export interface IndexedNativeLine {
	fileID: string;
	hunkID: string;
	lineID: string;
	content: string;
	oldLineNumber: number | null;
	newLineNumber: number | null;
}

export interface IndexedNativeMatch extends IndexedNativeLine {
	offset: number;
	sourceIndex: number;
}

export interface PierreFindResults {
	results: IndexedNativeMatch[];
	hasMore: boolean;
}

export const MAX_RETAINED_FIND_RESULTS = 10_000;

const patchFor = (file: DiffFile) => {
	const oldPath = file.oldDisplayPath ?? file.displayPath;
	const lines = (file.hunks ?? []).flatMap((hunk) => [
		hunk.header,
		...hunk.lines.map(
			(line) =>
				`${line.kind === 'addition' ? '+' : line.kind === 'deletion' ? '-' : line.kind === 'noNewline' ? '\\' : ' '}${line.content}`
		)
	]);
	return [
		`diff --git a/${oldPath} b/${file.displayPath}`,
		`--- a/${oldPath}`,
		`+++ b/${file.displayPath}`,
		...lines
	].join('\n');
};

const createDiffFileHeader = (file: PierreFile, collapsed: boolean, onActivate: () => void) => {
	const isBlockingLoad = file.loadState === 'loading' && !file.isRevalidating;
	const header = document.createElement('button');
	header.type = 'button';
	header.className = 'diff-file-header';
	header.setAttribute(
		'aria-label',
		`${isBlockingLoad ? 'Loading' : collapsed ? 'Expand' : 'Collapse'} diff for ${file.displayPath}`
	);
	header.setAttribute('aria-expanded', String(!collapsed));
	header.disabled = isBlockingLoad;
	header.addEventListener('click', onActivate);

	const chevron = document.createElement('span');
	chevron.className = 'diff-file-chevron';
	chevron.setAttribute('aria-hidden', 'true');
	chevron.textContent = '›';

	const status = document.createElement('span');
	status.className = 'status-badge';
	if (file.status === 'added') status.classList.add('status-badge-added');
	if (file.status === 'deleted') status.classList.add('status-badge-deleted');
	status.textContent = file.status.slice(0, 1).toUpperCase();

	const path = document.createElement('strong');
	path.textContent = file.displayPath;

	const delta = document.createElement('span');
	delta.className = 'diff-file-delta';
	const additions = document.createElement('span');
	additions.className = 'summary-additions';
	additions.textContent = `+${file.stats.additions}`;
	const deletions = document.createElement('span');
	deletions.className = 'summary-deletions';
	deletions.textContent = `−${file.stats.deletions}`;
	delta.append(additions, deletions);

	header.append(chevron, status, path, delta);
	return header;
};

const createFileAnnotation = (annotation: Exclude<PierreFileAnnotation, CommentAnnotation>) => {
	const content = document.createElement('section');
	content.className = 'fallback-content';
	const message = document.createElement('p');
	message.textContent = annotation.message;
	content.append(message);
	if (annotation.content !== null) {
		const patch = document.createElement('pre');
		patch.textContent = annotation.content;
		content.append(patch);
	}
	return content;
};

const highlightErrorMessage = (error: unknown) => {
	if (error instanceof Error) return error.message;
	if (
		typeof error === 'object' &&
		error !== null &&
		'type' in error &&
		error.type === 'error' &&
		'error' in error &&
		typeof error.error === 'string'
	)
		return error.error;
	return 'Highlighting failed';
};

const contentRevision = (file: DiffFile) => {
	let digest = 2_166_136_261;
	const add = (value: string) => {
		for (const byte of new TextEncoder().encode(value)) {
			digest ^= byte;
			digest = Math.imul(digest, 16_777_619) >>> 0;
		}
		digest ^= 0xff;
		digest = Math.imul(digest, 16_777_619) >>> 0;
	};
	add(file.displayPath);
	add(file.oldDisplayPath ?? '');
	add(file.status);
	for (const hunk of file.hunks ?? []) {
		add(hunk.hunkID);
		add(hunk.header);
		for (const line of hunk.lines) {
			add(line.lineID);
			add(line.kind);
			add(String(line.oldLineNumber));
			add(String(line.newLineNumber));
			add(line.content);
		}
	}
	return digest.toString(16).padStart(8, '0');
};

const observeHighlightErrors = (
	pool: PoolPort,
	onError: (error: unknown) => void,
	onSuccess: () => void,
	isCurrent: () => boolean
): PoolPort => {
	const observedInstances = new WeakMap<object, object>();
	const observe = (instance: HighlightInstance) => {
		const existing = observedInstances.get(instance);
		if (existing) return existing;
		const observed = new Proxy(instance, {
			get(target, property, receiver) {
				if (property === 'onHighlightError')
					return (error: unknown) => {
						if (isCurrent()) onError(error);
					};
				const value = Reflect.get(target, property, receiver);
				if (property === 'onHighlightSuccess' && typeof value === 'function')
					return (...arguments_: unknown[]) => {
						if (isCurrent()) {
							const result = Reflect.apply(value, target, arguments_);
							onSuccess();
							return result;
						}
					};
				return value;
			}
		});
		observedInstances.set(instance, observed);
		return observed;
	};
	return new Proxy(pool, {
		get(target, property, receiver) {
			const value = Reflect.get(target, property, receiver);
			if (typeof value !== 'function') return value;
			if (property === 'highlightFileAST' || property === 'highlightDiffAST')
				return (instance: HighlightInstance, ...arguments_: unknown[]) =>
					Reflect.apply(value, target, [observe(instance), ...arguments_]);
			if (property === 'cleanUpTasks')
				return (instance: object) =>
					Reflect.apply(value, target, [observedInstances.get(instance) ?? instance]);
			return value.bind(target);
		}
	});
};

const changeType = (file: DiffFile): FileDiffMetadata['type'] => {
	switch (file.status) {
		case 'added':
			return 'new';
		case 'deleted':
			return 'deleted';
		case 'renamed':
			return file.stats.additions === 0 && file.stats.deletions === 0
				? 'rename-pure'
				: 'rename-changed';
		default:
			return 'change';
	}
};

const emptyFileDiff = (file: DiffFile): FileDiffMetadata => ({
	name: file.displayPath,
	prevName: file.oldDisplayPath ?? undefined,
	type: changeType(file),
	hunks: [],
	splitLineCount: 0,
	unifiedLineCount: 0,
	isPartial: true,
	deletionLines: [],
	additionLines: []
});

const annotationFor = (
	file: PierreFile
): Exclude<PierreFileAnnotation, CommentAnnotation> | null => {
	if (file.loadState === 'loading' && !file.isRevalidating)
		return { kind: 'loading', message: 'Loading diff…', content: null };
	const fallbackReason =
		file.fallbackReason ??
		(file.fallback?.type === 'metadataOnly' || file.fallback?.type === 'unavailable'
			? file.fallback.reason
			: file.fallback?.type === 'boundedRawPatch'
				? file.fallback.isTruncated
					? 'Showing bounded plain text'
					: 'Showing plain text'
				: file.sizeReasons.join(', '));
	if (!fallbackReason) return null;
	return {
		kind: 'fallback',
		message: fallbackReason,
		content: file.fallback?.type === 'boundedRawPatch' ? file.fallback.content : null
	};
};

const itemFor = (file: PierreFile, version: number): CodeViewDiffItem<PierreFileAnnotation> => {
	const parsed = file.hunks === null ? null : parsePatchFiles(patchFor(file))[0]?.files[0];
	const annotation = annotationFor(file);
	return {
		id: file.fileID,
		type: 'diff',
		fileDiff: {
			...(parsed ?? emptyFileDiff(file)),
			cacheKey: `${file.fileID}:${contentRevision(file)}`
		},
		annotations: annotation
			? [{ side: 'additions', lineNumber: 0, metadata: annotation }]
			: undefined,
		collapsed: file.collapsed ?? true,
		version
	};
};

export class PierreNativeSourceIndex {
	private files = new Map<string, DiffFile>();
	private lines: IndexedNativeLine[] = [];

	append(files: readonly PierreRendererFile[]) {
		const merged = mergeDiffFiles([...this.files.values()], files);
		if (!merged) return false;
		this.files = new Map(merged.map((file) => [file.fileID, file]));
		this.lines = [];
		for (const file of merged) {
			for (const hunk of file.hunks ?? [])
				for (const line of hunk.lines)
					this.lines.push({ ...line, fileID: file.fileID, hunkID: hunk.hunkID });
		}
		return true;
	}

	clear() {
		this.files.clear();
		this.lines = [];
	}

	find(query: string): PierreFindResults {
		if (!query) return { results: [], hasMore: false };
		const needle = query.toLocaleLowerCase();
		const results: IndexedNativeMatch[] = [];
		for (const [sourceIndex, line] of this.lines.entries()) {
			const content = line.content.toLocaleLowerCase();
			for (
				let offset = content.indexOf(needle);
				offset >= 0;
				offset = content.indexOf(needle, offset + needle.length)
			) {
				if (results.length === MAX_RETAINED_FIND_RESULTS) return { results, hasMore: true };
				results.push({ ...line, offset, sourceIndex });
			}
		}
		return { results, hasMore: false };
	}

	next(query: string, after: IndexedNativeMatch | null): IndexedNativeMatch | null {
		if (!query || this.lines.length === 0) return null;
		const needle = query.toLocaleLowerCase();
		const matchInLine = (sourceIndex: number, start: number, maximum = Infinity) => {
			const line = this.lines[sourceIndex];
			const offset = line.content.toLocaleLowerCase().indexOf(needle, start);
			return offset >= 0 && offset <= maximum ? { ...line, offset, sourceIndex } : null;
		};
		if (!after) {
			for (let sourceIndex = 0; sourceIndex < this.lines.length; sourceIndex += 1) {
				const match = matchInLine(sourceIndex, 0);
				if (match) return match;
			}
			return null;
		}
		const sameLineMatch = matchInLine(after.sourceIndex, after.offset + needle.length);
		if (sameLineMatch) return sameLineMatch;
		for (
			let sourceIndex = after.sourceIndex + 1;
			sourceIndex < this.lines.length;
			sourceIndex += 1
		) {
			const match = matchInLine(sourceIndex, 0);
			if (match) return match;
		}
		for (let sourceIndex = 0; sourceIndex < after.sourceIndex; sourceIndex += 1) {
			const match = matchInLine(sourceIndex, 0);
			if (match) return match;
		}
		return matchInLine(after.sourceIndex, 0, after.offset);
	}

	line(fileID: string, lineNumber: number, side: 'additions' | 'deletions') {
		return this.lines.find(
			(line) =>
				line.fileID === fileID &&
				(side === 'additions'
					? line.newLineNumber === lineNumber
					: line.oldLineNumber === lineNumber)
		);
	}

	nativeSelection(fileID: string, range: SelectedLineRange): DiffSelectionAnchor | null {
		const startSide = range.side ?? 'additions';
		const endSide = range.endSide ?? startSide;
		const start = this.line(fileID, range.start, startSide);
		const end = this.line(fileID, range.end, endSide);
		if (!start || !end) return null;
		return {
			start: {
				fileID,
				lineID: start.lineID,
				side: startSide === 'additions' ? 'new' : 'old',
				offset: 0
			},
			end: {
				fileID,
				lineID: end.lineID,
				side: endSide === 'additions' ? 'new' : 'old',
				offset: end.content.length
			}
		};
	}

	focusedTarget(fileID: string, lineNumber: number, side: 'additions' | 'deletions') {
		const line = this.line(fileID, lineNumber, side);
		return line ? { fileID, hunkID: line.hunkID, lineID: line.lineID } : null;
	}

	lineByID(fileID: string, lineID: string) {
		return this.lines.find((line) => line.fileID === fileID && line.lineID === lineID);
	}
}

export class PierreRendererAdapter {
	readonly index = new PierreNativeSourceIndex();
	selection: DiffSelectionAnchor | null = null;
	fallback: { text: string; code: 'workerFailed'; phase: 'degraded' } | null = null;
	findHasMore = false;
	private view: PierreViewPort | null = null;
	private pool: PoolPort | null = null;
	private host: HTMLElement | null = null;
	private files: PierreFile[] = [];
	private findResults: IndexedNativeMatch[] = [];
	private findQuery = '';
	private findCursor: IndexedNativeMatch | null = null;
	private epoch = 0;
	private active = false;
	private highlightCompleted = 0;
	private itemVersions = new Map<string, number>();
	private itemAnnotations = new Map<
		string,
		CodeViewDiffItem<PierreFileAnnotation>['annotations']
	>();
	private codeViewOptions: CodeViewOptions<PierreFileAnnotation> | null = null;

	private commentScope: string | null = null;
	setCommentScope(scope: string) {
		if (this.commentScope === scope) return;
		this.commentScope = scope;
		this.itemAnnotations.clear();
		this.comments.clear();
	}
	private readonly comments = new DiffComments(
		(ids) => {
			for (const file of this.files)
				if (ids.has(file.fileID)) this.view?.updateItem?.(this.item(file));
		},
		(intent) =>
			this.options.emit?.(
				intent.type as
					| 'requestCommentChip'
					| 'updateCommentChip'
					| 'removeCommentChip'
					| 'setCommentEditorFocus',
				intent
			),
		(consumedRange) => {
			if (
				consumedRange &&
				this.selection &&
				(['start', 'end'] as const).every((endpoint) => {
					const current = this.selection?.[endpoint];
					const consumed = consumedRange[endpoint];
					return (
						current?.fileID === consumed.fileID &&
						current.lineID === consumed.lineID &&
						current.side === consumed.side &&
						current.offset === consumed.offset
					);
				})
			) {
				this.view?.setSelectedLines(null, { notify: false });
				this.selection = null;
				this.options.emit?.('selectionChanged', null);
			}
			const root = this.host?.querySelector<HTMLElement>('[tabindex]') ?? this.host;
			if (root) {
				root.tabIndex = 0;
				root.focus({ preventScroll: true });
			}
		}
	);
	constructor(private readonly options: PierreRendererAdapterOptions) {}
	setComments(comments: readonly DiffComment[], result?: CommentMutationResult | null) {
		this.comments.sync(comments, result);
	}
	private item(file: PierreFile) {
		const item = itemFor(file, this.nextItemVersion(file.fileID));
		const annotations = [...(item.annotations ?? []), ...this.comments.annotations(file.fileID)];
		const next = annotations.length ? annotations : undefined;
		const previous = this.itemAnnotations.get(file.fileID);
		// Pierre clears measured wrapped-line heights when annotation identity changes.
		item.annotations = sameRendererValue(previous, next) ? previous : next;
		this.itemAnnotations.set(file.fileID, item.annotations);
		return item;
	}

	mount(host: HTMLElement) {
		this.host = host;
		this.start();
	}

	append(files: readonly DiffFile[]) {
		if (!this.active) return false;
		if (!validatesUniqueDiffIDs(this.files, files)) return false;
		this.files.push(...files);
		this.index.append(files);
		const items = files.map((file) => this.item(file));
		try {
			this.view?.addItems(items);
			this.options.emit?.('renderProgress', { completedItems: this.files.length });
			return true;
		} catch (error) {
			this.fail(error);
			return false;
		}
	}

	update(files: readonly PierreRendererFile[]) {
		if (
			!this.active ||
			files.length < this.files.length ||
			!validatesUniqueDiffIDs([], files) ||
			this.files.some((file, index) => files[index]?.fileID !== file.fileID)
		)
			return false;
		const previousFiles = this.files;
		const cursor = this.findCursor;
		this.files = structuredClone(files) as PierreFile[];
		this.index.clear();
		this.index.append(this.files);
		if (this.findQuery) {
			const matches = this.index.find(this.findQuery);
			this.findResults = matches.results;
			this.findHasMore = matches.hasMore;
			this.findCursor = cursor
				? (matches.results.find(
						(match) =>
							match.fileID === cursor.fileID &&
							match.lineID === cursor.lineID &&
							match.offset === cursor.offset
					) ?? null)
				: null;
		}
		try {
			for (const [index, file] of this.files.entries()) {
				const previousFile = previousFiles[index];
				if (!previousFile) continue;
				if (sameRendererValue(file, previousFile)) continue;
				if (canRetainCollapsedItem(previousFile, file) || samePresentedFile(previousFile, file))
					continue;
				const item = this.item(file);
				if (this.view?.updateItem?.(item) !== true) return false;
			}
			const additions = this.files.slice(previousFiles.length).map((file) => this.item(file));
			if (additions.length > 0) this.view?.addItems(additions);
			this.options.emit?.('renderProgress', { completedItems: this.files.length });
			return true;
		} catch (error) {
			this.fail(error);
			return false;
		}
	}

	replace(files: readonly PierreRendererFile[]) {
		if (!this.active || !validatesUniqueDiffIDs([], files)) return false;
		this.files = structuredClone(files) as PierreFile[];
		this.itemVersions.clear();
		this.itemAnnotations.clear();
		this.index.clear();
		this.index.append(this.files);
		this.selection = null;
		this.findResults = [];
		this.findQuery = '';
		this.findCursor = null;
		this.findHasMore = false;
		const items = this.files.map((file) => this.item(file));
		try {
			this.view?.setItems(items);
			this.options.emit?.('renderProgress', { completedItems: this.files.length });
			return true;
		} catch (error) {
			this.fail(error);
			return false;
		}
	}

	setOverflow(overflow: 'scroll' | 'wrap') {
		if (
			!this.active ||
			!this.view ||
			!this.codeViewOptions ||
			(this.codeViewOptions.overflow ?? 'scroll') === overflow
		)
			return;
		this.codeViewOptions = { ...this.codeViewOptions, overflow };
		this.view.setOptions?.(this.codeViewOptions);
	}

	setDiffStyle(diffStyle: 'unified' | 'split') {
		if (
			!this.active ||
			!this.view ||
			!this.codeViewOptions ||
			(this.codeViewOptions.diffStyle ?? 'unified') === diffStyle
		)
			return;
		this.codeViewOptions = { ...this.codeViewOptions, diffStyle };
		this.view.setOptions?.(this.codeViewOptions);
	}

	focus(target: {
		fileID: string;
		lineNumber: number;
		side: 'additions' | 'deletions';
	}): DiffFocusedTargetAnchor | null {
		const focused = this.index.focusedTarget(target.fileID, target.lineNumber, target.side);
		if (focused) this.options.emit?.('focusedTargetChanged', focused);
		return focused;
	}

	find(query: string) {
		const matches = this.index.find(query);
		this.findResults = matches.results;
		this.findHasMore = matches.hasMore;
		this.findQuery = query;
		this.findCursor = null;
		return this.findResults;
	}

	findNext() {
		const result = this.index.next(this.findQuery, this.findCursor);
		if (!result) return null;
		this.findCursor = result;
		const side = result.newLineNumber !== null ? 'additions' : 'deletions';
		const lineNumber = result.newLineNumber ?? result.oldLineNumber;
		if (lineNumber !== null) {
			this.view?.scrollTo({ type: 'line', id: result.fileID, lineNumber, side, align: 'center' });
			this.focus({ fileID: result.fileID, lineNumber, side });
		}
		return result;
	}

	focusFile(path: string) {
		if (!this.active || !this.view) return false;
		const file = this.files.find((candidate) => candidate.displayPath === path);
		if (!file) return false;
		try {
			this.view.scrollTo({ type: 'item', id: file.fileID, align: 'start' });
			return true;
		} catch {
			return false;
		}
	}

	private setFileCollapsed(fileID: string, collapsed: boolean) {
		const fileIndex = this.files.findIndex((file) => file.fileID === fileID);
		if (fileIndex < 0) return false;
		const file = { ...this.files[fileIndex], collapsed };
		const item = this.item(file);
		if (this.view?.updateItem?.(item) !== true) return false;
		this.files[fileIndex] = file;
		return true;
	}

	private activateFileHeader(fileID: string) {
		const file = this.files.find((candidate) => candidate.fileID === fileID);
		if (!file || (file.loadState === 'loading' && !file.isRevalidating)) return;
		if (file.loadState === 'unloaded') {
			this.options.emit?.('requestFileDiff', { fileID });
			return;
		}
		const collapsed = !(file.collapsed ?? true);
		if (!this.setFileCollapsed(fileID, collapsed)) return;
		this.options.emit?.('fileCollapsedChanged', { fileID, collapsed });
	}

	private nextItemVersion(fileID: string) {
		const version = (this.itemVersions.get(fileID) ?? 0) + 1;
		this.itemVersions.set(fileID, version);
		return version;
	}

	restore(hints: DiffRestoreHints) {
		if (hints.selection) {
			const start = this.index.lineByID(hints.selection.start.fileID, hints.selection.start.lineID);
			const end = this.index.lineByID(hints.selection.end.fileID, hints.selection.end.lineID);
			if (start && end) {
				const startSide = hints.selection.start.side === 'new' ? 'additions' : 'deletions';
				const endSide = hints.selection.end.side === 'new' ? 'additions' : 'deletions';
				const startNumber = startSide === 'additions' ? start.newLineNumber : start.oldLineNumber;
				const endNumber = endSide === 'additions' ? end.newLineNumber : end.oldLineNumber;
				if (startNumber !== null && endNumber !== null)
					this.view?.setSelectedLines({
						id: start.fileID,
						range: { start: startNumber, side: startSide, end: endNumber, endSide }
					});
			}
		}
		if (hints.focusedTarget?.lineID) {
			const line = this.index.lineByID(hints.focusedTarget.fileID, hints.focusedTarget.lineID);
			const lineNumber = line?.newLineNumber ?? line?.oldLineNumber;
			if (line && lineNumber !== null && lineNumber !== undefined)
				this.view?.scrollTo({
					type: 'line',
					id: line.fileID,
					lineNumber,
					side: line.newLineNumber !== null ? 'additions' : 'deletions',
					align: 'center'
				});
		}
	}

	fail(error: unknown) {
		if (!this.active) return;
		const message = highlightErrorMessage(error);
		this.fallback = {
			text: `${message}\n${this.files.map(patchFor).join('\n').slice(0, 65_536)}`,
			code: 'workerFailed',
			phase: 'degraded'
		};
		this.options.emit?.('renderFailed', { code: 'workerFailed', message });
		this.stop();
	}

	release() {
		this.stop();
		this.comments.clear();
		this.files = [];
		this.itemVersions.clear();
		this.itemAnnotations.clear();
		this.index.clear();
		this.findResults = [];
		this.findQuery = '';
		this.findCursor = null;
		this.findHasMore = false;
	}

	setCommentEnabled(enabled: boolean) {
		if (!this.codeViewOptions || !this.view?.setOptions) return;
		this.codeViewOptions = { ...this.codeViewOptions, enableGutterUtility: enabled };
		this.view.setOptions(this.codeViewOptions);
	}

	private start() {
		if (!this.host) return;
		const epoch = ++this.epoch;
		this.active = true;
		this.highlightCompleted = 0;
		this.fallback = null;
		try {
			const configuration: PoolConfiguration = {
				workerFactory: () => {
					const worker = new Worker(pierreWorkerURL, { type: 'module' });
					const rejectWorker = (event: ErrorEvent | MessageEvent) => {
						if (this.active && epoch === this.epoch)
							this.fail(event instanceof ErrorEvent ? (event.error ?? event.message) : event.data);
					};
					worker.addEventListener('error', rejectWorker);
					worker.addEventListener('messageerror', rejectWorker);
					return worker;
				},
				poolSize: this.options.poolSize,
				totalASTLRUCacheSize: this.options.totalASTLRUCacheSize
			};
			const pool =
				this.options.createPool?.(configuration) ?? new WorkerPoolManager(configuration, {});
			this.pool = observeHighlightErrors(
				pool,
				(error) => this.fail(error),
				() => {
					this.highlightCompleted = Math.min(this.highlightCompleted + 1, this.files.length);
					this.options.emit?.('renderProgress', {
						phase: 'rendering',
						completedItems: this.highlightCompleted
					});
				},
				() => this.active && epoch === this.epoch
			);
			const codeViewOptions: CodeViewOptions<PierreFileAnnotation> = {
				...ibudoCodeViewOptions,
				disableErrorHandling: true,
				enableLineSelection: true,
				enableGutterUtility: this.options.canComment?.() ?? false,
				onGutterUtilityClick: (range, context) => {
					if (!this.active || epoch !== this.epoch || !this.options.canComment?.()) return;
					const file = this.files.find((file) => file.fileID === context.item.id);
					const normalized =
						range.start <= range.end
							? range
							: {
									start: range.end,
									end: range.start,
									side: range.endSide ?? range.side,
									endSide: range.side
								};
					const selection = this.index.nativeSelection(context.item.id, normalized);
					if (
						!file ||
						file.isRevalidating ||
						!selection ||
						!validCommentSelection(selection, this.files)
					)
						return;
					this.comments.open(
						{
							fileID: file.fileID,
							side: selection.start.side,
							startLine: normalized.start,
							endLine: normalized.end
						},
						selection,
						this.index.nativeSelection(context.item.id, range) ?? selection
					);
				},
				controlledSelection: true,
				renderCustomHeader: (_fileDiff, context) => {
					const file = this.files.find((candidate) => candidate.fileID === context.item.id);
					if (!file) return null;
					const collapsed = context.item.collapsed === true;
					return createDiffFileHeader(file, collapsed, () => {
						if (!this.active || epoch !== this.epoch) return;
						this.activateFileHeader(file.fileID);
					});
				},
				onPostRender: () => this.comments.didRender(),
				renderAnnotation: (annotation) =>
					annotation.metadata?.kind === 'comments'
						? this.comments.render(annotation.metadata.key)
						: annotation.metadata
							? createFileAnnotation(annotation.metadata)
							: undefined,
				onSelectedLinesChange: (value) => {
					if (!this.active || epoch !== this.epoch) return;
					this.view?.setSelectedLines(value, { notify: false });
					this.selection = value ? this.index.nativeSelection(value.id, value.range) : null;
					this.options.emit?.('selectionChanged', this.selection);
				},
				onLineClick: (props, context) => {
					if (!this.active || epoch !== this.epoch || props.type !== 'diff-line') return;
					this.focus({
						fileID: context.item.id,
						lineNumber: props.lineNumber,
						side: props.annotationSide
					});
				}
			};
			this.codeViewOptions = codeViewOptions;
			this.view =
				this.options.createView?.(codeViewOptions, this.pool) ??
				new CodeView(codeViewOptions, this.pool as WorkerPoolManager);
			this.view.setup(this.host);
		} catch (error) {
			this.fail(error);
		}
	}

	private stop() {
		this.active = false;
		this.epoch += 1;
		this.view?.cleanUp();
		this.pool?.terminate();
		this.view = null;
		this.pool = null;
		this.codeViewOptions = null;
	}
}
