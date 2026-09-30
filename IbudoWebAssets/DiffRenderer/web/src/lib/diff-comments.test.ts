import { describe, expect, it, vi } from 'vitest';

import { DiffComments } from './diff-comments';
import type { DiffComment, DiffRendererIntent, DiffSelectionAnchor } from './renderer';

const range: DiffSelectionAnchor = {
	start: { fileID: 'f', lineID: 'a', side: 'new', offset: 0 },
	end: { fileID: 'f', lineID: 'b', side: 'new', offset: 4 }
};
const anchor = { fileID: 'f', side: 'new' as const, startLine: 2, endLine: 4 };
const saved: DiffComment = { ...anchor, commentID: 'saved', commentText: 'Existing' };
const setup = () => {
	const emitted: DiffRendererIntent[] = [];
	const changed = vi.fn();
	const comments = new DiffComments(changed, (intent) => {
		emitted.push(intent);
	});
	return { comments, emitted, changed };
};
const button = (node: HTMLElement, text: string) => {
	const found = [...node.querySelectorAll('button')].find((button) => button.textContent === text);
	if (!found) throw Error(text);
	return found;
};
const write = (node: HTMLElement, value: string) => {
	const input = node.querySelector('textarea');
	if (!input) throw Error('Missing editor');
	input.value = value;
	input.dispatchEvent(new Event('input'));
	return input;
};

const startEdit = (node: HTMLElement) => {
	if (!node.isConnected) document.body.append(node);
	const input = node.querySelector('textarea');
	if (!input) throw Error('Missing saved input');
	input.focus();
};

describe('inline diff comments', () => {
	it('does not redraw unchanged comments when native property order changes', () => {
		const { comments, changed } = setup();
		comments.sync([saved]);
		changed.mockClear();
		comments.sync([
			{
				commentText: saved.commentText,
				endLine: saved.endLine,
				startLine: saved.startLine,
				side: saved.side,
				fileID: saved.fileID,
				commentID: saved.commentID
			}
		]);
		expect(changed).not.toHaveBeenCalled();
	});
	it('waits for native ack, keeps rejected text, then projects a saved anchored card', () => {
		const { comments, emitted } = setup();
		comments.open(anchor, range);
		const node = comments.render('f:new:4');
		expect(node.textContent).toContain('new:L2-L4');
		expect(emitted).toEqual([]);
		write(node, 'Review this');
		button(node, 'Add comment').click();
		const request = emitted.at(-1);
		if (request?.type !== 'requestCommentChip') throw Error('Missing create');
		expect(request.range).toEqual(range);
		expect(node.querySelector('textarea')?.disabled).toBe(true);
		comments.sync([], { mutationID: request.mutationID, succeeded: false });
		expect(node.querySelector('textarea')?.value).toBe('Review this');
		expect(node.querySelector('[role=alert]')).not.toBeNull();
		button(node, 'Add comment').click();
		const retry = emitted.at(-1);
		if (retry?.type !== 'requestCommentChip') throw Error('Missing retry');
		comments.sync([{ ...anchor, commentID: retry.commentID, commentText: retry.commentText }], {
			mutationID: retry.mutationID,
			succeeded: true
		});
		expect(node.querySelector('textarea')?.readOnly).toBe(true);
		expect(node.querySelector('textarea')?.value).toBe('Review this');
		expect(comments.annotations('f')).toHaveLength(1);
	});
	it('groups multiple cards at a line and edits/deletes by identity without optimistic removal', () => {
		const { comments, emitted } = setup();
		comments.sync([saved, { ...saved, commentID: 'second', commentText: 'Second', startLine: 4 }]);
		const node = comments.render('f:new:4');
		expect(node.querySelectorAll('article')).toHaveLength(2);
		expect(comments.annotations('f')).toHaveLength(1);
		startEdit(node);
		write(node, 'Updated');
		button(node, 'Save comment').click();
		const update = emitted.at(-1);
		if (update?.type !== 'updateCommentChip') throw Error('Missing update');
		expect(update.commentID).toBe('saved');
		comments.sync([{ ...saved, commentText: 'Updated' }], {
			mutationID: update.mutationID,
			succeeded: true
		});
		button(node, 'Delete').click();
		const remove = emitted.at(-1);
		if (remove?.type !== 'removeCommentChip') throw Error('Missing delete');
		expect(node.querySelector('textarea')?.value).toBe('Updated');
		comments.sync([], { mutationID: remove.mutationID, succeeded: true });
		expect(comments.annotations('f')).toEqual([]);
	});
	it('retains draft DOM, text, caret and focus through projection updates and remounts', () => {
		const { comments } = setup();
		comments.open(anchor, range);
		const node = comments.render('f:new:4');
		document.body.append(node);
		const input = write(node, 'Draft text');
		input.focus();
		input.setSelectionRange(3, 5);
		comments.sync([{ ...saved, fileID: 'other' }]);
		expect(node.querySelector('textarea')).toBe(input);
		expect(input.value).toBe('Draft text');
		expect(document.activeElement).toBe(input);
		expect(input.selectionStart).toBe(3);
		node.remove();
		expect(comments.render('f:new:4')).toBe(node);
		expect(node.querySelector('textarea')?.value).toBe('Draft text');
		comments.clear();
		expect(comments.annotations('f')).toEqual([]);
	});
	it.each([{}, { metaKey: true }, { ctrlKey: true }])(
		'supports keyboard submit/cancel without stealing IME composition (%j)',
		(modifiers) => {
			const { comments, emitted } = setup();
			comments.open(anchor, range);
			const node = comments.render('f:new:4');
			const input = write(node, 'Draft');
			input.dispatchEvent(
				new KeyboardEvent('keydown', {
					key: 'Enter',
					...modifiers,
					isComposing: true,
					bubbles: true
				})
			);
			expect(emitted).toEqual([]);
			input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', isComposing: true }));
			expect(node.querySelector('textarea')).toBe(input);
			const newline = new KeyboardEvent('keydown', {
				key: 'Enter',
				shiftKey: true,
				cancelable: true
			});
			input.dispatchEvent(newline);
			expect(newline.defaultPrevented).toBe(false);
			expect(emitted).toEqual([]);
			input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', ...modifiers }));
			expect(emitted.at(-1)?.type).toBe('requestCommentChip');
			const another = setup();
			another.comments.open(anchor, range);
			const other = another.comments.render('f:new:4');
			other
				.querySelector('textarea')
				?.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape' }));
			expect(another.comments.annotations('f')).toEqual([]);
		}
	);
});

describe('comment projection lifecycle', () => {
	it('clears mounted content and invalidates captured actions when scope ends', () => {
		const { comments, emitted, changed } = setup();
		comments.open(anchor, range);
		const node = comments.render('f:new:4');
		write(node, 'Old draft');
		const add = button(node, 'Add comment');
		comments.clear();
		add.click();
		expect(emitted.filter((event) => event.type === 'requestCommentChip')).toEqual([]);
		expect(node.childNodes).toHaveLength(0);
		expect(changed).toHaveBeenLastCalledWith(new Set(['f']));
	});
	it('removes an edited saved comment when composer removes it', () => {
		const { comments } = setup();
		comments.sync([saved]);
		const node = comments.render('f:new:4');
		startEdit(node);
		write(node, 'Unsaved edit');
		comments.sync([]);
		expect(comments.annotations('f')).toEqual([]);
		expect(node.querySelector('textarea')).toBeNull();
	});
	it('serializes mutations and reports rejected deletes', () => {
		const { comments, emitted } = setup();
		comments.sync([saved]);
		const node = comments.render('f:new:4');
		button(node, 'Delete').click();
		const request = emitted.at(-1);
		if (request?.type !== 'removeCommentChip') throw Error('Missing delete');
		expect(button(node, 'Delete').disabled).toBe(true);
		comments.sync([saved], { mutationID: request.mutationID, succeeded: false });
		expect(node.querySelector('[role=alert]')?.textContent).toContain('Could not delete');
		expect(button(node, 'Delete').disabled).toBe(false);
	});
	it('keeps active annotation index and metadata stable when other cards disappear', () => {
		const { comments } = setup();
		comments.sync([{ ...saved, endLine: 1, startLine: 1 }, saved]);
		comments.open({ ...anchor, endLine: 7 }, range);
		const before = comments.annotations('f')[0];
		comments.sync([saved]);
		const after = comments.annotations('f')[0];
		expect(after.lineNumber).toBe(7);
		expect(after.metadata).toBe(before.metadata);
	});
});

describe('independent drafts', () => {
	it('opens another anchor while a detached draft retains its text', () => {
		const { comments } = setup();
		comments.open(anchor, range);
		const first = comments.render('f:new:4');
		document.body.append(first);
		write(first, 'Keep draft A');
		first.remove();
		const other = { ...anchor, endLine: 8, startLine: 8 };
		comments.open(other, range);
		const second = comments.render('f:new:8');
		expect(second.querySelector('textarea')).not.toBeNull();
		write(second, 'Draft B');
		comments.open(anchor, range);
		expect(comments.render('f:new:4').querySelector('textarea')?.value).toBe('Keep draft A');
		expect(second.querySelector('textarea')?.value).toBe('Draft B');
	});
});

describe('draft mutation ownership', () => {
	it('serializes drafts and acknowledges only the submitted editor without stealing focus', () => {
		const { comments, emitted } = setup();
		comments.open(anchor, range);
		const first = comments.render('f:new:4');
		write(first, 'A');
		const other = { ...anchor, fileID: 'other' };
		comments.open(other, range);
		const second = comments.render('other:new:4');
		document.body.append(second);
		const input = write(second, 'B');
		input.focus();
		button(first, 'Add comment').click();
		const create = emitted.at(-1);
		if (create?.type !== 'requestCommentChip') throw Error('Missing create');
		expect(button(second, 'Add comment').disabled).toBe(true);
		expect(second.querySelector('textarea')).toBe(input);
		expect(document.activeElement).toBe(input);
		comments.sync([{ ...anchor, commentID: create.commentID, commentText: 'A' }], {
			mutationID: create.mutationID,
			succeeded: true
		});
		expect(first.querySelector('textarea')?.readOnly).toBe(true);
		expect(second.querySelector('textarea')?.value).toBe('B');
		expect(button(second, 'Add comment').disabled).toBe(false);
		expect(document.activeElement).toBe(input);
		button(second, 'Add comment').click();
		const next = emitted.at(-1);
		if (next?.type !== 'requestCommentChip') throw Error('Missing second create');
		comments.sync([{ ...anchor, commentID: create.commentID, commentText: 'A' }], {
			mutationID: next.mutationID,
			succeeded: false
		});
		expect(second.querySelector('textarea')?.value).toBe('B');
		expect(second.querySelector('[role=alert]')).not.toBeNull();
	});
	it('allows editing another anchor and clears every draft on scope end', () => {
		const { comments } = setup();
		comments.open(anchor, range);
		const first = comments.render('f:new:4');
		write(first, 'Draft A');
		const other = { ...saved, fileID: 'other' };
		comments.sync([other]);
		const second = comments.render('other:new:4');
		startEdit(second);
		write(second, 'Edit B');
		expect(first.querySelector('textarea')?.value).toBe('Draft A');
		expect(second.textContent).toContain('Draft · new:L2-L4');
		comments.clear();
		expect(first.querySelector('textarea')).toBeNull();
		expect(second.querySelector('textarea')).toBeNull();
		expect(comments.annotations('f')).toEqual([]);
		expect(comments.annotations('other')).toEqual([]);
	});
});

describe('focused draft annotation ordering', () => {
	it('pins the newly focused anchor before later unrelated projections', () => {
		let delivered: ReturnType<DiffComments['annotations']> = [];
		const comments = new DiffComments(
			() => {
				delivered = comments.annotations('f');
			},
			() => undefined
		);
		comments.open(anchor, range);
		const a = comments.render('f:new:4');
		document.body.append(a);
		const inputA = write(a, 'A');
		const other = { ...anchor, startLine: 8, endLine: 8 };
		comments.open(other, range);
		const b = comments.render('f:new:8');
		document.body.append(b);
		const inputB = write(b, 'B');
		inputB.focus();
		expect(delivered[0].lineNumber).toBe(8);
		inputA.focus();
		expect(delivered[0].lineNumber).toBe(4);
		const metadata = delivered[0].metadata;
		inputA.setSelectionRange(1, 1);
		comments.sync([{ ...saved, startLine: 10, endLine: 10 }]);
		expect(delivered[0].metadata).toBe(metadata);
		expect(a.querySelector('textarea')).toBe(inputA);
		expect(document.activeElement).toBe(inputA);
		expect(inputA.selectionStart).toBe(1);
	});
	it('resumes the existing draft range when a new selection ends on its anchor', () => {
		const { comments, emitted } = setup();
		comments.open(anchor, range);
		const node = comments.render('f:new:4');
		write(node, 'Original');
		comments.open({ ...anchor, startLine: 4 }, { ...range, start: range.end });
		expect(node.textContent).toContain('Draft · new:L2-L4');
		button(node, 'Add comment').click();
		expect(emitted.at(-1)).toMatchObject({
			type: 'requestCommentChip',
			range,
			commentText: 'Original'
		});
	});
});

describe('saved comment input interaction', () => {
	it('focuses a saved input to edit and restores saved text on Cancel using the same input', () => {
		const { comments } = setup();
		comments.sync([saved]);
		const node = comments.render('f:new:4');
		document.body.append(node);
		const input = node.querySelector('textarea');
		expect(input).not.toBeNull();
		if (!input) throw Error('Missing saved input');
		expect(input.readOnly).toBe(true);
		expect([...node.querySelectorAll('button')].map((button) => button.textContent)).toEqual([
			'Delete'
		]);
		input.focus();
		expect(input.readOnly).toBe(false);
		input.setSelectionRange(2, 2);
		write(node, 'Unsaved');
		button(node, 'Cancel').click();
		expect(node.querySelector('textarea')).toBe(input);
		expect(input.value).toBe('Existing');
		expect(input.readOnly).toBe(true);
		expect([...node.querySelectorAll('button')].map((button) => button.textContent)).toEqual([
			'Delete'
		]);
	});
});

describe('saved input identity', () => {
	it('keeps editing through blur and native projection until save acknowledgment', () => {
		const { comments, emitted } = setup();
		comments.sync([saved]);
		const node = comments.render('f:new:4');
		startEdit(node);
		const input = write(node, 'Revised');
		input.blur();
		expect(button(node, 'Save comment')).toBeDefined();
		expect(input.readOnly).toBe(false);
		button(node, 'Save comment').click();
		const update = emitted.at(-1);
		if (update?.type !== 'updateCommentChip') throw Error('Missing update');
		expect(update.commentID).toBe(saved.commentID);
		expect(input.disabled).toBe(true);
		comments.sync([{ ...saved, commentText: 'Revised' }]);
		expect(input.disabled).toBe(true);
		comments.sync([{ ...saved, commentText: 'Revised' }], {
			mutationID: update.mutationID,
			succeeded: true
		});
		expect(node.querySelector('textarea')).toBe(input);
		expect(input.value).toBe('Revised');
		expect(input.readOnly).toBe(true);
		expect(input.disabled).toBe(false);
		expect([...node.querySelectorAll('button')].map((button) => button.textContent)).toEqual([
			'Delete'
		]);
		expect(document.activeElement).not.toBe(input);
	});
	it('edits multiple saved comments alongside a new draft at the same anchor', () => {
		const { comments, emitted } = setup();
		comments.sync([saved, { ...saved, commentID: 'second', commentText: 'Second' }]);
		comments.open(anchor, range);
		const node = comments.render('f:new:4');
		document.body.append(node);
		const inputs = [...node.querySelectorAll('textarea')];
		expect(inputs).toHaveLength(3);
		const [a, b, draft] = inputs;
		draft.value = 'New draft';
		draft.dispatchEvent(new Event('input'));
		a.focus();
		a.value = 'Edit A';
		a.dispatchEvent(new Event('input'));
		b.focus();
		b.value = 'Edit B';
		b.dispatchEvent(new Event('input'));
		expect(a.value).toBe('Edit A');
		expect(draft.value).toBe('New draft');
		const card = b.closest('article');
		if (!card) throw Error('Missing card');
		button(card, 'Save comment').click();
		expect(emitted.at(-1)).toMatchObject({
			type: 'updateCommentChip',
			commentID: 'second',
			commentText: 'Edit B'
		});
	});
	it('does not move the focused saved input when an earlier card is removed', () => {
		const { comments } = setup();
		const second = { ...saved, commentID: 'second', commentText: 'Second' };
		comments.sync([saved, second]);
		const node = comments.render('f:new:4');
		document.body.append(node);
		const input = node.querySelectorAll('textarea')[1];
		input.focus();
		input.value = 'In progress';
		input.dispatchEvent(new Event('input'));
		input.setSelectionRange(3, 5);
		const card = input.closest('article');
		const inserted = vi.spyOn(node, 'insertBefore');
		comments.sync([second]);
		expect(inserted).not.toHaveBeenCalled();
		expect(node.firstElementChild).toBe(card);
		expect(input.value).toBe('In progress');
		expect(input.selectionStart).toBe(3);
		expect(document.activeElement).toBe(input);
	});
});
