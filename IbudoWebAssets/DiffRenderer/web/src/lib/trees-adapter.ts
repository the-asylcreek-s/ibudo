import type { FileTreeCompositionOptions, FileTreeOptions, GitStatusEntry } from '@pierre/trees';
import { FileTree } from '@pierre/trees';
import { mount, unmount } from 'svelte';

import FileTreeActionMenu from './FileTreeActionMenu.svelte';
import type { DiffFileRailRow, DiffFileRailSelectionOrigin } from './renderer';

export interface TreesFileTreePort {
	render(options: { containerWrapper: HTMLElement }): void;
	resetPaths(
		paths: readonly string[],
		options?: { initialExpandedPaths?: readonly string[] }
	): void;
	setGitStatus(status: readonly GitStatusEntry[]): void;
	setComposition(composition?: FileTreeCompositionOptions): void;
	setSearch(value: string | null): void;
	getSelectedPaths(): readonly string[];
	getItem(path: string): {
		select(): unknown;
		deselect(): unknown;
		focus(): unknown;
		isFocused(): boolean;
		isSelected(): boolean;
		isDirectory(): boolean;
		collapse?(): unknown;
		expand?(): unknown;
		isExpanded?(): boolean;
	} | null;
	focusPath(path: string): void;
	scrollToPath(path: string, options: { focus: boolean; offset: 'nearest' }): void;
	cleanUp(): void;
}

export interface TreesRailAdapterOptions {
	createTree?: (options: FileTreeOptions) => TreesFileTreePort;
	initialFilter?: string;
	onSelectFile?: (selection: { path: string; origin: 'tree' }) => void;
	onFilterChange?: (state: { filterText: string; origin: 'tree' }) => void;
	onFileAction?: (actionID: string) => void;
}

const contentStateRank = { current: 0, fallback: 1, stale: 2 } as const;

export const aggregateFileRailRows = (rows: readonly DiffFileRailRow[]) => {
	const byPath = new Map<string, DiffFileRailRow>();
	for (const row of rows) {
		const existing = byPath.get(row.path);
		if (!existing) {
			byPath.set(row.path, structuredClone(row));
			continue;
		}
		byPath.set(row.path, {
			...existing,
			status: existing.status === 'unmerged' ? existing.status : row.status,
			stagedState: existing.stagedState === row.stagedState ? existing.stagedState : 'partial',
			additions: existing.additions + row.additions,
			deletions: existing.deletions + row.deletions,
			isConflicted: existing.isConflicted || row.isConflicted,
			isPending: existing.isPending || row.isPending,
			contentState:
				contentStateRank[existing.contentState] >= contentStateRank[row.contentState]
					? existing.contentState
					: row.contentState,
			stageActionID: existing.stageActionID ?? row.stageActionID,
			unstageActionID: existing.unstageActionID ?? row.unstageActionID
		});
	}
	return [...byPath.values()];
};

const gitStatus = (status: DiffFileRailRow['status']): GitStatusEntry['status'] => {
	switch (status) {
		case 'added':
		case 'deleted':
		case 'modified':
		case 'renamed':
			return status;
		case 'copied':
		case 'typeChanged':
		case 'unmerged':
		case 'unknown':
			return 'modified';
	}
};

const directoryPaths = (paths: readonly string[]) => {
	const directories = new Set<string>();
	for (const path of paths) {
		const parts = path.split('/');
		parts.pop();
		for (let index = 1; index <= parts.length; index += 1)
			directories.add(parts.slice(0, index).join('/'));
	}
	return directories;
};

export class TreesRailAdapter {
	private tree: TreesFileTreePort | null = null;
	private host: HTMLElement | null = null;
	private rows = new Map<string, DiffFileRailRow>();
	private released = false;
	private suppressEvents = false;
	private actionMenuComponent: ReturnType<typeof mount> | null = null;

	constructor(private readonly options: TreesRailAdapterOptions = {}) {}

	mount(host: HTMLElement, rows: readonly DiffFileRailRow[]) {
		if (this.tree || this.released) return;
		const currentRows = aggregateFileRailRows(rows);
		this.rows = new Map(currentRows.map((row) => [row.path, row]));
		const treeOptions: FileTreeOptions = {
			paths: currentRows.map((row) => row.path),
			initialExpansion: 'open',
			initialSearchQuery: this.options.initialFilter ?? '',
			flattenEmptyDirectories: true,
			search: true,
			searchBlurBehavior: 'retain',
			fileTreeSearchMode: 'hide-non-matches',
			dragAndDrop: false,
			renaming: false,
			onSelectionChange: (paths) => this.selectionChanged(paths),
			onSearchChange: (value) => this.searchChanged(value)
		};
		this.tree =
			this.options.createTree?.(treeOptions) ??
			(new FileTree(treeOptions) as unknown as TreesFileTreePort);
		this.host = host;
		host.addEventListener('click', this.activateSelectedFile, true);
		this.tree.render({ containerWrapper: host });
		this.applyRows(currentRows);
	}

	update(rows: readonly DiffFileRailRow[]) {
		if (!this.tree || this.released) return;
		this.applyRows(aggregateFileRailRows(rows));
	}

	select(path: string, origin: DiffFileRailSelectionOrigin) {
		if (origin !== 'native' && origin !== 'tree') return;
		if (!this.tree || !this.rows.has(path)) return;
		const item = this.tree.getItem(path);
		if (!item) return;
		this.suppressEvents = true;
		try {
			for (const selectedPath of this.tree.getSelectedPaths())
				if (selectedPath !== path) this.tree.getItem(selectedPath)?.deselect();
			item.select();
			this.tree.scrollToPath(path, { focus: false, offset: 'nearest' });
		} finally {
			this.suppressEvents = false;
		}
	}

	setFilter(filter: string, origin: DiffFileRailSelectionOrigin) {
		if (origin !== 'native' && origin !== 'tree') return;
		if (!this.tree) return;
		this.suppressEvents = true;
		try {
			this.tree.setSearch(filter.slice(0, 256));
		} finally {
			this.suppressEvents = false;
		}
	}

	release() {
		if (this.released) return;
		this.released = true;
		this.host?.removeEventListener('click', this.activateSelectedFile, true);
		this.host = null;
		this.releaseActionMenu();
		this.tree?.cleanUp();
		this.tree = null;
		this.rows.clear();
	}

	private applyRows(rows: readonly DiffFileRailRow[]) {
		if (!this.tree) return;
		const previousDirectories = directoryPaths([...this.rows.keys()]);
		const nextDirectories = directoryPaths(rows.map((row) => row.path));
		const expandedDirectories = [...nextDirectories].filter(
			(path) => !previousDirectories.has(path) || this.tree?.getItem(path)?.isExpanded?.() === true
		);
		this.rows = new Map(rows.map((row) => [row.path, row]));
		this.tree.resetPaths(
			rows.map((row) => row.path),
			{ initialExpandedPaths: expandedDirectories }
		);
		this.tree.setGitStatus(rows.map((row) => ({ path: row.path, status: gitStatus(row.status) })));
		this.tree.setComposition({
			contextMenu: {
				enabled: rows.some((row) => row.stageActionID || row.unstageActionID),
				triggerMode: 'button',
				buttonVisibility: 'when-needed',
				render: (item, context) => this.actionMenu(item.path, context.close),
				onClose: () => this.releaseActionMenu()
			}
		});
	}

	private activateSelectedFile = (event: MouseEvent) => {
		if (
			event.defaultPrevented ||
			event.button !== 0 ||
			event.metaKey ||
			event.ctrlKey ||
			event.shiftKey ||
			event.altKey
		)
			return;
		const elements = event
			.composedPath()
			.filter((target): target is HTMLElement => target instanceof HTMLElement);
		if (elements.some((element) => element.dataset.type === 'context-menu-trigger')) return;
		const path = elements.find((element) => element.dataset.itemPath)?.dataset.itemPath;
		const selected = this.tree?.getSelectedPaths();
		if (path && this.rows.has(path) && selected?.length === 1 && selected[0] === path)
			this.selectionChanged([path]);
	};

	private selectionChanged(paths: readonly string[]) {
		if (this.suppressEvents || !this.tree) return;
		const path = [...paths].reverse().find((candidate) => this.rows.has(candidate));
		if (!path) return;
		this.suppressEvents = true;
		try {
			for (const selectedPath of this.tree.getSelectedPaths())
				if (selectedPath !== path) this.tree.getItem(selectedPath)?.deselect();
		} finally {
			this.suppressEvents = false;
		}
		this.options.onSelectFile?.({ path, origin: 'tree' });
	}

	private searchChanged(value: string | null) {
		if (this.suppressEvents) return;
		this.options.onFilterChange?.({ filterText: (value ?? '').slice(0, 256), origin: 'tree' });
	}

	private actionMenu(path: string, close: () => void) {
		const row = this.rows.get(path);
		if (!row) return null;
		const actions = [
			row.stageActionID
				? { actionID: row.stageActionID, label: 'Stage', type: 'stage' as const }
				: null,
			row.unstageActionID
				? { actionID: row.unstageActionID, label: 'Unstage', type: 'unstage' as const }
				: null
		].filter((action) => action !== null);
		if (actions.length === 0) return null;

		this.releaseActionMenu();
		const host = document.createElement('div');
		Object.assign(host.style, {
			position: 'absolute',
			top: 'calc(100% + 4px)',
			right: '0'
		});
		this.actionMenuComponent = mount(FileTreeActionMenu, {
			target: host,
			props: {
				actions,
				onSelect: (actionID) => {
					this.options.onFileAction?.(actionID);
					close();
				}
			}
		});
		return host;
	}

	private releaseActionMenu() {
		if (!this.actionMenuComponent) return;
		void unmount(this.actionMenuComponent);
		this.actionMenuComponent = null;
	}
}
