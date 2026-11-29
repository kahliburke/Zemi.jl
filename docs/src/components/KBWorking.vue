<!--
  Working now: the Slate notebooks people of the viewer's projects are working on, as each person and
  notebook lets them be seen (see working_now.jl). A card for each: its title and project, who is in it,
  when it last changed, and, shown with details, its latest figure, its outline and who has written in
  it. Drop in, or ask to join, as its people allow. Refreshed while open.
-->
<script setup lang="ts">
import KBNeedsService from './KBNeedsService.vue'
import { ref, computed } from 'vue'
import { getJSON, onLive, every, api } from './kbApi'
import { clock, plural } from './kbFormat'
import { projectHref, pageLink } from './kbLinks'

type Person = { name: string; since: string }
type Card = { project: string; room: string; document: string; title: string; people: Person[]; others: number; server: boolean;
              changed_at: string; drop_in: 'no' | 'ask' | 'open'; hub: string; address: string; join: string;
              details: { outline: string[]; shot: boolean; contributors: string[] } | null }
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
    cards.value = r.cards
    tick.value = Math.floor(Date.now() / 60_000)
    error.value = ''
  } catch (e: any) { error.value = e.message ?? String(e) }
  loaded.value = true
}
onLive(async () => { await load(); return every(15_000, load) })

const shot = (c: Card) => `${api.value}/api/projects/${encodeURIComponent(c.project)}/collab/shot?document=${encodeURIComponent(c.document)}&t=${tick.value}`
const who = (c: Card) => [...c.people.map(p => p.name), ...(c.others ? [plural(c.others, 'other')] : [])].join(', ')
const working = computed(() => cards.value.reduce((n, c) => n + c.people.length + c.others, 0))
</script>

<template>
  <div class="kbw">
    <KBNeedsService shared>
      <p v-if="!on" class="kb-dim">Writing notebooks together is not turned on here.</p>
      <template v-else-if="loaded">
        <p class="kb-dim">
          {{ cards.length ? `${plural(working, 'person', 'people')} in ${plural(cards.length, 'notebook')}.` : 'Nobody is working on a notebook you can see right now.' }}
          What you show of your own work is set on <a :href="pageLink('/service/account')">your account</a>.
        </p>
        <div class="kbw-cards">
          <article v-for="c in cards" :key="c.room" class="kbw-card">
            <img v-if="c.details?.shot" class="kbw-shot" :src="shot(c)" alt="" loading="lazy" />
            <div class="kbw-body">
              <header class="kbw-head">
                <h3 class="kbw-title">{{ c.title || c.document }}</h3>
                <a class="kbw-project" :href="projectHref(c.project)">{{ c.project }}</a>
              </header>
              <p class="kbw-who">
                <span class="kbw-dot" aria-hidden="true"></span>{{ who(c) }}
                <span v-if="c.server" class="kbw-tag" title="Its project's hosted hub is in it: the notebook runs on the group's server too">server</span>
                <span v-else-if="c.hub === 'own'" class="kbw-tag" title="It runs on its people's own hubs">own hub</span>
              </p>
              <p v-if="c.changed_at" class="kbw-when kb-dim">changed {{ clock(c.changed_at) }}</p>
              <template v-if="c.details">
                <ol v-if="c.details.outline.length" class="kbw-outline">
                  <li v-for="(h, i) in c.details.outline.slice(0, 8)" :key="i">{{ h }}</li>
                </ol>
                <p v-if="c.details.contributors.length" class="kbw-by kb-dim">Written by {{ c.details.contributors.join(', ') }}</p>
              </template>
              <div v-if="c.join" class="kbw-actions">
                <a class="kb-primary kbw-join" :href="c.join" target="_blank" rel="noopener">{{ c.drop_in === 'open' ? 'Drop in' : 'Ask to join' }}</a>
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
.kbw-join { display: inline-block; text-decoration: none; }
</style>
