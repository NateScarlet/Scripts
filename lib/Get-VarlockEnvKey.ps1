# 当前用户的 varlock 环境密钥（_VARLOCK_ENV_KEY）。
#
# 密钥用 Windows DPAPI（CurrentUser）加密后落盘：加密与解密都绑定当前 Windows
# 用户账户，其他用户即使拿到密钥文件也无法解密。

function Get-VarlockEnvKey {
    <#
    .SYNOPSIS
        读取当前用户的 varlock 环境密钥。
    .PARAMETER KeyPath
        DPAPI 保护的密钥文件路径。
    #>
    param (
        [Parameter(Mandatory = $true)]
        [string]$KeyPath
    )

    if (-not (Test-Path -LiteralPath $KeyPath -PathType Leaf)) {
        throw "未找到 varlock 环境密钥: $KeyPath（请先运行 Deploy-CurrentCommit.ps1 生成）"
    }

    $protected = [System.IO.File]::ReadAllBytes($KeyPath)
    $plain = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $protected, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
    return [System.Text.Encoding]::UTF8.GetString($plain)
}

function Set-VarlockEnvKey {
    <#
    .SYNOPSIS
        以 DPAPI（CurrentUser）保护并保存 varlock 环境密钥。
    .PARAMETER KeyPath
        密钥文件路径，父目录不存在时自动创建。
    .PARAMETER Key
        明文密钥（varlock generate-key 的输出）。
    #>
    param (
        [Parameter(Mandatory = $true)]
        [string]$KeyPath,

        [Parameter(Mandatory = $true)]
        [string]$Key
    )

    $directory = Split-Path -Parent $KeyPath
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }

    $plain = [System.Text.Encoding]::UTF8.GetBytes($Key)
    $protected = [System.Security.Cryptography.ProtectedData]::Protect(
        $plain, $null, [System.Security.Cryptography.DataProtectionScope]::CurrentUser)
    [System.IO.File]::WriteAllBytes($KeyPath, $protected)
}
