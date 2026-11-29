<!--
  A hosted project's notebooks, on its board: the ones its hub keeps (hosted_slate.jl), newest first,
  each with who has it open, opened through the hub's sign-in; and a new one made there. A hub the
  knowledge base runs may be asleep: opening a notebook starts it.
-->
<script setup lang="ts">
import { ref, watch } from 'vue'
import { getJSON, onLive, every } from './kbApi'
import { clock } from './kbFormat'

type Notebook = { name: string; title: string; changed: number; people: string[]; open: string }
const props = defineProps<{ project: string }>()
const hosted = ref(false)
const asleep = ref(false)
const notebooks = ref<Notebook[]>([])
const fresh = ref('')
const error = ref('')

async function load() {
  try {
    const r = await getJSON(`/api/projects/${encodeURIComponent(props.project)}/collab/notebooks`)
    hosted.value = r.hosted; asleep.value = !!r.asleep; notebooks.value = r.notebooks; fresh.value = r.new; error.value = r.error
  } catch { hosted.value = false }
}
onLive(async () => { await load(); return every(30_000, load) })
watch(() => props.project, load)
const when = (t: number) => clock(new Date(t * 1000).toISOString())
</script>

<template>
  <section v-if="hosted" class="kbpn" aria-label="The project's notebooks">
    <header class="kbpn-head">
      <h3 class="kbpn-title">Notebooks</h3>
      <span class="kb-dim kbpn-sub">on the project's hub<template v-if="asleep">, asleep: opening one starts it</template></span>
      <a v-if="fresh" class="kb-primary kbpn-new" :href="fresh" target="_blank" rel="noopener">New notebook</a>
    </header>
    <p v-if="error" class="kb-dim">{{ error }}</p>
    <p v-else-if="!notebooks.length" class="kb-dim">None yet.</p>
    <ul v-else class="kbpn-list">
      <li v-for="n in notebooks" :key="n.name" class="kbpn-row">
        <a class="kbpn-name" :href="n.open" target="_blank" rel="noopener">{{ n.title || n.name }}</a>
        <span class="kbpn-file">{{ n.name }}</span>
        <span class="kbpn-who"><template v-if="n.people.length"><span class="kbpn-dot" aria-hidden="true"></span>{{ n.people.join(', ') }}</template></span>
        <span class="kb-dim kbpn-when">{{ when(n.changed) }}</span>
      </li>
    </ul>
  </section>
</template>

<style scoped>
.kbpn { margin: 0.6rem 0 1rem; border: 1px solid var(--vp-c-divider); border-radius: 10px; padding: 0.6rem 0.9rem; background: var(--vp-c-bg-soft); }
.kbpn-head { display: flex; align-items: baseline; gap: 0.6rem; margin-bottom: 0.4rem; }
.kbpn-title { margin: 0; font-size: 0.95rem; border: 0; padding: 0; }
.kbpn-sub { font-size: 0.8rem; flex: 1; }
.kbpn-new { text-decoration: none; font-size: 0.85rem; }
.kbpn-list { list-style: none; margin: 0; padding: 0; }
.kbpn-row { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 1.2fr) minmax(0, 1.5fr) auto; gap: 0.8rem; align-items: center;
  padding: 0.35rem 0; border-top: 1px solid var(--vp-c-divider); font-size: 0.88rem; }
.kbpn-row:first-child { border-top: 0; }
.kbpn-name { font-weight: 600; text-decoration: none; overflow-wrap: anywhere; }
.kbpn-file { font-family: var(--vp-font-family-mono); font-size: 0.78rem; color: var(--vp-c-text-2); overflow-wrap: anywhere; }
.kbpn-who { display: flex; align-items: center; gap: 0.4rem; color: var(--vp-c-text-1); }
.kbpn-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--vp-c-green-1, #3fb950); }
.kbpn-when { font-size: 0.8rem; white-space: nowrap; }
</style>
