// See https://svelte.dev/docs/kit/types#app.d.ts
// for information about these interfaces
import type { RendererController } from '$lib/renderer';

declare global {
	interface Window {
		ibudoDiffRenderer?: Pick<RendererController, 'receive'> & {
			dispatch(request: unknown): unknown | Promise<unknown>;
			release(request: unknown): boolean;
			configure(configuration: unknown): boolean | Promise<boolean>;
			lifecycleSnapshot(): {
				workerPoolReleaseCount: number;
				treeCleanupCount: number;
				treeMountCount: number;
				pierreMountCount: number;
				treeFocusCount: number;
				pierreFocusCount: number;
				incrementalUpdateCount: number;
				emittedEventCount: number;
			};
		};
		webkit?: {
			messageHandlers: {
				ibudoDiffRenderer?: { postMessage(payload: unknown): void };
			};
		};
	}
	namespace App {
		// interface Error {}
		// interface Locals {}
		// interface PageData {}
		// interface PageState {}
		// interface Platform {}
	}
}

export {};
