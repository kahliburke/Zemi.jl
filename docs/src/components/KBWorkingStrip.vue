<!--
  A project's notebooks being worked on now, as a strip on its board: each notebook and who is in it,
  as they let themselves be seen, leading to Working now.
-->
<script setup lang="ts">
import { computed, onMounted } from 'vue'
import { workingCards, followWorking } from './kbWorking'
import { pageLink } from './kbLinks'

const props = defineProps<{ project: string }>()
onMounted(followWorking)
const cards = computed(() => workingCards.value.filter(c => c.project === props.project))
const who = (c: { people: { name: string }[]; others: number }) =>
  [...c.people.map(p => p.name), ...(c.others ? [`${c.others} more`] : [])].join(', ')
</script>

<template>
  <div v-if="cards.length" class="kbws" aria-label="Notebooks being worked on now">
    <span class="kbws-label">Working now</span>
    <a v-for="c in cards" :key="c.room" class="kbws-item" :href="pageLink('/working')">
      <span class="kbws-dot" aria-hidden="true"></span><strong>{{ c.title || c.document }}</strong> · {{ who(c) }}
    </a>
  </div>
</template>

<style scoped>
.kbws { display: flex; flex-wrap: wrap; align-items: center; gap: 0.4rem 0.8rem; margin: 0.4rem 0 0.8rem; font-size: 0.85rem; }
.kbws-label { color: var(--vp-c-text-2); font-weight: 600; }
.kbws-item { display: inline-flex; align-items: center; gap: 0.4rem; padding: 0.15rem 0.6rem; border-radius: 999px;
  border: 1px solid var(--vp-c-divider); background: var(--vp-c-bg-soft); color: var(--vp-c-text-1); text-decoration: none; }
.kbws-item:hover { border-color: var(--vp-c-brand-1); }
.kbws-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--vp-c-green-1, #3fb950); }
</style>
