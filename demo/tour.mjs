// The guide's tour of the explore page, played on the demo knowledge base and recorded: a video (mp4,
// from the browser's own frames, with ffmpeg), its poster, and a still at the end of each scene. The page
// is driven as a person would, the pointer moving visibly between documents, with a caption for each
// scene.
//
//   node demo/tour.mjs [site] [--scenes map,space,...] [--speed 1] [--slow 2] [--theme dark|light]
//                      [--size 1920x1080] [--no-captions] [--doc <id>] [--out <folder>]
//
// Without `site`, it serves the demo itself (`serve.jl --shared`, as screenshots.mjs does) and stops it
// after; it signs in as Rowan (ZEMI_EMAIL for another). The video and poster go to `--out`, by default
// guide/src/public/video, where the guide's build finds them; the stills to ~/.cache/zemi/tour/stills.
//
// While recording, the page's clock runs `--slow` times slower (its animation frames, timers and CSS
// transitions), so the browser's frames, which come at their own pace, are that many times as many per
// second of the tour; the video plays them back at the tour's own speed. `--doc` is the paper the tour
// chooses; by default a well-connected one. Scenes that make the server build something (a cluster
// mapped by itself) are played once beforehand, unrecorded, so the recording does not wait on the build.
import { createRequire } from 'node:module'
import { mkdirSync, rmSync, existsSync } from 'node:fs'
import { execFileSync, spawn } from 'node:child_process'
import { homedir } from 'node:os'
import { join } from 'node:path'

const require = createRequire(new URL('../docs/package.json', import.meta.url))
const { chromium } = require('playwright-core')

// ── Options ──────────────────────────────────────────────────────────────────────────────────────

const args = process.argv.slice(2)
const site_ = args[0] && !args[0].startsWith('--') ? args[0] : null
const opt = (name, fallback) => { const i = args.indexOf(`--${name}`); return i >= 0 ? args[i + 1] : fallback }
const ALL = ['map', 'sources', 'space', 'choose', 'hover', 'layouts', 'colour', 'size', 'lens']
const scenes = opt('scenes', ALL.join(',')).split(',').filter(s => ALL.includes(s))
const speed = Number(opt('speed', '1'))
const SLOW = Number(opt('slow', '2'))
let slow = 1                                       // the page's clock, slowed while recording
const theme = opt('theme', 'dark')
const [width, height] = opt('size', '1920x1080').split('x').map(Number)
const captions = !args.includes('--no-captions')
const out = join(homedir(), '.cache', 'zemi', 'tour')
const video = opt('out', new URL('../guide/src/public/video/', import.meta.url).pathname)
const REPO = new URL('..', import.meta.url).pathname
const PORT = Number(process.env.ZEMI_PORT || 8020)
const site = site_ ?? `http://127.0.0.1:${PORT}`
const EMAIL = process.env.ZEMI_EMAIL ?? 'rowan@example.org'

// The page's own settings at the start, so a run does not depend on what was chosen last.
const SETTINGS = { view: '2d', layout: 'tsne', colour: 'cluster', size: 'links', legend: true, panel: 'colours',
                   abstracts: true, drift: 1, pairs: false }

// ── In the page: its clock slowed, a pointer that shows, a ⌥ badge, and captions ─────────────────

// The page's time `k` times slower: what animates by the clock (performance.now, Date.now, animation
// frames' times) and what waits on timers.
const SLOWED = k => {
  if (k === 1) return
  const t0 = performance.now(), d0 = Date.now()
  const now = performance.now.bind(performance), dateNow = Date.now
  const at = () => t0 + (now() - t0) / k
  performance.now = at
  Date.now = () => Math.floor(d0 + (dateNow() - d0) / k)                   // whole milliseconds, as it gives
  const frame = requestAnimationFrame.bind(window)
  window.requestAnimationFrame = cb => frame(() => cb(at()))
  const later = setTimeout.bind(window), every = setInterval.bind(window)
  window.setTimeout = (f, ms = 0, ...a) => later(f, ms * k, ...a)
  window.setInterval = (f, ms = 0, ...a) => every(f, ms * k, ...a)
}

const OVERLAY = ({ settings, captions, dark }) => {
  for (const [k, v] of Object.entries(settings)) localStorage.setItem(`kb-explore-${k}`, JSON.stringify(v))
  addEventListener('DOMContentLoaded', () => {
    const css = document.createElement('style')
    css.textContent = `
      #tour-pointer { position: fixed; z-index: 2147483647; pointer-events: none; width: 22px; height: 22px;
        margin: -3px 0 0 -3px; transition: transform .12s; filter: drop-shadow(0 1px 2px rgba(0,0,0,.6)); }
      #tour-pointer.down { transform: scale(.85); }
      #tour-key { position: fixed; z-index: 2147483647; pointer-events: none; display: none; padding: 2px 7px;
        border-radius: 6px; background: rgba(240,240,248,.95); color: #111; font: 600 15px system-ui; }
      #tour-caption { position: fixed; z-index: 2147483646; left: 50%; bottom: 44px; transform: translateX(-50%);
        max-width: 70%; padding: 14px 26px; border-radius: 12px; font: 500 22px/1.35 system-ui; text-align: center;
        opacity: 0; transition: opacity .5s; pointer-events: none; backdrop-filter: blur(8px);
        background: ${dark ? 'rgba(52,52,66,.72)' : 'rgba(255,255,255,.78)'}; color: ${dark ? '#f4f4fa' : '#16161c'};
        border: 1px solid ${dark ? 'rgba(255,255,255,.14)' : 'rgba(0,0,0,.10)'}; box-shadow: 0 6px 24px rgba(0,0,0,.35); }
      #tour-caption.on { opacity: 1; }
      .tour-clean #tour-pointer, .tour-clean #tour-key, .tour-clean #tour-caption { visibility: hidden; }`
    document.head.append(css)
    const pointer = document.createElement('div')
    pointer.id = 'tour-pointer'
    pointer.innerHTML = '<svg viewBox="0 0 24 24" width="22" height="22"><path d="M3 2l7 19 2.6-7.4L20 11z" fill="#fff" stroke="#111" stroke-width="1.4" stroke-linejoin="round"/></svg>'
    const badge = document.createElement('div'); badge.id = 'tour-key'; badge.textContent = '⌥'
    const caption = document.createElement('div'); caption.id = 'tour-caption'
    document.body.append(pointer, badge, caption)
    addEventListener('mousemove', e => {
      pointer.style.left = e.clientX + 'px'; pointer.style.top = e.clientY + 'px'
      badge.style.left = e.clientX + 18 + 'px'; badge.style.top = e.clientY + 18 + 'px'
    }, true)
    addEventListener('mousedown', () => pointer.classList.add('down'), true)
    addEventListener('mouseup', () => pointer.classList.remove('down'), true)
    addEventListener('keydown', e => { if (e.key === 'Alt') badge.style.display = 'block' }, true)
    addEventListener('keyup', e => { if (e.key === 'Alt') badge.style.display = 'none' }, true)
    window.__tourCaption = text => {
      if (!captions) return
      caption.classList.remove('on')
      if (text) setTimeout(() => { caption.textContent = text; caption.classList.add('on') }, 250)
    }
  })
}

// ── Driving it ───────────────────────────────────────────────────────────────────────────────────

// A span of the tour's time, in real milliseconds: longer by the page's slowing.
const real = ms => ms * slow / speed
const wait = ms => new Promise(r => setTimeout(r, real(ms)))
let at = { x: width / 2, y: height / 2 }

// The pointer moved to (x, y) over `ms`, eased, as a hand moves it.
async function glide(page, x, y, ms = 700) {
  const steps = Math.max(8, Math.round(ms / 16))
  const from = at
  for (let i = 1; i <= steps; i++) {
    const t = i / steps, e = t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2
    await page.mouse.move(from.x + (x - from.x) * e, from.y + (y - from.y) * e)
    await page.waitForTimeout(real(16))
  }
  at = { x, y }
}
// Zoomed with the wheel at (x, y), as a hand turns it: `notches` in (negative) or out, over `ms`. The
// turn is sent as a small step each frame, eased in and out, so the view glides rather than jumps.
async function zoom(page, x, y, notches, ms = 1500) {
  await glide(page, x, y, 500)
  const total = notches * 120, n = Math.max(24, Math.round(ms / 16))
  let sent = 0
  for (let i = 1; i <= n; i++) {
    const t = i / n, e = t < 0.5 ? 2 * t * t : 1 - (-2 * t + 2) ** 2 / 2
    const step = total * e - sent
    sent += step
    await page.mouse.wheel(0, step)
    await page.waitForTimeout(real(16))
  }
}
// The space turned by dragging across it, a share `by` of the width, from a little left of the middle.
async function turn(page, by, ms = 3000) {
  await glide(page, width * 0.42, height * 0.55, 500)
  await page.mouse.down()
  await glide(page, width * (0.42 + by), height * 0.53, ms)
  await page.mouse.up()
}
const gotoLocator = async (page, locator, ms = 700) => {
  const b = await locator.boundingBox()
  await glide(page, b.x + b.width / 2, b.y + b.height / 2, ms)
}
const click = async (page, locator, ms) => { await gotoLocator(page, locator, ms); await wait(150); await page.mouse.down(); await page.mouse.up() }
const caption = (page, text) => page.evaluate(t => window.__tourCaption?.(t), text)
const settled = page => page.waitForFunction(() => window.__kbExplore?.settled(), null, { timeout: 120000 })
const screenOf = (page, id) => page.evaluate(id => window.__kbExplore?.screenOf(id), id)
// A document's place on screen, once the map has it.
async function placeOf(page, id) {
  await page.waitForFunction(id => window.__kbExplore?.screenOf(id), id, { timeout: 30000 })
  return screenOf(page, id)
}
async function still(page, name) {
  await page.evaluate(() => document.documentElement.classList.add('tour-clean'))
  await page.screenshot({ path: join(out, 'stills', `${name}.png`) })
  await page.evaluate(() => document.documentElement.classList.remove('tour-clean'))
}
async function select(page, label, value) {
  const s = page.getByLabel(label, { exact: true })
  await gotoLocator(page, s)
  await s.selectOption(value)
}
// The range on the colour bar's end dragged from `from` to `to` (0 to 1).
async function dragRange(page, label, from, to, ms = 1400) {
  const b = await page.getByLabel(label).boundingBox()
  const x = v => b.x + 4 + v * (b.width - 8), y = b.y + b.height / 2
  await glide(page, x(from), y)
  await page.mouse.down()
  await glide(page, x(to), y, ms)
  await page.mouse.up()
}

// A well-connected paper to choose: the given one, or the paper with the most links among those placed.
async function featured(page) {
  const doc = opt('doc', '')
  if (doc) return doc
  return page.evaluate(() => {
    const k = window.__kbExplore
    return k.ids().map(k.node).filter(n => n?.kind === 'paper' && /^\d{4}\.\d{4,5}$/.test(n.id)).sort((a, b) => b.links - a.links)[0].id
  })
}

// ── The scenes ───────────────────────────────────────────────────────────────────────────────────

const SCENES = {
  async map(page) {
    await caption(page, 'Every document in the library, placed by meaning: near ones are alike')
    await wait(3000)
    await zoom(page, width * 0.45, height * 0.42, -6, 2200)
    await wait(1800)
    await zoom(page, width * 0.45, height * 0.42, 6, 2000)
    await caption(page, 'Clusters are found as communities of nearest neighbours, and named')
    await wait(3000)
  },

  // Where the documents come from, said over the kinds of document the map can show.
  async sources(page) {
    await click(page, page.getByRole('tab', { name: 'Settings' }))
    const chip = name => page.locator('.kbx-panel button', { hasText: name }).last()       // the Documents row's
    const say = [
      ['Papers', 'Papers come from arXiv and DOIs, PDFs uploaded, and the daily arXiv watch: read in full, or kept by their abstract'],
      ['Notes and records', 'Notes and records sync in from people’s folders, Obsidian vaults and Zotero'],
      ['Codebases', 'Codebases are read file by file, from the group’s repositories'],
      ['Resources', 'Resources are works kept by their citation: closed papers, books, pages and Zotero items'],
      ['Findings', 'Findings are what the group concludes, each resting on its evidence'],
      ['Tasks', 'And the tasks of the group’s projects, that people and agents work on'],
    ]
    for (const [name, text] of say) {
      await caption(page, text)
      if (await chip(name).count()) await gotoLocator(page, chip(name), 800)
      await wait(3600)
    }
    await caption(page, 'Every one placed by meaning, and linked: citations, references, evidence, tasks')
    await wait(3200)
    await click(page, page.getByRole('tab', { name: 'Legend' }))
  },

  async space(page) {
    await caption(page, 'Or in three dimensions, to turn and fly through')
    await click(page, page.getByRole('button', { name: 'Space', exact: true }))
    await wait(2500)
    await settled(page)
    await turn(page, 0.12, 3500)
    await zoom(page, width * 0.5, height * 0.5, -4, 1800)
    await glide(page, width * 0.5, height - 30, 500)            // off the documents, so no tooltip
    await wait(1200)
    await still(page, 'space')
  },

  async choose(page, doc) {
    await caption(page, 'Choose one: its card, and its nearest in meaning, with how alike each is')
    // The featured paper if it is in view, else the best-linked paper that is: the tour follows it on.
    if (!(await screenOf(page, doc))?.open) {
      doc = await page.evaluate(() => {
        const k = window.__kbExplore
        return k.ids().filter(id => k.screenOf(id)?.open).map(k.node).filter(n => n?.kind === 'paper' && /^\d{4}\.\d{4,5}$/.test(n.id))
                .sort((a, b) => b.links - a.links)[0]?.id
      }) ?? doc
    }
    const p = await placeOf(page, doc)
    await glide(page, p.x, p.y, 700)
    await page.mouse.down(); await page.mouse.up()
    await wait(2500)
    await settled(page)
    await turn(page, 0.08, 3000)
    await still(page, 'choose')
    await wait(1500)
    return doc
  },

  async hover(page, doc) {
    await caption(page, 'Point at a document to see what it is')
    const near = await page.evaluate(id => window.__kbExplore.nearest(id, 24).filter(i => /^\d{4}\.\d{4,5}$/.test(i)), doc)
    const open = []
    for (const id of near) { const p = await screenOf(page, id); if (p?.open) open.push(id) }
    for (const id of open.slice(0, 3)) {
      const p = await screenOf(page, id)
      await glide(page, p.x, p.y, 900); await wait(1400)
    }
    const peeked = open[3] ?? open[0]
    if (peeked) {
      await caption(page, 'Hold ⌥ to see its links and nearest where you are, the rest set back')
      const p = await screenOf(page, peeked)
      await glide(page, p.x, p.y, 900)
      await page.keyboard.down('Alt')
      await page.mouse.move(p.x + 1, p.y)                       // the page reads ⌥ as the pointer moves
      await wait(3500)
      await still(page, 'hover')
      await page.keyboard.up('Alt')
      await page.mouse.move(p.x, p.y)
      await wait(800)
    }
  },

  async layouts(page) {
    await click(page, page.getByRole('tab', { name: 'Settings' }))
    await caption(page, 'Three layouts of the same meanings: t-SNE keeps neighbourhoods, UMAP and PaCMAP more of the whole')
    await wait(1500)
    for (const name of ['UMAP', 'PaCMAP', 't-SNE']) {
      await click(page, page.getByRole('button', { name, exact: true }))
      await wait(2800)
      await settled(page)
      if (name === 'UMAP') await still(page, 'layouts')
    }
    await click(page, page.getByRole('tab', { name: 'Legend' }))
  },

  async colour(page) {
    await caption(page, 'Colour by what matters: where the field is busy right now')
    await select(page, 'Colour by', 'recent')
    await wait(3000)
    await caption(page, 'The documents that bridge clusters')
    await select(page, 'Colour by', 'bridge')
    await wait(3000)
    await caption(page, 'When each was published')
    await select(page, 'Colour by', 'year')
    await wait(3000)
    await select(page, 'Colour by', 'recent')
    await wait(1500)
    await caption(page, 'Drag the ends of the scale to keep only part of it')
    await dragRange(page, 'Show from', 0, 0.75)
    await wait(2500)
    await still(page, 'range')
    await caption(page, 'Drift steps from document to nearest, staying within the range')
    await zoom(page, width * 0.55, height * 0.5, 5, 1800)       // out, to see the trail grow
    await click(page, page.locator('button[title^="Move from document to document"]'))
    await glide(page, width * 0.55, height - 30, 600)
    await wait(14000)
    await click(page, page.locator('button[title^="Move from document to document"]'))
    await still(page, 'drift')
    await wait(1500)
    await click(page, page.locator('.kbx-scale-span button'))
    await wait(1200)
  },

  async size(page) {
    await caption(page, 'Size by the group’s attention: nearer its notes, and used in its findings and tasks')
    await select(page, 'Size by', 'attention')
    await wait(3500)
    await still(page, 'size')
    await select(page, 'Size by', 'links')
    await wait(1200)
  },

  async lens(page) {
    await select(page, 'Colour by', 'cluster')
    await wait(1200)
    await caption(page, 'The clusters in the legend: choose one to go to it and light it')
    const labels = await page.locator('.kbx-panel li:has(.kbx-map-row:not(.few)) .kbx-key-label').allTextContents()
    const rowOf = label => page.locator('.kbx-panel li').filter({ has: page.locator('.kbx-key-label', { hasText: label }) }).first()
    for (const label of [labels[2], labels[5], labels[0]].filter(Boolean)) {
      await click(page, rowOf(label).locator('button').first())
      await wait(3200)
    }
    const row = rowOf(labels[0])
    await caption(page, 'Map it by itself: a local map of just its documents')
    await click(page, row.locator('.kbx-map-row'))
    await glide(page, width * 0.45, height - 30, 600)
    // The cluster's own map, once built: its way back to the whole library is the sign.
    await page.getByText('All documents', { exact: true }).waitFor({ timeout: 900000 })
    await page.waitForSelector('.kbx-building', { state: 'detached', timeout: 600000 }).catch(() => {})
    await wait(2000)
    await settled(page)
    await turn(page, 0.1, 3000)
    await still(page, 'lens')
    await caption(page, 'Its subtopics, found afresh among just these documents')
    const ids = await page.evaluate(() => window.__kbExplore.ids().filter(i => /^\d{4}\.\d{4,5}$/.test(i)).slice(0, 400))
    let shown = 0
    for (const id of ids.sort(() => Math.random() - 0.5)) {
      const p = await screenOf(page, id)
      if (!p?.open) continue
      await glide(page, p.x, p.y, 900); await wait(1100)
      if (++shown === 3) break
    }
    const subs = page.locator('.kbx-panel li button[title^="Go to"]')
    for (const k of [1, 3]) {
      if (await subs.count() > k) { await click(page, subs.nth(k)); await wait(3000) }
    }
    await still(page, 'lens-subtopic')
    await caption(page, 'And back to the whole library')
    await click(page, page.getByText('All documents', { exact: true }))
    await wait(3000)
    await settled(page)
    await caption(page, '')
    await wait(1000)
  },
}
// Scenes that make the server build something, played once unrecorded first.
const BUILDS = new Set(['lens'])

// ── Running it ───────────────────────────────────────────────────────────────────────────────────

async function open(browser, recording) {
  const ctx = await browser.newContext({ viewport: { width, height }, colorScheme: theme, deviceScaleFactor: 1 })
  // Signed in, as the browser stays after the sign-in page; VitePress's theme as the tour's.
  const signing = await ctx.newPage()
  await signing.goto(`${site}/auth/sign-in?return_to=/`)
  await signing.fill('form.l input[name=email]', EMAIL)
  await signing.click('form.l button')
  await signing.waitForLoadState('load')
  await signing.close()
  await ctx.addInitScript(t => localStorage.setItem('vitepress-theme-appearance', t), theme)
  await ctx.addInitScript(SLOWED, recording ? SLOW : 1)
  await ctx.addInitScript(OVERLAY, { settings: SETTINGS, captions: recording && captions, dark: theme === 'dark' })
  const page = await ctx.newPage()
  if (recording) {
    const cdp = await ctx.newCDPSession(page)
    await cdp.send('Animation.enable')
    await cdp.send('Animation.setPlaybackRate', { playbackRate: 1 / SLOW })
  }
  page.on('pageerror', e => console.error('page error:', String(e)))
  return { ctx, page }
}
async function start(page, doc) {
  await page.goto(`${site}/kb/explore`)
  await page.waitForSelector('.kbx-panel', { timeout: 180000 })
  // A map still being built (its layouts, after the data changed) is waited out, as it covers the page.
  await page.waitForSelector('.kbx-building', { state: 'detached', timeout: 1800000 }).catch(() => {})
  await settled(page)
  await wait(1000)
  return doc ?? featured(page)
}

// The page's frames as the browser paints them (its screencast), streamed into ffmpeg as they come, so no
// frame is kept on disk: full quality, where a recorder's own encoding blurs fine lines and text. The
// video runs at 30 fps of the tour's time (the slowing taken out), each frame held until the next was
// painted. Frames are RGB, converted to BT.709 by way of RGB (a YUV to YUV conversion keeps the matrix it
// came in, and shows muted when tagged as another) and tagged so.
async function record(page, mp4) {
  const ffmpeg = spawn('ffmpeg', ['-y', '-loglevel', 'error', '-f', 'image2pipe', '-c:v', 'png', '-framerate', '30', '-i', '-',
    '-vf', 'format=rgb24,scale=out_color_matrix=bt709:out_range=tv:flags=accurate_rnd+full_chroma_int,format=yuv420p,' +
           'setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv',
    '-c:v', 'libx264', '-crf', '17', '-preset', 'slow',
    '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-color_range', 'tv',
    '-movflags', '+faststart', mp4], { stdio: ['pipe', 'inherit', 'inherit'] })
  const done = new Promise((ok, fail) => ffmpeg.on('exit', code => (code === 0 ? ok() : fail(new Error(`ffmpeg stopped (${code})`)))))
  // Each 1/30 s of the tour's time gets the frame last painted before it.
  let first = null, last = null, slots = 0, painted = 0, writing = Promise.resolve()
  const fill = upTo => {
    let full = false
    while (last && slots < upTo) { slots++; full = !ffmpeg.stdin.write(last) || full }
    if (full) writing = new Promise(r => ffmpeg.stdin.once('drain', r))              // one wait, however many filled it
  }
  const cdp = await page.context().newCDPSession(page)
  cdp.on('Page.screencastFrame', async ({ data, metadata, sessionId }) => {
    cdp.send('Page.screencastFrameAck', { sessionId }).catch(() => {})       // the next frame sent meanwhile
    first ??= metadata.timestamp
    await writing
    fill(Math.floor((metadata.timestamp - first) / slow * 30))
    last = Buffer.from(data, 'base64'); painted++
  })
  await cdp.send('Page.startScreencast', { format: 'png', maxWidth: width, maxHeight: height, everyNthFrame: 1 })
  return async () => {
    await cdp.send('Page.stopScreencast')
    await writing
    fill(slots + 1)
    ffmpeg.stdin.end()
    await done
    return painted
  }
}

// The demo, served here when no site is given, until its site is built: serve.jl leaves a file saying so.
let server = null
if (!site_) {
  const ready = join(process.env.XDG_CACHE_HOME ?? join(homedir(), '.cache'), 'zemi', 'demo', 'serve', 'ready')
  rmSync(ready, { force: true })
  server = spawn('julia', ['--project=app', 'demo/serve.jl', '--shared'], { cwd: REPO, stdio: ['ignore', 'inherit', 'inherit'],
                                                                          env: { ...process.env, ZEMI_PORT: String(PORT) } })
  server.on('exit', code => { console.error(`The demo stopped (${code})`); process.exit(1) })
  const deadline = Date.now() + 30 * 60_000
  while (!existsSync(ready)) {
    if (Date.now() > deadline) { server.kill(); throw new Error('The demo did not build its site in 30 minutes') }
    await new Promise(r => setTimeout(r, 5000))
  }
}

mkdirSync(join(out, 'stills'), { recursive: true })
mkdirSync(video, { recursive: true })
const browser = await chromium.launch({ channel: 'chrome' }).catch(() => chromium.launch())

let doc = null
if (scenes.some(s => BUILDS.has(s))) {
  console.log('Warming up: playing the scenes that build, unrecorded')
  const { ctx, page } = await open(browser, false)
  doc = await start(page, null)
  for (const s of ['choose', 'lens']) {
    // A step that fails leaves a picture of the page, to see why.
    try { await SCENES[s](page, doc) } catch (e) { await page.screenshot({ path: join(out, `failed-${s}.png`) }); throw e }
  }
  await ctx.close()
}

slow = SLOW
const { ctx, page } = await open(browser, true)
doc = await start(page, doc)
const mp4 = join(video, 'explore-tour.mp4')
const stop = await record(page, mp4)
console.log(`Touring with ${doc}: ${scenes.join(', ')}`)
for (const s of scenes) {
  console.log(`  ${s}`)
  doc = (await SCENES[s](page, doc)) ?? doc
}
const painted = await stop()
await ctx.close()
await browser.close()

// The poster: the chosen document's still, as the video's first frame before it plays.
const poster = join(out, 'stills', 'choose.png')
if (existsSync(poster)) execFileSync('ffmpeg', ['-y', '-loglevel', 'error', '-i', poster, '-q:v', '3', join(video, 'explore-tour.jpg')])
console.log(`Wrote ${mp4} (${painted} frames painted)`)
console.log(`Stills in ${join(out, 'stills')}`)
server?.removeAllListeners('exit')
server?.kill()
