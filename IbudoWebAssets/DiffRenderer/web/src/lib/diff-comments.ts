import type {
	CommentMutationResult,
	DiffComment,
	DiffRendererIntent,
	DiffSelectionAnchor
} from './renderer';
import { sameRendererValue } from './renderer-equality';

export type CommentAnchor = Pick<DiffComment, 'fileID' | 'side' | 'startLine' | 'endLine'>;
export type CommentAnnotation = { kind: 'comments'; key: string };
type Editor = {
	comment: DiffComment;
	range?: DiffSelectionAnchor;
	consumedRange?: DiffSelectionAnchor;
	text: string;
	pending: string | null;
	error: boolean;
};
const keyFor = (anchor: CommentAnchor) => `${anchor.fileID}:${anchor.side}:${anchor.endLine}`;
const labelFor = (anchor: CommentAnchor) =>
	`${anchor.side}:L${anchor.startLine}${anchor.startLine === anchor.endLine ? '' : `-L${anchor.endLine}`}`;

export class DiffComments {
	private comments: readonly DiffComment[] = [];
	private editors = new Map<string, Editor>();
	private activeEditorKey: string | null = null;
	private get mutationPending() {
		return (
			this.pendingDeletes.size > 0 ||
			[...this.editors.values()].some((editor) => editor.pending !== null)
		);
	}
	private annotationMetadata = new Map<string, CommentAnnotation>();
	private nodes = new Map<string, HTMLElement>();
	private cards = new Map<
		string,
		{
			root: HTMLElement;
			label: HTMLElement;
			input: HTMLTextAreaElement;
			actions: HTMLElement;
			error: HTMLElement;
		}
	>();
	private wantsFocus = false;
	private revision = 0;
	private deleteErrors = new Set<string>();
	private pendingDeletes = new Map<string, string>();
	constructor(
		private readonly changed: (fileIDs: Set<string>) => void,
		private readonly emit: (intent: DiffRendererIntent) => boolean | void,
		private readonly focusViewer: (consumedRange?: DiffSelectionAnchor) => void = () => undefined
	) {}

	sync(comments: readonly DiffComment[], result?: CommentMutationResult | null) {
		const unchanged = sameRendererValue(this.comments, comments);
		const affected = new Set([...this.comments, ...comments].map((comment) => comment.fileID));
		this.comments = comments;
		let acknowledged = false;
		for (const [key, editor] of this.editors) {
			if (
				!editor.range &&
				!comments.some((comment) => comment.commentID === editor.comment.commentID)
			) {
				affected.add(editor.comment.fileID);
				this.closeEditor(key, false);
				acknowledged = true;
				continue;
			}
			if (result && editor.pending === result.mutationID) {
				affected.add(editor.comment.fileID);
				if (result.succeeded) this.closeEditor(key, true);
				else {
					editor.pending = null;
					editor.error = true;
				}
				acknowledged = true;
			}
		}

		if (result && this.pendingDeletes.has(result.mutationID)) {
			const commentID = this.pendingDeletes.get(result.mutationID);
			if (commentID && !result.succeeded) this.deleteErrors.add(commentID);
			this.pendingDeletes.delete(result.mutationID);
			acknowledged = true;
		}
		if (!unchanged || acknowledged) this.refresh(affected);
	}

	private closeEditor(key: string, restoreFocus: boolean) {
		const editor = this.editors.get(key);
		if (editor) this.cards.get(editor.comment.commentID)?.input.blur();
		this.editors.delete(key);
		if (this.activeEditorKey !== key) return;
		this.activeEditorKey = null;
		this.wantsFocus = false;
		if (restoreFocus) this.focusViewer(editor?.consumedRange);
		this.emit({ type: 'setCommentEditorFocus', isFocused: false });
	}
	open(anchor: CommentAnchor, range: DiffSelectionAnchor, consumedRange = range) {
		const key = keyFor(anchor);
		this.activeEditorKey = key;
		this.wantsFocus = true;
		if (!this.editors.has(key))
			this.editors.set(key, {
				comment: { ...anchor, commentID: crypto.randomUUID(), commentText: '' },
				range,
				consumedRange,
				text: '',
				pending: null,
				error: false
			});
		this.refresh(new Set([anchor.fileID]));
		queueMicrotask(() => {
			if (this.activeEditorKey === key) {
				const editor = this.editors.get(key);
				if (editor) this.cards.get(editor.comment.commentID)?.input.focus();
			}
		});
	}

	annotations(fileID: string) {
		const anchors = new Map<string, CommentAnchor>();
		const active = this.activeEditorKey ? this.editors.get(this.activeEditorKey) : undefined;
		if (active?.range && active.comment.fileID === fileID)
			anchors.set(keyFor(active.comment), active.comment);
		for (const editor of this.editors.values())
			if (editor.range && editor.comment.fileID === fileID)
				anchors.set(keyFor(editor.comment), editor.comment);
		for (const comment of this.comments)
			if (comment.fileID === fileID) anchors.set(keyFor(comment), comment);
		return [...anchors].map(([key, anchor]) => {
			let metadata = this.annotationMetadata.get(key);
			if (!metadata) {
				metadata = { kind: 'comments', key };
				this.annotationMetadata.set(key, metadata);
			}
			return {
				side: anchor.side === 'old' ? ('deletions' as const) : ('additions' as const),
				lineNumber: anchor.endLine,
				metadata
			};
		});
	}

	render(key: string) {
		let node = this.nodes.get(key);
		if (!node) {
			node = document.createElement('section');
			node.className = 'diff-comment-thread';
			node.setAttribute('aria-label', 'Diff comments');
			this.nodes.set(key, node);
			this.populate(key, node);
		}
		return node;
	}
	didRender() {
		queueMicrotask(() => {
			if (!this.wantsFocus || !this.activeEditorKey) return;
			const editor = this.editors.get(this.activeEditorKey);
			const input = editor ? this.cards.get(editor.comment.commentID)?.input : undefined;
			if (input?.isConnected && !input.disabled) input.focus({ preventScroll: true });
		});
	}
	clear() {
		const affected = new Set([
			...this.comments.map((comment) => comment.fileID),
			...[...this.editors.values()].map((editor) => editor.comment.fileID)
		]);
		this.revision += 1;
		for (const node of this.nodes.values()) node.replaceChildren();
		this.wantsFocus = false;
		this.emit({ type: 'setCommentEditorFocus', isFocused: false });
		this.comments = [];
		this.editors.clear();
		this.activeEditorKey = null;
		this.nodes.clear();
		this.cards.clear();
		this.annotationMetadata.clear();
		this.pendingDeletes.clear();
		this.deleteErrors.clear();
		this.changed(affected);
	}
	private refresh(fileIDs: Set<string>) {
		for (const editor of this.editors.values()) fileIDs.add(editor.comment.fileID);
		for (const [key, node] of this.nodes) this.populate(key, node);
		this.changed(fileIDs);
	}
	private populate(key: string, node: HTMLElement) {
		const entries = this.comments
			.filter((comment) => keyFor(comment) === key)
			.map((comment) => ({ comment, editorKey: `saved:${comment.commentID}` }));
		const draft = this.editors.get(key);
		if (draft?.range) entries.push({ comment: draft.comment, editorKey: key });
		const cards = entries.map(({ comment, editorKey }) => this.populateCard(comment, editorKey));
		const retained = new Set(cards);
		for (const child of [...node.children])
			if (child instanceof HTMLElement && !retained.has(child)) child.remove();
		for (const [index, card] of cards.entries())
			if (node.children[index] !== card) node.insertBefore(card, node.children[index] ?? null);
	}
	private populateCard(comment: DiffComment, key: string) {
		let card = this.cards.get(comment.commentID);
		if (!card) {
			const root = document.createElement('article');
			const label = document.createElement('strong');
			const input = document.createElement('textarea');
			const actions = document.createElement('div');
			const error = document.createElement('p');
			actions.className = 'diff-comment-actions';
			error.setAttribute('role', 'alert');
			root.dataset.commentId = comment.commentID;
			input.dataset.commentId = comment.commentID;
			root.append(label, input, actions, error);
			card = { root, label, input, actions, error };
			this.cards.set(comment.commentID, card);
		}
		const { root, label, input, actions, error } = card;
		const editor = this.editors.get(key);
		label.textContent = editor ? `Draft · ${labelFor(editor.comment)}` : labelFor(comment);
		input.setAttribute('aria-label', `Comment on ${labelFor(comment)}`);
		input.placeholder = 'Add a comment…';
		input.readOnly = !editor;
		const value = editor?.text ?? comment.commentText;
		if (input.value !== value) input.value = value;
		const deleting = [...this.pendingDeletes.values()].includes(comment.commentID);
		input.disabled = (editor?.pending !== null && editor?.pending !== undefined) || deleting;
		const submit = () => {
			if (
				!editor ||
				this.editors.get(key) !== editor ||
				this.mutationPending ||
				!editor.text.trim()
			)
				return;
			const mutationID = crypto.randomUUID();
			editor.pending = mutationID;
			editor.error = false;
			this.refresh(new Set([comment.fileID]));
			const accepted = this.emit(
				editor.range
					? {
							type: 'requestCommentChip',
							mutationID,
							commentID: comment.commentID,
							range: editor.range,
							commentText: editor.text
						}
					: {
							type: 'updateCommentChip',
							mutationID,
							commentID: comment.commentID,
							commentText: editor.text
						}
			);
			if (accepted === false) this.sync(this.comments, { mutationID, succeeded: false });
		};
		const cancel = () => {
			if (!editor || this.editors.get(key) !== editor || editor.pending) return;
			this.closeEditor(key, true);
			this.refresh(new Set([comment.fileID]));
		};
		const buttons: HTMLButtonElement[] = [];
		if (!editor?.range) {
			const remove = this.button('Delete', () => {
				if (this.mutationPending) return;
				const mutationID = crypto.randomUUID();
				this.pendingDeletes.set(mutationID, comment.commentID);
				this.deleteErrors.delete(comment.commentID);
				this.refresh(new Set([comment.fileID]));
				if (
					this.emit({ type: 'removeCommentChip', mutationID, commentID: comment.commentID }) ===
					false
				)
					this.sync(this.comments, { mutationID, succeeded: false });
			});
			remove.className = 'diff-comment-delete';
			remove.disabled = this.mutationPending;
			buttons.push(remove);
		}
		let save: HTMLButtonElement | undefined;
		if (editor) {
			const cancelButton = this.button('Cancel', cancel);
			cancelButton.disabled = editor.pending !== null;
			save = this.button(editor.range ? 'Add comment' : 'Save comment', submit);
			save.className = 'diff-comment-submit';
			save.disabled = this.mutationPending || !editor.text.trim();
			buttons.push(cancelButton, save);
		}
		actions.replaceChildren(...buttons);
		error.textContent = editor?.error
			? 'Could not save this comment. Your text is still here.'
			: this.deleteErrors.has(comment.commentID)
				? 'Could not delete this comment. Try again.'
				: '';
		error.hidden = !error.textContent;
		input.onfocus = () => {
			const changedAnchor = this.activeEditorKey !== key;
			const startsEditing = !this.editors.has(key);
			if (startsEditing)
				this.editors.set(key, { comment, text: comment.commentText, pending: null, error: false });
			this.activeEditorKey = key;
			this.wantsFocus = true;
			input.readOnly = false;
			this.emit({ type: 'setCommentEditorFocus', isFocused: true });
			if (startsEditing) this.refresh(new Set([comment.fileID]));
			else if (changedAnchor) this.changed(new Set([comment.fileID]));
		};
		input.onblur = () => {
			if (this.activeEditorKey !== key) return;
			if (input.isConnected) this.wantsFocus = false;
			this.emit({ type: 'setCommentEditorFocus', isFocused: false });
		};
		input.oninput = () => {
			const current = this.editors.get(key);
			if (!current) return;
			current.text = input.value;
			if (save) save.disabled = this.mutationPending || !current.text.trim();
		};
		input.onkeydown = (event) => {
			if (event.isComposing || event.keyCode === 229 || !editor) return;
			if (event.key === 'Enter' && !event.shiftKey && !event.altKey) {
				event.preventDefault();
				event.stopPropagation();
				submit();
			} else if (event.key === 'Escape') {
				event.preventDefault();
				event.stopPropagation();
				cancel();
			}
		};
		return root;
	}

	private button(title: string, action: () => void) {
		const revision = this.revision;
		const button = document.createElement('button');
		button.type = 'button';
		button.textContent = title;
		button.onclick = () => {
			if (revision === this.revision) action();
		};
		return button;
	}
}
