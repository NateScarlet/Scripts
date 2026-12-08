<#
.SYNOPSIS
    发送时间日志。
.DESCRIPTION
    从环境变量读取 TIME_LOG_WEBHOOK_URL，并将时间日志以 JSON 格式 POST 到该 Webhook。

    以点号（.）加载本文件时只定义 Send-TimeLog 函数，不发送请求（供测试使用）。
.PARAMETER Event
    必填。发生的事件或任务名称。
.PARAMETER Amount
    可选。耗时（默认为空字符串）。
.PARAMETER Tags
    可选。标签数组。
.PARAMETER Time
    可选。发生的时间点（[datetime]，字符串会自动转换）。默认取当前时间。
.EXAMPLE
    .\Send-TimeLog.ps1 -Event "写代码" -Tags "dev", "cli"
.EXAMPLE
    .\Send-TimeLog.ps1 -Event "喝咖啡" -Amount "9.9" -Time "2026/12/08 14:30:00"
.EXAMPLE
    .\Send-TimeLog.ps1 -Event "写代码" -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory = $true, HelpMessage = "请输入事件名称")]
    [string]$Event,

    [Parameter(Mandatory = $false)]
    [string]$Amount = "",

    [Parameter(Mandatory = $false)]
    [string[]]$Tags = @(),

    [Parameter(Mandatory = $false)]
    [datetime]$Time = (Get-Date)
)

# 把一次时间日志 POST 到 Webhook。
#
# 时间在内部统一格式化为 "yyyy/MM/dd HH:mm:ss"，调用方只需传入 [datetime]。
# WebhookUrl 显式注入，测试时可替换为任意地址并 mock Invoke-RestMethod。
function Send-TimeLog {
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [Parameter(Mandatory = $true)]
        [string]$WebhookUrl,

        [Parameter(Mandatory = $true)]
        [string]$Event,

        [Parameter(Mandatory = $false)]
        [string]$Amount = "",

        [Parameter(Mandatory = $false)]
        [string[]]$Tags = @(),

        [Parameter(Mandatory = $false)]
        [datetime]$Time = (Get-Date)
    )

    # 调用方可能漏传或显式传 $null，归一化为数组，避免发送 "tags":null
    if ($null -eq $Tags) {
        $Tags = @()
    }

    # 构造请求体；使用固定区域性，避免非公历日历改写年份
    $bodyObject = [ordered]@{
        time   = $Time.ToString("yyyy/MM/dd HH:mm:ss", [System.Globalization.CultureInfo]::InvariantCulture)
        event  = $Event
        amount = $Amount
        tags   = $Tags
    }

    # 转换为紧凑的 JSON 字符串，避免 PowerShell 默认格式化带来的换行符问题
    $jsonBody = $bodyObject | ConvertTo-Json -Compress -Depth 5
    Write-Host "Payload: $jsonBody" -ForegroundColor DarkGray

    if (-not $PSCmdlet.ShouldProcess($WebhookUrl, "发送时间日志")) {
        return
    }

    Write-Host "正在发送时间日志 ..." -ForegroundColor Cyan
    $null = Invoke-RestMethod -Uri $WebhookUrl `
        -Method Post `
        -Body $jsonBody `
        -ContentType "application/json" `
        -ErrorAction Stop
    Write-Host "✅ 时间日志发送成功！" -ForegroundColor Green
}

# 直接运行脚本时发送；被点号加载时只定义函数。
if ($MyInvocation.InvocationName -ne '.') {
    $webhookUrl = $env:TIME_LOG_WEBHOOK_URL

    # -WhatIf 只预览计划，不要求已经配置 Webhook
    if ([string]::IsNullOrWhiteSpace($webhookUrl)) {
        if (-not $WhatIfPreference) {
            Write-Error "未找到环境变量 TIME_LOG_WEBHOOK_URL。"
            exit 1
        }
        $webhookUrl = '(未配置 TIME_LOG_WEBHOOK_URL)'
    }

    try {
        Send-TimeLog -WebhookUrl $webhookUrl -Event $Event -Amount $Amount -Tags $Tags -Time $Time -WhatIf:$WhatIfPreference
    }
    catch {
        Write-Host "❌ 发送失败！" -ForegroundColor Red
        Write-Host "错误信息: $($_.Exception.Message)" -ForegroundColor Red

        # 错误详情（如服务端返回的 400 响应体），尝试提取并打印
        if ($_.ErrorDetails.Message) {
            Write-Host "详细信息: $($_.ErrorDetails.Message)" -ForegroundColor Yellow
        }
        exit 1
    }
}
