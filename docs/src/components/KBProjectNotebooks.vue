<!--
  A hosted project's notebooks, on a page of their own (`/project-notebooks#KEY`, reached from the
  board's Notebooks view): the ones its hub keeps (hosted_slate.jl), newest first, each with who has it
  open, opened through the hub's sign-in; and a new one made there. A hub the knowledge base runs may
  be asleep: opening a notebook starts it.
-->
<script setup lang="ts">
import { ref, onMounted, onUnmounted } from 'vue'
import { getJSON, onLive, every } from './kbApi'
import { clock } from './kbFormat'
import { projectHref } from './kbLinks'

type Notebook = { name: string; title: string; changed: number; people: string[]; open: string }
const project = ref('')
const loaded = ref(false)
const hosted = ref(false)
const asleep = ref(false)
const notebooks = ref<Notebook[]>([])
const fresh = ref('')
const error = ref('')

const fromHash = () => (location.hash.slice(1).toUpperCase().match(/^[A-Z][A-Z0-9]*$/) || [''])[0]
async function load() {
  if (!project.value) { loaded.value = true; return }
  try {
    const r = await getJSON(`/api/projects/${encodeURIComponent(project.value)}/collab/notebooks`)
    hosted.value = r.hosted; asleep.value = !!r.asleep; notebooks.value = r.notebooks; fresh.value = r.new; error.value = r.error
  } catch (e: any) { hosted.value = false; error.value = e.message }
  loaded.value = true
}
const onHash = () => { project.value = fromHash(); load() }
onMounted(() => { project.value = fromHash(); window.addEventListener('hashchange', onHash) })
onUnmounted(() => window.removeEventListener('hashchange', onHash))
onLive(async () => { await load(); return every(30_000, load) })
const when = (t: number) => clock(new Date(t * 1000).toISOString())
</script>

<template>
  <section class="kbpn" aria-label="The project's notebooks">
    <header class="kbpn-head">
      <h1 class="kbpn-title">{{ project ? `${project}'s notebooks` : 'Notebooks' }}</h1>
      <a v-if="project" class="kbpn-board" :href="projectHref(project)">Board</a>
      <span class="kbpn-gap"></span>
      <a v-if="hosted && fresh" class="kb-primary kbpn-new" :href="fresh" target="_blank" rel="noopener">New notebook</a>
    </header>
    <p v-if="hosted" class="kb-dim kbpn-sub">Kept and run on the project's own hub<template v-if="asleep">, which is asleep: opening a notebook starts it</template>.</p>
    <p v-if="!loaded" class="kb-dim">Loading…</p>
    <p v-else-if="!project" class="kb-dim">No project named in the address.</p>
    <p v-else-if="!hosted" class="kb-dim">{{ error || `${project}'s notebooks are not kept on a hub here.` }}</p>
    <p v-else-if="error" class="kb-dim">{{ error }}</p>
    <p v-else-if="!notebooks.length" class="kb-dim">None yet: start one with New notebook.</p>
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
.kbpn-head { display: flex; align-items: baseline; gap: 0.8rem; margin-bottom: 0.2rem; }
.kbpn-title { margin: 0; border: 0; padding: 0; }
.kbpn-board { font-size: 0.9rem; text-decoration: none; }
.kbpn-gap { flex: 1; }
.kbpn-new { text-decoration: none; font-size: 0.9rem; }
.kbpn-sub { margin: 0 0 1rem; font-size: 0.9rem; }
.kbpn-list { list-style: none; margin: 0; padding: 0; }
.kbpn-row { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 1.2fr) minmax(0, 1.5fr) auto; gap: 0.8rem; align-items: center;
  padding: 0.6rem 0; border-top: 1px solid var(--vp-c-divider); }
.kbpn-row:first-child { border-top: 0; }
.kbpn-name { font-weight: 600; text-decoration: none; overflow-wrap: anywhere; }
.kbpn-file { font-family: var(--vp-font-family-mono); font-size: 0.82rem; color: var(--vp-c-text-2); overflow-wrap: anywhere; }
.kbpn-who { display: flex; align-items: center; gap: 0.4rem; color: var(--vp-c-text-1); font-size: 0.9rem; }
.kbpn-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--vp-c-green-1, #3fb950); }
.kbpn-when { font-size: 0.85rem; white-space: nowrap; }
@media (max-width: 640px) { .kbpn-row { grid-template-columns: minmax(0, 1fr) auto; } .kbpn-file, .kbpn-who { display: none; } }
</style>
