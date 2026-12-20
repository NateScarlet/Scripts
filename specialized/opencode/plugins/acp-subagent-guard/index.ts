import { Plugin } from "@opencode/plugin";

// #region 常量与纯函数

// OpenCode 的 `acp` 入口在启动服务前设置 process.env.OPENCODE_CLIENT = "acp"，
// 其他客户端（tui/cli 等）为各自的名字，因此可用它区分是否运行在 ACP 模式下。
const ACP_CLIENT = "acp";

// 内层子代理工具名：不带命名空间的原生工具（subagent、subagent_fork）。
// MCP 注入的工具带命名空间前缀（如 dshteam_xxx_subagent），不会命中此正则。
const INNER_SUBAGENT_RE = /^subagent(_fork)?$/;

// 外层宿主的子代理工具：命名空间化的工具，如 dshteam_xxx_subagent、dshteam_xxx_subagent_fork。
// 末尾锚定，避免把 list_subagent_models 之类仅名字相关的工具当成子代理。
const OUTER_SUBAGENT_RE = /(^|[_-])subagent(_fork)?$/i;

export const isAcp = (env: NodeJS.ProcessEnv = process.env): boolean =>
  env.OPENCODE_CLIENT === ACP_CLIENT;

export const findOuterSubagentTools = (ids: readonly string[]): string[] =>
  ids.filter((id) => !INNER_SUBAGENT_RE.test(id) && OUTER_SUBAGENT_RE.test(id));

export const buildSubagentDisabledMessage = (
  outerTools: readonly string[]
): string =>
  outerTools.length > 0
    ? `[acp-subagent-guard] 内层子代理工具在 ACP 环境中已禁用。请改用外层宿主提供的子代理工具：${outerTools.join(", ")}。`
    : "[acp-subagent-guard] 内层子代理工具在 ACP 环境中已禁用，且外层宿主未提供子代理工具。请停止当前任务并询问用户如何处理。";

// #endregion

export default Plugin.define({
  id: "acp-subagent-guard",
  async setup(ctx) {
    // 非 ACP 环境保持原生子代理行为。
    if (!isAcp()) return;

    // 把原生子代理工具替换成同名的报错桩：能力被禁用，但模型调用时能收到明确的替代指引。
    // 外层工具可能在插件加载后（MCP 异步连接）才出现，因此桩在执行时实时查询工具列表。
    await ctx.tool.transform((editor) => {
      const innerTools = editor.list().filter((tool) =>
        INNER_SUBAGENT_RE.test(tool.id)
      );

      for (const inner of innerTools) {
        const { id, name, description, input, options } = inner;
        editor.remove(id);
        editor.add({
          name,
          description: `${description}\n\n[acp-subagent-guard] ACP 模式下内层子代理已禁用：请改用外层宿主的子代理工具；若外层未提供，请停下来询问用户。`,
          input,
          options,
          async execute() {
            const ids = (await ctx.tool.list()).map((tool) => tool.id);
            throw new Error(buildSubagentDisabledMessage(findOuterSubagentTools(ids)));
          },
        });
      }
    });
  },
});
