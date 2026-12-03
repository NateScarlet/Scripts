BeforeAll {
    . "$PSScriptRoot/Uninstall-IrohRelayWizard.ps1" -SkipMain
}

Describe 'Assert-SafeInstallDir' {
    It '拒绝驱动器根目录，避免把整个磁盘移走' {
        { Assert-SafeInstallDir -Path 'C:\' } | Should -Throw
    }

    It '返回去掉末尾反斜杠的完整路径' {
        $result = Assert-SafeInstallDir -Path "$TestDrive\iroh-relay\"
        $result | Should -Be (Join-Path $TestDrive 'iroh-relay')
    }
}

Describe 'New-TrashDestination' {
    It '返回不与回收目录已有条目冲突的新路径' {
        $trashRoot = Join-Path $TestDrive 'trash'
        New-Item -ItemType Directory -Path $trashRoot | Out-Null

        # 覆盖当前及随后两秒的时间戳，避免跨秒导致断言失效
        $existing = foreach ($offset in 0..2) {
            $stamp = (Get-Date).AddSeconds($offset).ToString('yyyyMMdd-HHmmss')
            $path = Join-Path $trashRoot "iroh-relay-$stamp"
            New-Item -ItemType Directory -Path $path -Force | Out-Null
            $path
        }

        $destination = New-TrashDestination -TrashRoot $trashRoot -SourceName 'iroh-relay'

        $existing | Should -Not -Contain $destination
        Test-Path -LiteralPath $destination | Should -BeFalse
    }
}

Describe 'Move-PathToTrash' {
    BeforeEach {
        # 每个用例独立回收目录：TestDrive 在整个容器内复用，固定名会互相污染
        $script:trashRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:source = Join-Path $TestDrive 'iroh-relay'
        New-Item -ItemType Directory -Path $script:source -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:source 'iroh-relay.toml') -Value 'enable_relay = true' -Encoding UTF8
        New-Item -ItemType Directory -Path (Join-Path $script:source 'logs') | Out-Null
    }

    It '把源目录连同内容整体移入回收目录' {
        $destination = Move-PathToTrash -Source $script:source -TrashRoot $script:trashRoot

        Test-Path -LiteralPath $script:source | Should -BeFalse
        $destination | Should -BeLike (Join-Path $script:trashRoot 'iroh-relay-*')
        Get-Content -LiteralPath (Join-Path $destination 'iroh-relay.toml') -Raw | Should -Match 'enable_relay'
        Test-Path -LiteralPath (Join-Path $destination 'logs') -PathType Container | Should -BeTrue
    }

    It '回收目录不存在时自动创建' {
        Test-Path -LiteralPath $script:trashRoot | Should -BeFalse

        $null = Move-PathToTrash -Source $script:source -TrashRoot $script:trashRoot

        Test-Path -LiteralPath $script:trashRoot -PathType Container | Should -BeTrue
    }
}
