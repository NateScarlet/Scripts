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

Describe '标签历史' {
    BeforeEach {
        # 每个测试用独立目录，避免 TestDrive 在同一 Describe 内跨测试保留文件
        $script:historyPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) |
            Join-Path -ChildPath 'io.github.natescarlet.scripts/Send-TimeLog-tags.json'
    }

    It '历史文件不存在时视为空历史' {
        Get-TimeLogTagHistory -HistoryPath $script:historyPath | Should -BeNullOrEmpty
    }

    It '保存在 AppData 的应用目录下' {
        $appData = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)

        Split-Path -Parent (Get-TimeLogTagHistoryPath) |
            Should -Be (Join-Path $appData 'io.github.natescarlet.scripts')
    }

    It '保存后按最近使用顺序读回' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'cli'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'cli,dev'
    }

    It '重复使用的标签移动到最前而不是重复记录' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'cli'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'dev,cli'
    }

    It '标签去重区分大小写' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'Dev'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'Dev,dev'
    }

    It '历史目录不存在时自动创建' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'

        Test-Path -LiteralPath $script:historyPath | Should -BeTrue
    }

    It '历史文件损坏时抛错且不覆盖原文件' {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $script:historyPath)
        [System.IO.File]::WriteAllText($script:historyPath, 'not json')

        { Get-TimeLogTagHistory -HistoryPath $script:historyPath } | Should -Throw
        { Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev' } | Should -Throw
        Get-Content -LiteralPath $script:historyPath -Raw | Should -Be 'not json'
    }
}

Describe 'Select-TimeLogTag' {
    BeforeEach {
        $script:answers = [System.Collections.Generic.Queue[string]]::new()
        $script:prompt = { param($Message) $script:answers.Dequeue() }
        $script:history = @('dev', 'cli')
    }

    It '按编号选择历史标签' {
        $script:answers.Enqueue('2')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -Be 'cli'
    }

    It '直接输入文本作为新标签' {
        $script:answers.Enqueue('review')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -Be 'review'
    }

    It '直接回车表示不加标签' {
        $script:answers.Enqueue('')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -BeNullOrEmpty
    }

    It '可以显式选择不加标签' {
        # 历史 2 项：1) dev 2) cli 3) 输入新标签 4) 不加标签
        $script:answers.Enqueue('4')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -BeNullOrEmpty
    }

    It '非法编号重新提示' {
        $script:answers.Enqueue('99')
        $script:answers.Enqueue('1')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -Be 'dev'
    }

    It '选择“输入新标签”后提示输入标签文本' {
        # 3 是“输入新标签”选项
        $script:answers.Enqueue('3')
        $script:answers.Enqueue('new-tag')

        Select-TimeLogTag -History $script:history -Prompt $script:prompt 6>$null | Should -Be 'new-tag'
    }
}

Describe 'Invoke-TimeLog' {
    BeforeEach {
        $script:historyPath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N')) |
            Join-Path -ChildPath 'io.github.natescarlet.scripts/Send-TimeLog-tags.json'
        $script:request = $null
        Mock Invoke-RestMethod {
            $script:request = @{ Body = $Body }
        }

        $script:answers = [System.Collections.Generic.Queue[string]]::new()
        $script:baseParams = @{
            WebhookUrl  = 'https://example.test/hook'
            Event       = '写代码'
            Time        = [datetime]'2026-12-08 14:30:00'
            HistoryPath = $script:historyPath
            Prompt      = { param($Message) $script:answers.Dequeue() }
        }
    }

    It '交互式且未传 -Tags 时按最近使用顺序菜单选择单个标签' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'cli'

        # 历史顺序为 cli,dev，选 1 即最近的 cli
        $script:answers.Enqueue('1')
        Invoke-TimeLog @script:baseParams -Interactive 6>$null

        $tags = @(($script:request.Body | ConvertFrom-Json).tags)
        $tags | Should -HaveCount 1
        $tags[0] | Should -Be 'cli'
    }

    It '菜单选择不加标签时发送空标签数组' {
        $script:answers.Enqueue('')
        Invoke-TimeLog @script:baseParams -Interactive 6>$null

        @(($script:request.Body | ConvertFrom-Json).tags) | Should -HaveCount 0
    }

    It '-Tags 显式传入时不显示菜单' {
        $params = $script:baseParams.Clone()
        $params.Prompt = { throw '不应显示菜单' }

        Invoke-TimeLog @params -Tags 'dev', 'cli' -Interactive

        (($script:request.Body | ConvertFrom-Json).tags) -join ',' | Should -Be 'dev,cli'
    }

    It '-Tags 显式传入空数组时不显示菜单' {
        $params = $script:baseParams.Clone()
        $params.Prompt = { throw '不应显示菜单' }

        Invoke-TimeLog @params -Tags @() -Interactive

        @(($script:request.Body | ConvertFrom-Json).tags) | Should -HaveCount 0
    }

    It '-Tags 显式传入 $null 时不显示菜单' {
        $params = $script:baseParams.Clone()
        $params.Prompt = { throw '不应显示菜单' }

        Invoke-TimeLog @params -Tags $null -Interactive

        @(($script:request.Body | ConvertFrom-Json).tags) | Should -HaveCount 0
    }

    It '非交互式时不显示菜单' {
        $params = $script:baseParams.Clone()
        $params.Prompt = { throw '不应显示菜单' }

        Invoke-TimeLog @params

        @(($script:request.Body | ConvertFrom-Json).tags) | Should -HaveCount 0
    }

    It '发送成功后记录标签，再次使用的标签移到最前' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'cli'

        Invoke-TimeLog @script:baseParams -Tags 'dev'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'dev,cli'
    }

    It '同时传入多个标签时全部记录' {
        Invoke-TimeLog @script:baseParams -Tags 'a', 'b'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'a,b'
    }

    It '交互选择的新标签也会记录到历史' {
        $script:answers.Enqueue('新标签')
        Invoke-TimeLog @script:baseParams -Interactive 6>$null

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be '新标签'
    }

    It '发送失败时不改变历史' {
        Update-TimeLogTagHistory -HistoryPath $script:historyPath -Tags 'dev'
        Mock Invoke-RestMethod { throw '服务端错误' }

        { Invoke-TimeLog @script:baseParams -Tags 'cli' } | Should -Throw '*服务端错误*'

        (Get-TimeLogTagHistory -HistoryPath $script:historyPath) -join ',' | Should -Be 'dev'
    }

    It '发送成功但历史保存失败时明确说明历史失败' {
        $null = New-Item -ItemType Directory -Path (Split-Path -Parent $script:historyPath)
        [System.IO.File]::WriteAllText($script:historyPath, 'not json')

        { Invoke-TimeLog @script:baseParams -Tags 'dev' } | Should -Throw '*标签历史保存失败*'

        # 请求已经发出，不能被报成发送失败
        $script:request | Should -Not -BeNullOrEmpty
    }

    It '-WhatIf 不发送也不更新历史' {
        Invoke-TimeLog @script:baseParams -Tags 'dev' -WhatIf

        Should -Invoke Invoke-RestMethod -Times 0 -Exactly
        Get-TimeLogTagHistory -HistoryPath $script:historyPath | Should -BeNullOrEmpty
    }
}
