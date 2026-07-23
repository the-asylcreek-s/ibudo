import { render } from '@testing-library/svelte';
import { describe, expect, it, vi } from 'vitest';

import FileRail from './FileRail.svelte';
import type { DiffFileRailRow } from './renderer';

const rows: DiffFileRailRow[] = [
	{
		rowID: 'app',
		path: 'Sources/App.swift',
		status: 'modified',
		stagedState: 'partial',
		additions: 2,
		deletions: 1,
		isConflicted: false,
		isPending: false,
		contentState: 'current',
		stageActionID: 'stage-app',
		unstageActionID: 'unstage-app'
	}
];

describe('file rail component', () => {
	it('mounts once, updates repeatedly, coordinates native state, and tears down one slot', async () => {
		const onRelease = vi.fn();
		const adapter = {
			mount: vi.fn(),
			update: vi.fn(),
			select: vi.fn(),
			setFilter: vi.fn(),
			release: vi.fn()
		};
		const createAdapter = vi.fn(() => adapter);
		const result = render(FileRail, {
			props: {
				rows,
				selectedPath: null,
				filter: '',
				onRelease,
				createAdapter
			}
		});
		expect(adapter.mount).toHaveBeenCalledOnce();
		expect(createAdapter).toHaveBeenCalledWith(expect.objectContaining({ initialFilter: '' }));

		await result.rerender({
			rows: [{ ...rows[0], additions: 4 }],
			selectedPath: 'Sources/App.swift',
			filter: 'App',
			onRelease,
			createAdapter
		});
		expect(adapter.update).toHaveBeenCalledWith([{ ...rows[0], additions: 4 }]);
		expect(adapter.select).toHaveBeenCalledWith('Sources/App.swift', 'native');
		expect(adapter.setFilter).toHaveBeenCalledWith('App', 'native');
		expect(adapter.mount).toHaveBeenCalledOnce();
		expect(adapter.release).not.toHaveBeenCalled();

		result.unmount();
		expect(adapter.release).toHaveBeenCalledOnce();
		expect(onRelease).toHaveBeenCalledOnce();
	});

	it('preserves a focused search input across native projection updates', async () => {
		let searchInput: HTMLInputElement;
		let treeRow: HTMLButtonElement;
		const adapter = {
			mount: (host: HTMLElement) => {
				searchInput = document.createElement('input');
				searchInput.type = 'search';
				treeRow = document.createElement('button');
				host.append(searchInput, treeRow);
			},
			update: vi.fn(),
			select: vi.fn(),
			setFilter: (filter: string) => {
				if (filter) treeRow.focus();
			},
			release: vi.fn()
		};
		const result = render(FileRail, {
			props: { rows, selectedPath: null, filter: '', createAdapter: () => adapter }
		});
		searchInput!.focus();

		await result.rerender({
			rows: [{ ...rows[0], additions: 4 }],
			selectedPath: null,
			filter: 'App',
			createAdapter: () => adapter
		});

		expect(document.activeElement).toBe(searchInput!);
	});

	it('projects a bounded rail-local degradation when mounting fails', () => {
		const onDegraded = vi.fn();
		const result = render(FileRail, {
			props: {
				rows,
				selectedPath: null,
				filter: '',
				onDegraded,
				createAdapter: () => ({
					mount: () => {
						throw new Error('Trees failed');
					},
					update: vi.fn(),
					select: vi.fn(() => false),
					setFilter: vi.fn(),
					release: vi.fn()
				})
			}
		});
		expect(result.container.querySelector('[data-file-rail-slot]')).toBeTruthy();
		expect(result.container.textContent).not.toContain('Trees failed');
		expect(result.container.querySelector('[role="status"]')?.textContent).toBe(
			'Changed files unavailable'
		);
		expect(onDegraded).toHaveBeenCalledOnce();
		expect(onDegraded).toHaveBeenCalledWith('fileRailUnavailable');
	});

	it('contains repeated update failures to the rail and still cleans up exactly once', async () => {
		const release = vi.fn();
		const onDegraded = vi.fn();
		const result = render(FileRail, {
			props: {
				rows,
				selectedPath: null,
				filter: '',
				onDegraded,
				createAdapter: () => ({
					mount: vi.fn(),
					update: () => {
						throw new Error('update failed');
					},
					select: vi.fn(() => false),
					setFilter: vi.fn(),
					release
				})
			}
		});

		await expect(
			result.rerender({
				rows: [{ ...rows[0], additions: 9 }],
				selectedPath: null,
				filter: '',
				createAdapter: () => {
					throw new Error('must retain the lifetime adapter');
				}
			})
		).resolves.toBeUndefined();
		result.unmount();
		expect(release).toHaveBeenCalledOnce();
		expect(onDegraded).toHaveBeenCalledOnce();
	});

	it.each([
		['selection', 'Sources/App.swift', '', true],
		['filter', null, 'App', false]
	] as const)(
		'degrades locally when native %s projection throws',
		(_, selectedPath, filter, selectionFails) => {
			const onDegraded = vi.fn();
			const result = render(FileRail, {
				props: {
					rows,
					selectedPath,
					filter,
					onDegraded,
					createAdapter: () => ({
						mount: vi.fn(),
						update: vi.fn(),
						select: selectionFails
							? () => {
									throw new Error('private selection detail');
								}
							: vi.fn(() => false),
						setFilter: selectionFails
							? vi.fn()
							: () => {
									throw new Error('private filter detail');
								},
						release: vi.fn()
					})
				}
			});

			expect(result.container.querySelector('[role="status"]')?.textContent).toBe(
				'Changed files unavailable'
			);
			expect(result.container.textContent).not.toContain('private');
			expect(onDegraded).toHaveBeenCalledWith('fileRailUnavailable');
			result.unmount();
		}
	);
});
