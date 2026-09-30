import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

import { ibudoCodeViewOptions, ibudoPierreUnsafeCSS } from './pierre-theme';

describe('Ibudo Pierre theme', () => {
	it('passes the approved Gruvbox theme and unsafe CSS to each CodeView', () => {
		expect(ibudoCodeViewOptions).toMatchObject({
			diffStyle: 'unified',
			lineDiffType: 'none',
			itemMetrics: {
				diffHeaderHeight: 40
			},
			layout: {
				gap: 12,
				paddingBottom: 32,
				paddingTop: 8
			},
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

	it('lets Pierre derive diff backgrounds from solid Gruvbox colors', () => {
		expect(ibudoPierreUnsafeCSS).toContain('--diffs-addition-color-override');
		expect(ibudoPierreUnsafeCSS).toContain('--diffs-deletion-color-override');
		for (const override of [
			'--diffs-bg-addition-override',
			'--diffs-bg-addition-emphasis-override',
			'--diffs-bg-addition-number-override',
			'--diffs-bg-deletion-override',
			'--diffs-bg-deletion-emphasis-override',
			'--diffs-bg-deletion-number-override'
		])
			expect(ibudoPierreUnsafeCSS).not.toContain(override);
	});

	it('lets CodeView account for all spacing between diff accordions', () => {
		const appCSS = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');
		expect(ibudoCodeViewOptions.layout.gap).toBe(12);
		expect(appCSS).not.toContain('diffs-container:not(:last-child)');
	});
});
