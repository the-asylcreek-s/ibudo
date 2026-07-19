import { spawnSync } from 'node:child_process';
import { readFileSync } from 'node:fs';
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
	const justfile = readFileSync(resolve(repository, 'justfile'), 'utf8');
	expect(justfile).toMatch(/^generate:\s*$/m);
	expect(justfile).not.toMatch(/^generate: diff-renderer-/m);
	expect(justfile).toMatch(/^build: generate$/m);
	expect(justfile).toMatch(/^build-debug-app: generate$/m);
	expect(justfile).toMatch(/^copy-app: build$/m);
});

it('points SwiftPM and both app resource inputs at the tracked shipping directory', () => {
	const packageManifest = readFileSync(resolve(repository, 'Package.swift'), 'utf8');
	const project = readFileSync(resolve(repository, 'project.yml'), 'utf8');
	const appTarget = project.slice(
		project.indexOf('  Ibudo:\n'),
		project.indexOf('  IbudoDebug:\n')
	);
	const debugAppTarget = project.slice(
		project.indexOf('  IbudoDebug:\n'),
		project.indexOf('  IbudoCore:\n')
	);
	expect(packageManifest).toContain('.copy("DiffRenderer/web/build")');
	expect(packageManifest).not.toContain('.copy("DiffRenderer/Resources")');
	expect(appTarget).toContain('IbudoWebAssets/DiffRenderer/web/build');
	expect(debugAppTarget).toContain('IbudoWebAssets/DiffRenderer/web/build');
	expect(project).not.toContain('IbudoWebAssets/DiffRenderer/Resources');
});
