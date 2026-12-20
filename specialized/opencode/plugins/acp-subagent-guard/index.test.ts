import assert from "node:assert/strict"
import test from "node:test"
import type { Plugin } from "@opencode/plugin"
import plugin from "./index.ts"

// 记录工具注册表的最小编辑器/上下文替身，只覆盖插件实际使用的接口
const createCtx = (toolIds: readonly string[]) => {
  const tools = new Map<string, Record<string, unknown>>(
    toolIds.map((id) => [id, { id, name: id, description: "", input: { type: "object" } }]),
  )

  const editor = {
    list: () => [...tools.values()],
    get: (id: string) => tools.get(id),
    namespace: () => {},
    add: (tool: Record<string, unknown>) => {
      tools.set(String(tool.name), { ...tool, id: String(tool.name) })
    },
    update: () => {},
    remove: (id: string) => {
      tools.delete(id)
    },
  }

  const ctx = {
    tool: {
      transform: async (callback: (value: typeof editor) => void) => {
        callback(editor)
      },
      list: async () => [...tools.values()],
    },
  } as unknown as Plugin.Context

  return { ctx, tools }
}

const withClient = async (client: string | undefined, run: () => Promise<void>) => {
  const previous = process.env.OPENCODE_CLIENT
  if (client === undefined) delete process.env.OPENCODE_CLIENT
  else process.env.OPENCODE_CLIENT = client
  try {
    await run()
  } finally {
    if (previous === undefined) delete process.env.OPENCODE_CLIENT
    else process.env.OPENCODE_CLIENT = previous
  }
}

const callSubagent = async (tools: Map<string, Record<string, unknown>>) => {
  const stub = tools.get("subagent") as { execute: () => Promise<unknown> }
  await stub.execute()
}

test("非 ACP 环境不修改工具", async () => {
  await withClient(undefined, async () => {
    const { ctx, tools } = createCtx(["subagent", "read"])
    await plugin.setup(ctx)
    assert.equal(tools.has("subagent"), true)
    assert.equal("execute" in tools.get("subagent")!, false)
  })
})

test("ACP 环境替换内层子代理，并指向外层子代理工具", async () => {
  await withClient("acp", async () => {
    const { ctx, tools } = createCtx([
      "subagent",
      "dshteam_demo_subagent",
      "dshteam_demo_subagent_fork",
      "read",
    ])
    await plugin.setup(ctx)

    assert.equal(tools.has("subagent"), true)
    await assert.rejects(callSubagent(tools), (error: Error) => {
      assert.match(error.message, /dshteam_demo_subagent/)
      assert.match(error.message, /dshteam_demo_subagent_fork/)
      return true
    })
  })
})

test("ACP 环境且外层未提供子代理时，提示停下来询问用户", async () => {
  await withClient("acp", async () => {
    const { ctx, tools } = createCtx(["subagent", "read"])
    await plugin.setup(ctx)

    await assert.rejects(callSubagent(tools), (error: Error) => {
      assert.match(error.message, /询问用户/)
      return true
    })
  })
})
