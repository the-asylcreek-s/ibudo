import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

describe('renderer typography', () => {
	it('defaults the overridable renderer token to Maple Mono and applies it to Pierre', () => {
		const stylesheet = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');
		expect(stylesheet).toContain("--ibudo-font-family: 'Maple Mono'");
		expect(stylesheet).toMatch(/font-family:\s*var\(--ibudo-font-family\)/);
		expect(stylesheet).toMatch(/diffs-container/);
	});
});
