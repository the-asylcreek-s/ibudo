import type { CodeViewOptions } from '@pierre/diffs';

export const ibudoPierreUnsafeCSS = `
	[data-diff] {
		--diffs-bg: var(--ibudo-diff-background) !important;
		--diffs-light-bg: var(--ibudo-diff-background) !important;
		--diffs-dark-bg: var(--ibudo-diff-background) !important;
		--diffs-fg: var(--ibudo-diff-foreground) !important;
		--diffs-light: var(--ibudo-diff-foreground) !important;
		--diffs-dark: var(--ibudo-diff-foreground) !important;
		--diffs-fg-number-override: var(--ibudo-diff-gutter) !important;
		--diffs-addition-color-override: var(--ibudo-diff-addition) !important;
		--diffs-deletion-color-override: var(--ibudo-diff-deletion) !important;
		--diffs-bg-addition-override: var(--ibudo-diff-addition-background) !important;
		--diffs-bg-addition-emphasis-override: var(--ibudo-diff-addition-emphasis) !important;
		--diffs-bg-addition-number-override: var(--ibudo-diff-addition-background) !important;
		--diffs-fg-number-addition-override: var(--ibudo-diff-addition-bright) !important;
		--diffs-bg-deletion-override: var(--ibudo-diff-deletion-background) !important;
		--diffs-bg-deletion-emphasis-override: var(--ibudo-diff-deletion-emphasis) !important;
		--diffs-bg-deletion-number-override: var(--ibudo-diff-deletion-background) !important;
		--diffs-fg-number-deletion-override: var(--ibudo-diff-deletion) !important;
		--diffs-selection-base: var(--ibudo-diff-selection) !important;
		--diffs-bg-selection-override: var(--ibudo-diff-selection-background) !important;
		--diffs-bg-selection-number-override: var(--ibudo-diff-selection-background) !important;
		--diffs-bg-hover-override: var(--ibudo-diff-hover) !important;
		--diffs-bg-separator-override: var(--ibudo-diff-separator) !important;
		--diffs-font-family: var(--ibudo-font-family), var(--diffs-font-fallback) !important;
		border-color: var(--ibudo-diff-border);
	}

	[data-diff],
	[data-diff] pre,
	[data-diff] code {
		background-color: var(--ibudo-diff-background) !important;
		font-family: var(--ibudo-font-family), var(--diffs-font-fallback) !important;
	}
`;

export const ibudoCodeViewOptions = {
	diffStyle: 'unified',
	overflow: 'scroll',
	stickyHeaders: true,
	theme: 'gruvbox-dark-hard',
	themeType: 'dark',
	unsafeCSS: ibudoPierreUnsafeCSS
} satisfies CodeViewOptions<undefined>;
