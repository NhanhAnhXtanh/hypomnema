import { expect, test, type Page } from "@playwright/test"

import { shot } from "./shot.js"

// Mobile chat composer layout and running-turn visibility with the software keyboard open (issue #2264).

const chat = {
  id: "cht_1",
  title: "composer mobile",
  bot: "bot_builder",
  provider: "claude-subscription",
  model: "claude-opus-5-5",
  effort: "",
  working: true,
  coordinator: true,
  context_usage: {
    context_window: 200000,
    reserve_tokens: 16384,
    tokens: 42000,
    percent: 21,
  },
  created_at: "2026-12-07T09:00:00Z",
  updated_at: "2026-12-07T09:00:00Z",
}

const builder = {
  id: "bot_builder",
  main: true,
  name: "builder",
  provider: "claude-subscription",
  model: "claude-opus-5-5",
  effort: "",
  instructions: "",
  memory: "",
  memory_limit: 2200,
  skills: [],
  skills_off: [],
  tools: [],
  tools_off: [],
  connections: { limited: false, names: [] },
  workers: { limited: false, names: [] },
  scopes: {},
  tool_display: "on",
  guaranteed_dispatches: 4,
  created_at: "2026-12-07T09:00:00Z",
  updated_at: "2026-12-07T09:00:00Z",
}

const models = [
  { provider: "claude-subscription", name: "claude-opus-5-5", kind: "claude_subscription" },
]

const gatewayModels = [
  {
    name: "claude-subscription/claude-opus-5-5",
    targets: [{ provider: "anthropic", upstream_model: "claude-opus-5-5" }],
    updated_at: "2026-12-07T09:00:00Z",
    attributes: {
      context_window: { source: "unknown" },
      max_output: { source: "unknown" },
      input: { source: "unknown" },
      reasoning: { value: true, source: "models_dev" },
      efforts: { value: ["low", "medium", "high", "max"], source: "models_dev" },
    },
  },
]

const messages = Array.from({ length: 12 }, (_, i) => ({
  seq: i + 1,
  chat_id: chat.id,
  role: i % 2 === 0 ? "owner" : "coordinator",
  text:
    i % 2 === 0
      ? `Check step ${i + 1} on the mobile chat layout.`
      : `Investigating step ${i + 1} and verifying how the composer behaves on a narrow screen.`,
  created_at: "2026-12-07T09:00:00Z",
}))

type Stream = { push: (text: string) => void; end: () => void }
type PageGlobal = typeof globalThis & { streams?: Stream[] }

const sseState = (working: boolean) => `event: state\ndata: ${JSON.stringify({ working })}\n\n`

async function setupServer(page: Page) {
  await page.addInitScript(() => {
    const g = globalThis as unknown as PageGlobal
    const streams: Stream[] = []
    g.streams = streams
    const real = g.fetch.bind(globalThis)
    g.fetch = (input, init) => {
      const url = input instanceof Request ? input.url : String(input)
      if (!/\/chats\/[^/]+\/stream/.test(url)) return real(input, init)
      const encoder = new TextEncoder()
      let writer: ReadableStreamDefaultController<Uint8Array> | undefined
      const body = new ReadableStream<Uint8Array>({ start: (c) => void (writer = c) })
      streams.push({
        push: (text) => writer?.enqueue(encoder.encode(text)),
        end: () => writer?.close(),
      })
      return Promise.resolve(
        new Response(body, { status: 200, headers: { "Content-Type": "text/event-stream" } }),
      )
    }
  })

  await page.route("**/api/v1/**", async (route) => {
    const url = new URL(route.request().url())
    const path = url.pathname.replace("/api/v1", "")
    const json = (body: unknown, status = 200) =>
      route.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) })

    if (path === "/me") return json({ id: "usr_1", name: "admin", kind: "owner" })
    if (path === "/me/preferences") return json({})
    if (path === "/events/stream") {
      return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" })
    }
    if (path === "/bots") return json({ data: [builder] })
    if (path === "/models") return json({ data: models })
    if (path === "/gateway/models") return json({ data: gatewayModels })
    if (path === "/skills") return json({ data: [] })
    if (path === "/routines") return json({ data: [] })
    if (path === "/chats") return json({ data: [chat] })
    if (path === `/chats/${chat.id}`) return json(chat)
    if (path === `/chats/${chat.id}/messages`) {
      return json({ data: messages, next_after: messages.length, has_more: false })
    }
    if (path === `/chats/${chat.id}/queue`) return json({ data: [] })
    if (path === `/chats/${chat.id}/runs`) return json({ data: [] })
    if (path === `/chats/${chat.id}/questions`) return json({ data: [] })
    if (path === `/chats/${chat.id}/approvals`) return json({ data: [] })
    if (path === `/chats/${chat.id}/connection-requests`) return json({ data: [] })
    if (path === `/chats/${chat.id}/setup-changes`) return json({ data: [] })
    if (path === "/approvals") return json({ data: [] })
    if (path === "/connection-requests") return json({ data: [] })
    if (path === "/questions") return json({ data: [] })
    if (path === "/runs") return json({ data: [] })
    if (path === "/tasks") return json({ data: [], runs: [], after: 0 })
    if (path === "/inbox") return json({ data: [], unread_count: 0 })
    if (path === "/notifications/status") return json({ configured: false })

    return json({ code: "not_found", message: "not found" }, 404)
  })
}

async function openWorkingChat(page: Page) {
  await page.goto(`/chats/${chat.id}`)
  await expect(page.getByRole("textbox", { name: "Message" })).toBeVisible()
  await page.waitForFunction(() => Boolean((globalThis as unknown as PageGlobal).streams?.length))
  await page.evaluate((frame) => {
    const g = globalThis as unknown as PageGlobal
    g.streams?.at(-1)?.push(frame)
  }, sseState(true))
  await expect(page.getByRole("button", { name: "Stop" })).toBeVisible()
  await expect(page.getByText("Working", { exact: true })).toBeVisible()
  await expect(page.getByRole("combobox", { name: /Model:/ })).toBeVisible()
  await expect(page.getByRole("button", { name: /Effort:/ })).toBeVisible()
}

async function assertFooterControlsDoNotOverlap(page: Page) {
  const form = page.locator("form").filter({ has: page.getByRole("textbox", { name: "Message" }) })
  const formBox = await form.boundingBox()
  expect(formBox).not.toBeNull()

  const controls = [
    page.getByRole("button", { name: "Attach files" }),
    page.getByRole("button", { name: "Add secret to Vault" }),
    page.getByRole("button", { name: /Context:/ }),
    page.getByRole("combobox", { name: /Model:/ }),
    page.getByRole("button", { name: /Effort:/ }),
    page.getByRole("button", { name: "Stop" }),
  ]

  const boxes = []
  for (const control of controls) {
    await expect(control).toBeVisible()
    const box = await control.boundingBox()
    expect(box).not.toBeNull()
    boxes.push(box!)
  }

  for (const box of boxes) {
    expect(box.x).toBeGreaterThanOrEqual(formBox!.x - 1)
    expect(box.x + box.width).toBeLessThanOrEqual(formBox!.x + formBox!.width + 1)
  }

  for (let i = 0; i < boxes.length - 1; i++) {
    const left = boxes[i]!
    const right = boxes[i + 1]!
    expect(
      left.x + left.width,
      `footer control ${i} right (${left.x + left.width}) overlaps control ${i + 1} left (${right.x})`,
    ).toBeLessThanOrEqual(right.x + 0.5)
  }
}

async function assertWorkingStatusVisibleAboveComposer(page: Page) {
  const working = page.getByText("Working", { exact: true })
  const form = page.locator("form").filter({ has: page.getByRole("textbox", { name: "Message" }) })
  const scroll = page.locator('[role="log"]')

  const workingBox = await working.boundingBox()
  const formBox = await form.boundingBox()
  const scrollBox = await scroll.boundingBox()

  expect(workingBox).not.toBeNull()
  expect(formBox).not.toBeNull()
  expect(scrollBox).not.toBeNull()

  expect(workingBox!.y).toBeGreaterThanOrEqual(scrollBox!.y)
  expect(workingBox!.y + workingBox!.height).toBeLessThanOrEqual(
    scrollBox!.y + scrollBox!.height + 1,
  )
  expect(workingBox!.y + workingBox!.height).toBeLessThanOrEqual(formBox!.y + 1)
}

test("composer fits 390px and 360px phone viewports with keyboard open and keeps working status visible", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "phone", "phone viewport scenario")
  await setupServer(page)

  // iPhone 14/15/16 portrait width (390x844).
  await page.setViewportSize({ width: 390, height: 844 })
  await openWorkingChat(page)

  // Focus the composer and simulate the software keyboard opening (~340px tall).
  await page.getByRole("textbox", { name: "Message" }).click()
  await page.setViewportSize({ width: 390, height: 504 })
  await page.waitForTimeout(100)

  await shot(page, "composer-390-keyboard")
  await assertFooterControlsDoNotOverlap(page)
  await assertWorkingStatusVisibleAboveComposer(page)

  // Narrower Android phone portrait width (360px) with keyboard open.
  await page.setViewportSize({ width: 360, height: 440 })
  await page.waitForTimeout(100)

  await shot(page, "composer-360-keyboard")
  await assertFooterControlsDoNotOverlap(page)
  await assertWorkingStatusVisibleAboveComposer(page)

  // Simulate iOS Safari software keyboard: window.innerHeight stays full height while
  // visualViewport.height shrinks by >150px. Bottom padding must drop safe-area clearance.
  await page.setViewportSize({ width: 390, height: 844 })
  await page.waitForTimeout(50)
  const composerDock = page.locator("[data-composer-dock]")
  await expect(composerDock).toBeVisible()
  const closedPadding = await composerDock.evaluate((el) => {
    const view = el.ownerDocument.defaultView
    return view ? Number.parseFloat(view.getComputedStyle(el).paddingBottom) : 0
  })
  expect(closedPadding).toBeGreaterThanOrEqual(15)

  await page.evaluate(() => {
    const g = globalThis as unknown as {
      visualViewport?: EventTarget & { height: number }
    }
    const vv = g.visualViewport
    if (!vv) return
    Object.defineProperty(vv, "height", { configurable: true, get: () => 500 })
    vv.dispatchEvent(new Event("resize"))
  })
  await expect(composerDock).toHaveAttribute("data-keyboard-open", "true")
  const openPadding = await composerDock.evaluate((el) => {
    const view = el.ownerDocument.defaultView
    return view ? Number.parseFloat(view.getComputedStyle(el).paddingBottom) : 0
  })
  expect(openPadding).toBeLessThanOrEqual(8)
})

test("desktop composer keeps full model and effort labels without overlap", async ({
  page,
}, testInfo) => {
  test.skip(testInfo.project.name !== "desktop", "desktop viewport scenario")
  await setupServer(page)

  await openWorkingChat(page)
  await expect(page.getByRole("button", { name: /Effort:/ })).toContainText("Default")
  await shot(page, "composer-desktop")
  await assertFooterControlsDoNotOverlap(page)
  await assertWorkingStatusVisibleAboveComposer(page)
})
