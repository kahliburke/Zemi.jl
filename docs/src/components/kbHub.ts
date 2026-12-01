// The person's own Slate hub, where "Open in my hub" goes (Working now, a project's Notebooks page): its
// address, remembered in this browser, and the link that asks it to join a notebook's room. The hub
// shows what joining means, and joins only when pressed on its own page.
import { ref } from 'vue'

const KEY = 'zemiSlateHub'
const FIRST = 'http://localhost:8765'
export const myHub = ref(typeof localStorage === 'undefined' ? FIRST : (localStorage.getItem(KEY) || FIRST))

export function changeHub() {
  const v = prompt('The address of your own Slate hub', myHub.value)
  if (v && /^https?:\/\//.test(v.trim())) { myHub.value = v.trim().replace(/\/+$/, ''); localStorage.setItem(KEY, myHub.value) }
}

/** The address on the person's hub that joins `document`'s room, of `project` at knowledge base `kb`. */
export const hubJoin = (kb: string, project: string, document: string, title: string) =>
  `${myHub.value}/collab/join?kb=${encodeURIComponent(kb)}&project=${encodeURIComponent(project)}` +
  `&document=${encodeURIComponent(document)}&title=${encodeURIComponent(title)}`
