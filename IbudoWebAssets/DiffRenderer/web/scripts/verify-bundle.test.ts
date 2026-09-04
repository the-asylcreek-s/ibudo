import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';

import {
	compareBuilds,
	verifyAppBundle,
	verifyDirectory,
	verifyFreshBuild,
	verifyFreshShippingBundle
} from './verify-bundle.mjs';

vi.mock('node:child_process', () => {
	const spawnSync = vi.fn();
	return { spawnSync, default: { spawnSync } };
});

const committedResources = resolve(dirname(fileURLToPath(import.meta.url)), '../build');
let temporaryRoot: string;
let shippingResources: string;

beforeEach(() => {
	vi.clearAllMocks();
	temporaryRoot = mkdtempSync(join(tmpdir(), 'ibudo-verify-bundle-'));
	shippingResources = join(temporaryRoot, 'Resources');
	cpSync(committedResources, shippingResources, { recursive: true });
});

afterEach(() => rmSync(temporaryRoot, { recursive: true, force: true }));

describe('shipping bundle freshness verifier', () => {
	it('verifies the committed adapter-static build directly', () => {
		expect(existsSync(join(temporaryRoot, 'build'))).toBe(false);
		expect(() =>
			verifyFreshShippingBundle(shippingResources, [committedResources, committedResources])
		).not.toThrow();
	});

	it('verifies an exact app product renderer directory', () => {
		const appBundle = join(temporaryRoot, 'Ibudo.app');
		const rendererDirectory = join(appBundle, 'Contents', 'Resources', 'DiffRenderer');
		cpSync(committedResources, rendererDirectory, { recursive: true });
		expect(verifyAppBundle(appBundle).buildIdentity).toMatch(/^[a-f0-9]{64}$/);
		rmSync(join(rendererDirectory, 'index.html'));
		expect(() => verifyAppBundle(appBundle)).toThrow(/Missing or undeclared production file/);
	});

	it('rejects an internally valid but stale app renderer', () => {
		const appBundle = join(temporaryRoot, 'Ibudo.app');
		const rendererDirectory = join(appBundle, 'Contents', 'Resources', 'DiffRenderer');
		cpSync(committedResources, rendererDirectory, { recursive: true });
		const staleContent = 'User-agent: *\nDisallow: /stale/\n';
		writeFileSync(join(rendererDirectory, 'robots.txt'), staleContent);
		const manifestPath = join(rendererDirectory, 'ibudo-diff-renderer-manifest.json');
		const manifest = verifyDirectory(committedResources);
		for (const resource of manifest.resources) {
			if (resource.path === 'robots.txt')
				resource.sha256 = createHash('sha256').update(staleContent).digest('hex');
		}
		writeFileSync(manifestPath, JSON.stringify(manifest));
		expect(() => verifyDirectory(rendererDirectory)).not.toThrow();
		expect(() => verifyAppBundle(appBundle)).toThrow(/Shipping resources are stale/);
	});

	it('verifies one app from another working directory without rebuilding', async () => {
		const appBundle = join(temporaryRoot, 'Ibudo.app');
		cpSync(committedResources, join(appBundle, 'Contents', 'Resources', 'DiffRenderer'), {
			recursive: true
		});
		const { spawnSync: runNode } =
			await vi.importActual<typeof import('node:child_process')>('node:child_process');
		const result = runNode(
			process.execPath,
			[resolve(committedResources, '../scripts/verify-bundle.mjs'), '--app-bundle', appBundle],
			{ cwd: temporaryRoot, encoding: 'utf8' }
		);
		expect(result.status, result.stderr).toBe(0);
		expect(result.stdout).toContain(`Verified app bundle ${appBundle}`);
		expect(existsSync(join(temporaryRoot, 'build'))).toBe(false);
	});

	it('rejects missing, extra, and changed Resources files', () => {
		const robotsPath = join(shippingResources, 'robots.txt');
		const robots = readFileSync(robotsPath);
		rmSync(robotsPath);
		expect(() =>
			verifyFreshShippingBundle(shippingResources, [committedResources, committedResources])
		).toThrow(/Missing or undeclared production file/);
		writeFileSync(robotsPath, robots);

		const extraPath = join(shippingResources, 'extra.js');
		writeFileSync(extraPath, 'extra');
		expect(() =>
			verifyFreshShippingBundle(shippingResources, [committedResources, committedResources])
		).toThrow(/Missing or undeclared production file/);
		rmSync(extraPath);

		const entryPath = join(shippingResources, 'index.html');
		const entry = readFileSync(entryPath);
		writeFileSync(entryPath, 'stale');
		expect(() =>
			verifyFreshShippingBundle(shippingResources, [committedResources, committedResources])
		).toThrow(/Hash mismatch: index\.html/);
		writeFileSync(entryPath, entry);
	});
});

describe('one-build freshness mode', () => {
	it('accepts an identical clean build', () => {
		expect(verifyFreshBuild(shippingResources, committedResources).buildIdentity).toMatch(
			/^[a-f0-9]{64}$/
		);
	});

	it('rejects an internally valid but stale shipping manifest', () => {
		const manifestPath = join(shippingResources, 'ibudo-diff-renderer-manifest.json');
		const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
		manifest.buildIdentity =
			manifest.buildIdentity === '0'.repeat(64) ? '1'.repeat(64) : '0'.repeat(64);
		writeFileSync(manifestPath, JSON.stringify(manifest));
		expect(() => verifyFreshBuild(shippingResources, committedResources)).toThrow(
			/Shipping resources are stale/
		);
	});

	it.each([true, false])(
		'builds the expected number of times with fresh=%s and cleans up',
		(fresh) => {
			const outputs: string[] = [];
			vi.mocked(spawnSync).mockImplementation((_command, _args, options) => {
				const output = options?.env?.IBUDO_RENDERER_OUTPUT_DIR;
				if (!output) throw new Error('Missing clean build output directory');
				outputs.push(output);
				cpSync(committedResources, output, { recursive: true });
				return { status: 0, pid: 0, output: [], stdout: '', stderr: '', signal: null };
			});
			expect(() => compareBuilds(shippingResources, fresh ? { fresh } : undefined)).not.toThrow();
			expect(spawnSync).toHaveBeenCalledTimes(fresh ? 1 : 2);
			for (const output of outputs) expect(existsSync(dirname(output))).toBe(false);
		}
	);

	it('cleans up when the clean build fails', () => {
		let output: string | undefined;
		vi.mocked(spawnSync).mockImplementation((_command, _args, options) => {
			output = options?.env?.IBUDO_RENDERER_OUTPUT_DIR;
			return { status: 1, pid: 0, output: [], stdout: '', stderr: '', signal: null };
		});
		expect(() => compareBuilds(shippingResources, { fresh: true })).toThrow(
			'Clean renderer build failed'
		);
		expect(spawnSync).toHaveBeenCalledTimes(1);
		expect(output).toBeDefined();
		if (output) expect(existsSync(dirname(output))).toBe(false);
	});
});
