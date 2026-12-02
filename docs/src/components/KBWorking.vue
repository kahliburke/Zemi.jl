<!--
  Working now: the Slate notebooks people of the viewer's projects are working on, as each person and
  notebook lets them be seen (see working_now.jl). A card for each: its title and project, who is in it,
  when it last changed, and, shown with details, its latest figure, its outline and who has written in
  it. Drop in, or ask to join, as its people allow. Refreshed while open. With `project`, only that
  project's notebooks, as its Notebooks page shows them, without the page's own lead.
-->
<script setup lang="ts">
import KBNeedsService from './KBNeedsService.vue'
import { ref, computed } from 'vue'
import { getJSON, post, onLive, every, api } from './kbApi'
import { clock, plural } from './kbFormat'
import { projectHref, pageLink, projectChatHref } from './kbLinks'
import { hubJoin } from './kbHub'
import KBHubAddress from './KBHubAddress.vue'

type Person = { name: string; since: string }
type Card = { project: string; room: string; document: string; title: string; people: Person[]; others: number; server: boolean;
              changed_at: string; drop_in: 'no' | 'ask' | 'open'; hub: string; address: string; join: string; server_join: string; unread?: number;
              details: { outline: string[]; shot: boolean; contributors: string[] } | null }
const props = defineProps<{ project?: string }>()
const on = ref(true)
const cards = ref<Card[]>([])
const loaded = ref(false)
const error = ref('')
// The figure's address changes when it is taken again, so the card shows the new one.
const tick = ref(0)

async function load() {
  try {
    const r = await getJSON('/api/collab/working')
    on.value = r.on
    kbAddress.value = r.kb || ''
    cards.value = props.project ? r.cards.filter((c: Card) => c.project === props.project) : r.cards
    tick.value = Math.floor(Date.now() / 60_000)
    error.value = ''
  } catch (e: any) { error.value = e.message ?? String(e) }
  loaded.value = true
}
onLive(async () => { await load(); return every(15_000, load) })

// The knowledge base's address, as it says it (the site may be served from elsewhere, as in development).
const kbAddress = ref('')
const kbBase = () => kbAddress.value || api.value || location.origin
const ownJoin = (c: Card) => hubJoin(kbBase(), c.project, c.document, c.title)

// Asking to join, by room: waiting for its people, then their answer.
const asks = ref<Record<string, 'waiting' | 'yes' | 'no' | 'gone' | 'error'>>({})
const askError = ref<Record<string, string>>({})
async function ask(c: Card) {
  asks.value[c.room] = 'waiting'
  try {
    const { id } = await post(`/api/projects/${encodeURIComponent(c.project)}/collab/knock`, JSON.stringify({ document: c.document }))
    const stop = every(2000, async () => {
      const { answer } = await getJSON(`/api/collab/knock/${id}`)
      if (answer !== 'waiting') { asks.value[c.room] = answer; stop() }
    })
  } catch (e: any) { asks.value[c.room] = 'error'; askError.value[c.room] = e.message ?? String(e) }
}
// What the visitor's ask says while it is not a yes (a yes opens the notebook instead).
const askText = (c: Card) => ({ waiting: 'Asked; waiting for an answer…', no: 'Not this time.', gone: 'Nobody answered.',
                                yes: '', error: askError.value[c.room] ?? '' } as Record<string, string>)[asks.value[c.room] ?? ''] ?? ''
// Whether the visitor may open the notebook now: it is open, or they asked and were let in.
const mayOpen = (c: Card) => c.drop_in === 'open' || asks.value[c.room] === 'yes'

const shot = (c: Card) => `${api.value}/api/projects/${encodeURIComponent(c.project)}/collab/shot?document=${encodeURIComponent(c.document)}&t=${tick.value}`
const who = (c: Card) => [...c.people.map(p => p.name), ...(c.others ? [plural(c.others, 'other')] : [])].join(', ')
const working = computed(() => cards.value.reduce((n, c) => n + c.people.length + c.others, 0))
</script>

<template>
  <div class="kbw">
    <KBNeedsService shared>
      <p v-if="!on" class="kb-dim">Writing notebooks together is not turned on here.</p>
      <template v-else-if="loaded">
        <p v-if="project" class="kb-dim">
          {{ cards.length ? `${plural(working, 'person', 'people')} working in ${plural(cards.length, 'notebook')}, here or on their own hubs.` :
             'No one is in this project\'s notebooks right now.' }}
        </p>
        <template v-else>
          <p class="kb-dim">
            {{ cards.length ? `${plural(working, 'person', 'people')} in ${plural(cards.length, 'notebook')}.` : 'No one is in a notebook right now.' }}
          </p>
          <p class="kb-dim kbw-hub">Joining opens the notebook on your hub <KBHubAddress /></p>
          <p class="kb-dim">You choose what others see of your work on <a :href="pageLink('/service/account')">your account page</a>.</p>
        </template>
        <div class="kbw-cards">
          <article v-for="c in cards" :key="c.room" class="kbw-card">
            <img v-if="c.details?.shot" class="kbw-shot" :src="shot(c)" alt="" loading="lazy" />
            <div class="kbw-body">
              <header class="kbw-head">
                <h3 class="kbw-title">{{ c.title || c.document }}</h3>
                <a v-if="!project" class="kbw-project" :href="projectHref(c.project)">{{ c.project }}</a>
              </header>
              <p class="kbw-who">
                <span class="kbw-dot" aria-hidden="true"></span>{{ who(c) }}
                <span v-if="c.server" class="kbw-tag" title="Its project's hosted hub is in it: the notebook runs on the group's server too">server</span>
                <span v-else-if="c.hub === 'own'" class="kbw-tag" title="It runs on its people's own hubs">on {{ c.people.length === 1 ? `${c.people[0].name}'s` : 'their own' }} hub</span>
              </p>
              <p v-if="c.changed_at" class="kbw-when kb-dim">changed {{ clock(c.changed_at) }}
                · <a class="kbw-chat" :href="projectChatHref(c.project, c.document)" title="This notebook's thread in its project's chat">{{ c.unread ? `${plural(c.unread, 'new message')}` : 'chat' }}</a></p>
              <template v-if="c.details">
                <ol v-if="c.details.outline.length" class="kbw-outline">
                  <li v-for="(h, i) in c.details.outline.slice(0, 8)" :key="i">{{ h }}</li>
                </ol>
                <p v-if="c.details.contributors.length" class="kbw-by kb-dim">Written by {{ c.details.contributors.join(', ') }}</p>
              </template>
              <div v-if="c.drop_in !== 'no'" class="kbw-actions">
                <template v-if="mayOpen(c)">
                  <template v-if="c.join">
                    <a class="kb-primary kbw-join" :href="c.join" target="_blank" rel="noopener" title="Open it on the project's hub, in the browser">Drop in</a>
                    <a class="kbw-join kbw-second" :href="ownJoin(c)" target="_blank" rel="noopener"
                       title="Join it from your own Slate hub: cells can run on your machine or the project's server">Open in my hub</a>
                  </template>
                  <template v-else>
                    <a class="kb-primary kbw-join" :href="ownJoin(c)" target="_blank" rel="noopener" title="Join it in your own Slate hub">Open in my hub</a>
                    <a v-if="c.server_join" class="kbw-join kbw-second" :href="c.server_join" target="_blank" rel="noopener"
                       title="Join it on the group's server, in the browser">On the group's server</a>
                  </template>
                </template>
                <button v-else-if="!asks[c.room]" class="kb-primary kbw-join" @click="ask(c)">Ask to join</button>
                <span v-else class="kb-dim kbw-asked">{{ askText(c) }}</span>
              </div>
            </div>
          </article>
        </div>
      </template>
      <p v-if="error" class="kb-error">{{ error }}</p>
    </KBNeedsService>
  </div>
</template>

<style scoped>
.kbw-cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(18rem, 1fr)); gap: 1rem; margin-top: 1rem; }
.kbw-card { display: flex; flex-direction: column; border: 1px solid var(--vp-c-divider); border-radius: 12px; overflow: hidden; background: var(--vp-c-bg-soft); }
.kbw-shot { width: 100%; aspect-ratio: 16 / 9; object-fit: cover; background: var(--vp-c-bg-alt); border-bottom: 1px solid var(--vp-c-divider); }
.kbw-body { padding: 0.8rem 1rem 1rem; display: flex; flex-direction: column; gap: 0.35rem; }
.kbw-head { display: flex; align-items: baseline; gap: 0.6rem; }
.kbw-title { margin: 0; font-size: 1.05rem; line-height: 1.3; flex: 1; overflow-wrap: anywhere; border: 0; padding: 0; }
.kbw-project { font-size: 0.78rem; font-weight: 600; text-decoration: none; padding: 0.05rem 0.45rem; border-radius: 6px; border: 1px solid var(--vp-c-divider); }
.kbw-who { margin: 0; font-size: 0.9rem; display: flex; align-items: center; gap: 0.45rem; flex-wrap: wrap; }
.kbw-dot { width: 8px; height: 8px; border-radius: 50%; background: var(--vp-c-green-1, #3fb950); box-shadow: 0 0 0 3px color-mix(in srgb, var(--vp-c-green-1, #3fb950) 25%, transparent); }
.kbw-tag { font-size: 0.72rem; color: var(--vp-c-text-2); border: 1px solid var(--vp-c-divider); border-radius: 999px; padding: 0 0.45rem; }
.kbw-when, .kbw-by { margin: 0; font-size: 0.8rem; }
.kbw-outline { margin: 0.2rem 0 0; padding-left: 1.2rem; font-size: 0.85rem; color: var(--vp-c-text-2); }
.kbw-outline li { margin: 0; }
.kbw-actions { margin-top: 0.4rem; }
.kbw-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 0.6rem; }
.kbw-join { display: inline-block; text-decoration: none; }
.kbw-second { font-size: 0.85rem; }
.kbw-asked { font-size: 0.85rem; }
.kbw-hub { display: flex; align-items: center; gap: 0.4rem; flex-wrap: wrap; }
.kbw-chat { text-decoration: none; }
</style>
