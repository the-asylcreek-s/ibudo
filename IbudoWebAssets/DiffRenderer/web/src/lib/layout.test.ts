import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const stylesheet = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');

const declarationsFor = (selector: string) => {
	const start = stylesheet.indexOf(`${selector} {`);
	const end = stylesheet.indexOf('}', start);
	return stylesheet.slice(start, end);
};

describe('changes pane layout', () => {
	it('keeps the toolbar visible while changes and files scroll independently', () => {
		expect(declarationsFor('html,\nbody')).toContain('height: 100%;');
		expect(declarationsFor('html,\nbody')).toContain('overflow: hidden;');
		expect(declarationsFor('.changes-shell')).toContain('height: 100dvh;');
		expect(declarationsFor('.changes-toolbar')).toContain('position: sticky;');
		expect(declarationsFor('.changes-toolbar')).toContain('top: 0;');
		expect(declarationsFor('.changes-workspace')).toContain('overflow: hidden;');
		expect(declarationsFor('.changes-main')).toContain('overflow: auto;');
		expect(declarationsFor('.files-sidebar')).toContain('overflow: auto;');
	});

	it('allows each diff header to stick inside the changes scroller', () => {
		expect(declarationsFor('.diff-host diffs-container')).toContain('overflow: clip;');
		expect(declarationsFor('.fallback-header')).toContain('position: sticky;');
		expect(declarationsFor('.fallback-header')).toContain('top: 0;');
	});
});
