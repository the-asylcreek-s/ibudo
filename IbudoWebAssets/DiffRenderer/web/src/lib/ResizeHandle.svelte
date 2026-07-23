<script lang="ts">
	let {
		initialSize,
		onResize
	}: {
		initialSize: number;
		onResize: (newSize: number) => void;
	} = $props();

	let isResizing = $state(false);

	function handleMouseDown(event: MouseEvent) {
		event.preventDefault();
		isResizing = true;
		const startX = event.clientX;
		const startSize = initialSize;

		function handleMouseMove(moveEvent: MouseEvent) {
			onResize(startSize + startX - moveEvent.clientX);
		}

		function handleMouseUp() {
			isResizing = false;
			window.removeEventListener('mousemove', handleMouseMove);
			window.removeEventListener('mouseup', handleMouseUp);
		}

		window.addEventListener('mousemove', handleMouseMove);
		window.addEventListener('mouseup', handleMouseUp);
	}
</script>

<!-- svelte-ignore a11y_no_noninteractive_element_interactions -->
<div
	role="separator"
	aria-label="Resize Files sidebar"
	aria-orientation="vertical"
	class:resizing={isResizing}
	onmousedown={handleMouseDown}
>
	<span aria-hidden="true"></span>
</div>

<style>
	div {
		position: relative;
		width: 4px;
		flex-shrink: 0;
		cursor: col-resize;
		user-select: none;
		background: transparent;
		transition: background 120ms ease;
	}

	div::before {
		position: absolute;
		inset: 0 -4px;
		content: '';
	}

	div:hover,
	div.resizing {
		background: rgb(250 189 47 / 38%);
	}

	span {
		position: absolute;
		top: 50%;
		left: 50%;
		width: 2px;
		height: 32px;
		border-radius: 999px;
		background: var(--ibudo-diff-border);
		opacity: 0;
		transform: translate(-50%, -50%);
		transition: opacity 120ms ease;
	}

	div:hover span,
	div.resizing span {
		opacity: 1;
	}
</style>
