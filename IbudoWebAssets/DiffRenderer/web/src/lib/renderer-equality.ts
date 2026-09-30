// Native structured messages do not preserve JSON object property order.
export const sameRendererValue = (left: unknown, right: unknown): boolean => {
	if (left === right) return true;
	if (left === null || right === null || typeof left !== 'object' || typeof right !== 'object')
		return false;
	if (Array.isArray(left) || Array.isArray(right))
		return (
			Array.isArray(left) &&
			Array.isArray(right) &&
			left.length === right.length &&
			left.every((value, index) => sameRendererValue(value, right[index]))
		);
	const leftObject = left as Record<string, unknown>;
	const rightObject = right as Record<string, unknown>;
	const keys = Object.keys(leftObject).filter((key) => leftObject[key] !== undefined);
	return (
		keys.length ===
			Object.keys(rightObject).filter((key) => rightObject[key] !== undefined).length &&
		keys.every(
			(key) =>
				Object.hasOwn(rightObject, key) && sameRendererValue(leftObject[key], rightObject[key])
		)
	);
};
