import { InteractionManager, type SelectedLineRange } from '@pierre/diffs';
import { describe, expect, it } from 'vitest';

import { fixtureLine, normalFixture } from './fixtures';
import { PierreRendererAdapter } from './pierre-adapter';
import type { DiffRendererIntent } from './renderer';

function fixture() {
	const host = document.createElement('div');
	host.tabIndex = 0;
	const pre = document.createElement('pre');
	pre.dataset.diffType = 'unified';
	const code = document.createElement('code');
	code.dataset.code = '';
	const gutter = document.createElement('div');
	const content = document.createElement('div');
	for (let line = 1; line <= 3; line++) {
		const number = document.createElement('div');
		const text = document.createElement('div');
		number.dataset.columnNumber = String(line);
		text.dataset.line = String(line);
		for (const node of [number, text]) {
			node.dataset.lineIndex = `${line - 1},${line - 1}`;
			node.dataset.lineType = 'change-addition';
		}
		gutter.append(number);
		content.append(text);
	}
	code.append(gutter, content);
	pre.append(code);
	const annotations = document.createElement('div');
	host.append(pre, annotations);
	document.body.append(host);
	let manager!: InteractionManager<'diff'>;
	let select: (range: SelectedLineRange | null) => void;
	const emitted: { type: string; payload: unknown }[] = [];
	const adapter = new PierreRendererAdapter({
		poolSize: 1,
		totalASTLRUCacheSize: 8,
		canComment: () => true,
		createPool: () => ({ terminate: () => undefined }),
		emit: (type, payload) => {
			emitted.push({ type, payload });
		},
		createView: (options) => {
			const context = { item: { id: 'normal-file', type: 'diff', fileDiff: {} } } as Parameters<
				NonNullable<typeof options.onGutterUtilityClick>
			>[1];
			select = (range) =>
				options.onSelectedLinesChange?.(range ? { id: 'normal-file', range } : null);
			manager = new InteractionManager('diff', {
				enableLineSelection: true,
				enableGutterUtility: true,
				controlledSelection: true,
				lineHoverHighlight: 'both',
				onLineSelected: select,
				onLineSelectionChange: select,
				onGutterUtilityClick: (range) => options.onGutterUtilityClick?.(range, context)
			});
			return {
				setup: () => undefined,
				addItems: () => undefined,
				setItems: () => undefined,
				scrollTo: () => undefined,
				setSelectedLines: (value) => manager.setSelection(value?.range ?? null, { notify: false }),
				cleanUp: () => manager.cleanUp(),
				setOptions: () => undefined,
				updateItem: (item) => {
					if (item.type !== 'diff') return false;
					annotations.replaceChildren(
						...(item.annotations ?? []).flatMap((annotation) => {
							const node = options.renderAnnotation?.(annotation, context);
							return node instanceof HTMLElement ? [node] : [];
						})
					);
					manager.setup(pre);
					return true;
				}
			};
		}
	});
	adapter.mount(host);
	const file = normalFixture();
	if (!file.hunks) throw Error('Missing fixture hunk');
	file.hunks[0].lines.push(fixtureLine('third-line', 'context', 'long third line', 3, 3));
	file.hunks[0].oldRange.count = 3;
	file.hunks[0].newRange.count = 3;
	adapter.append([file]);
	manager.setup(pre);
	const number = (line: number) => gutter.children[line - 1] as HTMLElement;
	const pointer = (target: Element, type: string) =>
		target.dispatchEvent(
			new PointerEvent(type, {
				bubbles: true,
				composed: true,
				cancelable: true,
				pointerId: 1,
				pointerType: 'mouse',
				button: 0
			})
		);
	const utilityLine = () => pre.querySelector('[data-gutter-utility-slot]')?.parentElement;
	const open = (start = 1, end = start) => {
		pointer(number(start), 'pointermove');
		expect(utilityLine()).toBe(number(start));
		const plus = pre.querySelector('[data-utility-button]');
		if (!plus) throw Error('Missing real Pierre plus button');
		pointer(plus, 'pointerdown');
		if (end !== start) pointer(number(end), 'pointermove');
		pointer(end === start ? plus : number(end), 'pointerup');
		expect(annotations.querySelector('textarea')).not.toBeNull();
	};
	const cancel = () => {
		const cancel = [...annotations.querySelectorAll('button')].find(
			(node) => node.textContent === 'Cancel'
		);
		if (!cancel) throw Error('Missing real comment Cancel button');
		cancel.click();
		expect(annotations.querySelector('textarea')).toBeNull();
	};
	return {
		manager,
		number,
		pointer,
		utilityLine,
		open,
		cancel,
		adapter,
		emitted,
		annotations,
		submit: () => {
			const input = annotations.querySelector('textarea');
			if (!input) throw Error('Missing editor');
			input.value = 'Review this';
			input.dispatchEvent(new Event('input'));
			const button = [...annotations.querySelectorAll('button')].find(
				(node) => node.textContent === 'Add comment'
			);
			if (!button) throw Error('Missing submit');
			button.click();
			const request = emitted.findLast(({ type }) => type === 'requestCommentChip')?.payload as
				DiffRendererIntent | undefined;
			if (request?.type !== 'requestCommentChip') throw Error('Missing mutation request');
			return request;
		},
		select: (range: SelectedLineRange | null) => select(range),
		cleanup: () => {
			adapter.release();
			host.remove();
		}
	};
}

describe('Pierre comment completion hover', () => {
	it('returns the plus to the hovered line after Cancel and clears native restoration selection', () => {
		const f = fixture();
		try {
			f.open();
			expect(f.manager.getSelection()).toEqual({ start: 1, end: 1, side: 'additions' });
			f.pointer(f.number(3), 'pointermove');
			expect(f.number(3).hasAttribute('data-hovered')).toBe(true);
			expect(f.utilityLine()).toBe(f.number(1));
			f.cancel();
			expect(f.manager.getSelection()).toBeNull();
			expect(f.adapter.selection).toBeNull();
			expect(f.emitted).toContainEqual({ type: 'selectionChanged', payload: null });
			expect(f.utilityLine()).toBe(f.number(3));
		} finally {
			f.cleanup();
		}
	});
	it.each(['additions', 'deletions'] as const)(
		'preserves a newer %s selection when the earlier editor is canceled',
		(side) => {
			const f = fixture();
			try {
				f.open();
				f.select({ start: 2, end: 2, side });
				const newer = f.adapter.selection;
				f.cancel();
				expect(f.adapter.selection).toEqual(newer);
				expect(f.manager.getSelection()).toEqual({ start: 2, end: 2, side });
				expect(f.emitted).not.toContainEqual({ type: 'selectionChanged', payload: null });
			} finally {
				f.cleanup();
			}
		}
	);
	it('retains selection on rejected submission and clears it once after accepted retry', () => {
		const f = fixture();
		try {
			f.open();
			const request = f.submit();
			f.adapter.setComments([], { mutationID: request.mutationID, succeeded: false });
			expect(f.manager.getSelection()).not.toBeNull();
			expect(f.annotations.querySelector('textarea')?.value).toBe('Review this');
			expect(f.emitted).not.toContainEqual({ type: 'selectionChanged', payload: null });
			const retry = f.submit();
			const saved = [
				{
					fileID: 'normal-file',
					side: 'new' as const,
					startLine: 1,
					endLine: 1,
					commentID: retry.commentID,
					commentText: retry.commentText
				}
			];
			f.adapter.setComments(saved, { mutationID: retry.mutationID, succeeded: true });
			f.adapter.setComments(saved, { mutationID: retry.mutationID, succeeded: true });
			expect(f.manager.getSelection()).toBeNull();
			expect(f.adapter.selection).toBeNull();
			expect(
				f.emitted.filter(({ type, payload }) => type === 'selectionChanged' && payload === null)
			).toHaveLength(1);
		} finally {
			f.cleanup();
		}
	});

	it('preserves selection when canceling an existing comment without a consumed range', () => {
		const f = fixture();
		try {
			f.adapter.setComments([
				{
					fileID: 'normal-file',
					side: 'new',
					startLine: 1,
					endLine: 1,
					commentID: 'saved',
					commentText: 'Existing'
				}
			]);
			f.select({ start: 1, end: 1, side: 'additions' });
			const selection = f.adapter.selection;
			f.annotations.querySelector('textarea')?.focus();
			const cancel = [...f.annotations.querySelectorAll('button')].find(
				(node) => node.textContent === 'Cancel'
			);
			if (!cancel) throw Error('Missing saved editor Cancel');
			cancel.click();
			expect(f.adapter.selection).toEqual(selection);
			expect(f.manager.getSelection()).not.toBeNull();
			expect(f.emitted).not.toContainEqual({ type: 'selectionChanged', payload: null });
		} finally {
			f.cleanup();
		}
	});
	it.each(['cancel', 'success'] as const)(
		'clears an upward 3-to-1 gutter drag after %s',
		(completion) => {
			const f = fixture();
			try {
				f.open(3, 1);
				expect(f.manager.getSelection()).toEqual({ start: 3, end: 1, side: 'additions' });
				expect(f.adapter.selection).toMatchObject({
					start: { lineID: 'third-line', offset: 0 },
					end: { lineID: 'added-line', offset: 3 }
				});
				if (completion === 'cancel') f.cancel();
				else {
					const request = f.submit();
					expect(request.range).toMatchObject({
						start: { lineID: 'added-line', offset: 0 },
						end: { lineID: 'third-line', offset: 15 }
					});
					f.adapter.setComments(
						[
							{
								fileID: 'normal-file',
								side: 'new',
								startLine: 1,
								endLine: 3,
								commentID: request.commentID,
								commentText: request.commentText
							}
						],
						{ mutationID: request.mutationID, succeeded: true }
					);
				}
				expect(f.manager.getSelection()).toBeNull();
				expect(f.adapter.selection).toBeNull();
				f.pointer(f.number(2), 'pointermove');
				expect(f.utilityLine()).toBe(f.number(2));
			} finally {
				f.cleanup();
			}
		}
	);
});
