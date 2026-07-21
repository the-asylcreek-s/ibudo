<script lang="ts">
	import { DropdownMenu } from 'bits-ui';

	interface FileTreeAction {
		actionID: string;
		label: string;
		type: 'stage' | 'unstage';
	}

	let {
		actions,
		onSelect
	}: {
		actions: FileTreeAction[];
		onSelect: (actionID: string) => void;
	} = $props();
</script>

<DropdownMenu.Root open>
	<DropdownMenu.ContentStatic loop class="file-tree-action-menu" aria-label="File actions">
		{#each actions as action (action.actionID)}
			<DropdownMenu.Item
				class="file-tree-action-menu-item"
				onSelect={() => onSelect(action.actionID)}
			>
				<span class="file-tree-action-icon" aria-hidden="true">
					{action.type === 'stage' ? '+' : '−'}
				</span>
				<span>{action.label}</span>
			</DropdownMenu.Item>
		{/each}
	</DropdownMenu.ContentStatic>
</DropdownMenu.Root>

<style>
	:global(.file-tree-action-menu) {
		min-width: 160px;
		overflow: hidden;
		border: 1px solid var(--ibudo-diff-border);
		border-radius: 6px;
		padding: 4px;
		background: var(--ibudo-surface-raised);
		box-shadow: 0 10px 24px rgb(0 0 0 / 32%);
		outline: none;
	}

	:global(.file-tree-action-menu-item) {
		display: flex;
		width: 100%;
		box-sizing: border-box;
		cursor: pointer;
		align-items: center;
		gap: 8px;
		border-radius: 4px;
		padding: 7px 9px;
		color: var(--ibudo-muted);
		font-size: 11px;
		outline: none;
		transition:
			background 120ms ease,
			color 120ms ease;
	}

	:global(.file-tree-action-menu-item:hover),
	:global(.file-tree-action-menu-item:focus) {
		background: var(--ibudo-surface-hover);
		color: var(--ibudo-diff-foreground);
	}

	.file-tree-action-icon {
		display: inline-flex;
		width: 14px;
		align-items: center;
		justify-content: center;
		color: var(--ibudo-diff-selection);
		font-weight: 700;
	}
</style>
