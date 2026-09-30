import { describe, expect, it, vi } from 'vitest';

import type { DiffFileRailRow } from './renderer';
import { type TreesFileTreePort, TreesRailAdapter, aggregateFileRailRows } from './trees-adapter';

const row = (overrides: Partial<DiffFileRailRow> = {}): DiffFileRailRow => ({
	rowID: 'unstaged:Sources/App.swift',
	path: 'Sources/App.swift',
	status: 'modified',
	stagedState: 'unstaged',
	additions: 2,
	deletions: 1,
	isConflicted: false,
	isPending: false,
	contentState: 'current',
	stageActionID: 'stage-app',
	unstageActionID: null,
	...overrides
});

const fakeTree = () => {
	const selected = new Set<string>();
	const directories = new Set(['Sources']);
	const expanded = new Set(directories);
	let focusedPath: string | null = null;
	let selectionListener: ((paths: readonly string[]) => void) | undefined;
	let searchListener: ((value: string | null) => void) | undefined;
	const tree: TreesFileTreePort = {
		render: vi.fn(),
		resetPaths: vi.fn((_paths, options) => {
			expanded.clear();
			for (const path of options?.initialExpandedPaths ?? directories) expanded.add(path);
		}),
		setGitStatus: vi.fn(),
		setComposition: vi.fn(),
		setSearch: vi.fn(),
		getSelectedPaths: () => [...selected],
		getItem: (path) => ({
			isDirectory: () => directories.has(path),
			isExpanded: () => expanded.has(path),
			collapse: () => expanded.delete(path),
			expand: () => expanded.add(path),
			focus: () => (focusedPath = path),
			isFocused: () => focusedPath === path,
			isSelected: () => selected.has(path),
			select: () => selected.add(path),
			deselect: () => selected.delete(path)
		}),
		focusPath: vi.fn((path) => (focusedPath = path)),
		scrollToPath: vi.fn(),
		cleanUp: vi.fn()
	};
	return {
		tree,
		createTree: vi.fn((options) => {
			selectionListener = options.onSelectionChange;
			searchListener = options.onSearchChange;
			return tree;
		}),
		select: (paths: readonly string[]) => {
			selected.clear();
			for (const path of paths) selected.add(path);
			selectionListener?.(paths);
		},
		search: (value: string | null) => searchListener?.(value)
	};
};

describe('Trees rail adapter', () => {
	it('aggregates staged and unstaged lanes into one canonical path row', () => {
		expect(
			aggregateFileRailRows([
				row(),
				row({
					rowID: 'staged:Sources/App.swift',
					stagedState: 'staged',
					additions: 3,
					deletions: 4,
					stageActionID: null,
					unstageActionID: 'unstage-app'
				})
			])
		).toEqual([
			expect.objectContaining({
				path: 'Sources/App.swift',
				stagedState: 'partial',
				additions: 5,
				deletions: 5,
				stageActionID: 'stage-app',
				unstageActionID: 'unstage-app'
			})
		]);
	});

	it('uses one vanilla tree lifetime and public update, status, composition, and cleanup APIs', () => {
		const fake = fakeTree();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree });
		const host = document.createElement('div');
		const rows = [row()];

		adapter.mount(host, rows);
		adapter.update([row({ additions: 4, isPending: true, contentState: 'stale' })]);
		adapter.release();
		adapter.release();

		expect(fake.createTree).toHaveBeenCalledTimes(1);
		expect(fake.createTree).toHaveBeenCalledWith(
			expect.objectContaining({ initialSearchQuery: '', searchBlurBehavior: 'retain' })
		);
		expect(fake.tree.render).toHaveBeenCalledWith({ containerWrapper: host });
		expect(fake.tree.resetPaths).toHaveBeenCalledWith(['Sources/App.swift'], {
			initialExpandedPaths: ['Sources']
		});
		expect(fake.tree.resetPaths).toHaveBeenCalledTimes(2);
		expect(fake.tree.setGitStatus).toHaveBeenCalledWith([
			{ path: 'Sources/App.swift', status: 'modified' }
		]);
		expect(fake.tree.setGitStatus).toHaveBeenCalledTimes(2);
		expect(fake.tree.setComposition).toHaveBeenCalledTimes(2);
		expect(fake.tree.cleanUp).toHaveBeenCalledTimes(1);
	});

	it('preserves a retained directory collapse across ordinary path updates', () => {
		const fake = fakeTree();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree });
		adapter.mount(document.createElement('div'), [row()]);
		const sources = fake.tree.getItem('Sources');
		expect(sources?.isExpanded?.()).toBe(true);
		sources?.collapse?.();

		adapter.update([row(), row({ rowID: 'new', path: 'Sources/New.swift' })]);

		expect(fake.createTree).toHaveBeenCalledOnce();
		expect(sources?.isExpanded?.()).toBe(false);
		expect(fake.tree.resetPaths).toHaveBeenLastCalledWith(
			['Sources/App.swift', 'Sources/New.swift'],
			{ initialExpandedPaths: [] }
		);
		expect(fake.tree.cleanUp).not.toHaveBeenCalled();
	});

	it('emits one tree-origin selection and suppresses programmatic selection echoes', () => {
		const fake = fakeTree();
		const onSelectFile = vi.fn();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree, onSelectFile });
		adapter.mount(document.createElement('div'), [row(), row({ rowID: 'b', path: 'B.swift' })]);

		fake.select(['Sources/App.swift', 'B.swift']);
		expect(onSelectFile).toHaveBeenCalledOnce();
		expect(onSelectFile).toHaveBeenCalledWith({ path: 'B.swift', origin: 'tree' });
		expect(fake.tree.getSelectedPaths()).toEqual(['B.swift']);

		adapter.select('Sources/App.swift', 'native');
		expect(onSelectFile).toHaveBeenCalledOnce();
		expect(fake.tree.focusPath).not.toHaveBeenCalled();
		expect(fake.tree.scrollToPath).toHaveBeenCalledWith('Sources/App.swift', {
			focus: false,
			offset: 'nearest'
		});
	});

	it('activates only ordinary clicks on selected file rows and removes the listener on release', () => {
		const fake = fakeTree();
		const onSelectFile = vi.fn();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree, onSelectFile });
		const host = document.createElement('div');
		const file = document.createElement('button');
		file.dataset.itemPath = 'Sources/App.swift';
		host.append(file);
		adapter.mount(host, [row()]);
		adapter.select('Sources/App.swift', 'native');
		file.click();
		expect(onSelectFile).toHaveBeenCalledExactlyOnceWith({
			path: 'Sources/App.swift',
			origin: 'tree'
		});
		file.dispatchEvent(new MouseEvent('click', { bubbles: true, metaKey: true }));
		file.dispatchEvent(new MouseEvent('click', { bubbles: true, shiftKey: true }));
		const menu = document.createElement('button');
		menu.dataset.type = 'context-menu-trigger';
		file.append(menu);
		menu.click();
		const directory = document.createElement('button');
		directory.dataset.itemPath = 'Sources';
		host.append(directory);
		directory.click();
		expect(onSelectFile).toHaveBeenCalledOnce();
		adapter.release();
		file.click();
		expect(onSelectFile).toHaveBeenCalledOnce();
	});

	it('bounds and origin-tags rail-only filtering without changing the diff index', () => {
		const fake = fakeTree();
		const onFilterChange = vi.fn();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree, onFilterChange });
		adapter.mount(document.createElement('div'), [row()]);

		fake.search('x'.repeat(300));
		expect(onFilterChange).toHaveBeenCalledWith({ filterText: 'x'.repeat(256), origin: 'tree' });
		adapter.setFilter('native filter', 'native');
		expect(fake.tree.setSearch).toHaveBeenCalledWith('native filter');
		expect(onFilterChange).toHaveBeenCalledTimes(1);
	});

	it('exposes only opaque file actions without row decorations', () => {
		const fake = fakeTree();
		const onFileAction = vi.fn();
		const adapter = new TreesRailAdapter({ createTree: fake.createTree, onFileAction });
		adapter.mount(document.createElement('div'), [
			row({
				stagedState: 'partial',
				isConflicted: true,
				isPending: true,
				contentState: 'fallback',
				unstageActionID: 'unstage-app'
			})
		]);

		const options = fake.createTree.mock.calls[0][0];
		expect(options.dragAndDrop).toBe(false);
		expect(options.renaming).toBe(false);
		expect(options.renderRowDecoration).toBeUndefined();

		const composition = vi.mocked(fake.tree.setComposition).mock.calls.at(-1)?.[0];
		const menu = composition?.contextMenu?.render?.(
			{ kind: 'file', name: 'App.swift', path: 'Sources/App.swift' },
			{
				close: vi.fn(),
				restoreFocus: vi.fn(),
				anchorElement: document.body,
				anchorRect: {} as DOMRect
			}
		);
		expect((menu as HTMLElement).style.position).toBe('absolute');
		expect((menu as HTMLElement).style.top).toBe('calc(100% + 4px)');
		expect((menu as HTMLElement).style.right).toBe('0px');
		expect(menu?.querySelector('[role="menu"]')).toBeTruthy();
		expect(menu?.querySelectorAll('[role="menuitem"]')).toHaveLength(2);
		(menu?.querySelector('[role="menuitem"]') as HTMLElement).click();
		expect(onFileAction).toHaveBeenCalledWith('stage-app');
		expect(menu?.textContent).not.toMatch(/hunk/i);
	});
});
