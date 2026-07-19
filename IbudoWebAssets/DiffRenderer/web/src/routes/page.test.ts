import { cleanup, render, screen, waitFor, within } from '@testing-library/svelte';
import userEvent from '@testing-library/user-event';
import { afterEach, describe, expect, it, vi } from 'vitest';

import {
	fixtureMetadata,
	fixtureRequest,
	fixtureRuntimeConfiguration,
	normalFixture,
	rendererFixtures
} from '$lib/fixtures';
import Page from './+page.svelte';

describe('diff renderer semantics', () => {
	afterEach(() => {
		cleanup();
		Reflect.deleteProperty(window, 'webkit');
	});

	it('reports the exact shell-ready identity after installing the bridge', async () => {
		const postMessage = vi.fn(() => {
			expect(window.ibudoDiffRenderer).toBeDefined();
		});
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 3,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);

		await waitFor(() =>
			expect(postMessage).toHaveBeenCalledWith({
				kind: 'shellReady',
				protocolVersion: 3,
				buildIdentity: 'build-123',
				shell: 'ready'
			})
		);
	});

	it('echoes the structured renderer identity and returns exact acknowledgements', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);

		await waitFor(() =>
			expect(postMessage).toHaveBeenCalledWith({
				protocolVersion: 1,
				requestID: 'request-1',
				paneID: 'pane-1',
				documentID: 'document-1',
				generation: 1,
				eventID: 'renderer-1',
				event: 'ready'
			})
		);
		const request = fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() });
		expect(await window.ibudoDiffRenderer?.dispatch(request)).toEqual({
			protocolVersion: 1,
			requestID: request.requestID,
			paneID: request.paneID,
			documentID: request.documentID,
			generation: request.generation,
			sequence: request.sequence
		});
	});

	it('saturates event diagnostics and resets the count on renderer remount', async () => {
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1,
				buildIdentity: 'build-123',
				runtime: fixtureRuntimeConfiguration()
			})
		).toBe(true);
		expect(
			await window.ibudoDiffRenderer?.dispatch(
				fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() })
			)
		).not.toBeNull();

		for (let sequence = 1; sequence <= 20_000; sequence += 1)
			window.ibudoDiffRenderer?.receive(
				fixtureRequest(
					'restoreHints',
					{ restoreHints: { focusedTarget: null, selection: null } },
					sequence
				)
			);

		expect(window.ibudoDiffRenderer?.lifecycleSnapshot()).toEqual({
			workerPoolReleaseCount: 0,
			incrementalUpdateCount: 0,
			emittedEventCount: 10_000
		});

		cleanup();
		render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(window.ibudoDiffRenderer?.lifecycleSnapshot().emittedEventCount).toBe(0);
	});

	it('does not report readiness without a valid native bootstrap', async () => {
		const postMessage = vi.fn();
		window.webkit = { messageHandlers: { ibudoDiffRenderer: { postMessage } } };

		render(Page);

		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		expect(
			await window.ibudoDiffRenderer?.configure({
				protocolVersion: 1.5,
				buildIdentity: 'build-123'
			})
		).toBe(false);
		expect(postMessage).not.toHaveBeenCalled();
	});

	it('announces state and exposes labeled keyboard traversal controls', async () => {
		render(Page);
		expect(screen.getByRole('main', { name: 'Diff renderer' })).toBeTruthy();
		expect(screen.getByRole('status').textContent).toMatch(/Loading|Receiving|Ready/);
		const next = screen.getByRole('button', { name: 'Next file' });
		expect((next as HTMLButtonElement).disabled).toBe(true);
		expect(screen.getByText(/additions/)).toBeTruthy();
		expect(screen.getByText(/deletions/)).toBeTruthy();
	});

	it('rejects duplicate file keys before Svelte renders them', async () => {
		const previousBridge = (
			window as unknown as { ibudoDiffRenderer?: { receive(request: unknown): boolean } }
		).ibudoDiffRenderer;
		const page = render(Page);
		await waitFor(() => {
			const currentBridge = (
				window as unknown as { ibudoDiffRenderer?: { receive(request: unknown): boolean } }
			).ibudoDiffRenderer;
			expect(currentBridge).toBeDefined();
			expect(currentBridge).not.toBe(previousBridge);
		});
		const bridge = (
			window as unknown as { ibudoDiffRenderer: { receive(request: unknown): boolean } }
		).ibudoDiffRenderer;
		expect(
			bridge.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(
			bridge.receive(
				fixtureRequest(
					'appendItems',
					{
						items: [normalFixture(), normalFixture({ displayPath: 'Duplicate.swift' })]
					},
					1
				)
			)
		).toBe(false);
		expect(within(page.container).getByText('Waiting for diff content')).toBeTruthy();
	});

	it('shows a completed empty state after an empty document delivery', async () => {
		const previousBridge = window.ibudoDiffRenderer;
		const page = render(Page);
		await waitFor(() => {
			expect(window.ibudoDiffRenderer).toBeDefined();
			expect(window.ibudoDiffRenderer).not.toBe(previousBridge);
		});
		const bridge = window.ibudoDiffRenderer;
		expect(
			bridge?.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(bridge?.receive(fixtureRequest('completeDocument', null, 1))).toBe(true);

		await waitFor(() =>
			expect(within(page.container).getByText('No changes to display')).toBeTruthy()
		);
		expect(within(page.container).queryByText('Waiting for diff content')).toBeNull();
	});

	it('reveals bounded fallback content only after explicit expansion', async () => {
		const user = userEvent.setup();
		const page = render(Page);
		await waitFor(() => expect(window.ibudoDiffRenderer).toBeDefined());
		const bridge = window.ibudoDiffRenderer;
		expect(
			bridge?.receive(fixtureRequest('beginDocument', { documentMetadata: fixtureMetadata() }))
		).toBe(true);
		expect(
			bridge?.receive(fixtureRequest('appendItems', { items: [rendererFixtures.longLine] }, 1))
		).toBe(true);

		const toggle = await screen.findByRole('button', {
			name: 'Expand fallback for Sources/App.swift'
		});
		expect(toggle.getAttribute('aria-expanded')).toBe('false');
		expect(within(page.container).queryByText('bounded')).toBeNull();

		await user.click(toggle);
		expect(toggle.getAttribute('aria-expanded')).toBe('true');
		expect(within(page.container).getByText('bounded')).toBeTruthy();

		await user.click(toggle);
		expect(toggle.getAttribute('aria-expanded')).toBe('false');
		expect(within(page.container).queryByText('bounded')).toBeNull();
	});
});
