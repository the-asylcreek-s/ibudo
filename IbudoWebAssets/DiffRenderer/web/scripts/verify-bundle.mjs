import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { extname, join, resolve } from 'node:path';
import { pathToFileURL } from 'node:url';

import { assertAssetURLs } from './asset-url-policy.mjs';
import { assertDirectoriesEqual, relativeFiles } from './bundle-packaging.mjs';

const manifestName = 'ibudo-diff-renderer-manifest.json';

const expectedMime = (path) =>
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

export const verifyDirectory = (directory) => {
	const manifest = JSON.parse(readFileSync(join(directory, manifestName), 'utf8'));
	const diskPaths = relativeFiles(directory).filter((path) => path !== manifestName);
	const declaredPaths = manifest.resources.map((resource) => resource.path).sort();
	if (JSON.stringify(diskPaths) !== JSON.stringify(declaredPaths))
		throw new Error('Missing or undeclared production file');
	if (
		manifest.protocolVersion !== 1 ||
		manifest.entryHTML !== 'index.html' ||
		!/^[a-f0-9]{64}$/.test(manifest.buildIdentity)
	)
		throw new Error('Invalid manifest identity');
	const workers = manifest.resources
		.filter((resource) => resource.role === 'worker')
		.map((resource) => resource.path)
		.sort();
	if (
		JSON.stringify(workers) !== JSON.stringify([...manifest.workers].sort()) ||
		workers.length === 0
	)
		throw new Error('Missing explicitly declared Pierre worker');
	const roles = new Set(manifest.resources.map((resource) => resource.role));
	for (const required of ['entry', 'style', 'chunk', 'worker', 'license'])
		if (!roles.has(required)) throw new Error(`Missing ${required} asset`);
	for (const resource of manifest.resources) {
		if (
			resource.path.startsWith('/') ||
			resource.path.split('/').some((part) => part === '.' || part === '..')
		)
			throw new Error('Non-canonical resource path');
		const bytes = readFileSync(join(directory, resource.path));
		if (createHash('sha256').update(bytes).digest('hex') !== resource.sha256)
			throw new Error(`Hash mismatch: ${resource.path}`);
		if (expectedMime(resource.path) !== resource.mime)
			throw new Error(`MIME mismatch: ${resource.path}`);
		if (/\b(fixture|src|source)\b/i.test(resource.path))
			throw new Error(`Source or fixture metadata: ${resource.path}`);
		if (/\.(html|css|js)$/.test(resource.path)) {
			const text = bytes.toString('utf8');
			assertAssetURLs(resource.path, text);
			if (/@pierre\/diffs\/react|react-dom|react\.production/.test(text))
				throw new Error(`React production input: ${resource.path}`);
		}
	}

	const graphPath = 'metadata/ibudo-production-graph.json';
	const graph = JSON.parse(readFileSync(join(directory, graphPath), 'utf8'));
	if (graph.version !== 1 || !Array.isArray(graph.nodes) || !Array.isArray(graph.packages))
		throw new Error('Invalid emitted production graph');
	const workerGraphPath = 'metadata/ibudo-worker-graph.json';
	const workerGraph = JSON.parse(readFileSync(join(directory, workerGraphPath), 'utf8'));
	if (
		workerGraph.version !== 1 ||
		!Array.isArray(workerGraph.nodes) ||
		!Array.isArray(workerGraph.packages)
	)
		throw new Error('Invalid emitted worker graph');
	const declared = new Set(declaredPaths);
	const verifyGraph = (candidate, label) => {
		const nodes = new Map(candidate.nodes.map((node) => [node.file, node]));
		if (nodes.size !== candidate.nodes.length) throw new Error(`Duplicate ${label} graph node`);
		for (const node of candidate.nodes) {
			if (!declared.has(node.file) || !node.file.endsWith('.js'))
				throw new Error(`${label} graph node is not a declared script: ${node.file}`);
			if (
				!Array.isArray(node.imports) ||
				!Array.isArray(node.assets) ||
				!Array.isArray(node.packages) ||
				!Array.isArray(node.packageEntries)
			)
				throw new Error(`Malformed ${label} graph node: ${node.file}`);
			for (const dependency of node.imports)
				if (!declared.has(dependency) || !nodes.has(dependency))
					throw new Error(`Missing ${label} graph edge: ${node.file} -> ${dependency}`);
			for (const asset of node.assets)
				if (!declared.has(asset))
					throw new Error(`Missing ${label} graph asset: ${node.file} -> ${asset}`);
		}
		const usedPackages = new Set(candidate.nodes.flatMap((node) => node.packages));
		const packageNames = new Set(candidate.packages);
		if (
			packageNames.size !== usedPackages.size ||
			[...packageNames].some((name) => !usedPackages.has(name))
		)
			throw new Error(`${label} package evidence does not exactly match emitted nodes`);
		return { nodes, usedPackages };
	};
	const main = verifyGraph(graph, 'Main');
	const worker = verifyGraph(workerGraph, 'Worker');
	const mainReachable = new Set();
	const visitMain = (path) => {
		if (mainReachable.has(path)) return;
		mainReachable.add(path);
		const node = main.nodes.get(path);
		if (!node) return;
		for (const dependency of node.imports) visitMain(dependency);
		for (const asset of node.assets) mainReachable.add(asset);
	};
	for (const node of graph.nodes.filter((candidate) => candidate.entry)) visitMain(node.file);
	for (const workerPath of workers)
		if (!mainReachable.has(workerPath))
			throw new Error(`Worker is not reachable from emitted main graph: ${workerPath}`);

	const workerEntries = workerGraph.nodes.filter((candidate) => candidate.entry);
	if (workerEntries.length === 0) throw new Error('Worker graph lacks an entry node');
	if (
		workers.length !== workerEntries.length ||
		workers.some((path) => !workerEntries.some((entry) => entry.file === path))
	)
		throw new Error('Worker graph entries do not exactly match manifest workers');
	const workerReachable = new Set();
	const visitWorker = (path) => {
		if (workerReachable.has(path)) return;
		workerReachable.add(path);
		const node = worker.nodes.get(path);
		if (!node) return;
		for (const dependency of node.imports) visitWorker(dependency);
		for (const asset of node.assets) workerReachable.add(asset);
	};
	for (const entry of workerEntries) visitWorker(entry.file);
	for (const node of workerGraph.nodes)
		if (!workerReachable.has(node.file))
			throw new Error(`Unreachable worker internal node: ${node.file}`);
	for (const resource of manifest.resources.filter((item) =>
		['text/javascript', 'text/css'].includes(item.mime)
	))
		if (!mainReachable.has(resource.path) && !workerReachable.has(resource.path))
			throw new Error(`Unreachable loadable production resource: ${resource.path}`);

	if (
		!main.usedPackages.has('svelte') ||
		!main.usedPackages.has('@pierre/diffs') ||
		!main.usedPackages.has('@pierre/trees') ||
		!main.usedPackages.has('preact')
	)
		throw new Error('Svelte, vanilla Pierre, Trees, or Preact missing from emitted module graph');
	if (
		!worker.usedPackages.has('@pierre/diffs') ||
		![...worker.usedPackages].some((name) => name === 'shiki' || name.startsWith('@shikijs/'))
	)
		throw new Error('Pierre or highlighting packages missing from worker graph');
	const unionPackages = new Set([...main.usedPackages, ...worker.usedPackages]);
	if ([...unionPackages].some((name) => name === 'react' || name === 'react-dom'))
		throw new Error('React package reached production graph');
	const treesEntries = [...graph.nodes, ...workerGraph.nodes].flatMap(
		(node) => node.packageEntries
	);
	if (
		treesEntries.length === 0 ||
		treesEntries.some((entry) =>
			/@pierre\/trees\/(?:dist\/)?(?:react|ssr|web-components)(?:\/|\.|$)/.test(entry)
		)
	)
		throw new Error(
			'Trees production graph is missing vanilla root or includes a non-vanilla entry'
		);
	const notices = JSON.parse(
		readFileSync(join(directory, 'licenses/THIRD-PARTY-NOTICES.json'), 'utf8')
	);
	const noticeNames = new Set(notices.map((item) => item.name));
	if (
		noticeNames.size !== unionPackages.size ||
		[...noticeNames].some((name) => !unionPackages.has(name))
	)
		throw new Error('Third-party notices do not exactly match main and worker package union');
	for (const item of notices) {
		if (
			!declared.has(item.licenseFile) ||
			readFileSync(join(directory, item.licenseFile)).length === 0
		)
			throw new Error(`Missing complete license evidence: ${item.name}`);
		if (
			item.name === '@pierre/trees' &&
			(typeof item.noticeFile !== 'string' ||
				!declared.has(item.noticeFile) ||
				readFileSync(join(directory, item.noticeFile)).length === 0)
		)
			throw new Error('Missing exact @pierre/trees notice evidence');
	}
	return manifest;
};

export const verifyAppBundle = (appBundle) =>
	verifyDirectory(join(resolve(appBundle), 'Contents', 'Resources', 'DiffRenderer'));

export const verifyFreshShippingBundle = (shippingDirectory, cleanBuildDirectories) => {
	if (cleanBuildDirectories.length !== 2)
		throw new Error('Freshness verification requires two clean builds');
	const shipping = verifyDirectory(shippingDirectory);
	const [firstDirectory, secondDirectory] = cleanBuildDirectories;
	const first = verifyDirectory(firstDirectory);
	const second = verifyDirectory(secondDirectory);
	if (JSON.stringify(first) !== JSON.stringify(second)) {
		const secondByPath = new Map(second.resources.map((resource) => [resource.path, resource]));
		const differences = first.resources
			.filter(
				(resource) => JSON.stringify(resource) !== JSON.stringify(secondByPath.get(resource.path))
			)
			.slice(0, 8)
			.map((resource) => resource.path);
		throw new Error(`Manifests differ between clean builds: ${differences.join(', ')}`);
	}
	for (const resource of first.resources) {
		if (
			!readFileSync(join(firstDirectory, resource.path)).equals(
				readFileSync(join(secondDirectory, resource.path))
			)
		)
			throw new Error(`Nondeterministic resource: ${resource.path}`);
	}
	assertDirectoriesEqual(firstDirectory, secondDirectory);
	assertDirectoriesEqual(firstDirectory, shippingDirectory);
	if (shipping.buildIdentity !== first.buildIdentity)
		throw new Error('Shipping Resources differ from clean deterministic build');
	return shipping;
};

export const verifyFreshBuild = (shippingDirectory, cleanBuildDirectory) => {
	const shipping = verifyDirectory(shippingDirectory);
	verifyDirectory(cleanBuildDirectory);
	assertDirectoriesEqual(cleanBuildDirectory, shippingDirectory);
	return shipping;
};

export const compareBuilds = (shippingDirectory, { fresh = false } = {}) => {
	const temporaryRoot = mkdtempSync(join(tmpdir(), 'ibudo-diff-renderer-'));
	try {
		const outputs = (fresh ? ['first'] : ['first', 'second']).map((name) =>
			join(temporaryRoot, name)
		);
		for (const output of outputs) {
			const result = spawnSync('mise', ['exec', '--', 'pnpm', 'build'], {
				stdio: 'inherit',
				env: { ...process.env, IBUDO_RENDERER_OUTPUT_DIR: output }
			});
			if (result.status !== 0) throw new Error('Clean renderer build failed');
		}
		return fresh
			? verifyFreshBuild(shippingDirectory, outputs[0])
			: verifyFreshShippingBundle(shippingDirectory, outputs);
	} finally {
		rmSync(temporaryRoot, { recursive: true, force: true });
	}
};

const isMain = process.argv[1] && import.meta.url === pathToFileURL(resolve(process.argv[1])).href;
if (isMain) {
	const appBundles = process.argv.flatMap((argument, index, arguments_) =>
		argument === '--app-bundle' && arguments_[index + 1] ? [arguments_[index + 1]] : []
	);
	if (appBundles.length > 0) {
		if (appBundles.length !== 2) throw new Error('Expected exact Ibudo and IbudoDebug app paths');
		for (const appBundle of appBundles) {
			const manifest = verifyAppBundle(appBundle);
			console.log(
				`Verified app bundle ${resolve(appBundle)}: ${manifest.resources.length} resources, ${manifest.workers.length} worker, build ${manifest.buildIdentity}`
			);
		}
	} else {
		const fresh = process.argv.includes('--fresh');
		const manifest = compareBuilds(resolve('build'), { fresh });
		console.log(
			`Verified ${manifest.resources.length} resources, ${manifest.workers.length} worker, build ${manifest.buildIdentity}; committed build is fresh (${fresh ? 'one clean build' : 'two deterministic clean builds'})`
		);
	}
}
