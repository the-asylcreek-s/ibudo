import type { SelectedLineRange } from '@pierre/diffs';
import { describe, expect, it, vi } from 'vitest';

import { fixtureMetadata, fixtureRequest, normalFixture, rendererFixtures } from './fixtures';
import { PierreRendererAdapter, type PierreViewPort } from './pierre-adapter';
import {
	type DiffSelectionAnchor,
	RendererController,
	StrictRendererSchema,
	validCommentSelection
} from './renderer';

const range = (side: 'old' | 'new' = 'old'): DiffSelectionAnchor => ({
	start: {
		fileID: 'normal-file',
		lineID: side === 'old' ? 'deleted-line' : 'added-line',
		side,
		offset: 0
	},
	end: { fileID: 'normal-file', lineID: 'context-line', side, offset: 6 }
});
const intent = () => ({
	type: 'requestCommentChip' as const,
	mutationID: 'mutation-1',
	commentID: 'comment-1',
	range: range(),
	commentText: 'Review this'
});
const event = (intent: unknown) => ({
	protocolVersion: 1,
	requestID: 'request-1',
	paneID: 'pane-1',
	documentID: 'document-1',
	generation: 1,
	eventID: 'comment-event',
	event: 'actionRequested',
	payload: { intent }
});

describe('diff comment selection contract', () => {
	it('accepts side-specific ranges and rejects mixed, missing, unavailable and gapped content', () => {
		expect(validCommentSelection(range(), [normalFixture()])).toBe(true);
		expect(validCommentSelection(range('new'), [normalFixture()])).toBe(true);
		expect(
			validCommentSelection({ start: range().start, end: range('new').end }, [normalFixture()])
		).toBe(false);
		expect(
			validCommentSelection({ start: range().start, end: { ...range().end, fileID: 'other' } }, [
				normalFixture()
			])
		).toBe(false);
		expect(
			validCommentSelection({ start: range().end, end: range().start }, [normalFixture()])
		).toBe(false);
		expect(validCommentSelection(range('new'), [normalFixture({ status: 'deleted' })])).toBe(false);
		expect(validCommentSelection(range(), [normalFixture({ status: 'added' })])).toBe(false);
		for (const file of [
			rendererFixtures.binary,
			rendererFixtures.rawFallback,
			normalFixture({ loadState: 'unloaded' }),
			{ ...normalFixture(), isRevalidating: true }
		])
			expect(validCommentSelection(range(), [file])).toBe(false);
		const file = normalFixture();
		if (!file.hunks) throw new Error('Missing fixture hunk');
		file.hunks[0].lines[2].oldLineNumber = 8;
		expect(validCommentSelection(range(), [file])).toBe(false);
	});
	it('uses a strict comment mutation event schema', () => {
		const request = intent();
		expect(StrictRendererSchema.parseEvent(event(request)).ok).toBe(true);
		for (const invalid of [
			{ ...request, commentText: '  ' },
			{ ...request, path: '/injected' },
			{ type: 'requestCommentChip', fileID: 'normal-file', lineID: 'deleted-line', side: 'old' },
			{ ...request, range: { ...range(), start: { ...range().start, lineNumber: 9 } } },
			{ ...request, range: { ...range(), end: range('new').end } }
		])
			expect(StrictRendererSchema.parseEvent(event(invalid)).ok).toBe(false);
	});
	it('emits only the selected range and fails closed after stale/release', () => {
		const emitted: unknown[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		expect(
			controller.receive(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, 1)
			)
		).toBe(true);
		expect(controller.receive(fixtureRequest('appendItems', { items: [normalFixture()] }, 2))).toBe(
			true
		);
		expect(controller.requestCommentChip(intent())).toBe(true);
		expect(emitted.at(-1)).toMatchObject({
			event: 'actionRequested',
			payload: { intent: intent() }
		});
		controller.snapshot.stale = true;
		expect(controller.requestCommentChip(intent())).toBe(false);
		controller.snapshot.stale = false;
		controller.receive(fixtureRequest('release', undefined, 3));
		expect(controller.requestCommentChip(intent())).toBe(false);
	});
});

describe('Pierre gutter comment action', () => {
	it('opens inline range annotations and sends only after submission', () => {
		let gutter: ((range: SelectedLineRange) => void) | undefined;
		const emitted: unknown[] = [];
		const updateItem = vi.fn(() => true);
		const view: PierreViewPort = {
			setup: vi.fn(),
			addItems: vi.fn(),
			setItems: vi.fn(),
			scrollTo: vi.fn(),
			setSelectedLines: vi.fn(),
			cleanUp: vi.fn(),
			setOptions: vi.fn(),
			updateItem
		};
		const adapter = new PierreRendererAdapter({
			poolSize: 1,
			totalASTLRUCacheSize: 8,
			canComment: () => true,
			createPool: () => ({ terminate: vi.fn() }),
			createView: (options) => {
				const context = { item: { id: 'normal-file', type: 'diff', fileDiff: {} } } as Parameters<
					NonNullable<typeof options.onGutterUtilityClick>
				>[1];
				gutter = (range) => options.onGutterUtilityClick?.(range, context);
				return view;
			},
			emit: (type, payload) => {
				if (type === 'requestCommentChip') emitted.push(payload);
			}
		});
		adapter.mount(document.createElement('div'));
		adapter.append([normalFixture()]);
		gutter?.({ start: 2, end: 1, side: 'deletions' });
		expect(emitted).toEqual([]);
		expect(updateItem).toHaveBeenLastCalledWith(
			expect.objectContaining({
				annotations: [
					expect.objectContaining({
						side: 'deletions',
						lineNumber: 2,
						metadata: expect.objectContaining({ kind: 'comments' })
					})
				]
			})
		);
		adapter.setCommentScope('next-document:2');
		expect(updateItem).toHaveBeenLastCalledWith(
			expect.objectContaining({ annotations: undefined })
		);
		const count = updateItem.mock.calls.length;
		adapter.release();
		gutter?.({ start: 1, end: 1, side: 'deletions' });
		expect(updateItem).toHaveBeenCalledTimes(count);
	});
});

describe('comment mutation schemas', () => {
	it('accepts exact update, remove and focus intents and rejects unknown content', () => {
		for (const value of [
			{ type: 'updateCommentChip', mutationID: 'm', commentID: 'c', commentText: 'Revised' },
			{ type: 'removeCommentChip', mutationID: 'm', commentID: 'c' },
			{ type: 'setCommentEditorFocus', isFocused: false }
		]) {
			expect(StrictRendererSchema.parseEvent(event(value)).ok).toBe(true);
			expect(StrictRendererSchema.parseEvent(event({ ...value, path: '/tmp/injected' })).ok).toBe(
				false
			);
		}
		expect(
			StrictRendererSchema.parseEvent(
				event({ type: 'updateCommentChip', mutationID: 'm', commentID: 'c', commentText: '  ' })
			).ok
		).toBe(false);
	});
	it('allows editor blur through stale capability gating', () => {
		const emitted: unknown[] = [];
		const controller = new RendererController((event) => emitted.push(event));
		controller.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }, 1));
		controller.snapshot.stale = true;
		expect(controller.requestCommentChip({ type: 'setCommentEditorFocus', isFocused: false })).toBe(
			true
		);
		expect(emitted.at(-1)).toMatchObject({
			event: 'actionRequested',
			payload: { intent: { type: 'setCommentEditorFocus', isFocused: false } }
		});
	});
});
