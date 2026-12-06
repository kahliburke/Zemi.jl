// The board (docs/src/components/KBProjects.vue) on the seeded test service (see serve.jl).
import { test, after } from 'node:test'
import assert from 'node:assert/strict'
import { open, api, closeBrowser, SITE } from './browser.mjs'

after(closeBrowser)

// The references on the cards of a column, by its status.
const cards = (page, status) => page.locator(`.kbp-col.${status} .kbp-card .kbp-ref`).allInnerTexts()

test('the columns, with their cards, and nothing failing', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  assert.deepEqual(await cards(page, 'ready'), ['BR-1'])
  assert.deepEqual(await cards(page, 'in_progress'), ['BR-2'])
  assert.deepEqual(await cards(page, 'review'), ['BR-5'])
  assert.ok((await cards(page, 'proposed')).includes('BR-6'))
  assert.deepEqual(errors, [])
  await close()
})

test('the page opens on the project this browser last showed', async () => {
  const { page, errors, close } = await open('/projects#OT', '.kbp-col')
  await page.goto(SITE + '/projects', { waitUntil: 'load' })
  await page.waitForFunction(() => location.hash === '#OT')
  assert.deepEqual(errors, [])
  await close()
})

test('cards hint at what waits on you, what is yours and what others changed lately', async () => {
  const me = await api('/api/me')
  await api('/api/tasks/BR-5', { assignee: me.id })
  try {
    const { page, errors, close } = await open('/projects#BR', '.kbp-card')
    const card = r => page.locator(`.kbp-card:has(.kbp-ref:text-is("${r}"))`)
    await card('BR-1').locator('.kbp-tag.asking').waitFor()                 // the agent's question waits on its answer
    assert.match(await card('BR-1').getAttribute('class'), /\basking\b/)
    assert.match(await card('BR-5').getAttribute('class'), /\bmine\b/)
    assert.doesNotMatch(await card('BR-2').getAttribute('class'), /\b(mine|asking)\b/)
    // Tinted when others changed them (an agent planned BR-6), not for what you did yourself (BR-2).
    assert.match(await card('BR-6').getAttribute('class'), /\brecent\b/)
    assert.match(await card('BR-6').locator('.kbp-changed-dot').getAttribute('title'), /^Changed by Claude/)
    assert.doesNotMatch(await card('BR-2').getAttribute('class'), /\b(recent|fresh)\b/)
    assert.equal(await card('BR-2').locator('.kbp-changed-dot').count(), 0)
    if (process.env.ZEMI_SHOT) await page.screenshot({ path: process.env.ZEMI_SHOT })
    // The window is chosen, and the tint turned off; both kept on the next visit.
    const within = page.getByLabel('Show what others changed within')
    await within.click()
    await within.selectOption('24')
    await page.getByLabel('Changed by others in').uncheck()
    assert.doesNotMatch(await card('BR-6').getAttribute('class'), /\brecent\b/)
    assert.ok(await within.isDisabled())
    await page.reload()
    await card('BR-1').locator('.kbp-tag.asking').waitFor()
    assert.doesNotMatch(await card('BR-6').getAttribute('class'), /\brecent\b/)
    assert.equal(await within.inputValue(), '24')
    await page.getByLabel('Changed by others in').check()
    assert.match(await card('BR-6').getAttribute('class'), /\brecent\b/)
    assert.deepEqual(errors, [])
    await close()
  } finally {
    await api('/api/tasks/BR-5', { assignee: '' })
  }
})

test('a card opens in the panel, its plan rendered', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  await page.locator('.kbp-card:has(.kbp-ref:text-is("BR-1"))').click()
  await page.waitForSelector('.kbp-panel .kbp-body')
  assert.equal(await page.locator('.kbp-panel .kbp-body mjx-container').count(), 2)            // inline and displayed math
  assert.equal(await page.locator('.kbp-panel .kbp-body li').count(), 2)
  assert.match(page.url(), /#BR-1$/)
  assert.deepEqual(errors, [])
  await close()
})

test('an edited note shows both timestamps and opens its earlier text', async () => {
  const task = await api('/api/tasks', { project: 'BR', title: 'Review the measurements' })
  const url = `/api/tasks/${task.ref}`
  try {
    const posted = await api(url + '/notes', { text: 'Initial reading' })
    const note = posted.activity.at(-1)
    const { page, close } = await open(`/projects#${task.ref}/${note.id}`, `[data-event="${note.id}"]`)
    try {
      const row = page.locator(`[data-event="${note.id}"]`)
      const history = row.getByRole('button', { name: /^edited / })
      assert.equal(await history.count(), 0)
      const updated = await api(`${url}/notes/${note.id}`, { text: 'Corrected reading' })
      const edited = updated.activity.find(e => e.id === note.id)
      await page.reload()
      await history.waitFor()
      assert.equal(await row.locator('.kbp-when').getAttribute('datetime'), note.at)
      assert.equal(await history.locator('time').getAttribute('datetime'), edited.edited_at)
      assert.ok((await history.locator('time').innerText()).trim())
      await history.click()
      await row.getByText('Initial reading', { exact: true }).waitFor()
      assert.equal(await history.getAttribute('aria-expanded'), 'true')
    } finally { await close() }
  } finally { await api(url + '/delete', {}) }
})

test('notes with the same number keep their own history and editor when switching tasks', async () => {
  const { page, close } = await open('/projects#BR-1/901', '[data-event="901"]')
  try {
    const row = page.locator('[data-event="901"]')
    const history = row.getByRole('button', { name: /^edited / })
    await history.click()
    await row.getByText('Earlier reading on BR-1', { exact: true }).waitFor()
    await row.getByRole('button', { name: 'Edit this note' }).click()
    await row.locator('.cm-content').fill('Unpublished draft on BR-1')
    await page.evaluate(() => { location.hash = 'OT-1/901' })
    await row.getByText('Revised reading on OT-1', { exact: true }).waitFor()
    assert.equal(await history.getAttribute('aria-expanded'), 'false')
    assert.equal(await row.locator('.kbp-note-editing').count(), 0)
    await history.click()
    await row.getByText('Earlier reading on OT-1', { exact: true }).waitFor()
    await row.getByRole('button', { name: 'Edit this note' }).click()
    assert.equal(await row.locator('.cm-content').innerText(), 'Revised reading on OT-1')
  } finally { await close() }
})

test('the address opens a task, and switching projects follows', async () => {
  const { page, errors, close } = await open('/projects#BR-2', '.kbp-panel')
  assert.match(await page.locator('.kbp-panel').innerText(), /Scan the reef crest/)
  await page.getByLabel('Project', { exact: true }).selectOption('OT')
  await page.waitForSelector('.kbp-card:has(.kbp-ref:text-is("OT-1"))')
  assert.match(page.url(), /#OT$/)
  assert.equal(await page.locator('.kbp-card:has(.kbp-ref:text-is("BR-1"))').count(), 0)
  assert.deepEqual(errors, [])
  await close()
})

test('dragging a card to another column moves it', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  // Onto the column below its cards: onto a card would make it that card's subtask.
  const column = page.locator('.kbp-col.in_progress')
  const box = await column.boundingBox()
  await page.locator('.kbp-card:has(.kbp-ref:text-is("BR-1"))').dragTo(column, { targetPosition: { x: box.width / 2, y: box.height - 6 } })
  await page.waitForFunction(() => document.querySelector('.kbp-col.in_progress')?.textContent.includes('BR-1'))
  const moved = await api('/api/tasks/BR-1')
  await api('/api/tasks/BR-1', { status: 'ready', parent: '' })                     // as it was
  assert.equal(moved.status, 'in_progress')
  assert.equal(moved.parent, '')
  assert.deepEqual(errors, [])
  await close()
})

test('dragging a card onto a milestone puts it there, and onto "No milestone" takes it out', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  const card = page.locator('.kbp-card:has(.kbp-ref:text-is("BR-5"))')
  await card.dragTo(page.locator('.kbp-milestones .kbp-ms:has-text("First")'))
  await page.waitForFunction(() => [...document.querySelectorAll('.kbp-card')].some(c => c.textContent.includes('BR-5') && c.textContent.includes('First')))
  const put = await api('/api/tasks/BR-5')
  // "No milestone" shows once the drag has begun, so the drag is made by hand.
  await card.hover()
  await page.mouse.down()
  await page.mouse.move(10, 10, { steps: 5 })
  const none = page.locator('.kbp-ms-none')
  await none.waitFor()
  await none.hover()
  await page.mouse.up()
  await page.waitForFunction(() => ![...document.querySelectorAll('.kbp-card')].some(c => c.textContent.includes('BR-5') && c.textContent.includes('First')))
  const out = await api('/api/tasks/BR-5')
  await api('/api/tasks/BR-5', { milestone: '' })                                  // as it was
  assert.equal(put.milestone, 'First')
  assert.equal(put.status, 'review')
  assert.equal(out.milestone, '')
  assert.deepEqual(errors, [])
  await close()
})

test('what waits on you: plans to approve, work to review, questions to answer', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-waiting')
  const chips = await page.locator('.kbp-waiting .kbp-ms').allInnerTexts()
  for (const w of ['to approve', 'to review', 'to answer']) assert.ok(chips.some(c => c.includes(w)), w)
  await page.locator('.kbp-waiting .kbp-ms:has-text("to answer")').click()
  assert.match(await page.locator('.kbp-waiting-list').innerText(), /Which transect first\?/)
  assert.deepEqual(errors, [])
  await close()
})

test('a milestone narrows the board to its tasks', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  await page.locator('.kbp-ms:has-text("First")').first().click()
  await page.waitForFunction(() => !document.body.textContent.includes('Scan the reef crest'))
  assert.deepEqual(await cards(page, 'ready'), ['BR-1'])
  assert.deepEqual(errors, [])
  await close()
})

test('a milestone\'s dates are changed from the board', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  await page.locator('.kbp-ms:has-text("First")').first().click()
  await page.getByRole('button', { name: 'Edit', exact: true }).click()
  await page.getByLabel('Starts').fill('2026-11-20')
  await page.getByLabel('Due').fill('2026-12-15')
  await page.getByRole('button', { name: 'Save' }).click()
  await page.waitForFunction(() => document.querySelector('.kbp-ms.on')?.textContent.includes('2026-11-20 – 2026-12-15'))
  assert.equal(await page.locator('.kbp-ms-edit').count(), 0)
  assert.deepEqual(errors, [])
  await close()
})

test('searching finds a task and opens it', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  await page.locator('input[placeholder^="Search tasks"]').fill('patches')
  await page.locator('.kbts-panel li[role="option"]').first().click()
  await page.waitForSelector('.kbp-panel')
  assert.match(await page.locator('.kbp-panel').innerText(), /Plot the reef patches/)
  assert.deepEqual(errors, [])
  await close()
})

test('the tasks\' search shows that it is running until its answer comes', async () => {
  const held = []
  const prepare = page => page.route(u => new URL(u).pathname.endsWith('/api/tasks/search'), r => { held.push(r) })
  const { page, errors, close } = await open('/projects#BR', '.kbp-card', { prepare })
  const spinner = page.locator('.kbts-spinner')
  await page.locator('input[placeholder^="Search tasks"]').fill('patches')
  await spinner.waitFor({ timeout: 100 })                                  // at once, before the pause in typing ends
  await page.waitForTimeout(400)
  assert.ok(held.length > 0 && await spinner.isVisible())
  await Promise.all(held.splice(0).map(r => r.continue()))
  await page.locator('.kbts-panel li[role="option"]').first().waitFor()
  await spinner.waitFor({ state: 'detached' })
  // Typed on: what the last query found is dimmed until the answer to this one comes.
  await page.locator('input[placeholder^="Search tasks"]').fill('patches reef')
  await page.locator('.kbts-panel.stale').waitFor({ timeout: 100 })
  await page.waitForTimeout(400)
  await Promise.all(held.splice(0).map(r => r.continue()))
  await spinner.waitFor({ state: 'detached' })
  assert.equal(await page.locator('.kbts-panel.stale').count(), 0)
  assert.deepEqual(errors, [])
  await close()
})

test('the review dashboard opens', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-card')
  await page.locator('nav[aria-label="The project\'s views"]').getByRole('button', { name: 'Review' }).click()
  await page.waitForSelector('text=start to done')
  assert.deepEqual(errors, [])
  await close()
})

test("a click to the right of a record's title, or of the Records heading, does nothing", async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-records')
  // The Records section, not the project's files below it, which are drawn alike.
  const records = page.locator('details.kbp-records').filter({ has: page.locator('.kbp-records-head', { hasText: /^Records/ }) })
  if (!(await records.evaluate(d => d.open))) await records.locator('.kbp-records-head .kbp-waiting-label').click()
  const link = records.locator('.kbp-records-list a', { hasText: 'Reef crest review' })
  await link.waitFor()
  const at = await link.boundingBox(), list = await records.locator('.kbp-records-list').boundingBox()
  assert.ok(at.x + at.width < list.x + list.width - 40, 'the link is as wide as its title')
  const before = page.url()
  await page.mouse.click(list.x + list.width - 10, at.y + at.height / 2)
  const head = await records.locator('.kbp-records-head').boundingBox()
  await page.mouse.click(list.x + list.width - 10, head.y + head.height / 2)
  await page.waitForTimeout(300)
  assert.equal(page.url(), before)
  assert.equal(await records.evaluate(d => d.open), true)
  assert.deepEqual(errors, [])
  await close()
})

test('a question waiting on you opens ready for your reply, and the answer goes under it', async () => {
  const { page, errors, close } = await open('/projects#BR', '.kbp-waiting')
  await page.locator('.kbp-waiting .kbp-ms:has-text("to answer")').click()
  await page.locator('.kbp-waiting-list li:has-text("Which transect first?") .kbp-reflink').click()
  await page.waitForSelector('.kbp-replying')
  assert.match(await page.locator('.kbp-replying').innerText(), /Replying to Claude for Rowan's question/)
  await page.locator('.kbp-comment .cm-content').click()
  await page.keyboard.type('Start at the crest.')
  await page.getByRole('button', { name: 'Answer', exact: true }).click()
  const answer = page.locator('.kbp-activity li.reply.comment', { hasText: 'Start at the crest.' })
  await answer.waitFor()
  assert.match(await answer.innerText(), /answer/)
  assert.match(await page.locator('.kbp-activity li.question', { hasText: 'Which transect first?' }).innerText(), /answered/)
  // A question asked of the agents waits for them, and a comment that is not a reply answers nothing.
  await page.locator('.kbp-comment .cm-content').click()
  await page.keyboard.type('Which tide table?')
  await page.locator('.kbp-ask-to').selectOption('agents')
  await page.getByRole('button', { name: 'Ask', exact: true }).click()
  const asked = page.locator('.kbp-activity li.question', { hasText: 'Which tide table?' })
  await asked.waitFor()
  assert.match(await asked.innerText(), /asked the agents[\s\S]*for the agents/)
  const t = await api('/api/tasks/BR-1')
  const q = t.activity.find(e => e.text === 'Which tide table?')
  assert.deepEqual([q.to_whom, q.state], ['agents', 'open'])
  assert.deepEqual(errors, [])
  await close()
})

test('a column sorts by priority, ASAP first, and stays so on the next visit', async () => {
  const made = []
  for (const [title, priority] of [['Low one', 3], ['ASAP one', 0], ['High one', 1]])
    made.push((await api('/api/tasks', { project: 'OT', title, priority, status: 'ready' })).ref)
  const [low, asap, high] = made
  try {
    const { page, errors, close } = await open('/projects#OT', '.kbp-card')
    await page.waitForSelector(`.kbp-card:has(.kbp-ref:text-is("${high}"))`)
    assert.deepEqual(await cards(page, 'ready'), ['OT-1', low, asap, high])
    await page.getByLabel('Sort each column').selectOption('priority')
    assert.deepEqual(await cards(page, 'ready'), [asap, high, 'OT-1', low])
    await page.reload()
    await page.waitForSelector(`.kbp-card:has(.kbp-ref:text-is("${high}"))`)
    assert.deepEqual(await cards(page, 'ready'), [asap, high, 'OT-1', low])
    await page.getByLabel('Sort each column').selectOption('manual')
    assert.deepEqual(await cards(page, 'ready'), ['OT-1', low, asap, high])
    assert.deepEqual(errors, [])
    await close()
  } finally {
    for (const r of made) await api(`/api/tasks/${r}/delete`, {})
  }
})
