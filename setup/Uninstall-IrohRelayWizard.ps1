<#
.SYNOPSIS
    iroh-relay 卸载脚本（Windows，Tailscale IP 直连模式）
.DESCRIPTION
    撤销 Install-IrohRelayWizard.ps1 对系统所做的修改：
      1. 停止并注销 iroh-relay Windows 服务（WinSW 注册）
      2. 移除仅限 Tailscale 网段的入站防火墙规则
      3. 把安装目录整体移动到工作区 .trash
    安装目录不直接删除：其中的配置、访问令牌和日志保留在 .trash，便于事后查证。
    确认不再需要后由人工清理 .trash 中对应的条目。
.PARAMETER InstallDir
    安装目录，必须与安装时传入的值一致。默认 $env:ProgramData\iroh-relay。
.PARAMETER TrashRoot
    安装目录的回收位置。默认 <仓库根>\.trash。
.EXAMPLE
    pwsh -File .\setup\Uninstall-IrohRelayWizard.ps1

    确认后依次停服务、删防火墙规则、把安装目录移到仓库根的 .trash。
.EXAMPLE
    pwsh -File .\setup\Uninstall-IrohRelayWizard.ps1 -WhatIf

    只打印将执行的动作，不修改系统。
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$InstallDir = "$env:ProgramData\iroh-relay",
    [string]$TrashRoot,
    # 仅供自动化测试：只加载函数，不进入主流程
    [switch]$SkipMain
)

$ErrorActionPreference = 'Stop'

# ===================== 路径与回收（可单测） =====================

function Assert-SafeInstallDir {
    # 卸载会移走整个目录，必须拒绝驱动器根目录之类的目标，避免误伤系统
    param([Parameter(Mandatory)][string]$Path)

    $full = [System.IO.Path]::GetFullPath($Path).TrimEnd('\')
    $root = [System.IO.Path]::GetPathRoot($full)
    if ([string]::IsNullOrEmpty($root) -or $full -eq $root.TrimEnd('\')) {
        throw "安装目录不能是驱动器根目录: $full"
    }
    return $full
}

function New-TrashDestination {
    # 目录名带时间戳；同秒重复执行时追加序号，绝不覆盖已有回收内容
    param(
        [Parameter(Mandatory)][string]$TrashRoot,
        [Parameter(Mandatory)][string]$SourceName
    )

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $destination = Join-Path $TrashRoot "$SourceName-$stamp"
    $index = 2
    while (Test-Path -LiteralPath $destination) {
        $destination = Join-Path $TrashRoot "$SourceName-$stamp-$index"
        $index++
    }
    return $destination
}

function Move-PathToTrash {
    # 把目录整体移入回收目录并返回新路径。
    # 跨卷时 Move-Item 不支持目录，退化为复制后移除源目录。
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$TrashRoot
    )

    $sourcePath = (Resolve-Path -LiteralPath $Source).ProviderPath.TrimEnd('\')
    $destination = New-TrashDestination -TrashRoot $TrashRoot -SourceName (Split-Path $sourcePath -Leaf)
    New-Item -ItemType Directory -Path $TrashRoot -Force | Out-Null

    if ([System.IO.Path]::GetPathRoot($sourcePath) -eq [System.IO.Path]::GetPathRoot($destination)) {
        Move-Item -LiteralPath $sourcePath -Destination $destination
    } else {
        Copy-Item -LiteralPath $sourcePath -Destination $destination -Recurse
        Remove-Item -LiteralPath $sourcePath -Recurse -Force
    }
    return $destination
}

function Wait-ServiceRemoved {
    # 服务注销是异步的，SCM 可能延迟若干秒才不再列出该服务
    param(
        [Parameter(Mandatory)][string]$Name,
        [int]$TimeoutSeconds = 15
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-Service -Name $Name -ErrorAction SilentlyContinue)) { return }
        Start-Sleep -Milliseconds 500
    }
    throw "服务 $Name 在 $TimeoutSeconds 秒内未被移除，请手动检查。"
}

function Test-Admin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]$identity
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

if ($SkipMain) { return }

# ===================== 主流程 =====================

$ServiceName  = 'iroh-relay'
$WinSWName    = 'iroh-relay-service.exe'
$FirewallRule = 'iroh-relay (Tailscale IP)'

if (-not (Test-Admin)) {
    Write-Host '  ✗ 需要管理员权限（停止/注销 Windows 服务、删除防火墙规则）。' -ForegroundColor Red
    Write-Host '    请右键 PowerShell -> 以管理员身份运行，重新执行本脚本。' -ForegroundColor Yellow
    exit 1
}

$installPath = Assert-SafeInstallDir -Path $InstallDir
if (-not $TrashRoot) {
    $TrashRoot = Join-Path (Split-Path $PSScriptRoot -Parent) '.trash'
}
$winswPath = Join-Path $installPath $WinSWName

$service   = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
$fwRule    = Get-NetFirewallRule -DisplayName $FirewallRule -ErrorAction SilentlyContinue
$dirExists = Test-Path -LiteralPath $installPath -PathType Container

Write-Host ''
Write-Host ('=' * 62) -ForegroundColor Cyan
Write-Host '  iroh-relay 卸载' -ForegroundColor Cyan
Write-Host ('=' * 62) -ForegroundColor Cyan
Write-Host ''
Write-Host '  将执行以下动作：' -ForegroundColor Gray
if ($service) {
    Write-Host "    [1/3] 停止并注销服务 $ServiceName（当前状态: $($service.Status)）"
} else {
    Write-Host "    [1/3] 服务 $ServiceName 不存在，跳过"
}
if ($fwRule) {
    Write-Host "    [2/3] 移除防火墙规则 $FirewallRule"
} else {
    Write-Host "    [2/3] 防火墙规则 $FirewallRule 不存在，跳过"
}
if ($dirExists) {
    Write-Host "    [3/3] 安装目录移动到回收目录: $installPath -> $TrashRoot"
} else {
    Write-Host "    [3/3] 安装目录不存在，跳过: $installPath"
}
Write-Host ''

if (-not $WhatIfPreference) {
    $answer = Read-Host -Prompt '  确认卸载？(y/N)'
    if ($answer -notmatch '^[yY]') {
        Write-Host '  已取消，未做任何修改。' -ForegroundColor Yellow
        exit 0
    }
    Write-Host ''
}

# ------------------- 1/3 移除服务 -------------------
Write-Host '  [1/3] 移除 Windows 服务' -ForegroundColor Cyan
if ($PSCmdlet.ShouldProcess("服务 $ServiceName", '停止并注销')) {
    if (-not $service) {
        Write-Host '    - 服务不存在，跳过。' -ForegroundColor Gray
    } else {
        if ($service.Status -ne 'Stopped') {
            Stop-Service -Name $ServiceName -Force
        }
        if (Test-Path -LiteralPath $winswPath) {
            & $winswPath uninstall
            if ($LASTEXITCODE -ne 0) { throw "WinSW 注销服务失败（exit $LASTEXITCODE）: $winswPath" }
        } else {
            # WinSW 可执行文件不在原位时，交给 SCM 直接删除服务注册
            & sc.exe delete $ServiceName | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "sc.exe 删除服务失败（exit $LASTEXITCODE）: $ServiceName" }
        }
        Wait-ServiceRemoved -Name $ServiceName
        Write-Host "    ✓ 服务已移除: $ServiceName" -ForegroundColor Green
    }
}

# ------------------- 2/3 移除防火墙规则 -------------------
Write-Host '  [2/3] 移除防火墙规则' -ForegroundColor Cyan
if ($PSCmdlet.ShouldProcess("防火墙规则 $FirewallRule", '移除')) {
    if (-not $fwRule) {
        Write-Host '    - 规则不存在，跳过。' -ForegroundColor Gray
    } else {
        Remove-NetFirewallRule -DisplayName $FirewallRule
        if (Get-NetFirewallRule -DisplayName $FirewallRule -ErrorAction SilentlyContinue) {
            throw "防火墙规则 $FirewallRule 仍然存在，请手动检查。"
        }
        Write-Host "    ✓ 已移除: $FirewallRule" -ForegroundColor Green
    }
}

# ------------------- 3/3 回收安装目录 -------------------
Write-Host '  [3/3] 移动安装目录到回收目录' -ForegroundColor Cyan
$movedTo = $null
if ($PSCmdlet.ShouldProcess($installPath, "移动到 $TrashRoot")) {
    if (-not $dirExists) {
        Write-Host "    - 目录不存在，跳过: $installPath" -ForegroundColor Gray
    } else {
        $movedTo = Move-PathToTrash -Source $installPath -TrashRoot $TrashRoot
        Write-Host "    ✓ 已移动到: $movedTo" -ForegroundColor Green
    }
}

# ------------------- 收尾 -------------------
Write-Host ''
if ($WhatIfPreference) {
    Write-Host ('=' * 62) -ForegroundColor Yellow
    Write-Host '  预演结束，未做任何修改（去掉 -WhatIf 才会真正执行）' -ForegroundColor Yellow
    Write-Host ('=' * 62) -ForegroundColor Yellow
} else {
    Write-Host ('=' * 62) -ForegroundColor Green
    Write-Host '  ✓ iroh-relay 卸载完成' -ForegroundColor Green
    Write-Host ('=' * 62) -ForegroundColor Green
}
Write-Host ''
if ($movedTo) {
    Write-Host "  安装目录（配置、访问令牌、日志）保留在: $movedTo" -ForegroundColor Gray
}
Write-Host '  其他设备上 UniClipboard 的自定义中继配置仍需手动改为新的中继地址。' -ForegroundColor Gray
Write-Host ''
