import { Plugin } from "@opencode/plugin";

// #region ACP 模式下禁用内层工具，改用外层宿主工具

// OpenCode 的 `acp` 入口在启动服务前设置 process.env.OPENCODE_CLIENT = "acp"，
// 其他客户端为各自的名字，因此可用它区分是否运行在 ACP 模式下。
const ACP_CLIENT = "acp";

interface Guard {
  /** 内层原生工具名（不带命名空间）。 */
  inner: RegExp;
  /** 外层等价工具名的匹配模式，仅用于报错时列出可用工具。 */
  outer: RegExp;
  /** 报错文案中的类别名。 */
  label: string;
}

// ACP 会话由外层宿主驱动：子代理与网页访问都应交给外层统一管理，
// 内层再执行会形成两套互不可见的资源（代理树、网络出口）。
const GUARDS: readonly Guard[] = [
  {
    inner: /^subagent(_fork)?$/,
    outer: /(^|[_-])subagent(_fork)?$/i,
    label: "子代理",
  },
  {
    inner: /^web_?(fetch|search)$/i,
    outer: /(^|[_-])web_?(fetch|search)$/i,
    label: "网页访问",
  },
];

const isAcp = (env: NodeJS.ProcessEnv = process.env): boolean =>
  env.OPENCODE_CLIENT === ACP_CLIENT;

// 外层工具可能在插件加载后（MCP 异步连接）才出现，因此只做纯匹配，由调用方决定时机。
// 先排除内层工具名本身。
const findOuterTools = (guard: Guard, ids: readonly string[]): string[] =>
  ids.filter((id) => !guard.inner.test(id) && guard.outer.test(id));

const buildDisabledMessage = (
  guard: Guard,
  outerTools: readonly string[]
): string =>
  outerTools.length > 0
    ? `[acp-subagent-guard] ACP 环境中内层${guard.label}工具已禁用。请改用外层宿主提供的工具：${outerTools.join(", ")}。`
    : `[acp-subagent-guard] ACP 环境中内层${guard.label}工具已禁用，且未发现外层宿主的等价工具。请停止当前任务并询问用户如何处理。`;

// #endregion

// #region 禁止后台任务

// 已知会在后台执行、并在完成后向会话投递唤醒消息的内层工具。
// 只按确切的工具名拦截，不假设外层宿主工具的命名；后续发现遗漏再补充。
const BACKGROUND_TOOLS: readonly { tool: string; field: string }[] = [
  { tool: "shell", field: "background" },
];

// 天然后台执行的图像生成工具：调用返回后仍在后台跑，完成才通知会话。
const IMAGE_TOOLS: ReadonlySet<string> = new Set([
  "experimental_image_generate",
  "generate_image",
]);

const buildBackgroundMessage = (tool: string, field: string): string =>
  `[acp-subagent-guard] ACP 模式下不允许后台执行（${tool} 的 ${field}）：后台完成通知无法唤醒 ACP 外层会话。请改为前台执行；确需后台任务时改用外层宿主提供的工具。`;

const buildImageMessage = (tool: string): string =>
  `[acp-subagent-guard] ACP 模式下图像生成工具（${tool}）已禁用：它在后台完成后才通知会话，ACP 外层会话无法被唤醒。请改用外层宿主的图像工具；若外层未提供，请停下来询问用户。`;

// #endregion

export default Plugin.define({
  id: "acp-subagent-guard",
  async setup(ctx) {
    // 非 ACP 环境保持原生工具行为。
    if (!isAcp()) return;

    // 把受保护的原生工具替换成同名的报错桩：能力被禁用，但模型调用时能收到明确的替代指引。
    await ctx.tool.transform((editor) => {
      for (const guard of GUARDS) {
        const innerTools = editor.list().filter((tool) => guard.inner.test(tool.id));

        for (const inner of innerTools) {
          const { id, name, description, input, options } = inner;
          editor.remove(id);
          editor.add({
            name,
            description: `${description}\n\n[acp-subagent-guard] ACP 模式下内层${guard.label}工具已禁用：请改用外层宿主的工具；若外层未提供，请停下来询问用户。`,
            input,
            options,
            async execute() {
              const ids = (await ctx.tool.list()).map((tool) => tool.id);
              throw new Error(buildDisabledMessage(guard, findOuterTools(guard, ids)));
            },
          });
        }
      }
    });

    // 后台任务的唤醒消息无法送达 ACP 外层，在调用前拒绝已知的后台工具。
    await ctx.tool.hook("execute.before", (event) => {
      if (IMAGE_TOOLS.has(event.tool)) {
        throw new Error(buildImageMessage(event.tool));
      }

      const input = event.input;
      if (!input || typeof input !== "object") return;

      for (const { tool, field } of BACKGROUND_TOOLS) {
        if (event.tool !== tool) continue;
        if ((input as Record<string, unknown>)[field] === true) {
          throw new Error(buildBackgroundMessage(tool, field));
        }
      }
    });
  },
});
