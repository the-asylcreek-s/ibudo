import { FileTree } from '@pierre/trees';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

describe('pinned tree search behavior', () => {
	let tree: FileTree;
	let host: HTMLDivElement;

	beforeEach(() => {
		vi.stubGlobal(
			'ResizeObserver',
			class {
				observe() {}
				unobserve() {}
				disconnect() {}
			}
		);
		host = document.createElement('div');
		document.body.append(host);
		tree = new FileTree({
			paths: ['App.swift', 'Other.swift'],
			search: true,
			searchBlurBehavior: 'retain',
			fileTreeSearchMode: 'hide-non-matches'
		});
		tree.render({ containerWrapper: host });
	});

	afterEach(() => {
		tree.cleanUp();
		host.remove();
		vi.unstubAllGlobals();
	});

	it('retains an interacted query on blur and still allows explicit clearing', async () => {
		tree.openSearch();
		await vi.waitFor(() =>
			expect(tree.getFileTreeContainer()?.shadowRoot?.querySelector('input')).not.toBeNull()
		);
		const input = tree.getFileTreeContainer()?.shadowRoot?.querySelector('input');
		if (!(input instanceof HTMLInputElement)) throw new Error('Search input missing');
		input.focus();
		input.value = 'app';
		input.dispatchEvent(new Event('input', { bubbles: true }));
		expect(tree.getSearchValue()).toBe('app');
		input.blur();
		expect(tree.getSearchValue()).toBe('app');
		tree.closeSearch();
		expect(tree.getSearchValue()).toBe('');
	});

	it('shows no rows for a missing query and restores rows when cleared', async () => {
		const rows = () =>
			tree.getFileTreeContainer()?.shadowRoot?.querySelectorAll('[role="treeitem"]').length;
		await vi.waitFor(() => expect(rows()).toBe(2));
		tree.setSearch('does-not-exist');
		await vi.waitFor(() => expect(rows()).toBe(0));
		tree.setSearch('');
		await vi.waitFor(() => expect(rows()).toBe(2));
	});
});
