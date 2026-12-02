// The person's own Slate hub, where "Open in my hub" goes (Working now, a project's Notebooks page): its
// address, remembered in this browser, and the link that asks it to join a notebook's room. The hub
// shows what joining means, and joins only when pressed on its own page.
import { ref } from 'vue'

const KEY = 'zemiSlateHub'
const FIRST = 'http://localhost:8765'
export const myHub = ref(typeof localStorage === 'undefined' ? FIRST : (localStorage.getItem(KEY) || FIRST))

/** Remember `address` as the person's hub. Returns false, changing nothing, unless it is an http(s) address. */
export function setHub(address: string): boolean {
  const v = address.trim().replace(/\/+$/, '')
  if (!/^https?:\/\/[^\s/]+/.test(v)) return false
  myHub.value = v
  localStorage.setItem(KEY, v)
  return true
}

/** The address on the person's hub that joins `document`'s room, of `project` at knowledge base `kb`. */
export const hubJoin = (kb: string, project: string, document: string, title: string) =>
  `${myHub.value}/collab/join?kb=${encodeURIComponent(kb)}&project=${encodeURIComponent(project)}` +
  `&document=${encodeURIComponent(document)}&title=${encodeURIComponent(title)}`
