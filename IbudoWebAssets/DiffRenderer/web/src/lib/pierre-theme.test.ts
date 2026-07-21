import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

import { ibudoCodeViewOptions, ibudoPierreUnsafeCSS } from './pierre-theme';

describe('Ibudo Pierre theme', () => {
	it('passes the approved Gruvbox theme and unsafe CSS to each CodeView', () => {
		expect(ibudoCodeViewOptions).toMatchObject({
			diffStyle: 'unified',
			overflow: 'scroll',
			stickyHeaders: true,
			theme: 'gruvbox-dark-hard',
			themeType: 'dark',
			unsafeCSS: ibudoPierreUnsafeCSS
		});
	});

	it('uses inherited Ibudo tokens and Maple Mono without forced italics', () => {
		const appCSS = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');
		for (const token of [
			'--ibudo-diff-background',
			'--ibudo-diff-foreground',
			'--ibudo-diff-gutter',
			'--ibudo-diff-addition',
			'--ibudo-diff-deletion',
			'--ibudo-diff-selection',
			'--ibudo-diff-hover',
			'--ibudo-diff-separator',
			'--ibudo-diff-border',
			'--ibudo-font-family'
		]) {
			expect(ibudoPierreUnsafeCSS).toContain(`var(${token})`);
			expect(appCSS).toContain(`${token}:`);
		}
		expect(ibudoPierreUnsafeCSS).toContain(
			'--diffs-font-family: var(--ibudo-font-family), var(--diffs-font-fallback)'
		);
		expect(ibudoPierreUnsafeCSS).not.toContain('font-style: italic');
	});

	it('separates adjacent diff accordions without trailing space', () => {
		const appCSS = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');
		expect(appCSS).toContain('diffs-container:not(:last-child)');
		expect(appCSS).toContain('margin-block-end: 0.5rem');
	});
});
