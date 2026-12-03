BeforeAll {
    $repoRoot = Split-Path -Path $PSScriptRoot -Parent
    . (Join-Path -Path $repoRoot -ChildPath 'Switch-AwsProfile.ps1')
}

Describe 'Get-AwsConfigPath' {
    BeforeEach { $script:savedConfigFile = $env:AWS_CONFIG_FILE }
    AfterEach  { $env:AWS_CONFIG_FILE = $script:savedConfigFile }

    It 'honours AWS_CONFIG_FILE' {
        $env:AWS_CONFIG_FILE = (Join-Path $TestDrive 'custom-config')
        Get-AwsConfigPath | Should -Be (Join-Path $TestDrive 'custom-config')
    }

    It 'defaults to ~/.aws/config' {
        $env:AWS_CONFIG_FILE = $null
        Get-AwsConfigPath | Should -Be (Join-Path $HOME '.aws/config')
    }
}

Describe 'Read-AwsProfileName' {
    It 'returns only [profile ...] sections' {
        $lines = '[default]', '[profile dev]', '[sso-session corp]', '[profile prod-2]', 'region = us-east-1'
        @(Read-AwsProfileName -Line $lines) | Should -Be @('dev', 'prod-2')
    }

    It 'tolerates extra whitespace around the header' {
        @(Read-AwsProfileName -Line '[profile   spaced]   ') | Should -Be @('spaced')
    }

    It 'returns nothing for an empty config' {
        @(Read-AwsProfileName -Line @()).Count | Should -Be 0
    }
}

Describe 'Get-NaturalSortKey' {
    It 'sorts numeric segments numerically' {
        (Get-NaturalSortKey 'Admin-2') | Should -BeLessThan (Get-NaturalSortKey 'Admin-10')
    }

    It 'is case-insensitive' {
        Get-NaturalSortKey 'ProdAdmin' | Should -Be (Get-NaturalSortKey 'prodadmin')
    }
}

Describe 'Get-VisibleProfile' {
    BeforeAll { $script:names = 'Prod-10', 'dev-2', 'Prod-2', 'Dev-10' }

    It 'keeps file order when unsorted and unfiltered' {
        @(Get-VisibleProfile -Name $script:names) | Should -Be $script:names
    }

    It 'sorts A→Z naturally' {
        @(Get-VisibleProfile -Name $script:names -SortMode 1) | Should -Be @('dev-2', 'Dev-10', 'Prod-2', 'Prod-10')
    }

    It 'sorts Z→A naturally' {
        @(Get-VisibleProfile -Name $script:names -SortMode 2) | Should -Be @('Prod-10', 'Prod-2', 'Dev-10', 'dev-2')
    }

    It 'filters by case-insensitive substring and still sorts' {
        @(Get-VisibleProfile -Name $script:names -SortMode 1 -Filter 'PROD') | Should -Be @('Prod-2', 'Prod-10')
    }

    It 'returns an empty list when nothing matches' {
        @(Get-VisibleProfile -Name $script:names -Filter 'zzz').Count | Should -Be 0
    }
}

Describe 'Get-WideGlyphCount' {
    It 'counts BMP emoji that render two columns wide' {
        Get-WideGlyphCount '❌ Disconnect [none]' | Should -Be 1
    }

    It 'does not count ordinary or arrow/triangle glyphs' {
        Get-WideGlyphCount 'plain ▲▼ ↑↓' | Should -Be 0
    }
}

Describe 'Format-BorderRow' {
    It 'is plain and exactly Width + 2 characters when nothing is hidden' {
        $row = Format-BorderRow -Left '└' -Right '┘' -Width 40 -Count 0 -Glyph '▼'
        $row.Label | Should -BeNullOrEmpty
        ($row.Head + $row.Label + $row.Tail).Length | Should -Be 42
    }

    It 'embeds a right-aligned label and keeps the same width' {
        $row = Format-BorderRow -Left '├' -Right '┤' -Width 40 -Count 3 -Glyph '▲'
        $row.Label | Should -Be ' ▲ 3 more '
        ($row.Head + $row.Label + $row.Tail).Length | Should -Be 42
        $row.Head | Should -Match '^├─+$'
        $row.Tail | Should -Be '─┤'
    }

    It 'falls back to a plain bar when the label does not fit' {
        $row = Format-BorderRow -Left '└' -Right '┘' -Width 8 -Count 120 -Glyph '▼'
        $row.Label | Should -BeNullOrEmpty
        $row.Head.Length | Should -Be 10
    }
}

Describe 'Get-MenuHint' {
    It 'shows full labels on a wide terminal' {
        $hints = @(Get-MenuHint -FilterMode $false -Width 80)
        $hints.Count | Should -Be 5
        ($hints | Where-Object Key -eq '[Enter]').Text | Should -Be ' Select'
    }

    It 'drops to the terse set on a narrow terminal' {
        $hints = @(Get-MenuHint -FilterMode $false -Width 40)
        ($hints | Where-Object Key -eq '[Enter]').Text | Should -BeNullOrEmpty
    }

    It 'offers a clear-filter hint while filtering' {
        $hints = @(Get-MenuHint -FilterMode $true -Width 80)
        ($hints | Where-Object Key -eq '[Esc]').Text | Should -Be ' Clear filter'
    }
}
