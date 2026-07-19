import {
	cpSync,
	existsSync,
	mkdtempSync,
	readFileSync,
	readdirSync,
	renameSync,
	rmSync,
	statSync
} from 'node:fs';
import { basename, dirname, join, relative, sep } from 'node:path';

const absoluteFiles = (directory) =>
	readdirSync(directory).flatMap((name) => {
		const path = join(directory, name);
		return statSync(path).isDirectory() ? absoluteFiles(path) : [path];
	});

export const relativeFiles = (directory) =>
	absoluteFiles(directory)
		.map((path) => relative(directory, path).split(sep).join('/'))
		.sort();

export const assertDirectoriesEqual = (expectedDirectory, actualDirectory) => {
	if (!existsSync(actualDirectory))
		throw new Error(`Shipping resources missing: ${actualDirectory}`);
	const expected = relativeFiles(expectedDirectory);
	const actual = relativeFiles(actualDirectory);
	const expectedPaths = new Set(expected);
	const actualPaths = new Set(actual);
	const missing = expected.filter((path) => !actualPaths.has(path));
	const extra = actual.filter((path) => !expectedPaths.has(path));
	const changed = expected.filter(
		(path) =>
			actualPaths.has(path) &&
			!readFileSync(join(expectedDirectory, path)).equals(readFileSync(join(actualDirectory, path)))
	);
	if (missing.length > 0 || extra.length > 0 || changed.length > 0) {
		const summarize = (label, paths) =>
			paths.length > 0 ? `${label}: ${paths.slice(0, 8).join(', ')}` : null;
		throw new Error(
			`Shipping resources are stale (${[
				summarize('missing', missing),
				summarize('extra', extra),
				summarize('changed', changed)
			]
				.filter(Boolean)
				.join('; ')})`
		);
	}
};

export const promoteVerifiedDirectory = (
	sourceDirectory,
	destinationDirectory,
	verifyDirectory,
	fileSystem = { rename: renameSync }
) => {
	verifyDirectory(sourceDirectory);
	const parent = dirname(destinationDirectory);
	const stagedDirectory = mkdtempSync(join(parent, `.${basename(destinationDirectory)}.next-`));
	const backupRoot = mkdtempSync(join(parent, `.${basename(destinationDirectory)}.backup-`));
	const backupDirectory = join(backupRoot, basename(destinationDirectory));
	let previousMoved = false;
	let preserveBackup = false;
	try {
		cpSync(sourceDirectory, stagedDirectory, { recursive: true });
		verifyDirectory(stagedDirectory);
		assertDirectoriesEqual(sourceDirectory, stagedDirectory);
		if (existsSync(destinationDirectory)) {
			fileSystem.rename(destinationDirectory, backupDirectory);
			previousMoved = true;
		}
		fileSystem.rename(stagedDirectory, destinationDirectory);
		previousMoved = false;
	} catch (error) {
		if (previousMoved && !existsSync(destinationDirectory)) {
			try {
				fileSystem.rename(backupDirectory, destinationDirectory);
				previousMoved = false;
			} catch (rollbackError) {
				preserveBackup = true;
				throw new Error(
					`Rollback failed after promotion error (${error instanceof Error ? error.message : String(error)}); backup preserved at ${backupDirectory}: ${rollbackError instanceof Error ? rollbackError.message : String(rollbackError)}`,
					{ cause: rollbackError }
				);
			}
		}
		throw error;
	} finally {
		rmSync(stagedDirectory, { recursive: true, force: true });
		if (!preserveBackup) rmSync(backupRoot, { recursive: true, force: true });
	}
};
