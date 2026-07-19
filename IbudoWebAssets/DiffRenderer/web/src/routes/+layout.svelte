<script lang="ts">
	import '../app.css';

	let { children } = $props();
</script>

<svelte:head>
	<meta
		http-equiv="content-security-policy"
		content="default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; img-src 'self'; font-src 'self'; worker-src 'self'; connect-src 'none'; frame-src 'none'; media-src 'none'"
	/>
</svelte:head>
{@render children()}
