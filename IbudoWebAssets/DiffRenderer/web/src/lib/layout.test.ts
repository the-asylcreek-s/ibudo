import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { describe, expect, it } from 'vitest';

const stylesheet = readFileSync(join(process.cwd(), 'src/app.css'), 'utf8');
const fileRailComponent = readFileSync(join(process.cwd(), 'src/lib/FileRail.svelte'), 'utf8');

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
		expect(declarationsFor('.files-sidebar')).toContain('display: flex;');
		expect(declarationsFor('.files-sidebar')).toContain('flex-direction: column;');
		expect(declarationsFor('.files-sidebar')).toContain('overflow: hidden;');
		expect(fileRailComponent).toMatch(/aside\s*\{[^}]*flex:\s*1;/s);
		expect(fileRailComponent).toMatch(/aside\s*\{[^}]*min-height:\s*0;/s);
	});

	it('allows each diff header to stick inside the changes scroller', () => {
		expect(declarationsFor('.diff-host diffs-container')).toContain('overflow: clip;');
		expect(declarationsFor('.diff-file-header')).toContain('position: sticky;');
		expect(declarationsFor('.diff-file-header')).toContain('top: 0;');
	});

	it('keeps the diff status and chevron centered on a fixed axis', () => {
		expect(declarationsFor('.diff-file-chevron')).toContain('display: grid;');
		expect(declarationsFor('.diff-file-chevron')).toContain('width: 20px;');
		expect(declarationsFor('.diff-file-chevron')).toContain('height: 20px;');
		expect(declarationsFor('.diff-file-chevron')).toContain('place-items: center;');
		expect(declarationsFor('.status-badge')).toContain('line-height: 1;');
	});
});
