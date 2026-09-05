import { spawnSync } from 'node:child_process';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { expect, it } from 'vitest';

const webDirectory = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const repository = resolve(webDirectory, '../../..');
const relativeBuildEntry = 'IbudoWebAssets/DiffRenderer/web/build/index.html';
const relativeShippingEntry = relativeBuildEntry;

const git = (...arguments_: string[]) =>
	spawnSync('git', arguments_, { cwd: repository, encoding: 'utf8' });

it('commits the single adapter-static shipping output', () => {
	expect(git('check-ignore', '-q', '--', relativeBuildEntry).status).toBe(1);
	expect(
		git(
			'ls-files',
			'--cached',
			'--others',
			'--exclude-standard',
			'--',
			relativeShippingEntry
		).stdout.trim()
	).toBe(relativeShippingEntry);
});

it('keeps frontend mutation out of ordinary generation and app builds', () => {
	for (const recipe of ['generate', 'build', 'build-debug-app', 'copy-app']) {
		const result = spawnSync('just', ['--dry-run', recipe], {
			cwd: repository,
			encoding: 'utf8'
		});
		expect(result.status).toBe(0);
		expect(result.stdout + result.stderr).not.toMatch(
			/sync-bundle\.mjs|pnpm (?:install|build)|build-ibudo-remote\.sh(?! --check)/
		);
	}
});
