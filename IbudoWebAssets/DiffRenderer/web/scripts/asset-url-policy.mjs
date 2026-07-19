import { parse as parseJavaScript } from 'acorn';
import { parse as parseHTML } from 'parse5';
import postcss from 'postcss';

const prohibitedURL = (value) => {
	const normalized = value.trim();
	return normalized.startsWith('/') || /^(?:https?|wss?|ftp|data|blob):/iu.test(normalized);
};

const rejectProhibited = (path, construct, value) => {
	if (prohibitedURL(value)) throw new Error(`Absolute or network URL in ${construct}: ${path}`);
};

const htmlURLAttributes = new Set([
	'action',
	'cite',
	'data',
	'formaction',
	'href',
	'poster',
	'src',
	'srcset'
]);

const assertHTMLURLs = (path, source) => {
	const visit = (node) => {
		for (const attribute of node.attrs ?? []) {
			if (!htmlURLAttributes.has(attribute.name.toLocaleLowerCase())) continue;
			const values =
				attribute.name.toLocaleLowerCase() === 'srcset'
					? attribute.value.split(',').map((candidate) => candidate.trim().split(/\s+/u)[0])
					: [attribute.value];
			for (const value of values) rejectProhibited(path, 'HTML attribute', value);
		}
		for (const child of node.childNodes ?? []) visit(child);
	};
	visit(parseHTML(source));
};

const cssURLs = (value) =>
	[...value.matchAll(/\burl\(\s*(['"]?)(.*?)\1\s*\)/giu)].map((match) => match[2]);

const cssImportURL = (parameters) => {
	const fromURL = cssURLs(parameters)[0];
	if (fromURL !== undefined) return fromURL;
	const quoted = parameters.match(/^\s*(['"])(.*?)\1/u);
	return quoted?.[2] ?? parameters.trim().split(/\s+/u)[0];
};

const assertCSSURLs = (path, source) => {
	const root = postcss.parse(source, { from: path });
	root.walkDecls((declaration) => {
		for (const value of cssURLs(declaration.value)) rejectProhibited(path, 'CSS url()', value);
	});
	root.walkAtRules('import', (rule) =>
		rejectProhibited(path, 'CSS @import', cssImportURL(rule.params))
	);
};

const staticString = (node) => {
	if (node?.type === 'Literal' && typeof node.value === 'string') return node.value;
	if (node?.type === 'TemplateLiteral' && node.expressions.length === 0)
		return node.quasis[0]?.value.cooked ?? node.quasis[0]?.value.raw;
	return null;
};

const identifierName = (node) => (node?.type === 'Identifier' ? node.name : null);

const memberName = (node) => {
	if (node?.type !== 'MemberExpression') return null;
	if (!node.computed) return identifierName(node.property);
	return staticString(node.property);
};

const assertJavaScriptURLs = (path, source) => {
	const root = parseJavaScript(source, {
		ecmaVersion: 'latest',
		sourceType: 'module',
		allowHashBang: true
	});
	const xmlHTTPRequests = new Set();
	const rejectArgument = (node, index, construct) => {
		const value = staticString(node.arguments?.[index]);
		if (value !== null) rejectProhibited(path, construct, value);
	};
	const visit = (node) => {
		if (!node || typeof node !== 'object') return;
		if (
			node.type === 'VariableDeclarator' &&
			node.id?.type === 'Identifier' &&
			node.init?.type === 'NewExpression' &&
			identifierName(node.init.callee) === 'XMLHttpRequest'
		)
			xmlHTTPRequests.add(node.id.name);
		if (
			node.type === 'AssignmentExpression' &&
			node.left?.type === 'Identifier' &&
			node.right?.type === 'NewExpression' &&
			(identifierName(node.right.callee) ?? memberName(node.right.callee)) === 'XMLHttpRequest'
		)
			xmlHTTPRequests.add(node.left.name);
		if (
			['ImportDeclaration', 'ExportNamedDeclaration', 'ExportAllDeclaration'].includes(node.type)
		) {
			const value = staticString(node.source);
			if (value !== null) rejectProhibited(path, 'JavaScript module import', value);
		}
		if (node.type === 'ImportExpression') {
			const value = staticString(node.source);
			if (value !== null) rejectProhibited(path, 'JavaScript loader', value);
		}
		if (node.type === 'NewExpression') {
			const name = identifierName(node.callee) ?? memberName(node.callee);
			if (['URL', 'Worker', 'SharedWorker', 'WebSocket', 'EventSource'].includes(name))
				rejectArgument(node, 0, 'JavaScript loader');
			if (name === 'URL') rejectArgument(node, 1, 'JavaScript loader');
		}
		if (node.type === 'CallExpression') {
			const name = identifierName(node.callee) ?? memberName(node.callee);
			if (name === 'fetch') rejectArgument(node, 0, 'JavaScript loader');
			if (name === 'importScripts')
				for (let index = 0; index < node.arguments.length; index += 1)
					rejectArgument(node, index, 'JavaScript loader');
			if (
				memberName(node.callee) === 'sendBeacon' &&
				identifierName(node.callee.object) === 'navigator'
			)
				rejectArgument(node, 0, 'JavaScript loader');
			if (
				memberName(node.callee) === 'open' &&
				(xmlHTTPRequests.has(identifierName(node.callee.object)) ||
					(node.callee.object?.type === 'NewExpression' &&
						identifierName(node.callee.object.callee) === 'XMLHttpRequest'))
			)
				rejectArgument(node, 1, 'JavaScript loader');
		}
		for (const value of Object.values(node)) {
			if (Array.isArray(value)) for (const child of value) visit(child);
			else if (value && typeof value === 'object') visit(value);
		}
	};
	visit(root);
};

export const assertAssetURLs = (path, source) => {
	if (path.endsWith('.html')) assertHTMLURLs(path, source);
	if (path.endsWith('.css')) assertCSSURLs(path, source);
	if (path.endsWith('.js') || path.endsWith('.mjs')) assertJavaScriptURLs(path, source);
};
