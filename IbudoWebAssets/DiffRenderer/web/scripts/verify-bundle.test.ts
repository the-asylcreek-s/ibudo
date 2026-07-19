import { cpSync, existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';

import { verifyAppBundle, verifyFreshShippingBundle } from './verify-bundle.mjs';

const committedResources = resolve(dirname(fileURLToPath(import.meta.url)), '../build');
let temporaryRoot: string;
let shippingResources: string;

beforeEach(() => {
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
