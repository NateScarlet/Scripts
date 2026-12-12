<#
.SYNOPSIS
    发送时间日志。
.DESCRIPTION
    从环境变量读取 TIME_LOG_WEBHOOK_URL，并将时间日志以 JSON 格式 POST 到该 Webhook。

    在交互式终端直接运行且未传 -Tags 时，会先列出历史标签供选择（按最近使用排序，
    也可输入新标签或选择不加标签）；历史保存在 %AppData%/io.github.natescarlet.scripts/，
    仅在发送成功后更新。非交互式调用或显式传入 -Tags 时不显示菜单。

    以点号（.）加载本文件时只定义各函数，不发送请求（供测试使用）。
.PARAMETER Event
    必填。发生的事件或任务名称。
.PARAMETER Amount
    可选。耗时（默认为空字符串）。
.PARAMETER Tags
    可选。标签数组。显式传入时（包括空数组）不显示交互式标签菜单。
.PARAMETER Time
    可选。发生的时间点（[datetime]，字符串会自动转换）。默认取当前时间。
.EXAMPLE
    .\Send-TimeLog.ps1 -Event "写代码"
    交互式终端中先从历史标签里选择（或输入新标签）。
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

# #region 标签历史

# 标签历史文件的默认位置：%AppData%/io.github.natescarlet.scripts/Send-TimeLog-tags.json
function Get-TimeLogTagHistoryPath {
    $appData = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
    if ([string]::IsNullOrEmpty($appData)) {
        throw '无法确定 %AppData% 目录，不能读写标签历史。'
    }

    return Join-Path (Join-Path $appData 'io.github.natescarlet.scripts') 'Send-TimeLog-tags.json'
}

# 读取标签历史，按最近使用顺序返回（第一个最常用）。
#
# 文件不存在视为空历史；文件损坏时抛错而不是静默清空，避免悄悄丢掉用户的历史。
function Get-TimeLogTagHistory {
    param (
        [Parameter(Mandatory = $true)]
        [string]$HistoryPath
    )

    if (-not (Test-Path -LiteralPath $HistoryPath)) {
        return @()
    }

    $raw = Get-Content -LiteralPath $HistoryPath -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "标签历史文件为空或损坏：$HistoryPath"
    }

    try {
        $data = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "标签历史文件损坏：$HistoryPath（$($_.Exception.Message)）"
    }

    # 期望格式为 { "tags": ["..."] }；结构不对同样按损坏处理
    if ($null -eq $data -or $data -isnot [pscustomobject] -or -not $data.PSObject.Properties['tags']) {
        throw "标签历史文件格式不正确：$HistoryPath"
    }

    $tags = @($data.tags)
    foreach ($tag in $tags) {
        if ($tag -isnot [string]) {
            throw "标签历史文件包含非字符串标签：$HistoryPath"
        }
    }

    # 同文件内去重（区分大小写），保留首次出现的顺序
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $result = foreach ($tag in $tags) {
        if ($seen.Add($tag)) { $tag }
    }

    return @($result)
}

# 把本次成功发送的标签记录到历史：这些标签移到最前，其余保持原顺序。
#
# 先读取（损坏时在覆盖前抛错）再写回；目录不存在时自动创建。
function Update-TimeLogTagHistory {
    param (
        [Parameter(Mandatory = $true)]
        [string]$HistoryPath,

        [Parameter(Mandatory = $false)]
        [string[]]$Tags = @()
    )

    $usedTags = @($Tags | Where-Object { -not [string]::IsNullOrEmpty($_) })
    if ($usedTags.Count -eq 0) {
        return
    }

    $existing = Get-TimeLogTagHistory -HistoryPath $HistoryPath

    # 区分大小写去重：本次标签在前，历史标签在后
    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $updated = [System.Collections.Generic.List[string]]::new()
    foreach ($tag in (@($usedTags) + @($existing))) {
        if ($seen.Add($tag)) { $updated.Add($tag) }
    }

    $directory = Split-Path -Parent $HistoryPath
    if (-not (Test-Path -LiteralPath $directory)) {
        $null = New-Item -ItemType Directory -Path $directory -Force
    }

    # 用对象包住数组，保证单元素历史也序列化为 JSON 数组
    $json = [ordered]@{ tags = $updated.ToArray() } | ConvertTo-Json -Compress
    Set-Content -LiteralPath $HistoryPath -Value $json -Encoding utf8NoBOM -ErrorAction Stop
}

# #endregion

# #region 标签选择

# 交互式选择单个标签：返回选中的标签，选择“不加标签”时返回 $null。
#
# 历史列表与提示函数都由调用方注入，测试时无需真实控制台输入。
function Select-TimeLogTag {
    param (
        [Parameter(Mandatory = $false)]
        [string[]]$History = @(),

        [Parameter(Mandatory = $true)]
        [scriptblock]$Prompt
    )

    while ($true) {
        Write-Host '选择要发送的标签（最近使用优先）：' -ForegroundColor Cyan
        for ($index = 0; $index -lt $History.Count; $index++) {
            Write-Host ("  {0}) {1}" -f ($index + 1), $History[$index])
        }
        $newTagOption = $History.Count + 1
        $noTagOption = $History.Count + 2
        Write-Host ("  {0}) 输入新标签" -f $newTagOption)
        Write-Host ("  {0}) 不加标签" -f $noTagOption)
        Write-Host '  直接回车不加标签；直接输入文本视为新标签。'

        $answer = & $Prompt '标签'
        $answer = if ($null -eq $answer) { '' } else { "$answer".Trim() }

        # 直接回车等价于不加标签
        if ([string]::IsNullOrEmpty($answer)) {
            return $null
        }

        $choice = 0
        if ([int]::TryParse($answer, [ref]$choice)) {
            if ($choice -ge 1 -and $choice -le $History.Count) {
                return $History[$choice - 1]
            }
            if ($choice -eq $noTagOption) {
                return $null
            }
            if ($choice -eq $newTagOption) {
                $newTag = & $Prompt '请输入新标签'
                $newTag = if ($null -eq $newTag) { '' } else { "$newTag".Trim() }
                if (-not [string]::IsNullOrEmpty($newTag)) {
                    return $newTag
                }
                Write-Host '标签不能为空，请重新选择。' -ForegroundColor Yellow
                continue
            }
            Write-Host '无效的编号，请重新选择。' -ForegroundColor Yellow
            continue
        }

        # 非编号文本视为新标签
        return $answer
    }
}

# #endregion

# #region 发送编排

# 入口编排：未显式传入 -Tags 且处于交互式环境时先让用户选标签，发送成功后写入历史。
#
# 只依据 $PSBoundParameters 判断 -Tags 是否绑定过：绑定空数组或 $null 同样不弹菜单。
function Invoke-TimeLog {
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
        [datetime]$Time = (Get-Date),

        [Parameter(Mandatory = $false)]
        [switch]$Interactive,

        [Parameter(Mandatory = $false)]
        [string]$HistoryPath = (Get-TimeLogTagHistoryPath),

        [Parameter(Mandatory = $false)]
        [scriptblock]$Prompt = { param($Message) Read-Host $Message }
    )

    if (-not $PSBoundParameters.ContainsKey('Tags') -and $Interactive) {
        $history = Get-TimeLogTagHistory -HistoryPath $HistoryPath
        $selected = Select-TimeLogTag -History $history -Prompt $Prompt
        # 交互选择只支持单个标签；不加标签时发送空数组
        $Tags = if ($null -eq $selected) { @() } else { @($selected) }
    }

    Send-TimeLog -WebhookUrl $WebhookUrl -Event $Event -Amount $Amount -Tags $Tags -Time $Time -WhatIf:$WhatIfPreference

    # -WhatIf 只是预览，不算发送成功，不更新历史
    if (-not $WhatIfPreference) {
        try {
            Update-TimeLogTagHistory -HistoryPath $HistoryPath -Tags $Tags
        }
        catch {
            # 请求已经发出，历史失败不能伪装成发送失败
            throw "时间日志已发送成功，但标签历史保存失败：$($_.Exception.Message)"
        }
    }
}

# #endregion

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

    # 只有真正的交互式终端才显示标签菜单；重定向输入/输出或非交互会话保持原行为
    $interactive = -not [Console]::IsInputRedirected -and
        -not [Console]::IsOutputRedirected -and
        [Environment]::UserInteractive

    $invokeParams = @{
        WebhookUrl  = $webhookUrl
        Event       = $Event
        Amount      = $Amount
        Time        = $Time
        Interactive = $interactive
        HistoryPath = Get-TimeLogTagHistoryPath
        Prompt      = { param($Message) Read-Host $Message }
    }
    # 未绑定 -Tags 时不传该键，交互式环境才会弹出菜单
    if ($PSBoundParameters.ContainsKey('Tags')) {
        $invokeParams.Tags = $Tags
    }

    try {
        Invoke-TimeLog @invokeParams -WhatIf:$WhatIfPreference
    }
    catch {
        Write-Host "❌ 时间日志处理失败！" -ForegroundColor Red
        Write-Host "错误信息: $($_.Exception.Message)" -ForegroundColor Red

        # 错误详情（如服务端返回的 400 响应体），尝试提取并打印
        if ($_.ErrorDetails.Message) {
            Write-Host "详细信息: $($_.ErrorDetails.Message)" -ForegroundColor Yellow
        }
        exit 1
    }
}
