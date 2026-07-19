import {
	existsSync,
	mkdirSync,
	mkdtempSync,
	readFileSync,
	renameSync,
	rmSync,
	writeFileSync
} from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';

import { assertDirectoriesEqual, promoteVerifiedDirectory } from './bundle-packaging.mjs';

const roots: string[] = [];
const directory = () => {
	const value = mkdtempSync(join(tmpdir(), 'ibudo-bundle-packaging-'));
	roots.push(value);
	return value;
};
const file = (root: string, path: string, content: string) => {
	const components = path.split('/');
	components.pop();
	mkdirSync(join(root, ...components), { recursive: true });
	writeFileSync(join(root, path), content);
};

afterEach(() => {
	for (const root of roots.splice(0)) rmSync(root, { recursive: true, force: true });
});

describe('shipping bundle packaging', () => {
	it('detects missing, extra, and stale shipping resources', () => {
		const expected = directory();
		const actual = directory();
		file(expected, 'index.html', 'current');
		file(expected, 'assets/app.js', 'current');
		file(actual, 'index.html', 'stale');
		file(actual, 'extra.js', 'extra');

		expect(() => assertDirectoriesEqual(expected, actual)).toThrow(
			/missing: assets\/app\.js; extra: extra\.js; changed: index\.html/
		);
	});

	it('replaces the shipping directory only after verifying a complete staged mirror', () => {
		const root = directory();
		const source = join(root, 'source');
		const destination = join(root, 'Resources');
		mkdirSync(source);
		mkdirSync(destination);
		file(source, 'index.html', 'current');
		file(source, 'assets/app.js', 'current');
		file(destination, 'stale.js', 'stale');
		const verified: string[] = [];

		promoteVerifiedDirectory(source, destination, (candidate) => verified.push(candidate));

		expect(verified).toHaveLength(2);
		expect(readFileSync(join(destination, 'index.html'), 'utf8')).toBe('current');
		expect(() => readFileSync(join(destination, 'stale.js'))).toThrow();
		expect(() => assertDirectoriesEqual(source, destination)).not.toThrow();
	});

	it('preserves the previous shipping directory when staged verification fails', () => {
		const root = directory();
		const source = join(root, 'source');
		const destination = join(root, 'Resources');
		mkdirSync(source);
		mkdirSync(destination);
		file(source, 'index.html', 'candidate');
		file(destination, 'index.html', 'previous');
		let verification = 0;

		expect(() =>
			promoteVerifiedDirectory(source, destination, () => {
				verification += 1;
				if (verification === 2) throw new Error('invalid staged output');
			})
		).toThrow('invalid staged output');

		expect(readFileSync(join(destination, 'index.html'), 'utf8')).toBe('previous');
	});

	it('preserves and reports the backup when promotion and rollback both fail', () => {
		const root = directory();
		const source = join(root, 'source');
		const destination = join(root, 'Resources');
		mkdirSync(source);
		mkdirSync(destination);
		file(source, 'index.html', 'candidate');
		file(destination, 'index.html', 'previous');
		const renames: Array<[string, string]> = [];

		let failure: unknown;
		try {
			promoteVerifiedDirectory(source, destination, () => undefined, {
				rename(from, to) {
					renames.push([from, to]);
					if (renames.length === 1) renameSync(from, to);
					else if (renames.length === 2) throw new Error('promotion failed');
					else throw new Error('rollback failed');
				}
			});
		} catch (error) {
			failure = error;
		}

		const backupDirectory = renames[0][1];
		expect(failure).toBeInstanceOf(Error);
		expect((failure as Error).message).toContain('Rollback failed');
		expect((failure as Error).message).toContain(backupDirectory);
		expect(existsSync(backupDirectory)).toBe(true);
		expect(readFileSync(join(backupDirectory, 'index.html'), 'utf8')).toBe('previous');
	});
});
