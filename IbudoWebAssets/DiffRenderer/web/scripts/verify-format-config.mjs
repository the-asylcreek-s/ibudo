import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { format, resolveConfig, resolveConfigFile } from 'prettier';

const configurationPath = new URL('../.prettierrc', import.meta.url);
const configuration = JSON.parse(await readFile(configurationPath, 'utf8'));
const resolved = await resolveConfig(
	new URL('../src/routes/+page.svelte', import.meta.url).pathname
);
const resolvedPath = await resolveConfigFile(
	new URL('../src/routes/+page.svelte', import.meta.url).pathname
);

assert.equal(resolvedPath, configurationPath.pathname);
assert.deepEqual(resolved?.plugins, configuration.plugins);
assert.deepEqual(resolved?.importOrder, configuration.importOrder);
assert.equal(resolved?.importOrderSeparation, true);
assert.equal(resolved?.importOrderSortSpecifiers, true);
assert.equal(resolved?.tailwindStylesheet, './src/app.css');

const classes = await format('<div class="text-white flex px-2"></div>\n', {
	...resolved,
	filepath: 'src/routes/format-proof.svelte'
});
assert.match(classes, /class="flex px-2 text-white"/);

console.log('Verified .prettierrc import and Tailwind ordering');
