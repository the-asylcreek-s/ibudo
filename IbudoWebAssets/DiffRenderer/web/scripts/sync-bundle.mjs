import { spawnSync } from 'node:child_process';
import { resolve } from 'node:path';

import { verifyDirectory } from './verify-bundle.mjs';

const shippingDirectory = resolve('build');

const result = spawnSync('mise', ['exec', '--', 'pnpm', 'build'], {
	stdio: 'inherit',
	env: process.env
});
if (result.error)
	throw new Error(`Unable to build renderer with mise and pnpm: ${result.error.message}`);
if (result.status !== 0) throw new Error(`Renderer build failed with exit status ${result.status}`);
const manifest = verifyDirectory(shippingDirectory);
console.log(
	`Synced ${manifest.resources.length} verified resources in ${shippingDirectory} (${manifest.buildIdentity})`
);
