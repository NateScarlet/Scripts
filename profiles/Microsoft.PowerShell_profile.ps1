# https://github.com/PowerShell/PSReadLine/issues/779
$OutputEncoding = [System.Text.UTF8Encoding]::new($false)
[System.Console]::OutputEncoding = [System.Text.Encoding]::UTF8
[System.Console]::InputEncoding = [System.Text.Encoding]::UTF8

# Refresh env
$env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")

# https://bugs.python.org/issue42627
# 获取 Internet 设置的注册表项
$proxySettings = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
# 检查是否启用了代理
if ($proxySettings.ProxyEnable -eq 1) {
    $env:HTTP_PROXY = $proxySettings.ProxyServer
    $env:HTTPS_PROXY = $proxySettings.ProxyServer
    $env:NO_PROXY = "localhost,127.0.0.1,::1,0.0.0.0,$(
        ($proxySettings.ProxyOverride -split ';' | ForEach-Object { $_ `
            -replace '^(\*\.)+','.' `
            -replace '^(\d+)(?:\.\*){1,3}$','$1.0.0.0/8' `
            -replace '^(\d+)\.(\d+)(?:\.\*){1,2}$','$1.$2.0.0/16' `
            -replace '^(\d+)\.(\d+)\.(\d+)\.\*$','$1.$2.$3.0/8' `
        }) -join ',' 
        )"
} 

# DSH 远程会话无法操作桌面弹窗：git 的 gpg 签名改为在当前终端询问口令
if ($env:DSH_SESSION_ID) {
    # gpg 默认通过 gpg-agent 调用图形 pinentry；loopback 模式让 gpg 直接在当前终端提示口令
    # git 运行子进程时会把自己的 bin 目录排到 PATH 最前，包装脚本必须使用用户实际配置的 gpg
    $env:GPG_LOOPBACK_PROGRAM = git config --global --get gpg.program
    $gitConfigIndex = [int]$env:GIT_CONFIG_COUNT
    Set-Item -Path "env:GIT_CONFIG_KEY_$gitConfigIndex" -Value 'gpg.program'
    Set-Item -Path "env:GIT_CONFIG_VALUE_$gitConfigIndex" -Value (Join-Path $PSScriptRoot 'bin/gpg-loopback.cmd')
    $env:GIT_CONFIG_COUNT = $gitConfigIndex + 1
}

if (-not $env:ANTIGRAVITY_AGENT) {
    try {
        Import-Module PSReadLine -ErrorAction Stop
    }
    catch {
        Write-Host "[提示] 命令行增强功能未启用: $_" -ForegroundColor DarkGray
        Write-Host "      运行: Install-Module PSReadLine -Scope CurrentUser" -ForegroundColor Cyan
    }


    $poshGitAvailable = $false
    try {
        Import-Module posh-git -ErrorAction Stop
        $poshGitAvailable = $true
    }
    catch {
        Write-Host "[提示] Git 状态支持未启用: $_" -ForegroundColor DarkGray
        Write-Host "      运行: Install-Module posh-git -Scope CurrentUser" -ForegroundColor Cyan
    }

    $ScriptsRoot = Resolve-Path "$PSScriptRoot/.."
    $ScriptLib = Resolve-Path "$PSScriptRoot/../lib"

    function global:prompt {
        # 获取当前路径并简化显示 
        # 每个盘符可能都建了个人文件夹　所以要保留盘符显示
        $currentPath = (Get-Location).Path -replace [regex]::Escape(($env:USERPROFILE -replace '^.+:', ':')), ":\~" 
        
        # 添加 Git 状态信息（如果 posh-git 已加载）
        $gitStatus = if ($poshGitAvailable) {
            try {
                # 直接调用 Write-VcsStatus，不依赖 $global:GitStatus
                Write-VcsStatus
            }
            catch {
                "" # 调用失败时返回空字符串
            }
        }
        
        # 组合最终提示
        "PS ${currentPath}${gitStatus}> "
    }
}
else {
    $ScriptsRoot = Resolve-Path "$PSScriptRoot/.."
    $ScriptLib = Resolve-Path "$PSScriptRoot/../lib"
}

function New-FileByReplace {
    py $ScriptLib/generate-by-replace.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

Set-Alias "generate:replace" New-FileByReplace

function Start-WaitIdle {
    uv run --project $ScriptsRoot $ScriptLib/wait-idle.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

Set-Alias "wait-idle" Start-WaitIdle

function Start-SearchDshSessions {
    uv run --no-project $ScriptsRoot/specialized/search_dsh_sessions.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

Set-Alias "search-dsh-sessions" Start-SearchDshSessions


function Start-ComfyRename {
    py $ScriptsRoot/specialized/comfy_ui/rename.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

Set-Alias "comfy-rename" Start-ComfyRename


function Start-ComfySearch {
    py $ScriptsRoot/specialized/comfy_ui/search.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

Set-Alias "comfy-search" Start-ComfySearch


function Remove-Duplicated-File {
    py $ScriptLib/remove-duplicated-file.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

function Update-File-Number {
    py $ScriptLib/renumber-files.py $args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

function Remove-Empty-Dir {
    Get-ChildItem -Directory $args | Where-Object { $_.GetFiles().Count -eq 0 -and $_.GetDirectories().Count -eq 0 } | ForEach-Object { $_; Remove-Item $_ }
}


. "$ScriptsRoot/specialized/chat2cli.ps1"


. "$ScriptLib/New-GitWorkspace.ps1"
. "$ScriptLib/Get-VarlockEnvKey.ps1"

# 当前用户的 varlock 环境密钥常驻会话，供 Send-TimeLog 及其他应用使用
$varlockEnvKeyPath = Join-Path $PSScriptRoot '.varlock-env-key'
if (Test-Path -LiteralPath $varlockEnvKeyPath -PathType Leaf) {
    $env:_VARLOCK_ENV_KEY = Get-VarlockEnvKey -KeyPath $varlockEnvKeyPath
}
else {
    Write-Host "[提示] 未找到 varlock 环境密钥，Send-TimeLog 不可用: $varlockEnvKeyPath" -ForegroundColor DarkGray
}

# 用已加载的密钥解密部署时冻结的环境，再发送时间日志
function Send-TimeLog {
    $frozenEnvPath = Join-Path $ScriptsRoot '.varlock-frozen-env'
    varlock run --frozen $frozenEnvPath '--' pwsh -NoProfile -File "$ScriptLib/Send-TimeLog.ps1" @args
    if ($LASTEXITCODE -ne 0) {
        throw "Command failed with exit code $LASTEXITCODE"
    }
}

$env:PATH = "$PSScriptRoot/bin;$env:PATH"

function dsh () {
    & pnpx `
        --allow-build='@deepseek-ai/dsh-subprocess-local' `
        --allow-build='@google/genai' `
        --allow-build='koffi' `
        --allow-build='node-pty' `
        --allow-build='protobufjs' `
        '@deepseek-ai/dsh@latest' @args
}
