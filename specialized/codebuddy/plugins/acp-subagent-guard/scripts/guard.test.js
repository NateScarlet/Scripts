const assert = require("node:assert/strict");
const test = require("node:test");
const { spawnSync } = require("node:child_process");
const path = require("node:path");

const {
  isAcp,
  evaluatePreToolUse,
  GUARDS,
  BACKGROUND_TOOLS,
  IMAGE_TOOLS,
} = require("./guard.js");

// #region 辅助函数

const ACP_ENV = { CODEBUDDY_ACP_GUARD: "1" };

const denyReason = (toolName, toolInput = {}, env = ACP_ENV) => {
  const result = evaluatePreToolUse({ tool_name: toolName, tool_input: toolInput }, env);
  assert.equal(result?.hookSpecificOutput?.permissionDecision, "deny");
  return result.hookSpecificOutput.permissionDecisionReason;
};

const runCli = (payload, env = ACP_ENV) =>
  spawnSync(process.execPath, [path.join(__dirname, "guard.js")], {
    input: JSON.stringify(payload),
    env: { ...process.env, ...env },
    encoding: "utf8",
  });

// #endregion

test("非 ACP 环境（未设置开关或值为 0）放行全部工具", () => {
  for (const env of [{}, { CODEBUDDY_ACP_GUARD: "0" }, { CODEBUDDY_ACP_GUARD: "false" }]) {
    assert.equal(isAcp(env), false);
    for (const tool of ["Agent", "WebFetch", "WebSearch", "ImageGen"]) {
      assert.equal(evaluatePreToolUse({ tool_name: tool }, env), null);
    }
    assert.equal(
      evaluatePreToolUse(
        { tool_name: "Bash", tool_input: { run_in_background: true } },
        env
      ),
      null
    );
  }
});

test("ACP 环境阻止内层子代理工具，并列出外层子代理工具模式", () => {
  const reason = denyReason("Agent");
  assert.match(reason, /内层子代理工具已禁用/);
  assert.match(reason, /mcp__dshteam_\*__\*subagent/);
  assert.match(reason, /mcp__dshteam_\*__\*subagent_fork/);
  assert.match(reason, /询问用户/);
});

test("ACP 环境阻止内层网页工具，并列出外层网页工具模式", () => {
  for (const tool of ["WebFetch", "WebSearch"]) {
    const reason = denyReason(tool);
    assert.match(reason, /内层网页访问工具已禁用/);
    assert.match(reason, /mcp__dshteam_\*__\*web_fetch/);
    assert.match(reason, /mcp__dshteam_\*__\*web_search/);
  }
});

test("ACP 环境拒绝后台执行，前台执行与未知工具放行", () => {
  for (const { tool } of BACKGROUND_TOOLS) {
    const reason = denyReason(tool, { run_in_background: true });
    assert.match(reason, /不允许后台执行/);
    assert.equal(evaluatePreToolUse({ tool_name: tool, tool_input: {} }, ACP_ENV), null);
    assert.equal(
      evaluatePreToolUse({ tool_name: tool, tool_input: { run_in_background: false } }, ACP_ENV),
      null
    );
  }

  // 未知外层 MCP 工具的后台任务由外层宿主管理
  assert.equal(
    evaluatePreToolUse(
      {
        tool_name: "mcp__dshteam_demo__pwsh",
        tool_input: { run_in_background: true },
      },
      ACP_ENV
    ),
    null
  );
});

test("ACP 环境拒绝已知图像生成工具，放行未知工具", () => {
  for (const tool of IMAGE_TOOLS) {
    assert.match(denyReason(tool, { prompt: "x" }), /图像生成/);
  }
  assert.equal(
    evaluatePreToolUse({ tool_name: "mcp__dshteam_demo__image_generate" }, ACP_ENV),
    null
  );
});

test("CLI 入口按 ACP 开关输出 deny JSON 或空内容", () => {
  const blocked = runCli({ tool_name: "Agent", tool_input: {} });
  assert.equal(blocked.status, 0);
  const decision = JSON.parse(blocked.stdout);
  assert.equal(decision.hookSpecificOutput.hookEventName, "PreToolUse");
  assert.equal(decision.hookSpecificOutput.permissionDecision, "deny");
  assert.match(decision.hookSpecificOutput.permissionDecisionReason, /mcp__dshteam_/);

  const allowed = runCli({ tool_name: "Read", tool_input: {} });
  assert.equal(allowed.status, 0);
  assert.equal(allowed.stdout, "");

  const nonAcp = runCli({ tool_name: "Agent", tool_input: {} }, { CODEBUDDY_ACP_GUARD: "0" });
  assert.equal(nonAcp.status, 0);
  assert.equal(nonAcp.stdout, "");
});

test("hooks.json 的 matcher 覆盖全部受控工具并指向 guard.js", () => {
  const hooks = require(path.join(__dirname, "..", "hooks", "hooks.json"));
  const entry = hooks.hooks.PreToolUse[0];
  const matcher = new RegExp(entry.matcher);
  const names = [
    ...GUARDS.flatMap((guard) => [...guard.inner.source.matchAll(/[A-Za-z]+/g)].map((m) => m[0])),
    ...BACKGROUND_TOOLS.map((item) => item.tool),
    ...IMAGE_TOOLS,
  ];
  for (const name of new Set(names)) {
    assert.equal(matcher.test(name), true, `matcher 应覆盖 ${name}`);
  }
  assert.equal(matcher.test("Read"), false);
  assert.equal(entry.hooks[0].command.includes("process.env.CODEBUDDY_PLUGIN_ROOT"), true);
});

test("hook 命令在 PowerShell 下以 Windows 或 MSYS 插件根目录均可执行", { skip: process.platform !== "win32" }, () => {
  const command = require(path.join(__dirname, "..", "hooks", "hooks.json"))
    .hooks.PreToolUse[0].hooks[0].command;
  const root = path.join(__dirname, "..").replace(/\\/g, "/");
  const msysRoot = "/" + root[0].toLowerCase() + root.slice(2);

  for (const pluginRoot of [root, msysRoot]) {
    const result = spawnSync("pwsh", ["-NoProfile", "-NonInteractive", "-Command", command], {
      input: JSON.stringify({ tool_name: "Agent", tool_input: {} }),
      env: { ...process.env, ...ACP_ENV, CODEBUDDY_PLUGIN_ROOT: pluginRoot },
      encoding: "utf8",
    });
    assert.equal(result.status, 0, result.stderr);
    const decision = JSON.parse(result.stdout);
    assert.equal(decision.hookSpecificOutput.permissionDecision, "deny");
    assert.match(decision.hookSpecificOutput.permissionDecisionReason, /mcp__dshteam_/);
  }
});
