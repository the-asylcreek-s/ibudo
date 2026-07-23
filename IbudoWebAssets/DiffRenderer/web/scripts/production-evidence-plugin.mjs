import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';

/** @typedef {{ name: string, version: string, license: string, text: string, notice: string | null }} PackageDetails */
/** @typedef {{ file: string, entry: boolean, imports: string[], assets: string[], packages: string[], packageEntries: string[] }} GraphNode */
/** @typedef {{ version: number, nodes: GraphNode[], packages: PackageDetails[] }} WorkerEvidence */

/** @param {string} moduleID @returns {PackageDetails | null} */
const packageDetails = (moduleID) => {
	const marker = '/node_modules/';
	const index = moduleID.lastIndexOf(marker);
	if (index < 0) return null;
	const rest = moduleID.slice(index + marker.length);
	const parts = rest.split('/');
	const name = parts[0].startsWith('@') ? `${parts[0]}/${parts[1]}` : parts[0];
	const root = join(moduleID.slice(0, index + marker.length), name);
	const packageJSONPath = join(root, 'package.json');
	if (!existsSync(packageJSONPath)) return null;
	const packageJSON = JSON.parse(readFileSync(packageJSONPath, 'utf8'));
	const licenseName = ['LICENSE', 'LICENSE.md', 'LICENSE.txt', 'LICENCE', 'COPYING'].find((file) =>
		existsSync(join(root, file))
	);
	const declaredLicense =
		typeof packageJSON.license === 'string' ? packageJSON.license : 'SEE LICENSE TEXT';
	const generatedLicense =
		declaredLicense.toUpperCase() === 'MIT'
			? `MIT License\n\nCopyright (c) ${packageJSON.author?.name ?? packageJSON.author ?? `${name} contributors`}\n\nPermission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:\n\nThe above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.\n\nTHE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.\n`
			: declaredLicense.toUpperCase() === 'APACHE-2.0'
				? readFileSync(join(process.cwd(), 'node_modules/typescript/LICENSE.txt'), 'utf8')
				: null;
	if (!licenseName && !generatedLicense)
		throw new Error(`Production package lacks license text: ${name} (${declaredLicense})`);
	const noticeName = ['NOTICE', 'NOTICE.md', 'NOTICE.txt'].find((file) =>
		existsSync(join(root, file))
	);
	return {
		name,
		version: packageJSON.version,
		license: declaredLicense,
		text: licenseName ? readFileSync(join(root, licenseName), 'utf8') : (generatedLicense ?? ''),
		notice: noticeName ? readFileSync(join(root, noticeName), 'utf8') : null
	};
};

/** @param {string[]} modules @returns {string[]} */
const packageEntriesFor = (modules) =>
	modules
		.flatMap((moduleID) => {
			const marker = '/node_modules/';
			const index = moduleID.lastIndexOf(marker);
			if (index < 0) return [];
			const entry = moduleID.slice(index + marker.length);
			return entry.startsWith('@pierre/trees/') ? [entry] : [];
		})
		.sort();

/** @param {string[]} modules @returns {PackageDetails[]} */
const packagesFor = (modules) => {
	/** @type {Map<string, PackageDetails>} */
	const packages = new Map();
	for (const moduleID of modules) {
		const details = packageDetails(moduleID);
		if (details) packages.set(details.name, details);
	}
	return [...packages.values()].sort((left, right) => left.name.localeCompare(right.name));
};

/** @param {string} name */
const safeName = (name) => name.replace('@', '').replaceAll('/', '__');

/** @type {WorkerEvidence | null} */
let workerEvidence = null;

/** @param {{ worker?: boolean }} [options] @returns {import('vite').Plugin} */
export const productionEvidencePlugin = ({ worker = false } = {}) => {
	return {
		name: 'ibudo-production-evidence',
		generateBundle(_outputOptions, bundle) {
			const chunks = Object.values(bundle).filter((item) => item.type === 'chunk');
			if (worker) {
				const allPackages = new Map();
				const nodes = chunks.map((chunk) => {
					const packages = packagesFor(Object.keys(chunk.modules));
					for (const item of packages) allPackages.set(item.name, item);
					return {
						file: chunk.fileName,
						entry: chunk.isEntry,
						imports: [...chunk.imports, ...chunk.dynamicImports].sort(),
						assets: [
							...(chunk.viteMetadata?.importedCss ?? []),
							...(chunk.viteMetadata?.importedAssets ?? [])
						].sort(),
						packages: packages.map((item) => item.name),
						packageEntries: packageEntriesFor(Object.keys(chunk.modules))
					};
				});
				workerEvidence = {
					version: 1,
					nodes: nodes.sort((left, right) => left.file.localeCompare(right.file)),
					packages: [...allPackages.values()].sort((left, right) =>
						left.name.localeCompare(right.name)
					)
				};
				return;
			}
			if (!chunks.some((chunk) => Object.keys(chunk.modules).some((id) => id.includes('/svelte/'))))
				return;
			if (!workerEvidence) return;
			const workerGraph = workerEvidence;

			const allPackages = new Map();
			const nodes = chunks.map((chunk) => {
				const packages = packagesFor(Object.keys(chunk.modules));
				for (const item of packages) allPackages.set(item.name, item);
				const workerAssets = workerGraph.nodes
					.filter((node) => node.entry)
					.filter((node) => chunk.code.includes(relative(dirname(chunk.fileName), node.file)))
					.map((node) => node.file);
				return {
					file: chunk.fileName,
					entry: chunk.isEntry,
					imports: [...chunk.imports, ...chunk.dynamicImports].sort(),
					assets: [
						...workerAssets,
						...(chunk.viteMetadata?.importedCss ?? []),
						...(chunk.viteMetadata?.importedAssets ?? [])
					].sort(),
					packages: packages.map((item) => item.name),
					packageEntries: packageEntriesFor(Object.keys(chunk.modules))
				};
			});
			const mainPackages = [...allPackages.values()].sort((left, right) =>
				left.name.localeCompare(right.name)
			);
			for (const item of workerGraph.packages) allPackages.set(item.name, item);
			const packages = [...allPackages.values()].sort((left, right) =>
				left.name.localeCompare(right.name)
			);
			const evidence = packages.map((item) => ({
				name: item.name,
				version: item.version,
				license: item.license,
				licenseFile: `licenses/${safeName(item.name)}-${item.version}.txt`,
				...(item.notice
					? { noticeFile: `licenses/${safeName(item.name)}-${item.version}-NOTICE.txt` }
					: {})
			}));
			for (const [index, item] of packages.entries()) {
				this.emitFile({ type: 'asset', fileName: evidence[index].licenseFile, source: item.text });
				if (item.notice)
					this.emitFile({
						type: 'asset',
						fileName: evidence[index].noticeFile,
						source: item.notice
					});
			}
			this.emitFile({
				type: 'asset',
				fileName: 'licenses/THIRD-PARTY-NOTICES.json',
				source: `${JSON.stringify(evidence, null, 2)}\n`
			});
			this.emitFile({
				type: 'asset',
				fileName: 'licenses/THIRD-PARTY-NOTICES.txt',
				source: `${evidence.map((item) => `${item.name} ${item.version} - ${item.license} - ${item.licenseFile}`).join('\n')}\n`
			});
			this.emitFile({
				type: 'asset',
				fileName: 'metadata/ibudo-production-graph.json',
				source: `${JSON.stringify({ version: 1, nodes: nodes.sort((left, right) => left.file.localeCompare(right.file)), packages: mainPackages.map((item) => item.name) }, null, 2)}\n`
			});
			this.emitFile({
				type: 'asset',
				fileName: 'metadata/ibudo-worker-graph.json',
				source: `${JSON.stringify(
					{
						version: workerGraph.version,
						nodes: workerGraph.nodes,
						packages: workerGraph.packages.map((item) => item.name)
					},
					null,
					2
				)}\n`
			});
		}
	};
};
