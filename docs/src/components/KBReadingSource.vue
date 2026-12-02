<script setup lang="ts">
import { ref, watch } from 'vue'
import { post } from './kbApi'
import { when } from './kbFormat'

export type ReadingSettings = { selection: string[]; checked: string | null; failed: boolean }
const props = defineProps<{ source: string; heading: string; label: string; hint: string; settings: ReadingSettings }>()
const emit = defineEmits<{ saved: [ReadingSettings] }>()
const draft = ref(props.settings.selection.join('\n'))
watch(() => props.settings.selection.join('\n'), value => { draft.value = value })
const busy = ref(false)
const error = ref('')
async function save() {
  busy.value = true
  error.value = ''
  try {
    const selection = draft.value.split('\n').map(s => s.trim()).filter(Boolean)
    const result = await post(`/api/library/reading/${props.source}`, JSON.stringify({ selection }))
    draft.value = result.selection.join('\n')
    emit('saved', result)
  } catch (e: any) { error.value = e.message }
  finally { busy.value = false }
}
</script>

<template>
  <section>
    <h3>{{ heading }}</h3>
    <form @submit.prevent="save">
      <label>{{ label }}<textarea v-model="draft" rows="3" :disabled="busy" /></label>
      <p class="kb-dim">{{ hint }}</p>
      <button class="kb-outline" :disabled="busy || draft === settings.selection.join('\n')">Save</button>
      <small v-if="settings.selection.length">
        {{ settings.failed ? 'Last check failed' : settings.checked ? 'Checked' : 'Waiting for first check' }}
        <template v-if="settings.checked"> · {{ when(settings.checked) }}</template>
      </small>
      <p v-if="error" role="alert" class="kb-error">{{ error }}</p>
    </form>
  </section>
</template>

<style scoped>
textarea { display: block; width: min(100%, 36rem); margin-top: .3rem; }
small { margin-left: .5rem; }
</style>
