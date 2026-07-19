import { describe, expect, it, vi } from 'vitest';

import { fixtureMetadata, fixtureRequest, rendererFixtures } from './fixtures';
import { PierreRendererAdapter } from './pierre-adapter';
import { type DiffFile, RendererController, StrictRendererSchema } from './renderer';

const render = (items: readonly DiffFile[]) => {
	const controller = new RendererController(() => {});
	controller.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }));
	controller.receive(fixtureRequest('appendItems', { items: [...items] }, 1));
	controller.rendererDidCommit({
		requestID: 'request-1',
		documentID: 'document-1',
		generation: 1,
		revision: controller.snapshot.renderRevision
	});
	controller.receive(fixtureRequest('completeDocument', null, 2));
	return controller;
};

describe('named deterministic production fixtures', () => {
	it('normal remains expanded, searchable, and copyable', () => {
		const controller = render([rendererFixtures.normal]);
		expect(controller.snapshot.files[0]).toMatchObject({ collapsed: true, fallbackReason: null });
		expect(controller.model.find('shared')).toHaveLength(1);
	});

	it('multi-file preserves deterministic order and progress count', () => {
		const controller = render(rendererFixtures.multiFile);
		expect(controller.snapshot.files.map((file) => file.fileID)).toEqual([
			'normal-file',
			'second-file'
		]);
		expect(controller.snapshot.announcement).toBe('Ready: 2 files');
	});

	it('renamed preserves old and new visible paths', () => {
		const renamed = render([rendererFixtures.renamed]).snapshot.files[0];
		expect(renamed).toMatchObject({
			status: 'renamed',
			oldDisplayPath: 'Old.swift',
			displayPath: 'Sources/App.swift'
		});
	});

	it('binary is collapsed with its metadata-only fallback', () => {
		expect(render([rendererFixtures.binary]).snapshot.files[0]).toMatchObject({
			collapsed: true,
			fallbackReason: 'Binary file',
			isBinary: true
		});
	});

	it('generated stays collapsed despite renderable hunks', () => {
		expect(render([rendererFixtures.generated]).snapshot.files[0]).toMatchObject({
			collapsed: true,
			isGenerated: true,
			sizeReasons: ['generated']
		});
	});

	it('large stays collapsed and remains semantically searchable', () => {
		const controller = render([rendererFixtures.large]);
		expect(controller.snapshot.files[0]).toMatchObject({ collapsed: true, sizeClass: 'large' });
		expect(controller.model.find('shared')).toHaveLength(1);
	});

	it('long-line exposes the bounded visible fallback', () => {
		expect(render([rendererFixtures.longLine]).snapshot.files[0]).toMatchObject({
			collapsed: true,
			fallbackReason: 'Showing bounded plain text',
			fallback: { type: 'boundedRawPatch', content: 'bounded', isTruncated: true }
		});
	});

	it('deletion-heavy is collapsed while retaining native hunks', () => {
		expect(render([rendererFixtures.deletionHeavy]).snapshot.files[0]).toMatchObject({
			collapsed: true,
			sizeReasons: ['deletionHeavy']
		});
	});

	it('malformed is rejected before production state mutation', () => {
		const request = fixtureRequest('appendItems', { items: [rendererFixtures.malformed] }, 1);
		expect(StrictRendererSchema.parseRequest(request).ok).toBe(false);
		const controller = new RendererController(() => {});
		controller.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }));
		expect(controller.receive(request)).toBe(false);
		expect(controller.snapshot.files).toHaveLength(0);
	});

	it('stale is visible and suppresses mutation interaction only', () => {
		const controller = new RendererController(() => {});
		controller.receive(
			fixtureRequest('beginDocument', {
				documentMetadata: fixtureMetadata(rendererFixtures.stale.contentState)
			})
		);
		expect(controller.snapshot).toMatchObject({ stale: true, phase: 'degraded' });
		expect(controller.requestAction({ type: 'navigate', target: 'nextFile' })).toBe(true);
		expect(
			controller.requestAction({
				type: 'stageHunk',
				fileID: 'normal-file',
				hunkID: 'normal-hunk'
			})
		).toBe(false);
	});

	it('parse-failed exposes the unavailable reason without fake hunks', () => {
		expect(render([rendererFixtures.parseFailed]).snapshot.files[0]).toMatchObject({
			hunks: null,
			fallbackReason: 'Parse failed'
		});
	});

	it('no-newline retains its semantic marker and does not fabricate a numbered line', () => {
		const line = render([rendererFixtures.noNewline]).snapshot.files[0].hunks?.[0].lines[0];
		expect(line).toEqual(
			expect.objectContaining({
				kind: 'noNewline',
				oldLineNumber: null,
				newLineNumber: null,
				content: 'No newline at end of file'
			})
		);
	});

	it('worker failure enters bounded degraded fallback and terminates', () => {
		const terminate = vi.fn();
		const events: string[] = [];
		const adapter = new PierreRendererAdapter({
			poolSize: 2,
			totalASTLRUCacheSize: 32,
			highlightSourceBytes: 524_288,
			createPool: () => ({ terminate }),
			createView: () => ({
				setup: () => undefined,
				addItems: () => undefined,
				setItems: () => undefined,
				scrollTo: () => undefined,
				setSelectedLines: () => undefined,
				cleanUp: () => undefined
			}),
			emit: (event) => events.push(event)
		});
		adapter.mount(document.createElement('div'));
		adapter.append([rendererFixtures.normal]);
		adapter.fail(rendererFixtures.workerFailure);
		expect(adapter.fallback).toMatchObject({ code: 'workerFailed', phase: 'degraded' });
		expect(adapter.fallback?.text).toContain('Worker failed');
		expect(events).toContain('renderFailed');
		expect(terminate).toHaveBeenCalledOnce();
	});
});
