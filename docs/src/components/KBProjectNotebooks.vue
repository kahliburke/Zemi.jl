<!--
  A hosted project's notebooks, on a page of their own (`/project-notebooks#KEY`, reached from the
  board's Notebooks view): the ones its hub keeps (hosted_slate.jl), newest first, each with who has it
  open, opened through the hub's sign-in; and a new one made there. A hub the knowledge base runs may
  be asleep: opening a notebook starts it. Each has its history (notebook_store.jl): the revisions the
  knowledge base kept, the change each made, and putting one back; files taken away are listed too.
-->
<script setup lang="ts">
import { ref, computed, onMounted, onUnmounted } from 'vue'
import { getJSON, post, onLive, every, api } from './kbApi'
import { clock } from './kbFormat'
import { projectHref } from './kbLinks'
import { hubJoin } from './kbHub'
import KBHubAddress from './KBHubAddress.vue'
import KBWorking from './KBWorking.vue'

type Notebook = { name: string; title: string; changed: number; people: string[]; open: string; document: string }
type Revision = { id: number; at: string; hash: string; people: string[]; restored: number; removed: boolean }
type Removed = { path: string; at: string }
const project = ref('')
const loaded = ref(false)
const hosted = ref(false)
const asleep = ref(false)
const notebooks = ref<Notebook[]>([])
const fresh = ref('')
const error = ref('')
const removed = ref<Removed[]>([])
// The history open, of one file at a time: its revisions, the one whose change is shown, and that change.
const history = ref<{ path: string; revisions: Revision[]; error: string } | null>(null)
const shown = ref(0)
const diff = ref<string | null>(null)
const busy = ref(false)

// The knowledge base's address, as it says it, which a person's own hub joins the notebook's room at.
const kbAddress = ref('')
const ownJoin = (n: Notebook) => hubJoin(kbAddress.value || api.value || location.origin, project.value, n.document, n.title || n.name)

const fromHash = () => (location.hash.slice(1).toUpperCase().match(/^[A-Z][A-Z0-9]*$/) || [''])[0]
async function load() {
  if (!project.value) { loaded.value = true; return }
  try {
    const r = await getJSON(`/api/projects/${encodeURIComponent(project.value)}/collab/notebooks`)
    hosted.value = r.hosted; asleep.value = !!r.asleep; notebooks.value = r.notebooks; fresh.value = r.new; error.value = r.error
    removed.value = r.removed || []
    kbAddress.value = r.kb || ''
  } catch (e: any) { hosted.value = false; error.value = e.message }
  loaded.value = true
}
const onHash = () => { project.value = fromHash(); load() }
onMounted(() => { project.value = fromHash(); window.addEventListener('hashchange', onHash) })
onUnmounted(() => window.removeEventListener('hashchange', onHash))
onLive(async () => { await load(); return every(30_000, load) })
const when = (t: number) => clock(new Date(t * 1000).toISOString())
const base = () => `/api/projects/${encodeURIComponent(project.value)}/collab/notebooks`

async function openHistory(path: string) {
  if (history.value?.path === path) { history.value = null; diff.value = null; return }
  history.value = { path, revisions: [], error: '' }; shown.value = 0; diff.value = null
  try {
    const r = await getJSON(`${base()}/history?path=${encodeURIComponent(path)}`)
    if (history.value?.path === path) history.value.revisions = r.revisions
  } catch (e: any) { if (history.value?.path === path) history.value.error = e.message }
}
async function showChange(id: number) {
  if (shown.value === id) { shown.value = 0; diff.value = null; return }
  shown.value = id; diff.value = ''
  try { diff.value = (await getJSON(`${base()}/diff?id=${id}`)).diff || '(no change)' } catch (e: any) { diff.value = e.message }
}
async function restore(r: Revision) {
  if (!history.value || !confirm(`Put back ${history.value.path} as it was ${clock(r.at)}? Whoever has it open sees it change.`)) return
  busy.value = true
  try {
    await post(`${base()}/restore`, JSON.stringify({ id: r.id }))
    const path = history.value.path
    history.value = null
    await load(); await openHistory(path)
  } catch (e: any) { if (history.value) history.value.error = e.message }
  busy.value = false
}
// The hub's notebooks, then the files taken away, which can be put back from their history.
const rows = computed(() => [...notebooks.value.map(n => ({ ...n, gone: '' })),
  ...removed.value.map(r => ({ name: r.path, title: '', changed: 0, people: [] as string[], open: '', document: '', gone: r.at }))])
const restoredAt = (id: number) => history.value?.revisions.find(x => x.id === id)?.at
const diffLines = computed(() => (diff.value ?? '').split('\n').map(l => ({ text: l,
  cls: /^(\+\+\+ |--- )/.test(l) ? 'file' : l.startsWith('+') ? 'add' : l.startsWith('-') ? 'del' : l.startsWith('@@') ? 'hunk' : '' })))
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
    <template v-if="project">
      <h2 class="kbpn-h2">Being worked on</h2>
      <KBWorking :project="project" />
      <h2 class="kbpn-h2">Kept on the project's hub</h2>
      <p v-if="hosted" class="kb-dim kbpn-sub">Open one in the browser, or in your own Slate hub, where its cells can run on your machine or on the project's server.</p>
      <p v-if="hosted" class="kb-dim kbpn-sub kbpn-hub">Your hub <KBHubAddress /></p>
    </template>
    <p v-if="!loaded" class="kb-dim">Loading…</p>
    <p v-else-if="!project" class="kb-dim">No project named in the address.</p>
    <p v-else-if="!hosted" class="kb-dim">{{ error || `${project}'s notebooks are not kept on a hub here.` }}</p>
    <p v-else-if="error" class="kb-dim">{{ error }}</p>
    <p v-else-if="!rows.length" class="kb-dim">None yet: start one with New notebook.</p>
    <ul v-else class="kbpn-list">
      <li v-for="n in rows" :key="n.name" class="kbpn-item">
        <div class="kbpn-row">
          <a v-if="!n.gone" class="kbpn-name" :href="n.open" target="_blank" rel="noopener">{{ n.title || n.name }}</a>
          <span v-else class="kbpn-name kb-dim">{{ n.name }}</span>
          <span class="kbpn-file">{{ n.gone ? 'taken away' : n.name }}</span>
          <span class="kbpn-who"><template v-if="n.people.length"><span class="kbpn-dot" aria-hidden="true"></span>{{ n.people.join(', ') }}</template></span>
          <span class="kb-dim kbpn-when">{{ n.gone ? clock(n.gone) : when(n.changed) }}</span>
          <a v-if="n.document" class="kbpn-small kbpn-own" :href="ownJoin(n)" target="_blank" rel="noopener"
             title="Join it from your own Slate hub">Open in my hub</a>
          <span v-else></span>
          <button class="kbpn-small" :aria-expanded="history?.path === n.name" @click="openHistory(n.name)">History</button>
        </div>
        <section v-if="history?.path === n.name" class="kbpn-history" :aria-label="`The history of ${n.name}`">
          <p v-if="history.error" class="kb-dim">{{ history.error }}</p>
          <p v-else-if="!history.revisions.length" class="kb-dim">No revisions kept yet: one is taken a couple of minutes after a change settles.</p>
          <ol v-else class="kbpn-revs">
            <li v-for="(r, i) in history.revisions" :key="r.id" class="kbpn-rev" :class="{ on: shown === r.id }">
              <button class="kbpn-revbtn" :aria-expanded="shown === r.id" @click="showChange(r.id)">
                <span class="kbpn-revwhen">{{ clock(r.at) }}</span>
                <span class="kbpn-revwhat">{{ r.removed ? 'Taken away' : r.restored ? `Put back as it was ${clock(restoredAt(r.restored) || '')}` : i === history.revisions.length - 1 ? 'First kept' : 'Changed' }}</span>
                <span class="kb-dim kbpn-revwho">{{ r.people.join(', ') }}</span>
              </button>
              <button v-if="i > 0 && !r.removed" class="kbpn-small" :disabled="busy" @click="restore(r)">Restore</button>
            </li>
          </ol>
          <div v-if="diff !== null" class="kbpn-diff" role="region" aria-label="What the revision changed"><span v-for="(l, j) in diffLines" :key="j" :class="l.cls">{{ l.text }}</span></div>
        </section>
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
.kbpn-h2 { margin: 1.4rem 0 0.4rem; border: 0; padding: 0; font-size: 1.05rem; }
.kbpn-list { list-style: none; margin: 0; padding: 0; }
.kbpn-item { border-top: 1px solid var(--vp-c-divider); }
.kbpn-item:first-child { border-top: 0; }
.kbpn-row { display: grid; grid-template-columns: minmax(0, 2fr) minmax(0, 1.2fr) minmax(0, 1.5fr) auto auto auto; gap: 0.8rem; align-items: center;
  padding: 0.6rem 0; }
.kbpn-own { text-decoration: none; color: inherit; white-space: nowrap; }
.kbpn-hub { display: flex; align-items: center; gap: 0.4rem; flex-wrap: wrap; }
.kbpn-small { font-size: 0.82rem; padding: 0.15rem 0.6rem; border: 1px solid var(--vp-c-divider); border-radius: 6px; background: var(--vp-c-bg-soft); cursor: pointer; }
.kbpn-small:disabled { opacity: 0.5; cursor: default; }
.kbpn-history { margin: 0 0 0.8rem; padding: 0.6rem 0.8rem; border: 1px solid var(--vp-c-divider); border-radius: 10px; }
.kbpn-revs { list-style: none; margin: 0; padding: 0; }
.kbpn-rev { display: flex; align-items: center; gap: 0.6rem; border-radius: 6px; }
.kbpn-rev.on { background: var(--vp-c-bg-soft); }
.kbpn-revbtn { flex: 1; display: grid; grid-template-columns: 9rem minmax(0, 1.4fr) minmax(0, 1fr); gap: 0.8rem; text-align: left;
  padding: 0.35rem 0.4rem; background: none; border: 0; cursor: pointer; color: inherit; font: inherit; font-size: 0.9rem; }
.kbpn-revwhen { white-space: nowrap; font-variant-numeric: tabular-nums; }
.kbpn-revwho { overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.kbpn-diff { margin: 0.6rem 0 0; padding: 0.5rem 0; max-height: 60vh; overflow: auto; border-radius: 8px; background: var(--vp-c-bg-alt);
  font-family: var(--vp-font-family-mono); font-size: 0.8rem; }
.kbpn-diff span { display: block; white-space: pre; padding: 0 0.7rem; min-height: 1.45em; }
.kbpn-diff .add { background: color-mix(in srgb, var(--vp-c-green-1, #3fb67c) 14%, transparent); }
.kbpn-diff .del { background: color-mix(in srgb, var(--vp-c-red-1, #e5534b) 14%, transparent); }
.kbpn-diff .hunk { color: var(--vp-c-text-3); }
.kbpn-diff .file { font-weight: 600; color: var(--vp-c-text-1); }
.kbpn-name { font-weight: 600; text-decoration: none; overflow-wrap: anywhere; }
.kbpn-file { font-family: var(--vp-font-family-mono); font-size: 0.82rem; color: var(--vp-c-text-2); overflow-wrap: anywhere; }
.kbpn-who { display: flex; align-items: center; gap: 0.4rem; color: var(--vp-c-text-1); font-size: 0.9rem; }
.kbpn-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--vp-c-green-1, #3fb950); }
.kbpn-when { font-size: 0.85rem; white-space: nowrap; }
@media (max-width: 640px) { .kbpn-row { grid-template-columns: minmax(0, 1fr) auto auto auto; } .kbpn-revbtn { grid-template-columns: 7.5rem minmax(0, 1fr); } .kbpn-revwho { display: none; } .kbpn-file, .kbpn-who { display: none; } }
</style>
