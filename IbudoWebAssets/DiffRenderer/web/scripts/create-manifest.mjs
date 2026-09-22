import { createHash } from 'node:crypto';
import { readFile, readdir, writeFile } from 'node:fs/promises';
import { extname, join, relative, sep } from 'node:path';

const outputDirectory = process.env.IBUDO_RENDERER_OUTPUT_DIR ?? 'build';
const manifestName = 'ibudo-diff-renderer-manifest.json';

const files = async (directory) => {
	const entries = await readdir(directory, { withFileTypes: true });
	const nested = await Promise.all(
		entries.map((entry) => {
			const path = join(directory, entry.name);
			return entry.isDirectory() ? files(path) : [path];
		})
	);
	return nested.flat();
};

const mime = (path) =>
	({
		'.html': 'text/html',
		'.css': 'text/css',
		'.js': 'text/javascript',
		'.json': 'application/json',
		'.svg': 'image/svg+xml',
		'.png': 'image/png',
		'.woff2': 'font/woff2',
		'.txt': 'text/plain',
		'.md': 'text/plain'
	})[extname(path)] ?? 'application/octet-stream';

const role = (path) => {
	if (path === 'index.html') return 'entry';
	if (path.startsWith('licenses/')) return 'license';
	if (path.endsWith('.css')) return 'style';
	if (/worker[^/]*\.js$/.test(path)) return 'worker';
	if (/\.(svg|png|woff2)$/.test(path)) return 'image';
	if (path.endsWith('.json')) return 'metadata';
	return 'chunk';
};

const resources = await Promise.all(
	(await files(outputDirectory))
		.filter((path) => !path.endsWith(manifestName))
		.map(async (absolutePath) => {
			const path = relative(outputDirectory, absolutePath).split(sep).join('/');
			const bytes = await readFile(absolutePath);
			return {
				path,
				sha256: createHash('sha256').update(bytes).digest('hex'),
				mime: mime(path),
				role: role(path)
			};
		})
);

resources.sort((left, right) => left.path.localeCompare(right.path));
const buildIdentity = createHash('sha256')
	.update(
		resources
			.map((resource) => `${resource.path}:${resource.sha256}:${resource.mime}:${resource.role}`)
			.join('\n')
	)
	.digest('hex');
const workers = resources
	.filter((resource) => resource.role === 'worker')
	.map((resource) => resource.path);
const manifest = { protocolVersion: 1, entryHTML: 'index.html', buildIdentity, workers, resources };
await writeFile(join(outputDirectory, manifestName), `${JSON.stringify(manifest, null, 2)}\n`);
