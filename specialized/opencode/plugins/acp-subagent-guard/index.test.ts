import assert from "node:assert/strict";
import test from "node:test";
import type { Plugin } from "@opencode/plugin";
import plugin from "./index.ts";

// 记录工具注册表的最小编辑器/上下文替身，只覆盖插件实际使用的接口
const createCtx = (toolIds: readonly string[]) => {
  const tools = new Map<string, Record<string, unknown>>(
    toolIds.map((id) => [
      id,
      { id, name: id, description: "", input: { type: "object" } },
    ])
  );
  const hooks = new Map<string, (event: Record<string, unknown>) => void>();

  const editor = {
    list: () => [...tools.values()],
    get: (id: string) => tools.get(id),
    namespace: () => {},
    add: (tool: Record<string, unknown>) => {
      tools.set(String(tool.name), { ...tool, id: String(tool.name) });
    },
    update: () => {},
    remove: (id: string) => {
      tools.delete(id);
    },
  };

  const ctx = {
    tool: {
      transform: async (callback: (value: typeof editor) => void) => {
        callback(editor);
      },
      list: async () => [...tools.values()],
      hook: async (
        name: string,
        callback: (event: Record<string, unknown>) => void
      ) => {
        hooks.set(name, callback);
        return { dispose: async () => {} };
      },
    },
  } as unknown as Plugin.Context;

  return { ctx, tools, hooks };
};

const withClient = async (
  client: string | undefined,
  run: () => Promise<void>
) => {
  const previous = process.env.OPENCODE_CLIENT;
  if (client === undefined) delete process.env.OPENCODE_CLIENT;
  else process.env.OPENCODE_CLIENT = client;
  try {
    await run();
  } finally {
    if (previous === undefined) delete process.env.OPENCODE_CLIENT;
    else process.env.OPENCODE_CLIENT = previous;
  }
};

const callTool = async (
  tools: Map<string, Record<string, unknown>>,
  id: string
) => {
  const stub = tools.get(id) as { execute: () => Promise<unknown> };
  await stub.execute();
};

const callHook = (
  hooks: Map<string, (event: Record<string, unknown>) => void>,
  event: Record<string, unknown>
) => {
  const hook = hooks.get("execute.before");
  assert.ok(hook, "execute.before 钩子应已注册");
  hook(event);
};

test("非 ACP 环境不修改工具", async () => {
  await withClient(undefined, async () => {
    const { ctx, tools, hooks } = createCtx(["subagent", "webfetch", "websearch"]);
    await plugin.setup(ctx);
    for (const id of ["subagent", "webfetch", "websearch"]) {
      assert.equal(tools.has(id), true);
      assert.equal("execute" in tools.get(id)!, false);
    }
    assert.equal(hooks.size, 0);
  });
});

test("ACP 环境替换内层子代理，并指向外层子代理工具", async () => {
  await withClient("acp", async () => {
    const { ctx, tools } = createCtx([
      "subagent",
      "dshteam_demo_subagent",
      "dshteam_demo_subagent_fork",
    ]);
    await plugin.setup(ctx);

    await assert.rejects(callTool(tools, "subagent"), (error: Error) => {
      assert.match(error.message, /dshteam_demo_subagent/);
      assert.match(error.message, /dshteam_demo_subagent_fork/);
      return true;
    });
  });
});

test("ACP 环境替换内层网页工具，并分别指向外层等价工具", async () => {
  await withClient("acp", async () => {
    const { ctx, tools } = createCtx([
      "webfetch",
      "websearch",
      "dshteam_demo_web_fetch",
      "dshteam_demo_web_search",
      "read",
    ]);
    await plugin.setup(ctx);

    await assert.rejects(callTool(tools, "webfetch"), (error: Error) => {
      assert.match(error.message, /dshteam_demo_web_fetch/);
      return true;
    });
    await assert.rejects(callTool(tools, "websearch"), (error: Error) => {
      assert.match(error.message, /dshteam_demo_web_search/);
      return true;
    });
  });
});

test("ACP 环境且外层未提供等价工具时，提示停下来询问用户", async () => {
  await withClient("acp", async () => {
    const { ctx, tools } = createCtx(["subagent", "webfetch", "websearch"]);
    await plugin.setup(ctx);

    for (const id of ["subagent", "webfetch", "websearch"]) {
      await assert.rejects(callTool(tools, id), (error: Error) => {
        assert.match(error.message, /询问用户/);
        return true;
      });
    }
  });
});

test("ACP 环境拒绝已知的后台工具", async () => {
  await withClient("acp", async () => {
    const { ctx, hooks } = createCtx([]);
    await plugin.setup(ctx);

    assert.throws(
      () =>
        callHook(hooks, {
          tool: "shell",
          input: { command: "dev server", background: true },
        }),
      /不允许后台执行/
    );
    assert.doesNotThrow(() =>
      callHook(hooks, { tool: "shell", input: { command: "echo hi" } })
    );

    // 未知工具不拦截：外层 MCP 工具（如 pwsh）的后台任务由外层宿主管理
    assert.doesNotThrow(() =>
      callHook(hooks, {
        tool: "dshteam_demo_pwsh",
        input: { command: "echo hi", run_in_background: true },
      })
    );
  });
});

test("ACP 环境拒绝已知的图像生成工具", async () => {
  await withClient("acp", async () => {
    const { ctx, hooks } = createCtx([]);
    await plugin.setup(ctx);

    for (const tool of ["experimental_image_generate", "generate_image"]) {
      assert.throws(
        () => callHook(hooks, { tool, input: { prompt: "x" } }),
        /图像生成/
      );
    }

    // 未列入已知名单的工具放行
    assert.doesNotThrow(() =>
      callHook(hooks, { tool: "dshteam_demo_image_generate", input: { prompt: "x" } })
    );
  });
});
