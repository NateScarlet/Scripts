<#
.SYNOPSIS
    自动记录考勤：补发上班时间日志、提醒下班忘打卡，并自注册下一次运行的计划任务。
#>
[CmdletBinding(SupportsShouldProcess)]
param()

$ErrorActionPreference = 'Stop'

. "$PSScriptRoot/../lib/Send-TimeLog.ps1" -Event '__load__'
. "$PSScriptRoot/../lib/Send-Notification.ps1"
. "$PSScriptRoot/../lib/Get-VarlockEnvKey.ps1"

# 计划任务名称固定：高熵后缀避免与其他任务冲突，每次运行覆盖同名任务
$AttendanceTaskName = '考勤自动记录_cb7b64d4'

# #region 时间与下一次运行

# 把色板返回的时间解析为带时区的绝对时间，并统一到本机时区便于展示；空值返回 $null。
# Invoke-RestMethod 会把 RFC3339 字符串自动解析为 DateTime，需要按 Kind 保留时区语义。
function ConvertTo-AttendanceTime {
    param (
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [AllowEmptyString()]
        [object]$Value
    )

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [DateTimeOffset]) {
        return $Value.ToLocalTime()
    }

    if ($Value -is [datetime]) {
        return ([DateTimeOffset]$Value).ToLocalTime()
    }

    if ([string]::IsNullOrWhiteSpace([string]$Value)) {
        return $null
    }

    return [DateTimeOffset]::Parse([string]$Value, [System.Globalization.CultureInfo]::InvariantCulture).ToLocalTime()
}

# 从窗口内的考勤结果中取最近一个严格晚于 now 的 expected.in/expected.out。
# 只考虑 now 到 now + 1 天（含边界）内的候选；找不到时回退到 now + 12 小时。
function Get-AttendanceNextRunTime {
    param (
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$Now,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$Previews
    )

    $windowEnd = $Now.AddDays(1)
    $next = $null

    foreach ($preview in $Previews) {
        if ($null -eq $preview -or $preview.isOffDay) {
            continue
        }

        foreach ($value in @($preview.expected.in, $preview.expected.out)) {
            $time = ConvertTo-AttendanceTime -Value $value
            if ($null -eq $time -or $time -le $Now -or $time -gt $windowEnd) {
                continue
            }
            if ($null -eq $next -or $time -lt $next) {
                $next = $time
            }
        }
    }

    if ($null -eq $next) {
        return $Now.AddHours(12)
    }

    return $next
}

# #endregion

# #region 考勤判定

# 上班时间已到、当天有上班卡且尚未发送过上班日志
function Test-AttendanceClockInLogDue {
    param (
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$Now,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $Preview,

        [Parameter(Mandatory = $true)]
        $State
    )

    if ($null -eq $Preview -or $Preview.isOffDay -or $State.clockInLogged) {
        return $false
    }

    $expectedIn = ConvertTo-AttendanceTime -Value $Preview.expected.in
    if ($null -eq $expectedIn -or $Now -lt $expectedIn) {
        return $false
    }

    $actualIn = ConvertTo-AttendanceTime -Value $Preview.actual.in
    return ($null -ne $actualIn)
}

# 下班时间已到、当天尚未提醒过，且存在到期的 NOT_CLOCKED_OUT 诊断
function Test-AttendanceClockOutNotificationDue {
    param (
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$Now,

        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $Preview,

        [Parameter(Mandatory = $true)]
        $State
    )

    if ($null -eq $Preview -or $Preview.isOffDay -or $State.clockOutNotified) {
        return $false
    }

    $expectedOut = ConvertTo-AttendanceTime -Value $Preview.expected.out
    if ($null -eq $expectedOut -or $Now -lt $expectedOut) {
        return $false
    }

    foreach ($diagnostic in @($Preview.diagnostics)) {
        if ($null -eq $diagnostic -or $diagnostic.code -ne 'NOT_CLOCKED_OUT') {
            continue
        }

        $notBefore = ConvertTo-AttendanceTime -Value $diagnostic.notBefore
        if ($null -ne $notBefore -and $notBefore -le $Now) {
            return $true
        }
    }

    return $false
}

# #endregion

# #region 色板查询

# 调用色板 GraphQL；GraphQL errors 视为请求失败，直接抛错。
function Invoke-CsheetGraphql {
    param (
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$AccessToken,

        [Parameter(Mandatory = $true)]
        [string]$Query,

        [Parameter(Mandatory = $true)]
        [hashtable]$Variables
    )

    $body = [ordered]@{
        query     = $Query
        variables = $Variables
    } | ConvertTo-Json -Compress -Depth 10

    $response = Invoke-RestMethod -Uri ($BaseUrl.TrimEnd('/') + '/api') -Method Post `
        -Headers @{ Authorization = "Bearer $AccessToken" } `
        -ContentType 'application/json' -Body $body -ErrorAction Stop

    if ($null -ne $response -and $response.PSObject.Properties['errors'] -and @($response.errors).Count -gt 0) {
        $messages = ($response.errors | ForEach-Object { $_.message }) -join '; '
        throw "色板 GraphQL 返回错误：$messages"
    }

    return $response.data
}

# 当前登录用户的色板 ID
function Get-CsheetViewerId {
    param (
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$AccessToken
    )

    $data = Invoke-CsheetGraphql -BaseUrl $BaseUrl -AccessToken $AccessToken `
        -Query 'query { viewer { id } }' -Variables @{}

    if ($null -eq $data -or $null -eq $data.viewer -or [string]::IsNullOrWhiteSpace([string]$data.viewer.id)) {
        throw '色板未返回当前用户信息（viewer.id）'
    }

    return [string]$data.viewer.id
}

# 查询指定时间点所属日的考勤结果预览
function Get-AttendanceResultPreview {
    param (
        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$AccessToken,

        [Parameter(Mandatory = $true)]
        [string]$UserId,

        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$Time
    )

    $query = @'
query($user: ID!, $time: Time!) {
  attendanceResultPreview(user: $user, time: $time) {
    date isOffDay clockLogCount
    expected { in out }
    actual { in out }
    diagnostics { severity code message notBefore }
  }
}
'@

    $variables = @{
        user = $UserId
        time = $Time.ToString('yyyy-MM-ddTHH:mm:sszzz', [System.Globalization.CultureInfo]::InvariantCulture)
    }

    $data = Invoke-CsheetGraphql -BaseUrl $BaseUrl -AccessToken $AccessToken -Query $query -Variables $variables
    return $data.attendanceResultPreview
}

# #endregion

# #region 考勤状态

# 状态文件默认位置：%AppData%/io.github.natescarlet.scripts/AttendanceTask-state.json
function Get-AttendanceStatePath {
    $appData = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
    if ([string]::IsNullOrEmpty($appData)) {
        throw '无法确定 %AppData% 目录，不能读写考勤状态。'
    }

    return Join-Path (Join-Path $appData 'io.github.natescarlet.scripts') 'AttendanceTask-state.json'
}

# 读取当日报账状态；文件不存在或日期变化时返回重置后的状态，文件损坏时抛错。
function Get-AttendanceState {
    param (
        [Parameter(Mandatory = $true)]
        [string]$StatePath,

        [Parameter(Mandatory = $true)]
        [string]$Date
    )

    $fresh = [pscustomobject]@{
        date              = $Date
        clockInLogged     = $false
        clockOutNotified  = $false
    }

    if (-not (Test-Path -LiteralPath $StatePath)) {
        return $fresh
    }

    $raw = Get-Content -LiteralPath $StatePath -Raw -ErrorAction Stop
    if ([string]::IsNullOrWhiteSpace($raw)) {
        throw "考勤状态文件为空或损坏：$StatePath"
    }

    try {
        $data = $raw | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "考勤状态文件损坏：$StatePath（$($_.Exception.Message)）"
    }

    if ($null -eq $data -or $data -isnot [pscustomobject] -or
        -not $data.PSObject.Properties['date'] -or
        -not $data.PSObject.Properties['clockInLogged'] -or
        -not $data.PSObject.Properties['clockOutNotified']) {
        throw "考勤状态文件格式不正确：$StatePath"
    }

    if ($data.date -isnot [string] -or $data.clockInLogged -isnot [bool] -or $data.clockOutNotified -isnot [bool]) {
        throw "考勤状态文件包含非法字段类型：$StatePath"
    }

    if ($data.date -ne $Date) {
        return $fresh
    }

    return [pscustomobject]@{
        date              = $data.date
        clockInLogged     = $data.clockInLogged
        clockOutNotified  = $data.clockOutNotified
    }
}

# 保存状态文件；目录不存在时自动创建。
function Save-AttendanceState {
    param (
        [Parameter(Mandatory = $true)]
        [string]$StatePath,

        [Parameter(Mandatory = $true)]
        $State
    )

    $directory = Split-Path -Parent $StatePath
    if (-not (Test-Path -LiteralPath $directory)) {
        $null = New-Item -ItemType Directory -Path $directory -Force
    }

    $json = [ordered]@{
        date              = $State.date
        clockInLogged     = [bool]$State.clockInLogged
        clockOutNotified  = [bool]$State.clockOutNotified
    } | ConvertTo-Json -Compress
    Set-Content -LiteralPath $StatePath -Value $json -Encoding utf8NoBOM -ErrorAction Stop
}

# #endregion

# 覆盖同名任务，注册下一次运行的一次性触发器；不列出或删除其他计划任务。
function Register-AttendanceTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$NextRun,

        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [Parameter(Mandatory = $true)]
        [string]$TaskName,

        [Parameter(Mandatory = $true)]
        [string]$PwshPath,

        [Parameter(Mandatory = $true)]
        [string]$UserId
    )

    $nextRunText = $NextRun.ToString('yyyy-MM-dd HH:mm:ss zzz', [System.Globalization.CultureInfo]::InvariantCulture)
    if (-not $PSCmdlet.ShouldProcess($TaskName, "注册考勤计划任务，下次运行 $nextRunText")) {
        return
    }

    $arguments = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$ScriptPath`""
    $action = New-ScheduledTaskAction -Execute $PwshPath -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -Once -At $NextRun.LocalDateTime
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    $principal = New-ScheduledTaskPrincipal -UserId $UserId -LogonType Interactive

    $null = Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger `
        -Settings $settings -Principal $principal -Force
}

# #region 环境自举

# 返回缺失或为空白的变量名
function Get-MissingAttendanceEnvironmentVariable {
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]]$Names
    )

    $missing = foreach ($name in $Names) {
        if ([string]::IsNullOrWhiteSpace([Environment]::GetEnvironmentVariable($name))) {
            $name
        }
    }

    return @($missing)
}

# 用 varlock 注入冻结环境并重新执行自身，返回子进程退出码
function Invoke-VarlockRun {
    param (
        [Parameter(Mandatory = $true)]
        [string]$FrozenEnvPath,

        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [Parameter(Mandatory = $false)]
        [switch]$WhatIf
    )

    $arguments = @('run', '--frozen', $FrozenEnvPath, '--', 'pwsh', '-NoProfile', '-File', $ScriptPath)
    if ($WhatIf) {
        $arguments += '-WhatIf'
    }

    & varlock @arguments
    return $LASTEXITCODE
}

# 从部署目录读取 varlock 密钥并用冻结环境重新执行自身
function Invoke-AttendanceEnvBootstrap {
    param (
        [Parameter(Mandatory = $true)]
        [string]$DeployRoot,

        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [Parameter(Mandatory = $false)]
        [switch]$WhatIf
    )

    $keyPath = Join-Path $DeployRoot 'profiles\.varlock-env-key'
    $frozenEnvPath = Join-Path $DeployRoot '.varlock-frozen-env'
    $previousKey = $env:_VARLOCK_ENV_KEY

    try {
        $env:_VARLOCK_ENV_KEY = Get-VarlockEnvKey -KeyPath $keyPath
        return Invoke-VarlockRun -FrozenEnvPath $frozenEnvPath -ScriptPath $ScriptPath -WhatIf:$WhatIf
    }
    finally {
        $env:_VARLOCK_ENV_KEY = $previousKey
    }
}

# #endregion

# #region 通知

# 发送通知；-WhatIf 时只显示计划
function Send-AttendanceNotification {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Title,

        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $false)]
        [int]$Priority = 5
    )

    if (-not $PSCmdlet.ShouldProcess($Title, "发送通知：$Message")) {
        return
    }

    Send-Notification -Title $Title -Message $Message -Priority $Priority
}

# 报告未处理错误；通知本身失败时只警告，不能阻断后续任务注册
function Send-AttendanceErrorNotification {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [string]$Message
    )

    if (-not $PSCmdlet.ShouldProcess('考勤自动记录出错', "发送通知：$Message")) {
        return
    }

    try {
        Send-Notification -Title '考勤自动记录出错' -Message $Message -Priority 8
    }
    catch {
        Write-Warning "发送考勤错误通知失败：$($_.Exception.Message)"
    }
}

# #endregion

# 执行一次考勤检查，并始终注册下一次任务；返回进程退出码
function Invoke-AttendanceTask {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param (
        [Parameter(Mandatory = $true)]
        [DateTimeOffset]$Now,

        [Parameter(Mandatory = $true)]
        [string]$BaseUrl,

        [Parameter(Mandatory = $true)]
        [string]$AccessToken,

        [Parameter(Mandatory = $true)]
        [string]$TimeLogWebhookUrl,

        [Parameter(Mandatory = $true)]
        [string]$StatePath,

        [Parameter(Mandatory = $true)]
        [string]$ScriptPath,

        [Parameter(Mandatory = $true)]
        [string]$TaskName,

        [Parameter(Mandatory = $true)]
        [string]$PwshPath,

        [Parameter(Mandatory = $true)]
        [string]$UserId
    )

    $exitCode = 0
    $nextRun = $null

    try {
        $date = $Now.ToString('yyyy-MM-dd', [System.Globalization.CultureInfo]::InvariantCulture)
        $state = Get-AttendanceState -StatePath $StatePath -Date $date
        $viewerId = Get-CsheetViewerId -BaseUrl $BaseUrl -AccessToken $AccessToken
        $preview = Get-AttendanceResultPreview -BaseUrl $BaseUrl -AccessToken $AccessToken -UserId $viewerId -Time $Now
        if ($null -eq $preview) {
            throw '色板未返回今天的考勤结果'
        }

        if (Test-AttendanceClockInLogDue -Now $Now -Preview $preview -State $state) {
            $actualIn = ConvertTo-AttendanceTime -Value $preview.actual.in
            Send-TimeLog -WebhookUrl $TimeLogWebhookUrl -Event '上班' -Tags @('工作') `
                -Time $actualIn.DateTime -WhatIf:$WhatIfPreference
            if (-not $WhatIfPreference) {
                $state.clockInLogged = $true
                Save-AttendanceState -StatePath $StatePath -State $state
            }
        }

        if (Test-AttendanceClockOutNotificationDue -Now $Now -Preview $preview -State $state) {
            $expectedOut = ConvertTo-AttendanceTime -Value $preview.expected.out
            $expectedOutText = $expectedOut.ToString(
                'HH:mm',
                [System.Globalization.CultureInfo]::InvariantCulture)
            $message = "应下班时间：$expectedOutText"
            Send-AttendanceNotification -Title '下班忘打卡提醒' -Message $message -Priority 8 `
                -WhatIf:$WhatIfPreference
            if (-not $WhatIfPreference) {
                $state.clockOutNotified = $true
                Save-AttendanceState -StatePath $StatePath -State $state
            }
        }

        $tomorrowPreview = Get-AttendanceResultPreview -BaseUrl $BaseUrl -AccessToken $AccessToken `
            -UserId $viewerId -Time $Now.AddDays(1)
        $nextRun = Get-AttendanceNextRunTime -Now $Now -Previews @($preview, $tomorrowPreview)
    }
    catch {
        $exitCode = 1
        Send-AttendanceErrorNotification -Message $_.Exception.Message -WhatIf:$WhatIfPreference
    }

    if ($null -eq $nextRun) {
        $nextRun = $Now.AddHours(12)
    }

    try {
        Register-AttendanceTask -NextRun $nextRun -ScriptPath $ScriptPath -TaskName $TaskName `
            -PwshPath $PwshPath -UserId $UserId -WhatIf:$WhatIfPreference
    }
    catch {
        $exitCode = 1
        Send-AttendanceErrorNotification -Message $_.Exception.Message -WhatIf:$WhatIfPreference
    }

    return $exitCode
}

# 直接运行脚本时执行；被点号加载时只定义函数。
if ($MyInvocation.InvocationName -ne '.') {
    $requiredVariables = @('CSHEET_BASE_URL', 'CSHEET_ACCESS_TOKEN', 'TIME_LOG_WEBHOOK_URL')
    $missingVariables = @(Get-MissingAttendanceEnvironmentVariable -Names $requiredVariables)

    $now = [DateTimeOffset]::Now
    $deployRoot = Split-Path -Parent $PSScriptRoot
    $pwshPath = Join-Path $PSHOME 'pwsh.exe'
    $userId = "$env:USERDOMAIN\$env:USERNAME"
    $exitCode = 0

    try {
        if ($missingVariables.Count -gt 0) {
            $exitCode = Invoke-AttendanceEnvBootstrap -DeployRoot $deployRoot -ScriptPath $PSCommandPath -WhatIf:$WhatIfPreference
        }
        else {
            $exitCode = Invoke-AttendanceTask -Now $now -BaseUrl $env:CSHEET_BASE_URL -AccessToken $env:CSHEET_ACCESS_TOKEN `
                -TimeLogWebhookUrl $env:TIME_LOG_WEBHOOK_URL -StatePath (Get-AttendanceStatePath) `
                -ScriptPath $PSCommandPath -TaskName $AttendanceTaskName -PwshPath $pwshPath -UserId $userId `
                -WhatIf:$WhatIfPreference
        }
    }
    catch {
        $exitCode = 1
        Send-AttendanceErrorNotification -Message $_.Exception.Message -WhatIf:$WhatIfPreference
        try {
            Register-AttendanceTask -NextRun $now.AddHours(12) -ScriptPath $PSCommandPath `
                -TaskName $AttendanceTaskName -PwshPath $pwshPath -UserId $userId -WhatIf:$WhatIfPreference
        }
        catch {
            Send-AttendanceErrorNotification -Message $_.Exception.Message -WhatIf:$WhatIfPreference
        }
    }

    exit $exitCode
}
