---
# Product /docs opens the guide directly (same pattern as Flow).
# Nginx also 301s /docs/ → /docs/quickstart; this covers GitHub Pages + SPA fallback.
---

<script setup>
import { onMounted } from 'vue'
import { withBase } from 'vitepress'

onMounted(() => {
  window.location.replace(withBase('/quickstart'))
})
</script>

Redirecting to [Quickstart](/quickstart)…
