BeforeAll {
    . "$PSScriptRoot/Invoke-AttendanceTask.ps1"

    function New-AttendancePreview {
        param(
            [string]$Date = '2026-12-15',
            [bool]$IsOffDay = $false,
            [string]$ExpectedIn = '',
            [string]$ExpectedOut = '',
            [string]$ActualIn = '',
            [string]$ActualOut = '',
            [object[]]$Diagnostics = @()
        )

        [pscustomobject]@{
            date        = $Date
            isOffDay    = $IsOffDay
            expected    = [pscustomobject]@{ in = $ExpectedIn; out = $ExpectedOut }
            actual      = [pscustomobject]@{ in = $ActualIn; out = $ActualOut }
            diagnostics = @($Diagnostics)
        }
    }

    # 计划任务 cmdlet 在沙箱内不可用，用同名的测试替身记录调用参数
    function New-ScheduledTaskAction {
        param([string]$Execute, [string]$Argument)
        $script:actionArgs = @{ Execute = $Execute; Argument = $Argument }
        [pscustomobject]@{}
    }
    function New-ScheduledTaskTrigger {
        param([switch]$Once, [datetime]$At)
        $script:triggerArgs = @{ At = $At; Once = [bool]$Once }
        [pscustomobject]@{}
    }
    function New-ScheduledTaskSettingsSet {
        param([switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, [switch]$StartWhenAvailable)
        $script:settingsArgs = @{
            AllowStartIfOnBatteries    = [bool]$AllowStartIfOnBatteries
            DontStopIfGoingOnBatteries = [bool]$DontStopIfGoingOnBatteries
            StartWhenAvailable         = [bool]$StartWhenAvailable
        }
        [pscustomobject]@{}
    }
    function New-ScheduledTaskPrincipal {
        param([string]$UserId, [string]$LogonType)
        $script:principalArgs = @{ UserId = $UserId; LogonType = $LogonType }
        [pscustomobject]@{}
    }
    function Register-ScheduledTask {
        param([string]$TaskName, $Action, $Trigger, $Settings, $Principal, [switch]$Force)
        $script:registerArgs = @{
            TaskName  = $TaskName
            Action    = $Action
            Trigger   = $Trigger
            Settings  = $Settings
            Principal = $Principal
            Force     = [bool]$Force
        }
        $null
    }
    function Get-ScheduledTask { throw '不应列出计划任务' }
    function Unregister-ScheduledTask { throw '不应删除计划任务' }

    function Invoke-TestAttendanceTask {
        param(
            [DateTimeOffset]$Now,
            [string]$StatePath,
            [switch]$WhatIf
        )

        Invoke-AttendanceTask -Now $Now -BaseUrl 'https://csheet.test' -AccessToken 'secret' `
            -TimeLogWebhookUrl 'https://hook.test' -StatePath $StatePath `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' `
            -TaskName '考勤自动记录_cb7b64d4' -PwshPath 'pwsh.exe' -UserId 'DOMAIN\user' `
            -WhatIf:$WhatIf
    }
}

Describe 'ConvertTo-AttendanceTime' {
    It '把非本机时区的时间转换到本机时区，同时保持绝对时间不变' {
        $parsed = ConvertTo-AttendanceTime -Value '2026-12-15T01:59:49Z'
        $expected = [DateTimeOffset]::Parse('2026-12-15T01:59:49Z').ToLocalTime()

        $parsed.Offset | Should -Be $expected.Offset
        $parsed.DateTime | Should -Be $expected.DateTime
        $parsed | Should -Be ([DateTimeOffset]::Parse('2026-12-15T01:59:49Z'))
    }

    It '把 JSON 解析出的 DateTime（Utc）转换到本机时区，保留其绝对时间' {
        $utc = [datetime]::Parse(
            '2026-12-16T01:59:49Z',
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind)
        $parsed = ConvertTo-AttendanceTime -Value $utc
        $expected = ([DateTimeOffset]$utc).ToLocalTime()

        $parsed.Offset | Should -Be $expected.Offset
        $parsed.DateTime | Should -Be $expected.DateTime
        $parsed | Should -Be ([DateTimeOffset]$utc)
    }

    It '空值返回 $null' {
        ConvertTo-AttendanceTime -Value '' | Should -BeNullOrEmpty
    }
}

Describe 'Get-AttendanceNextRunTime' {
    It '取窗口内最近的严格晚于 now 的 expected 时间' {
        $today = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' -ExpectedOut '2026-12-15T19:00:00+08:00'
        $tomorrow = New-AttendancePreview -Date '2026-12-16' -ExpectedIn '2026-12-16T10:00:00+08:00' -ExpectedOut '2026-12-16T19:00:00+08:00'
        $now = [DateTimeOffset]::Parse('2026-12-15T12:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($today, $tomorrow)

        $next | Should -Be ([DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00'))
    }

    It '恰好等于 now 的 expected 不算下一次运行时间' {
        $today = New-AttendancePreview -ExpectedIn '2026-12-15T19:00:00+08:00'
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($today)

        $next | Should -Be $now.AddHours(12)
    }

    It '超出 now + 1 天窗口的 expected 被忽略' {
        $tomorrow = New-AttendancePreview -Date '2026-12-16' -ExpectedIn '2026-12-16T13:00:00+08:00'
        $now = [DateTimeOffset]::Parse('2026-12-15T12:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($tomorrow)

        $next | Should -Be $now.AddHours(12)
    }

    It '窗口内找不到 expected 时取 now + 12 小时' {
        $offDay = New-AttendancePreview -IsOffDay $true
        $now = [DateTimeOffset]::Parse('2026-12-15T12:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($offDay, $null)

        $next | Should -Be $now.AddHours(12)
    }

    It '忽略休息日的 expected' {
        $offDay = New-AttendancePreview -IsOffDay $true -ExpectedIn '2026-12-15T13:00:00+08:00'
        $now = [DateTimeOffset]::Parse('2026-12-15T12:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($offDay)

        $next | Should -Be $now.AddHours(12)
    }

    It '不同时区偏移的 expected 按绝对时间比较' {
        $preview = New-AttendancePreview -ExpectedOut '2026-12-16T01:00:00+00:00'
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')

        $next = Get-AttendanceNextRunTime -Now $now -Previews @($preview)

        $next | Should -Be ([DateTimeOffset]::Parse('2026-12-16T09:00:00+08:00'))
    }
}

Describe 'Test-AttendanceClockInLogDue' {
    It '上班时间已到且有上班卡时发送时间日志' {
        $now = [DateTimeOffset]::Parse('2026-12-15T10:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' -ActualIn '2026-12-15T09:59:49+08:00'
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockInLogDue -Now $now -Preview $preview -State $state | Should -BeTrue
    }

    It '10:00 还没打卡时不发送，19:00 补发' {
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }
        $preview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' -ActualIn ''

        $atTen = [DateTimeOffset]::Parse('2026-12-15T10:00:00+08:00')
        Test-AttendanceClockInLogDue -Now $atTen -Preview $preview -State $state | Should -BeFalse

        $atNineteen = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview.actual.in = '2026-12-15T10:05:00+08:00'
        Test-AttendanceClockInLogDue -Now $atNineteen -Preview $preview -State $state | Should -BeTrue
    }

    It '未到 expected.in 时不发送' {
        $now = [DateTimeOffset]::Parse('2026-12-15T09:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' -ActualIn '2026-12-15T08:50:00+08:00'
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockInLogDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }

    It '没有上班卡时不发送' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00'
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockInLogDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }

    It '休息日或无 expected 时不发送' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }
        $offDay = New-AttendancePreview -IsOffDay $true -ExpectedIn '2026-12-15T10:00:00+08:00' -ActualIn '2026-12-15T09:59:49+08:00'
        $noExpected = New-AttendancePreview -ActualIn '2026-12-15T09:59:49+08:00'

        Test-AttendanceClockInLogDue -Now $now -Preview $offDay -State $state | Should -BeFalse
        Test-AttendanceClockInLogDue -Now $now -Preview $noExpected -State $state | Should -BeFalse
    }

    It '当天已发送过时不再发送' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' -ActualIn '2026-12-15T09:59:49+08:00'
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $true; clockOutNotified = $false }

        Test-AttendanceClockInLogDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }
}

Describe 'Test-AttendanceClockOutNotificationDue' {
    It '下班时间已到且缺卡诊断到期时提醒' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
        )
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockOutNotificationDue -Now $now -Preview $preview -State $state | Should -BeTrue
    }

    It '未到 expected.out 时不提醒' {
        $now = [DateTimeOffset]::Parse('2026-12-15T18:59:59+08:00')
        $preview = New-AttendancePreview -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T18:00:00+08:00' }
        )
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockOutNotificationDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }

    It '诊断 notBefore 未到期时不提醒' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:01:00+08:00' }
        )
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockOutNotificationDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }

    It '没有 NOT_CLOCKED_OUT 诊断时不提醒' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $preview = New-AttendancePreview -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @(
            [pscustomobject]@{ code = 'LATE'; notBefore = '2026-12-15T10:00:00+08:00' }
        )
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockOutNotificationDue -Now $now -Preview $preview -State $state | Should -BeFalse
    }

    It '休息日、无 expected 或当天已提醒过时不提醒' {
        $now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $diagnostic = [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
        $offDay = New-AttendancePreview -IsOffDay $true -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @($diagnostic)
        $noExpected = New-AttendancePreview -Diagnostics @($diagnostic)
        $due = New-AttendancePreview -ExpectedOut '2026-12-15T19:00:00+08:00' -Diagnostics @($diagnostic)
        $notified = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $true }
        $fresh = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $false; clockOutNotified = $false }

        Test-AttendanceClockOutNotificationDue -Now $now -Preview $offDay -State $fresh | Should -BeFalse
        Test-AttendanceClockOutNotificationDue -Now $now -Preview $noExpected -State $fresh | Should -BeFalse
        Test-AttendanceClockOutNotificationDue -Now $now -Preview $due -State $notified | Should -BeFalse
    }
}

Describe '考勤状态' {
    It '状态文件位于 %AppData%/io.github.natescarlet.scripts' {
        $path = Get-AttendanceStatePath

        Split-Path -Leaf $path | Should -Be 'AttendanceTask-state.json'
        Split-Path -Leaf (Split-Path -Parent $path) | Should -Be 'io.github.natescarlet.scripts'
    }

    It '状态文件不存在时返回当日未记录状态' {
        $state = Get-AttendanceState -StatePath (Join-Path $TestDrive 'state.json') -Date '2026-12-15'

        $state.date | Should -Be '2026-12-15'
        $state.clockInLogged | Should -BeFalse
        $state.clockOutNotified | Should -BeFalse
    }

    It '保存后能读回相同状态，JSON 形状符合约定' {
        $path = Join-Path $TestDrive 'state.json'
        $state = [pscustomobject]@{ date = '2026-12-15'; clockInLogged = $true; clockOutNotified = $false }

        Save-AttendanceState -StatePath $path -State $state
        $loaded = Get-AttendanceState -StatePath $path -Date '2026-12-15'
        $json = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json

        $loaded.date | Should -Be '2026-12-15'
        $loaded.clockInLogged | Should -BeTrue
        $loaded.clockOutNotified | Should -BeFalse
        $json.date | Should -Be '2026-12-15'
        $json.clockInLogged | Should -BeTrue
        $json.clockOutNotified | Should -BeFalse
    }

    It '日期变化时重置状态' {
        $path = Join-Path $TestDrive 'state.json'
        $old = [pscustomobject]@{ date = '2026-12-14'; clockInLogged = $true; clockOutNotified = $true }
        Save-AttendanceState -StatePath $path -State $old

        $state = Get-AttendanceState -StatePath $path -Date '2026-12-15'

        $state.date | Should -Be '2026-12-15'
        $state.clockInLogged | Should -BeFalse
        $state.clockOutNotified | Should -BeFalse
    }

    It '状态文件损坏或结构不正确时抛错' {
        $path = Join-Path $TestDrive 'state.json'
        Set-Content -LiteralPath $path -Value '{broken' -Encoding utf8NoBOM
        { Get-AttendanceState -StatePath $path -Date '2026-12-15' } | Should -Throw

        Set-Content -LiteralPath $path -Value '{"date":"2026-12-15","clockInLogged":"yes","clockOutNotified":false}' -Encoding utf8NoBOM
        { Get-AttendanceState -StatePath $path -Date '2026-12-15' } | Should -Throw
    }
}

Describe '色板 GraphQL 查询' {
    It '向 /api 发送带 Bearer 令牌的 POST 请求' {
        Mock Invoke-RestMethod {
            $script:request = @{
                Uri         = $Uri
                Method      = $Method
                Headers     = $Headers
                Body        = $Body
                ContentType = $ContentType
            }
            [pscustomobject]@{ data = [pscustomobject]@{ viewer = [pscustomobject]@{ id = 'u1' } } }
        }

        $data = Invoke-CsheetGraphql -BaseUrl 'https://csheet.test/' -AccessToken 'secret' `
            -Query 'query { viewer { id } }' -Variables @{}

        $script:request.Uri | Should -Be 'https://csheet.test/api'
        $script:request.Method | Should -Be 'Post'
        $script:request.Headers['Authorization'] | Should -Be 'Bearer secret'
        $script:request.ContentType | Should -Be 'application/json'
        ($script:request.Body | ConvertFrom-Json).query | Should -Be 'query { viewer { id } }'
        $data.viewer.id | Should -Be 'u1'
    }

    It 'GraphQL 返回 errors 时抛错' {
        Mock Invoke-RestMethod {
            [pscustomobject]@{ errors = @([pscustomobject]@{ message = 'boom' }) }
        }

        { Invoke-CsheetGraphql -BaseUrl 'https://csheet.test' -AccessToken 'secret' `
                -Query 'query { viewer { id } }' -Variables @{} } | Should -Throw '*boom*'
    }

    It 'viewer.id 查询返回当前用户，缺失时抛错' {
        Mock Invoke-CsheetGraphql { [pscustomobject]@{ viewer = [pscustomobject]@{ id = 'u1' } } }
        Get-CsheetViewerId -BaseUrl 'https://csheet.test' -AccessToken 'secret' | Should -Be 'u1'

        Mock Invoke-CsheetGraphql { [pscustomobject]@{ viewer = $null } }
        { Get-CsheetViewerId -BaseUrl 'https://csheet.test' -AccessToken 'secret' } | Should -Throw
    }

    It '以 RFC3339 时间查询当日考勤结果' {
        Mock Invoke-CsheetGraphql {
            $script:query = $Query
            $script:variables = $Variables
            [pscustomobject]@{ attendanceResultPreview = [pscustomobject]@{ date = '2026-12-15' } }
        }

        $preview = Get-AttendanceResultPreview -BaseUrl 'https://csheet.test' -AccessToken 'secret' `
            -UserId 'u1' -Time ([DateTimeOffset]::Parse('2026-12-15T10:00:00+08:00'))

        $script:variables.user | Should -Be 'u1'
        $script:variables.time | Should -Be '2026-12-15T10:00:00+08:00'
        $script:query | Should -Match 'attendanceResultPreview'
        $script:query | Should -Match 'diagnostics'
        $preview.date | Should -Be '2026-12-15'
    }
}

Describe 'Register-AttendanceTask' {
    BeforeEach {
        $script:actionArgs = $null
        $script:triggerArgs = $null
        $script:settingsArgs = $null
        $script:principalArgs = $null
        $script:registerArgs = $null
    }

    It '以固定名称和一次性触发器覆盖注册任务' {
        $next = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')

        Register-AttendanceTask -NextRun $next `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' `
            -TaskName '考勤自动记录_cb7b64d4' `
            -PwshPath 'C:\Program Files\PowerShell\7\pwsh.exe' `
            -UserId 'DOMAIN\user'

        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
        $script:registerArgs.Force | Should -BeTrue
        $script:actionArgs.Execute | Should -Be 'C:\Program Files\PowerShell\7\pwsh.exe'
        $script:actionArgs.Argument | Should -Be '-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "C:\deploy\automation\Invoke-AttendanceTask.ps1"'
        $script:triggerArgs.At | Should -Be $next.LocalDateTime
        $script:triggerArgs.Once | Should -BeTrue
        $script:settingsArgs.AllowStartIfOnBatteries | Should -BeTrue
        $script:settingsArgs.DontStopIfGoingOnBatteries | Should -BeTrue
        $script:settingsArgs.StartWhenAvailable | Should -BeTrue
        $script:principalArgs.UserId | Should -Be 'DOMAIN\user'
        $script:principalArgs.LogonType | Should -Be 'Interactive'
    }

    It '-WhatIf 只打印计划，不注册任务' {
        $next = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')

        Register-AttendanceTask -NextRun $next `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' `
            -TaskName '考勤自动记录_cb7b64d4' `
            -PwshPath 'pwsh.exe' `
            -UserId 'DOMAIN\user' `
            -WhatIf

        $script:registerArgs | Should -BeNullOrEmpty
        $script:actionArgs | Should -BeNullOrEmpty
        $script:triggerArgs | Should -BeNullOrEmpty
        $script:settingsArgs | Should -BeNullOrEmpty
        $script:principalArgs | Should -BeNullOrEmpty
    }
}

Describe '考勤计划任务名' {
    It '任务名固定且带高熵后缀' {
        $AttendanceTaskName | Should -Match '^考勤自动记录_[0-9a-f]{8}$'
    }
}

Describe 'Get-MissingAttendanceEnvironmentVariable' {
    It '只返回缺失或为空白的变量名' {
        $name = '__ATTENDANCE_BOOTSTRAP_TEST__'
        [Environment]::SetEnvironmentVariable($name, $null, 'Process')
        try {
            @(Get-MissingAttendanceEnvironmentVariable -Names @($name)) | Should -Be @($name)

            [Environment]::SetEnvironmentVariable($name, 'value', 'Process')
            @(Get-MissingAttendanceEnvironmentVariable -Names @($name)).Count | Should -Be 0
        }
        finally {
            [Environment]::SetEnvironmentVariable($name, $null, 'Process')
        }
    }
}

Describe 'Invoke-AttendanceEnvBootstrap' {
    BeforeEach {
        $script:deployRoot = Join-Path $TestDrive 'deploy'
        $script:previousKey = $env:_VARLOCK_ENV_KEY
        $script:keyPath = $null
        $script:varlockArgs = $null
        Mock Get-VarlockEnvKey {
            $script:keyPath = $KeyPath
            'test-key'
        }
        Mock Invoke-VarlockRun {
            $script:varlockArgs = @{
                FrozenEnvPath = $FrozenEnvPath
                ScriptPath    = $ScriptPath
                WhatIf        = [bool]$WhatIf
                KeyDuringCall = $env:_VARLOCK_ENV_KEY
            }
            0
        }
    }

    AfterEach {
        $env:_VARLOCK_ENV_KEY = $script:previousKey
    }

    It '设置环境密钥并用冻结环境重新执行自身，透传 -WhatIf' {
        $exitCode = Invoke-AttendanceEnvBootstrap -DeployRoot $script:deployRoot `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' -WhatIf

        $exitCode | Should -Be 0
        $script:keyPath | Should -Be (Join-Path $script:deployRoot 'profiles\.varlock-env-key')
        $script:varlockArgs.FrozenEnvPath | Should -Be (Join-Path $script:deployRoot '.varlock-frozen-env')
        $script:varlockArgs.ScriptPath | Should -Be 'C:\deploy\automation\Invoke-AttendanceTask.ps1'
        $script:varlockArgs.WhatIf | Should -BeTrue
        $script:varlockArgs.KeyDuringCall | Should -Be 'test-key'
        $env:_VARLOCK_ENV_KEY | Should -Be $script:previousKey
    }

    It '返回 varlock 子进程的退出码' {
        Mock Invoke-VarlockRun { 7 }

        Invoke-AttendanceEnvBootstrap -DeployRoot $script:deployRoot `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' | Should -Be 7
    }
}

Describe 'Invoke-VarlockRun' {
    BeforeAll {
        function varlock {
            $script:varlockInvocation = @($args)
            $global:LASTEXITCODE = 3
        }
    }

    BeforeEach {
        $script:varlockInvocation = $null
    }

    It '以 varlock run --frozen 重新执行自身，并透传 -WhatIf' {
        $exitCode = Invoke-VarlockRun -FrozenEnvPath 'C:\deploy\.varlock-frozen-env' `
            -ScriptPath 'C:\deploy\automation\Invoke-AttendanceTask.ps1' -WhatIf

        $exitCode | Should -Be 3
        $script:varlockInvocation | Should -Be @(
            'run', '--frozen', 'C:\deploy\.varlock-frozen-env', '--',
            'pwsh', '-NoProfile', '-File', 'C:\deploy\automation\Invoke-AttendanceTask.ps1', '-WhatIf'
        )
    }
}

Describe 'Invoke-AttendanceTask' {
    BeforeEach {
        $script:now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $script:statePath = Join-Path $TestDrive ("AttendanceTask-state-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:todayPreview = New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' `
            -ExpectedOut '2026-12-15T19:00:00+08:00' -ActualIn '2026-12-15T09:59:49+08:00'
        $script:tomorrowPreview = New-AttendancePreview -Date '2026-12-16' `
            -ExpectedIn '2026-12-16T10:00:00+08:00' -ExpectedOut '2026-12-16T19:00:00+08:00'
        $script:timeLogCalls = @()
        $script:notificationCalls = @()
        $script:throwOnTimeLog = $false
        $script:throwOnNotificationTitle = $null
        $script:actionArgs = $null
        $script:triggerArgs = $null
        $script:settingsArgs = $null
        $script:principalArgs = $null
        $script:registerArgs = $null

        Mock Get-CsheetViewerId { 'u1' }
        Mock Get-AttendanceResultPreview {
            if ($Time -eq $script:now) {
                return $script:todayPreview
            }
            if ($Time -eq $script:now.AddDays(1)) {
                return $script:tomorrowPreview
            }
            return $null
        }
        Mock Send-TimeLog {
            $script:timeLogCalls += @{
                WebhookUrl = $WebhookUrl
                Event      = $Event
                Tags       = $Tags
                Time       = $Time
                Amount     = $Amount
            }
            if ($script:throwOnTimeLog) {
                throw 'webhook down'
            }
        }
        Mock Send-Notification {
            $script:notificationCalls += @{
                Title    = $Title
                Message  = $Message
                Priority = $Priority
            }
            if ($null -ne $script:throwOnNotificationTitle -and $Title -eq $script:throwOnNotificationTitle) {
                throw 'gotify down'
            }
        }
    }

    It '上班时间已过且已有上班卡时发送一次时间日志并写入状态' {
        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 1
        $script:timeLogCalls[0].WebhookUrl | Should -Be 'https://hook.test'
        $script:timeLogCalls[0].Event | Should -Be '上班'
        $script:timeLogCalls[0].Tags | Should -Be @('工作')
        $script:timeLogCalls[0].Time | Should -Be ([datetime]'2026-12-15 09:59:49')
        $script:notificationCalls | Should -HaveCount 0

        $state = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
        $state.date | Should -Be '2026-12-15'
        $state.clockInLogged | Should -BeTrue
        $state.clockOutNotified | Should -BeFalse

        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
        $script:registerArgs.Force | Should -BeTrue
        $script:triggerArgs.At | Should -Be ([DateTimeOffset]::Parse('2026-12-16T10:00:00+08:00')).LocalDateTime
    }

    It '色板返回 UTC 时间时，时间日志与提醒使用本机时间' {
        $script:todayPreview.expected.in = '2026-12-15T02:00:00Z'
        $script:todayPreview.expected.out = '2026-12-15T11:00:00Z'
        $script:todayPreview.actual.in = '2026-12-15T01:59:49Z'
        $script:todayPreview.diagnostics = @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T11:00:00Z' }
        )

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 1
        $script:timeLogCalls[0].Time | Should -Be ([DateTimeOffset]::Parse('2026-12-15T01:59:49Z')).LocalDateTime

        $expectedOutLocal = [DateTimeOffset]::Parse('2026-12-15T11:00:00Z').ToLocalTime()
        $expectedOutText = $expectedOutLocal.ToString('HH:mm', [System.Globalization.CultureInfo]::InvariantCulture)
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Message | Should -Be "应下班时间：$expectedOutText"
        $script:notificationCalls[0].Message | Should -Not -Match '\d{4}-\d{2}-\d{2}'
    }

    It '色板字段已被 JSON 解析为 DateTime 时，时间日志仍使用本机时间' {
        $utcActualIn = [datetime]::Parse(
            '2026-12-16T01:59:49Z',
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind)
        $script:todayPreview.expected.in = [datetime]::Parse(
            '2026-12-16T02:00:00Z',
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind)
        $script:todayPreview.expected.out = [datetime]::Parse(
            '2026-12-16T11:00:00Z',
            [System.Globalization.CultureInfo]::InvariantCulture,
            [System.Globalization.DateTimeStyles]::RoundtripKind)
        $script:todayPreview.actual.in = $utcActualIn
        $script:now = [DateTimeOffset]::Parse('2026-12-16T19:00:00+08:00')

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 1
        $script:timeLogCalls[0].Time | Should -Be ([DateTimeOffset]$utcActualIn).LocalDateTime
    }

    It '同一天再次运行不重复发送上班时间日志' {
        Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath | Out-Null
        $firstRegister = $script:registerArgs.TaskName
        $script:registerArgs = $null

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 1
        $script:registerArgs.TaskName | Should -Be $firstRegister
        $script:registerArgs.Force | Should -BeTrue
    }

    It '下班缺卡诊断到期时发送一次通知并记录状态' {
        $script:todayPreview.actual.in = ''
        $script:todayPreview.diagnostics = @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
        )

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 0
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Title | Should -Be '下班忘打卡提醒'
        $script:notificationCalls[0].Message | Should -Not -Match '\d{4}-\d{2}-\d{2}'
        $script:notificationCalls[0].Message | Should -Match '19:00'
        $script:notificationCalls[0].Priority | Should -Be 8

        $state = Get-Content -LiteralPath $script:statePath -Raw | ConvertFrom-Json
        $state.clockOutNotified | Should -BeTrue

        Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath | Out-Null
        $script:notificationCalls | Should -HaveCount 1
    }

    It '休息日或无 expected 时不发送日志或提醒，仍注册下一次任务' {
        $script:todayPreview.isOffDay = $true
        $script:todayPreview.actual.in = ''
        $script:todayPreview.diagnostics = @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
        )

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 0
        $script:timeLogCalls | Should -HaveCount 0
        $script:notificationCalls | Should -HaveCount 0
        $script:triggerArgs.At | Should -Be ([DateTimeOffset]::Parse('2026-12-16T10:00:00+08:00')).LocalDateTime
    }

    It '窗口内找不到 expected 时下一次任务为 now + 12 小时' {
        $script:todayPreview.expected.in = ''
        $script:todayPreview.expected.out = ''
        $script:todayPreview.actual.in = ''
        $script:tomorrowPreview.expected.in = ''
        $script:tomorrowPreview.expected.out = ''

        Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath | Out-Null

        $script:triggerArgs.At | Should -Be $script:now.AddHours(12).LocalDateTime
    }

    It '色板请求失败时发送错误通知，仍注册下一次任务并返回非零' {
        Mock Get-CsheetViewerId { throw 'csheet down' }

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 1
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Title | Should -Be '考勤自动记录出错'
        $script:notificationCalls[0].Message | Should -Match 'csheet down'
        $script:notificationCalls[0].Priority | Should -Be 8
        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
        $script:triggerArgs.At | Should -Be $script:now.AddHours(12).LocalDateTime
    }

    It '考勤结果 preview 为 null 时视为错误并报告' {
        Mock Get-AttendanceResultPreview { $null }

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 1
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Title | Should -Be '考勤自动记录出错'
        $script:notificationCalls[0].Message | Should -Be '色板未返回今天的考勤结果'
        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
    }

    It '时间日志发送失败时不更新状态，报告错误并仍注册下一次任务' {
        $script:throwOnTimeLog = $true

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 1
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Title | Should -Be '考勤自动记录出错'
        $script:notificationCalls[0].Message | Should -Match 'webhook down'
        Test-Path -LiteralPath $script:statePath | Should -BeFalse
        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
        $script:triggerArgs.At | Should -Be $script:now.AddHours(12).LocalDateTime
    }

    It '通知调用抛出异常时不记录已提醒，报告错误并仍注册下一次任务' {
        $script:todayPreview.actual.in = ''
        $script:todayPreview.diagnostics = @(
            [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
        )
        $script:throwOnNotificationTitle = '下班忘打卡提醒'

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 1
        $script:notificationCalls | Should -HaveCount 2
        $script:notificationCalls[0].Title | Should -Be '下班忘打卡提醒'
        $script:notificationCalls[1].Title | Should -Be '考勤自动记录出错'
        Test-Path -LiteralPath $script:statePath | Should -BeFalse
        $script:registerArgs.TaskName | Should -Be '考勤自动记录_cb7b64d4'
    }

    It '任务注册失败时报告错误并返回非零' {
        Mock Register-ScheduledTask { throw 'task register failed' }

        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath

        $exitCode | Should -Be 1
        $script:notificationCalls | Should -HaveCount 1
        $script:notificationCalls[0].Title | Should -Be '考勤自动记录出错'
        $script:notificationCalls[0].Message | Should -Match 'task register failed'
    }
}

Describe 'Invoke-AttendanceTask -WhatIf' {
    BeforeEach {
        $script:now = [DateTimeOffset]::Parse('2026-12-15T19:00:00+08:00')
        $script:statePath = Join-Path $TestDrive ("AttendanceTask-whatif-{0}.json" -f [guid]::NewGuid().ToString('N'))
        $script:registerArgs = $null

        Mock Get-CsheetViewerId { 'u1' }
        Mock Get-AttendanceResultPreview {
            if ($Time -eq $script:now) {
                return New-AttendancePreview -ExpectedIn '2026-12-15T10:00:00+08:00' `
                    -ExpectedOut '2026-12-15T19:00:00+08:00' -ActualIn '2026-12-15T09:59:49+08:00' -Diagnostics @(
                        [pscustomobject]@{ code = 'NOT_CLOCKED_OUT'; notBefore = '2026-12-15T19:00:00+08:00' }
                    )
            }
            return $null
        }
        Mock Invoke-RestMethod { throw '不应发送 HTTP 请求' }
        Mock Send-Notification { throw '不应发送通知' }
    }

    It '只打印计划，不发送日志或通知、不注册任务、不写状态' {
        $exitCode = Invoke-TestAttendanceTask -Now $script:now -StatePath $script:statePath -WhatIf

        $exitCode | Should -Be 0
        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Should -Invoke Send-Notification -Times 0 -Exactly
        $script:registerArgs | Should -BeNullOrEmpty
        Test-Path -LiteralPath $script:statePath | Should -BeFalse
    }
}
