BeforeAll {
    # 点号加载：脚本入口不执行，只定义 Send-TimeLog 函数；
    # -Event 只是满足脚本必填参数的绑定。
    . "$PSScriptRoot/Send-TimeLog.ps1" -Event '__load__'
}

Describe 'Send-TimeLog' {
    BeforeEach {
        $script:request = $null
        Mock Invoke-RestMethod {
            $script:request = @{
                Uri         = $Uri
                Method      = $Method
                Body        = $Body
                ContentType = $ContentType
            }
        }
    }

    It '把时间统一格式化为 yyyy/MM/dd HH:mm:ss' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' `
            -Time ([datetime]'2026-12-08 14:30:00')

        ($script:request.Body | ConvertFrom-Json).time | Should -Be '2026/12/08 14:30:00'
    }

    It '字符串形式的时间参数自动转换为时间对象' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' `
            -Time '2026/12/08 14:30:00'

        ($script:request.Body | ConvertFrom-Json).time | Should -Be '2026/12/08 14:30:00'
    }

    It 'POST 完整的 JSON 请求体' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '喝咖啡' `
            -Amount '9.9' -Tags 'dev', 'cli' -Time ([datetime]'2026-12-08 14:30:00')

        $script:request.Uri | Should -Be 'https://example.test/hook'
        $script:request.Method | Should -Be 'Post'
        $script:request.ContentType | Should -Be 'application/json'

        $payload = $script:request.Body | ConvertFrom-Json
        $payload.time | Should -Be '2026/12/08 14:30:00'
        $payload.event | Should -Be '喝咖啡'
        $payload.amount | Should -Be '9.9'
        $payload.tags | Should -Be @('dev', 'cli')
    }

    It '省略可选参数时发送空耗时与空标签' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' `
            -Time ([datetime]'2026-12-08 14:30:00')

        $payload = $script:request.Body | ConvertFrom-Json
        $payload.amount | Should -Be ''
        @($payload.tags) | Should -HaveCount 0
    }

    It 'Tags 显式为 $null 时发送空数组而不是 null' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' `
            -Tags $null -Time ([datetime]'2026-12-08 14:30:00')

        $script:request.Body | Should -Not -Match '"tags":null'
        @(($script:request.Body | ConvertFrom-Json).tags) | Should -HaveCount 0
    }

    It '默认取当前时间' {
        $before = (Get-Date).AddSeconds(-1)
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码'
        $after = (Get-Date).AddSeconds(1)

        $time = [datetime]::ParseExact(
            ($script:request.Body | ConvertFrom-Json).time,
            'yyyy/MM/dd HH:mm:ss',
            [System.Globalization.CultureInfo]::InvariantCulture)
        $time | Should -BeGreaterOrEqual $before
        $time | Should -BeLessOrEqual $after
    }

    It '-WhatIf 只显示计划，不发送请求' {
        Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' -WhatIf

        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
    }

    It '请求失败时向外抛错' {
        Mock Invoke-RestMethod { throw '服务端错误' }

        { Send-TimeLog -WebhookUrl 'https://example.test/hook' -Event '写代码' } |
            Should -Throw '*服务端错误*'
    }
}
