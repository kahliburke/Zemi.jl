// Who is working on which notebook now (see working_now.jl), for the parts of the site that show it in
// passing: a project's strip of its notebooks in use, and the top bar's count. Asked once a page, again
// every half minute.
import { ref } from 'vue'
import { getJSON, every } from './kbApi'

export type WorkingCard = { project: string; room: string; document: string; title: string; people: { name: string; since: string }[];
                            others: number; drop_in: string }
export const workingCards = ref<WorkingCard[]>([])
let following = false

export function followWorking() {
  if (following) return
  following = true
  const load = async () => {
    try { const r = await getJSON('/api/collab/working'); workingCards.value = r.on ? r.cards : [] } catch { /* the next try */ }
  }
  load()
  every(30_000, load)
}

export const peopleWorking = (cards: WorkingCard[]) => cards.reduce((n, c) => n + c.people.length + c.others, 0)
