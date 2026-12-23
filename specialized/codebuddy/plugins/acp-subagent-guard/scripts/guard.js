"use strict";

// #region ACP 模式判定

const ACP_ENV = "CODEBUDDY_ACP_GUARD";

// 由外层宿主显式开启；未设置或为其他值时保持 CodeBuddy 原生行为。
const isAcp = (env = process.env) =>
  env[ACP_ENV] === "1" || env[ACP_ENV] === "true";

// #endregion

// #region 内层工具禁用

// ACP 会话由外层宿主驱动：子代理与网页访问都应交给外层统一管理，
// 内层再执行会形成两套互不可见的资源（代理树、网络出口）。
// outer 为静态已知的外层宿主工具模式，插件 hook 无法枚举当前会话的实时工具列表。
const GUARDS = [
  {
    inner: /^Agent$/,
    label: "子代理",
    outer: ["mcp__dshteam_*__*subagent", "mcp__dshteam_*__*subagent_fork"],
  },
  {
    inner: /^WebFetch$|^WebSearch$/,
    label: "网页访问",
    outer: ["mcp__dshteam_*__*web_fetch", "mcp__dshteam_*__*web_search"],
  },
];

const buildDisabledMessage = (guard) =>
  `[acp-subagent-guard] ACP 环境中内层${guard.label}工具已禁用。请改用外层宿主提供的工具：${guard.outer.join(", ")}（具体名称以当前会话可用工具为准）；若外层未提供，请停下来询问用户。`;

// #endregion

// #region 后台与图像生成工具

// 已知会在后台执行、并在完成后向会话投递唤醒消息的内层工具。
// 只按确切的工具名拦截，不假设外层宿主工具的命名；后续发现遗漏再补充。
const BACKGROUND_TOOLS = [
  { tool: "Bash", field: "run_in_background" },
  { tool: "PowerShell", field: "run_in_background" },
];

// 天然后台执行的图像生成工具：调用返回后仍在后台跑，完成才通知会话。
const IMAGE_TOOLS = new Set([
  "ImageGen",
  "experimental_image_generate",
  "generate_image",
]);

const buildBackgroundMessage = (tool, field) =>
  `[acp-subagent-guard] ACP 模式下不允许后台执行（${tool} 的 ${field}）：后台完成通知无法唤醒 ACP 外层会话。请改为前台执行；确需后台任务时改用外层宿主提供的工具，若外层未提供请停下来询问用户。`;

const buildImageMessage = (tool) =>
  `[acp-subagent-guard] ACP 模式下图像生成工具（${tool}）已禁用：它在后台完成后才通知会话，ACP 外层会话无法被唤醒。请改用外层宿主的图像工具；若外层未提供，请停下来询问用户。`;

// #endregion

// #region PreToolUse 判定

const deny = (reason) => ({
  hookSpecificOutput: {
    hookEventName: "PreToolUse",
    permissionDecision: "deny",
    permissionDecisionReason: reason,
  },
});

const evaluatePreToolUse = (event, env = process.env) => {
  if (!isAcp(env)) return null;
  const tool = event?.tool_name;
  if (typeof tool !== "string") return null;

  for (const guard of GUARDS) {
    if (guard.inner.test(tool)) return deny(buildDisabledMessage(guard));
  }

  if (IMAGE_TOOLS.has(tool)) return deny(buildImageMessage(tool));

  const input = event.tool_input;
  if (input && typeof input === "object") {
    for (const { tool: backgroundTool, field } of BACKGROUND_TOOLS) {
      if (tool === backgroundTool && input[field] === true) {
        return deny(buildBackgroundMessage(backgroundTool, field));
      }
    }
  }

  return null;
};

// #endregion

// Windows 上 hook 命令的 ${CODEBUDDY_PLUGIN_ROOT} 会被展开成 MSYS 路径（/c/...），
// 而实际执行 shell 可能是 PowerShell，因此由 hook 命令读取环境变量并归一化盘符后加载本文件。
const runCli = () => {
  let raw = "";
  process.stdin.setEncoding("utf8");
  process.stdin.on("data", (chunk) => {
    raw += chunk;
  });
  process.stdin.on("end", () => {
    const decision = evaluatePreToolUse(JSON.parse(raw));
    if (decision) process.stdout.write(JSON.stringify(decision));
  });
};

module.exports = {
  isAcp,
  evaluatePreToolUse,
  runCli,
  GUARDS,
  BACKGROUND_TOOLS,
  IMAGE_TOOLS,
};

if (require.main === module) runCli();
