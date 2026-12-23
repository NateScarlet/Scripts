# acp-subagent-guard

在 ACP 宿主环境下禁用 CodeBuddy 内层子代理、网页、后台执行与图像生成工具，引导模型改用外层宿主提供的工具。仅当显式设置 `CODEBUDDY_ACP_GUARD` 开关时生效，未设置时保持 CodeBuddy 原生行为。

## 期望的启动参数

外层宿主启动 CodeBuddy 时只需两项，**不使用 `--plugin-dir`**：

1. 环境变量 `CODEBUDDY_ACP_GUARD=1`（或 `true`）—— 插件启用开关，默认关闭。由外层宿主按 ACP 会话注入，不写入用户 `settings.json` 的 `env`，避免非 ACP 会话被误拦。
2. ACP 模式：`codebuddy --acp`；JetBrains Air 等多项目宿主使用 `codebuddy-acp-server`。

插件通过 settings 启用（见下节），启动参数中不需要加载路径。例如：

```powershell
$env:CODEBUDDY_ACP_GUARD = "1"
codebuddy --acp
```

DeepSeek Harness 等通过 ACP spawn `codebuddy` 的宿主，只需把 `CODEBUDDY_ACP_GUARD=1` 注入 CodeBuddy 子进程环境，并移除原来的 `--plugin-dir` 参数。

## 通过 settings 配置启用

插件由本地市场安装，启用状态记录在 `settings.json` 的 `enabledPlugins` 中。市场清单 `.codebuddy-plugin/marketplace.json` 已随仓库交付，无需手工编写。

1. 把仓库的 `specialized/codebuddy/plugins/` 整目录同步到部署目录 `~/AppData/Local/Scripts/specialized/codebuddy/plugins/`，其中包含市场清单与 `acp-subagent-guard/`。

2. 添加市场并安装插件（默认安装到用户作用域）：

```bash
codebuddy plugin marketplace add ~/AppData/Local/Scripts/specialized/codebuddy/plugins --name local-tools
codebuddy plugin install acp-subagent-guard@local-tools --scope user
```

3. 确认 `~/.codebuddy/settings.json` 中包含：

```json
{
  "enabledPlugins": {
    "acp-subagent-guard@local-tools": true
  }
}
```

项目级共享可把同一 `enabledPlugins` 片段写入项目 `.codebuddy/settings.json`。

## 主动部署更新

插件的编辑源目录是 `C:/Workspaces/scripts/specialized/codebuddy/plugins/`，运行副本由用户主动部署到 `~/AppData/Local/Scripts/specialized/codebuddy/plugins/`。

助手只在源目录修改和测试，不直接修改部署目录或运行中的缓存。更新步骤：

1. 在源目录 `acp-subagent-guard/` 修改代码并运行 `node --test scripts/guard.test.js`。
2. 递增 `acp-subagent-guard/.codebuddy-plugin/plugin.json` 的 `version`——CodeBuddy 以版本作为插件缓存键，版本不变可能不会刷新缓存。
3. 由用户手动把源目录 `specialized/codebuddy/plugins/` 同步到部署目录（主动部署）。
4. 重启 CodeBuddy 会话；必要时执行 `codebuddy plugin update acp-subagent-guard@local-tools`。

这样设计是因为市场插件会被复制到 `~/.codebuddy/plugins/cache/local-tools/acp-subagent-guard/` 下按版本命名的不可变缓存，会话运行的是缓存副本，不会因助手在会话中编辑源插件而热更新，避免中途改动把当前会话自己拦住。

## 拦截范围

| 内层工具 | 条件 | 提示的外层工具模式 |
| --- | --- | --- |
| `Agent` | 调用即拒绝 | `mcp__dshteam_*__*subagent`、`mcp__dshteam_*__*subagent_fork` |
| `WebFetch`、`WebSearch` | 调用即拒绝 | `mcp__dshteam_*__*web_fetch`、`mcp__dshteam_*__*web_search` |
| `Bash`、`PowerShell` | `run_in_background: true` | 改为前台执行，或改用外层宿主工具 |
| `ImageGen` | 调用即拒绝 | 改用外层宿主图像工具，否则停下来询问用户 |

外层工具名以静态模式提示：插件 hook 无法枚举当前会话的实时工具列表；若外层未提供等价工具，拒绝原因会要求停下来询问用户。

## 验证

```bash
node --test scripts/guard.test.js
codebuddy plugin validate .
```
