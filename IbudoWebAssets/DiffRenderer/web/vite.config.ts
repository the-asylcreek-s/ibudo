import adapter from '@sveltejs/adapter-static';
import { sveltekit } from '@sveltejs/kit/vite';
import tailwindcss from '@tailwindcss/vite';
import { defineConfig } from 'vite';

import { productionEvidencePlugin } from './scripts/production-evidence-plugin.mjs';

const outputDirectory = process.env.IBUDO_RENDERER_OUTPUT_DIR ?? 'build';

export default defineConfig({
	plugins: [
		productionEvidencePlugin(),
		tailwindcss(),
		sveltekit({
			version: { name: 'ibudo-diff-renderer-v1', pollInterval: 0 },
			compilerOptions: {
				// Force runes mode for the project, except for libraries. Can be removed in svelte 6.
				runes: ({ filename }) =>
					filename.split(/[/\\]/).includes('node_modules') ? undefined : true
			},
			adapter: adapter({ pages: outputDirectory, assets: outputDirectory, fallback: undefined })
		})
	],
	worker: {
		format: 'es',
		plugins: () => [productionEvidencePlugin({ worker: true })]
	}
});
