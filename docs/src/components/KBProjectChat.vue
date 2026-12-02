<!--
  A project's chat (project_chat.jl): its own thread and a thread for each notebook, the same messages
  people write beside the notebook in Slate. Mounted with the board all the time, so the board's Chat
  button shows what is unread; the panel itself shows when `open`. Live by a long poll on the chat's
  version. A person deletes their own messages, and keeps a thread, or the messages they pick, as a
  record of the project.
-->
<script setup lang="ts">
import { ref, computed, watch, nextTick } from 'vue'
import KBDock from './KBDock.vue'
import { getJSON, post, me, api, onLive, every } from './kbApi'
import { recordHref } from './kbLinks'
import { when } from './kbFormat'
import { myHub, hubJoin } from './kbHub'

type Message = { id: number; thread: string; author: string; user_id: number | null; agent: boolean; text: string; cell: string;
                 sent_at: string; deleted: boolean }
type Thread = { thread: string; title: string; messages: number; latest: Message | null; unread: number; hub?: string; join?: string }

const props = defineProps<{ project: string; open: boolean; editable: boolean; thread?: string }>()
const emit = defineEmits<{ close: []; unread: [n: number]; space: [{ right: number; bottom: number }] }>()

const threads = ref<Thread[]>([])
const current = ref('')
const messages = ref<Message[]>([])
const more = ref(false)
const draft = ref('')
const error = ref('')
const sending = ref(false)
const picking = ref(false)
const picked = ref(new Set<number>())
const kept = ref('')
const list = ref<HTMLElement | null>(null)
let version = -1

const base = () => `/api/projects/${encodeURIComponent(props.project)}/chat`
const unread = computed(() => threads.value.reduce((n, t) => n + t.unread, 0))
watch(unread, n => emit('unread', n), { immediate: true })
const here = computed(() => threads.value.find(t => t.thread === current.value))
const title = (t: Thread | undefined) => !t ? '' : t.thread === '' ? `${props.project} (everyone)` : (t.title || `Notebook ${t.thread}`)

async function loadThreads() {
  const r = await getJSON(`${base()}/threads`)
  threads.value = r.threads
}

// The latest page of the open thread, kept with any earlier pages read, each message as it is now.
async function loadMessages(scroll = false) {
  const r = await getJSON(`${base()}?thread=${encodeURIComponent(current.value)}`)
  const byId = new Map(messages.value.map(m => [m.id, m]))
  for (const m of r.messages as Message[]) byId.set(m.id, m)
  const first = (r.messages[0] as Message | undefined)?.id ?? Infinity
  messages.value = [...byId.values()].filter(m => m.thread === current.value).sort((a, b) => a.id - b.id)
  if (messages.value.length === r.messages.length || !messages.value.some(m => m.id < first)) more.value = r.more
  if (scroll) { await nextTick(); list.value?.scrollTo({ top: list.value.scrollHeight }) }
  seen()
}

async function earlier() {
  const before = messages.value[0]?.id ?? 0
  const r = await getJSON(`${base()}?thread=${encodeURIComponent(current.value)}&before=${before}`)
  messages.value = [...r.messages, ...messages.value]
  more.value = r.more
}

// What the person has read, once they can see it.
function seen() {
  const last = messages.value.at(-1)
  if (!props.open || !last || !here.value?.unread) return
  post(`${base()}/seen`, JSON.stringify({ thread: current.value, id: last.id })).then(loadThreads).catch(() => {})
}

async function refresh(scroll = false) {
  try { await loadThreads(); if (props.open) await loadMessages(scroll); error.value = '' }
  catch (e: any) { error.value = e.message ?? String(e) }
}

onLive(async () => {
  await refresh(true)
  let failed = false
  return every(() => failed ? 5000 : 0, async () => {
    try {
      const r = await getJSON(`${base()}/wait?since=${version}`)
      failed = false
      if (r.version !== version) { const first = version < 0; version = r.version; if (!first) await refresh(atBottom()) }
    } catch (e) { failed = true; throw e }
  })
})

const atBottom = () => !list.value || list.value.scrollHeight - list.value.scrollTop - list.value.clientHeight < 40
watch(() => props.open, o => { if (o) { messages.value = []; refresh(true) } })
watch(() => props.thread, t => { if (t !== undefined && t !== current.value) pick(t) }, { immediate: true })
watch(() => props.project, () => { version = -1; messages.value = []; current.value = ''; refresh(true) })

function pick(t: string) {
  current.value = t
  messages.value = []
  picking.value = false
  picked.value = new Set()
  kept.value = ''
  loadMessages(true).catch(e => { error.value = e.message ?? String(e) })
}

async function send() {
  const text = draft.value.trim()
  if (!text || sending.value) return
  sending.value = true
  try {
    await post(base(), JSON.stringify({ thread: current.value, text }))
    draft.value = ''
    await loadMessages(true)
  } catch (e: any) { error.value = e.message ?? String(e) }
  sending.value = false
}

function key(e: KeyboardEvent) {
  if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); send() }
}

const mine = (m: Message) => !!me.value && m.user_id !== null && String(m.user_id) === String(me.value.id)
async function remove(m: Message) {
  try { await post(`${base()}/${m.id}/delete`); await loadMessages() } catch (e: any) { error.value = e.message ?? String(e) }
}

function togglePick(m: Message) {
  const s = new Set(picked.value)
  s.has(m.id) ? s.delete(m.id) : s.add(m.id)
  picked.value = s
}
async function keep() {
  try {
    const ids = picked.value.size ? [...picked.value] : undefined
    const r = await post(`${base()}/record`, JSON.stringify({ thread: current.value, ids }))
    kept.value = r.id
    picking.value = false
    picked.value = new Set()
  } catch (e: any) { error.value = e.message ?? String(e) }
}

// Where the open notebook's thread can be opened: dropped in on the project's hub, or in one's own hub.
const kbBase = () => api.value || location.origin
const openIn = computed(() => {
  const t = here.value
  if (!t || !t.thread) return []
  const out: { label: string; href: string }[] = []
  if (t.join) out.push({ label: 'Drop in', href: t.join })
  out.push({ label: 'Open in my hub', href: hubJoin(kbBase(), props.project, t.thread, t.title || t.thread) })
  return out
})
</script>

<template>
  <KBDock v-if="open" name="chat" start="float" @close="emit('close')" @space="s => emit('space', s)">
    <template #head>
      <strong class="kbc-head">Chat</strong>
      <select class="kbc-thread" :value="current" aria-label="Thread" @change="pick(($event.target as HTMLSelectElement).value)">
        <option v-for="t in threads" :key="t.thread" :value="t.thread">{{ title(t) }}{{ t.unread ? ` (${t.unread})` : '' }}</option>
      </select>
    </template>
    <div class="kbc">
      <p v-if="openIn.length" class="kbc-open kb-dim">
        This notebook's thread, also beside it in Slate:
        <a v-for="o in openIn" :key="o.label" :href="o.href" target="_blank" rel="noopener">{{ o.label }}</a>
        <span v-if="!here?.join" class="kbc-hub">(your hub: {{ myHub }})</span>
      </p>
      <div ref="list" class="kbc-list">
        <button v-if="more" class="kb-link kbc-earlier" @click="earlier">Earlier messages</button>
        <p v-if="!messages.length" class="kb-dim kbc-empty">No messages yet.</p>
        <article v-for="m in messages" :key="m.id" class="kbc-msg" :class="{ mine: mine(m), deleted: m.deleted, picked: picked.has(m.id) }"
                 @click="picking && !m.deleted && togglePick(m)">
          <header class="kbc-meta">
            <input v-if="picking && !m.deleted" type="checkbox" :checked="picked.has(m.id)" @click.stop="togglePick(m)" />
            <span class="kbc-author">{{ m.author }}</span>
            <span v-if="m.cell" class="kbc-cell" title="The cell it is about">on {{ m.cell }}</span>
            <span class="kb-dim kbc-when">{{ when(m.sent_at) }}</span>
            <button v-if="mine(m) && !m.deleted && !picking" class="kbc-delete" title="Delete this message" aria-label="Delete" @click.stop="remove(m)">✕</button>
          </header>
          <p class="kbc-text">{{ m.deleted ? 'Deleted' : m.text }}</p>
        </article>
      </div>
      <p v-if="kept" class="kbc-kept">Kept as a record: <a :href="recordHref(kept)">open it</a>.</p>
      <p v-if="error" class="kb-error">{{ error }}</p>
      <div v-if="editable" class="kbc-actions">
        <template v-if="picking">
          <span class="kb-dim">{{ picked.size ? `${picked.size} picked` : 'Pick messages, or keep them all' }}</span>
          <button class="kb-primary" @click="keep">Keep as a record</button>
          <button class="kb-link" @click="picking = false; picked = new Set()">Cancel</button>
        </template>
        <button v-else-if="messages.some(m => !m.deleted)" class="kb-link" title="Make a record of the project from this conversation"
                @click="picking = true; kept = ''">Keep as a record…</button>
      </div>
      <form v-if="editable" class="kbc-form" @submit.prevent="send">
        <textarea v-model="draft" rows="2" maxlength="4000" placeholder="Write a message (Enter sends, Shift+Enter for a new line)" @keydown="key"></textarea>
        <button class="kb-primary" :disabled="sending || !draft.trim()">Send</button>
      </form>
      <p v-else class="kb-dim kbc-readonly">You can read this chat; contributors write in it.</p>
    </div>
  </KBDock>
</template>

<style scoped>
.kbc-head { font-size: 0.95rem; }
.kbc-thread { flex: 1; min-width: 0; font-size: 0.85rem; padding: 0.15rem 0.3rem; border: 1px solid var(--vp-c-divider); border-radius: 6px; background: var(--vp-c-bg); }
.kbc { display: flex; flex-direction: column; height: 100%; gap: 0.5rem; }
.kbc-open { margin: 0; font-size: 0.8rem; display: flex; flex-wrap: wrap; gap: 0.5rem; align-items: baseline; }
.kbc-hub { font-size: 0.75rem; }
.kbc-list { flex: 1; overflow-y: auto; display: flex; flex-direction: column; gap: 0.45rem; padding-right: 0.25rem; min-height: 6rem; }
.kbc-earlier { align-self: center; font-size: 0.8rem; }
.kbc-empty { margin: auto; }
.kbc-msg { border: 1px solid var(--vp-c-divider); border-radius: 10px; padding: 0.35rem 0.6rem; background: var(--vp-c-bg-soft); max-width: 92%; }
.kbc-msg.mine { align-self: flex-end; background: color-mix(in srgb, var(--vp-c-brand-1) 12%, var(--vp-c-bg-soft)); }
.kbc-msg.deleted { opacity: 0.55; font-style: italic; }
.kbc-msg.picked { outline: 2px solid var(--vp-c-brand-1); }
.kbc-meta { display: flex; align-items: baseline; gap: 0.45rem; font-size: 0.75rem; }
.kbc-author { font-weight: 600; }
.kbc-cell { font-family: var(--vp-font-family-mono); font-size: 0.72rem; padding: 0 0.3rem; border-radius: 4px; border: 1px solid var(--vp-c-divider); }
.kbc-when { margin-left: auto; }
.kbc-delete { border: 0; background: none; color: var(--vp-c-text-3); cursor: pointer; font-size: 0.75rem; padding: 0 0.15rem; }
.kbc-delete:hover { color: var(--vp-c-danger-1, #f66); }
.kbc-text { margin: 0.15rem 0 0; white-space: pre-wrap; overflow-wrap: anywhere; font-size: 0.88rem; line-height: 1.4; }
.kbc-actions { display: flex; align-items: center; gap: 0.6rem; font-size: 0.82rem; }
.kbc-kept { margin: 0; font-size: 0.82rem; }
.kbc-form { display: flex; gap: 0.5rem; align-items: flex-end; }
.kbc-form textarea { flex: 1; resize: vertical; min-height: 2.6rem; font: inherit; font-size: 0.88rem; padding: 0.4rem 0.55rem;
                     border: 1px solid var(--vp-c-divider); border-radius: 8px; background: var(--vp-c-bg); color: var(--vp-c-text-1); }
.kbc-readonly { margin: 0; font-size: 0.8rem; }
</style>
