<script setup lang="ts">
// The person's Slate hub address, shown as a chip with a Change button that edits it in place.
import { nextTick, ref } from 'vue'
import { myHub, setHub } from './kbHub'

const editing = ref(false)
const draft = ref('')
const bad = ref(false)
const field = ref<HTMLInputElement | null>(null)

async function start() {
  draft.value = myHub.value
  bad.value = false
  editing.value = true
  await nextTick()
  field.value?.select()
}

function save() {
  if (setHub(draft.value)) editing.value = false
  else bad.value = true
}
</script>

<template>
  <span class="kbh">
    <template v-if="!editing">
      <code class="kbh-addr" :title="'Your Slate hub: ' + myHub">{{ myHub }}</code>
      <button type="button" class="kbh-btn" @click="start">Change</button>
    </template>
    <form v-else class="kbh-form" @submit.prevent="save" @keydown.esc="editing = false">
      <input ref="field" v-model="draft" class="kbh-input" :class="{ bad }" type="url" spellcheck="false"
             aria-label="Your Slate hub's address" placeholder="http://localhost:8765" @input="bad = false" />
      <button type="submit" class="kbh-btn kbh-save">Save</button>
      <button type="button" class="kbh-btn" @click="editing = false">Cancel</button>
      <span v-if="bad" class="kbh-bad">Starts with http:// or https://</span>
    </form>
  </span>
</template>

<style scoped>
.kbh { display: inline-flex; align-items: center; gap: 0.4rem; flex-wrap: wrap; vertical-align: middle; }
.kbh-addr { font-size: 0.85em; padding: 0.1rem 0.45rem; border-radius: 6px; background: var(--vp-c-bg-soft);
  border: 1px solid var(--vp-c-divider); color: var(--vp-c-text-1); max-width: 22rem; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
.kbh-btn { font: inherit; font-size: 0.8em; line-height: 1.4; padding: 0.1rem 0.55rem; border-radius: 6px; cursor: pointer;
  border: 1px solid var(--vp-c-divider); background: transparent; color: var(--vp-c-brand-1); }
.kbh-btn:hover { border-color: var(--vp-c-brand-1); }
.kbh-save { background: var(--vp-c-brand-1); border-color: var(--vp-c-brand-1); color: var(--vp-c-white); }
.kbh-save:hover { background: var(--vp-c-brand-2); border-color: var(--vp-c-brand-2); }
.kbh-form { display: inline-flex; align-items: center; gap: 0.4rem; flex-wrap: wrap; }
.kbh-input { font-family: var(--vp-font-family-mono); font-size: 0.85em; padding: 0.15rem 0.45rem; width: 16rem; max-width: 100%;
  border: 1px solid var(--vp-c-divider); border-radius: 6px; background: var(--vp-c-bg); color: var(--vp-c-text-1); }
.kbh-input:focus { outline: none; border-color: var(--vp-c-brand-1); }
.kbh-input.bad { border-color: var(--vp-c-danger-1); }
.kbh-bad { font-size: 0.8em; color: var(--vp-c-danger-1); }
</style>
