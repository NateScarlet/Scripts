BeforeAll {
    . "$PSScriptRoot/Get-VarlockEnvKey.ps1"
}

Describe 'Varlock 环境密钥' {
    BeforeEach {
        $script:keyPath = Join-Path $TestDrive 'varlock/env-key'
    }

    It '保存后能读回同一个密钥' {
        Set-VarlockEnvKey -KeyPath $script:keyPath -Key 'abc123'
        Get-VarlockEnvKey -KeyPath $script:keyPath | Should -Be 'abc123'
    }

    It '密钥文件不是明文' {
        Set-VarlockEnvKey -KeyPath $script:keyPath -Key 'super-secret-key'
        [System.IO.File]::ReadAllText($script:keyPath) | Should -Not -Match 'super-secret-key'
    }

    It '密钥文件不存在时抛错' {
        { Get-VarlockEnvKey -KeyPath (Join-Path $TestDrive 'missing') } | Should -Throw
    }
}
