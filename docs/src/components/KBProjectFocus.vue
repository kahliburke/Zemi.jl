<!--
  On a project's board: its focus areas (see src/project_research.jl), the topics it researches, which
  papers are judged against for it. A maintainer adds, changes or takes one out, and keeps one an agent
  proposed.
-->
<script setup lang="ts">
import { ref } from 'vue'
import { post } from './kbApi'
import KBIcon from './KBIcon.vue'

export type FocusArea = { id: number; name: string; description: string; status: 'kept' | 'proposed'; added_by: string; by_agent: boolean }

const props = defineProps<{ project: string; areas: FocusArea[]; manages: boolean }>()
const emit = defineEmits<{ changed: [] }>()

// The area being written: a new one (id 0) or one being changed.
const draft = ref<{ id: number; name: string; description: string } | null>(null)
const error = ref('')
const busy = ref(false)

async function send(body: Record<string, unknown>) {
  if (busy.value) return false
  busy.value = true; error.value = ''
  try { await post(`/api/projects/${props.project}/focus-areas`, JSON.stringify(body)); emit('changed'); return true }
  catch (e: any) { error.value = e.message; return false }
  finally { busy.value = false }
}
async function save() {
  const d = draft.value
  if (!d || !d.name.trim()) return
  if (await send({ ...(d.id ? { id: d.id } : {}), name: d.name, description: d.description })) draft.value = null
}
const keep = (a: FocusArea) => send({ id: a.id, keep: true })
const remove = (a: FocusArea) => confirm(`Take "${a.name}" from ${props.project}'s focus areas? Papers are then judged without it.`) &&
  send({ id: a.id, remove: true })
</script>

<template>
  <div class="kbpf">
    <span class="kbpf-label">Focus</span>
    <ul v-if="areas.length" class="kbpf-list">
      <li v-for="a in areas" :key="a.id" class="kbpf-item" :class="{ proposed: a.status === 'proposed' }">
        <span class="kbpf-name">{{ a.name }}</span>
        <span v-if="a.description" class="kbpf-description">{{ a.description }}</span>
        <span v-if="a.status === 'proposed'" class="kbpf-mark">proposed by {{ a.added_by }}</span>
        <template v-if="manages">
          <button v-if="a.status === 'proposed'" class="kbpf-small" :disabled="busy" @click="keep(a)">Keep</button>
          <button class="kbpf-x" :title="`Change ${a.name}`" :aria-label="`Change ${a.name}`" :disabled="busy"
                  @click="draft = { id: a.id, name: a.name, description: a.description }"><KBIcon name="edit" :size="13" /></button>
          <button class="kbpf-x" :title="`Take ${a.name} out`" :aria-label="`Take ${a.name} out`" :disabled="busy"
                  @click="remove(a)"><KBIcon name="close" :size="13" /></button>
        </template>
      </li>
    </ul>
    <span v-else class="kb-dim kbpf-dim">None yet: papers are judged against the project's description alone</span>
    <button v-if="manages && draft === null" class="kbpf-icon" title="Add a focus area" aria-label="Add a focus area"
            @click="draft = { id: 0, name: '', description: '' }"><KBIcon name="plus" :size="15" /></button>
    <form v-if="draft !== null" class="kbpf-add" @submit.prevent="save">
      <input v-model="draft.name" class="kbpf-input kbpf-input-name" aria-label="Name" placeholder="Name: a topic, in a few words" />
      <input v-model="draft.description" class="kbpf-input" aria-label="Description" placeholder="One sentence on what the project wants to know of it" />
      <button class="kbpf-small" :disabled="busy || !draft.name.trim()">{{ draft.id ? 'Save' : 'Add' }}</button>
      <button type="button" class="kbpf-small" @click="draft = null">Cancel</button>
    </form>
    <p v-if="error" class="kbpf-error">{{ error }}</p>
  </div>
</template>

<style scoped>
.kbpf { display: flex; flex-wrap: wrap; gap: 0.4rem 0.5rem; align-items: baseline; margin-top: 0.5rem; font-size: 0.85rem; }
.kbpf-label { font-size: 0.72rem; letter-spacing: 0.05em; text-transform: uppercase; color: var(--vp-c-text-2); margin-right: 0.3rem; }
.kbpf-list { display: contents; list-style: none; }
.kbpf-item { display: inline-flex; flex-wrap: wrap; gap: 0.4rem; align-items: baseline; margin: 0; padding: 0.1rem 0.45rem;
             border: 1px solid var(--vp-c-divider); border-radius: 6px; max-width: 100%; }
.kbpf-item.proposed { border-style: dashed; }
.kbpf-name { font-weight: 500; }
.kbpf-description { color: var(--vp-c-text-2); font-size: 0.8rem; }
.kbpf-mark { font-size: 0.75rem; color: var(--vp-c-warning-1); }
.kbpf-dim { font-size: 0.8rem; }
.kbpf-icon { display: inline-flex; align-items: center; justify-content: center; width: 28px; height: 28px; border-radius: 6px;
             border: none; background: none; cursor: pointer; color: var(--vp-c-text-2); align-self: center; }
.kbpf-icon:hover { background: var(--vp-c-default-soft); }
.kbpf-x { display: inline-flex; align-self: center; padding: 1px; border-radius: 4px; color: var(--vp-c-text-3); }
.kbpf-x:hover { color: var(--vp-c-brand-1); background: var(--vp-c-default-soft); }
.kbpf-small { display: inline-flex; align-items: center; gap: 0.2rem; padding: 0.15rem 0.55rem; border-radius: 6px; cursor: pointer;
              border: 1px solid var(--vp-c-divider); background: none; color: var(--vp-c-text-2); font: inherit; font-size: 0.8rem; }
.kbpf-small:hover:not(:disabled) { border-color: var(--vp-c-brand-1); color: var(--vp-c-brand-1); }
.kbpf-small:disabled { opacity: 0.5; cursor: default; }
.kbpf-add { flex-basis: 100%; display: flex; flex-wrap: wrap; gap: 0.4rem; align-items: center; }
.kbpf-input { padding: 0.3rem 0.5rem; border-radius: 6px; border: 1px solid var(--vp-c-divider); background: var(--vp-c-bg-soft);
              color: var(--vp-c-text-1); font: inherit; font-size: 0.85rem; flex: 2; min-width: 16rem; }
.kbpf-input-name { flex: 1; min-width: 10rem; }
.kbpf-error { flex-basis: 100%; margin: 0; font-size: 0.8rem; color: var(--vp-c-danger-1); }
@media (max-width: 640px) { .kbpf-icon { width: 40px; height: 40px; } .kbpf-input, .kbpf-input-name { min-width: 0; flex-basis: 100%; } }
</style>
