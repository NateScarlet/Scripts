import { Plugin } from "@opencode/plugin";

// #region ACP 模式下禁用内层工具，改用外层宿主工具

// OpenCode 的 `acp` 入口在启动服务前设置 process.env.OPENCODE_CLIENT = "acp"，
// 其他客户端为各自的名字，因此可用它区分是否运行在 ACP 模式下。
const ACP_CLIENT = "acp";

interface Guard {
  /** 内层原生工具名（不带命名空间）。 */
  inner: RegExp;
  /** 外层宿主提供的等价工具名（通常带 MCP 命名空间前缀）。 */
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

// 外层工具带命名空间前缀（如 dshteam_xxx_web_search），先排除内层工具名本身。
// 外层工具可能在插件加载后（MCP 异步连接）才出现，因此只做纯匹配，由调用方决定时机。
const findOuterTools = (
  guard: Guard,
  ids: readonly string[]
): string[] =>
  ids.filter((id) => !guard.inner.test(id) && guard.outer.test(id));

const buildDisabledMessage = (
  guard: Guard,
  outerTools: readonly string[]
): string =>
  outerTools.length > 0
    ? `[acp-subagent-guard] ACP 环境中内层${guard.label}工具已禁用。请改用外层宿主提供的工具：${outerTools.join(", ")}。`
    : `[acp-subagent-guard] ACP 环境中内层${guard.label}工具已禁用，且外层宿主未提供等价工具。请停止当前任务并询问用户如何处理。`;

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
  },
});
