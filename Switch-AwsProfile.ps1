<#
.SYNOPSIS
    Interactive AWS SSO profile switcher with arrow key navigation.

.DESCRIPTION
    Reads AWS SSO profiles from ~/.aws/config (or $env:AWS_CONFIG_FILE) and presents an interactive menu.
    Triggers aws sso login and, once it succeeds, sets AWS_PROFILE in the current shell.

.EXAMPLE
    Switch-AwsProfile
    Displays interactive menu to select and switch AWS profiles.

.EXAMPLE
    sap
    Short alias for Switch-AwsProfile.

.NOTES
    Requires PowerShell 7+ and AWS CLI with configured SSO profiles.
    For the fastest shell startup, don't dot-source this file in $PROFILE; define a tiny stub there that runs
    it on demand (see README). Dot-sourcing still works and defines Switch-AwsProfile and sap.
#>

# --- Helpers (script scope so they can be unit-tested; see tests/) ---

function Get-AwsConfigPath {
    if ($env:AWS_CONFIG_FILE) { return $env:AWS_CONFIG_FILE }
    return (Join-Path $HOME '.aws/config')
}

# Returns the name of every "[profile NAME]" section found in the given config lines.
function Read-AwsProfileName {
    param([string[]]$Line)

    foreach ($entry in $Line) {
        if ($entry -match '^\[profile\s+(.+?)\]\s*$') { $matches[1] }
    }
}

# Splits on non-alphanumeric boundaries; pads numeric segments so they sort correctly.
function Get-NaturalSortKey([string]$str) {
    ($str -split '[^a-zA-Z0-9]+' | ForEach-Object {
        if ($_ -match '^\d+$') { $_.PadLeft(10, '0') } else { $_.ToLower() }
    }) -join '|'
}

# Applies the case-insensitive substring filter, then the sort mode (0=original 1=A→Z 2=Z→A).
function Get-VisibleProfile {
    param([string[]]$Name, [int]$SortMode = 0, [string]$Filter = '')

    $items = @($Name)
    if ($Filter) {
        $items = @($items | Where-Object { $_.IndexOf($Filter, [StringComparison]::OrdinalIgnoreCase) -ge 0 })
    }
    if ($SortMode -eq 1) { return @($items | Sort-Object { Get-NaturalSortKey $_ }) }
    if ($SortMode -eq 2) { return @($items | Sort-Object { Get-NaturalSortKey $_ } -Descending) }
    return $items
}

# Extra terminal columns a string occupies beyond its .Length: BMP emoji render 2 columns wide but count
# as 1 char. (Astral emoji are surrogate pairs, so .Length is already 2.)
function Get-WideGlyphCount {
    param([string]$Text)

    return ([regex]::Matches($Text, '[⌚⌛✅❌❎✨⭐⭕]')).Count
}

# Builds a horizontal border row. When $Count > 0 a right-aligned "▲/▼ N more" label replaces the end of
# the bar to signal items hidden beyond the viewport. Head + Label + Tail is always Width + 2 characters.
function Format-BorderRow {
    param([string]$Left, [string]$Right, [int]$Width, [int]$Count, [string]$Glyph)

    $label = if ($Count -gt 0) { " $Glyph $Count more " } else { '' }
    if (-not $label -or ($label.Length + 2) -gt $Width) {
        return [pscustomobject]@{ Head = "$Left$('─' * $Width)$Right"; Label = ''; Tail = '' }
    }
    return [pscustomobject]@{
        Head  = "$Left$('─' * ($Width - $label.Length - 1))"
        Label = $label
        Tail  = "─$Right"
    }
}

# Key hints for the bottom bar; falls back to a terser set when the terminal is narrow.
function Get-MenuHint {
    param([bool]$FilterMode, [int]$Width)

    if ($FilterMode) {
        $sets = @(
            @(@('↑↓', ' Navigate'), @('[Enter]', ' Select'), @('[Esc]', ' Clear filter')),
            @(@('↑↓', ''), @('[Enter]', ''), @('[Esc]', ' Clear'))
        )
    } else {
        $sets = @(
            @(@('↑↓', ' Navigate'), @('[Enter]', ' Select'), @('[/]', ' Filter'), @('[S]', ' Sort'), @('[Esc]', ' Cancel')),
            @(@('↑↓', ''), @('[Enter]', ''), @('[/]', ' Find'), @('[S]', ' Sort'), @('[Esc]', ' Quit'))
        )
    }

    $chosen = $sets[-1]
    foreach ($set in $sets) {
        $len = 2 + 3 * ($set.Count - 1)
        foreach ($pair in $set) { $len += $pair[0].Length + $pair[1].Length }
        if ($len -le $Width) { $chosen = $set; break }
    }
    foreach ($pair in $chosen) { [pscustomobject]@{ Key = $pair[0]; Text = $pair[1] } }
}

function Switch-AwsProfile {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8

    if (-not (Get-Command aws -ErrorAction SilentlyContinue)) {
        Write-Host "aws CLI not found. Install it from https://aws.amazon.com/cli/" -ForegroundColor Red
        return
    }

    $configPath = Get-AwsConfigPath

    if (-not (Test-Path $configPath)) {
        Write-Host "AWS config not found at $configPath" -ForegroundColor Red
        return
    }

    $profiles = @(Read-AwsProfileName -Line (Get-Content $configPath))

    if ($profiles.Count -eq 0) {
        Write-Host "No profiles found in $configPath"
        return
    }

    $sortMode   = 0   # 0=original  1=A→Z  2=Z→A
    $sortLabels = @('', ' · A→Z', ' · Z→A')
    $filter     = ''
    $filterMode = $false

    $displayProfiles = $profiles

    # --- Disconnect entry ---
    # Pinned at the top of the menu; shows the currently-active session and clears it when selected.
    $activeProfile = $env:AWS_PROFILE
    $activeRegion  = if ($env:AWS_REGION) { $env:AWS_REGION } elseif ($env:AWS_DEFAULT_REGION) { $env:AWS_DEFAULT_REGION } else { $null }
    $target = if ($activeProfile) { if ($activeRegion) { "$activeProfile@$activeRegion" } else { $activeProfile } } else { "none" }
    $disconnectLabel = "❌ Disconnect [$target]"

    $menuItems = @($disconnectLabel) + $displayProfiles

    # --- Layout ---
    # The viewport is sized from the *unfiltered* list so it stays constant while filtering.
    $longestName = (@($disconnectLabel) + $profiles | Measure-Object -Property Length -Maximum).Maximum
    $fullCount   = $menuItems.Count
    $ui = @{}

    function Initialize-Layout {
        $ui.Width  = [Console]::WindowWidth
        $ui.Height = [Console]::WindowHeight

        $inner    = [Math]::Min([Math]::Max($longestName + 4, 40), $ui.Width - 4)
        $viewport = [Math]::Min($fullCount, $ui.Height - 6)
        $ui.Ready = ($viewport -ge 1 -and $inner -ge 12)
        if (-not $ui.Ready) { return }

        $ui.InnerWidth   = $inner
        $ui.ViewportSize = $viewport
        # +4: top border, title, separator, bottom border; +1: hints bar
        $ui.TotalLines   = $viewport + 5
        $ui.TopBorder    = "┌$('─' * $inner)┐"
    }

    Initialize-Layout
    if (-not $ui.Ready) {
        Write-Host "Terminal too small to display menu." -ForegroundColor Yellow
        $profiles | ForEach-Object { Write-Host "  $_" }
        return
    }

    function Write-BorderRow {
        param($Row)

        [Console]::Write($Row.Head)
        if ($Row.Label) {
            $prevFg = [Console]::ForegroundColor
            [Console]::ForegroundColor = [ConsoleColor]::Cyan
            [Console]::Write($Row.Label)
            [Console]::ForegroundColor = $prevFg
        }
        [Console]::WriteLine($Row.Tail)
    }

    function Show-Menu {
        param($selected, $scrollOffset)

        [Console]::SetCursorPosition(0, $ui.DrawTop)

        $innerWidth = $ui.InnerWidth
        $viewport   = $ui.ViewportSize
        $count      = $menuItems.Count

        $filterInfo = if ($filterMode) { " · /$filter▏" } else { "" }
        $scrollInfo = if ($count -gt $viewport) { " ($($selected + 1)/$count)" } else { "" }
        $title = " AWS SSO Profiles$($sortLabels[$sortMode])$filterInfo$scrollInfo"
        if ($title.Length -gt $innerWidth) { $title = $title.Substring(0, $innerWidth - 1) + '…' }

        $above = $scrollOffset
        $below = [Math]::Max(0, $count - ($scrollOffset + $viewport))

        [Console]::WriteLine($ui.TopBorder)
        [Console]::WriteLine("│$($title.PadRight($innerWidth))│")
        Write-BorderRow (Format-BorderRow -Left '├' -Right '┤' -Width $innerWidth -Count $above -Glyph '▲')

        $noMatches = ($filter -and $count -eq 1)
        for ($i = $scrollOffset; $i -lt $scrollOffset + $viewport; $i++) {
            $name = if ($i -lt $count) { $menuItems[$i] } elseif ($noMatches -and $i -eq 1) { '(no matches)' } else { '' }
            if ($name.Length -gt $innerWidth - 4) {
                $name = $name.Substring(0, $innerWidth - 5) + '…'
            }
            # Wide glyphs (e.g. the ❌ emoji) render in 2 columns but count as 1 char; trim padding to keep the border aligned.
            $wide = Get-WideGlyphCount $name
            $line = "  $($name.PadRight($innerWidth - 2 - $wide))"
            [Console]::Write("│")
            if ($i -eq $selected -and $i -lt $count) {
                $prevFg = [Console]::ForegroundColor
                $prevBg = [Console]::BackgroundColor
                [Console]::ForegroundColor = [ConsoleColor]::White
                [Console]::BackgroundColor = [ConsoleColor]::DarkCyan
                [Console]::Write($line)
                [Console]::ForegroundColor = $prevFg
                [Console]::BackgroundColor = $prevBg
            } else {
                [Console]::Write($line)
            }
            [Console]::WriteLine("│")
        }

        Write-BorderRow (Format-BorderRow -Left '└' -Right '┘' -Width $innerWidth -Count $below -Glyph '▼')

        # Hints bar
        $prevFg = [Console]::ForegroundColor
        $used = 2
        [Console]::Write("  ")
        $first = $true
        foreach ($hint in (Get-MenuHint -FilterMode $filterMode -Width ($ui.Width - 1))) {
            if (-not $first) { [Console]::Write("   "); $used += 3 }
            $first = $false
            [Console]::ForegroundColor = [ConsoleColor]::Cyan
            [Console]::Write($hint.Key)
            [Console]::ForegroundColor = $prevFg
            [Console]::Write($hint.Text)
            $used += $hint.Key.Length + $hint.Text.Length
        }
        [Console]::WriteLine(" " * [Math]::Max(0, $ui.Width - 1 - $used))
    }

    # Blanks the menu region and parks the cursor at its top.
    function Clear-Menu {
        $lastRow = [Console]::BufferHeight - 1
        for ($row = $ui.DrawTop; $row -lt $ui.DrawTop + $ui.TotalLines -and $row -le $lastRow; $row++) {
            [Console]::SetCursorPosition(0, $row)
            [Console]::Write(" " * [Console]::WindowWidth)
        }
        [Console]::SetCursorPosition(0, [Math]::Min($ui.DrawTop, $lastRow))
    }

    # Pre-allocate space so any required terminal scroll happens before we capture DrawTop
    for ($i = 0; $i -lt $ui.TotalLines; $i++) { [Console]::WriteLine("") }
    $ui.DrawTop = [Console]::CursorTop - $ui.TotalLines

    # Open on the currently-active profile when there is one; otherwise on Disconnect.
    $selected = 0
    if ($activeProfile) {
        $activeIndex = [Array]::IndexOf([array]$menuItems, $activeProfile)
        if ($activeIndex -ge 0) { $selected = $activeIndex }
    }
    $scrollOffset = [Math]::Max(0, [Math]::Min($selected - [int]($ui.ViewportSize / 2), $menuItems.Count - $ui.ViewportSize))

    $outcome = 'abort'   # 'select' | 'cancel' | 'abort' (Ctrl+C or an error)
    try {
        [Console]::CursorVisible = $false
        Show-Menu $selected $scrollOffset

        while ($true) {
            # Wait for a key, redrawing from scratch if the terminal is resized meanwhile.
            # Poll in short steps: a long sleep here makes held-key repeat arrive in laggy batches.
            $idleTicks = 0
            while (-not $Host.UI.RawUI.KeyAvailable) {
                Start-Sleep -Milliseconds 10
                if ((++$idleTicks % 10) -ne 0) { continue }   # check for resize about every 100 ms
                if ([Console]::WindowWidth -ne $ui.Width -or [Console]::WindowHeight -ne $ui.Height) {
                    Initialize-Layout
                    [Console]::Clear()
                    if ($ui.Ready) {
                        $ui.DrawTop = 0
                        $maxOffset = [Math]::Max(0, $menuItems.Count - $ui.ViewportSize)
                        $scrollOffset = [Math]::Min($scrollOffset, $maxOffset)
                        if ($selected -ge $scrollOffset + $ui.ViewportSize) { $scrollOffset = $selected - $ui.ViewportSize + 1 }
                        Show-Menu $selected $scrollOffset
                    }
                }
            }
            $key = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            if (-not $ui.Ready) { continue }

            $count   = $menuItems.Count
            $vk      = $key.VirtualKeyCode
            $half    = [Math]::Max(1, [int]($ui.ViewportSize / 2))
            $rebuild = $null   # 'sort' | 'filter'

            if ($vk -eq 38) { $selected = ($selected - 1 + $count) % $count }                # Up (wraps)
            elseif ($vk -eq 40) { $selected = ($selected + 1) % $count }                     # Down (wraps)
            elseif ($vk -eq 33) { $selected = [Math]::Max(0, $selected - $half) }            # Page Up
            elseif ($vk -eq 34) { $selected = [Math]::Min($count - 1, $selected + $half) }   # Page Down
            elseif ($vk -eq 36) { $selected = 0 }                                            # Home
            elseif ($vk -eq 35) { $selected = $count - 1 }                                   # End
            elseif ($vk -eq 13) {                                                            # Enter
                # With a filter that matches nothing, Enter must not fall through to "Disconnect".
                if ($filter -and $count -eq 1) { continue }
                $outcome = 'select'
                break
            }
            elseif ($vk -eq 27) {                                                            # Esc
                if ($filterMode) { $filter = ''; $filterMode = $false; $rebuild = 'filter' }
                else { $outcome = 'cancel'; break }
            }
            elseif ($filterMode) {
                if ($vk -eq 8) {                                                             # Backspace
                    if ($filter.Length -gt 0) { $filter = $filter.Substring(0, $filter.Length - 1); $rebuild = 'filter' }
                    else { $filterMode = $false }
                }
                elseif ($key.Character -ne [char]0 -and -not [char]::IsControl($key.Character)) {
                    $filter += $key.Character
                    $rebuild = 'filter'
                }
            }
            elseif ($key.Character -eq '/') { $filterMode = $true }                          # start filtering
            elseif ($vk -eq 83) { $rebuild = 'sort' }                                        # S — cycle sort

            if ($rebuild) {
                $currentItem = $menuItems[$selected]
                if ($rebuild -eq 'sort') { $sortMode = ($sortMode + 1) % 3 }
                $displayProfiles = @(Get-VisibleProfile -Name $profiles -SortMode $sortMode -Filter $filter)
                $menuItems       = @($disconnectLabel) + $displayProfiles
                if ($rebuild -eq 'filter') {
                    $selected = if ($filter -and $menuItems.Count -gt 1) { 1 } else { 0 }    # first match
                } else {
                    $newIndex = [Array]::IndexOf([array]$menuItems, $currentItem)
                    $selected = if ($newIndex -ge 0) { $newIndex } else { 0 }
                }
            }

            $maxOffset = [Math]::Max(0, $menuItems.Count - $ui.ViewportSize)
            if ($scrollOffset -gt $maxOffset) { $scrollOffset = $maxOffset }
            if ($selected -lt $scrollOffset) { $scrollOffset = $selected }
            if ($selected -ge ($scrollOffset + $ui.ViewportSize)) { $scrollOffset = $selected - $ui.ViewportSize + 1 }

            # More keys already queued (e.g. a held arrow key): apply them first and draw once.
            if ($Host.UI.RawUI.KeyAvailable) { continue }

            Show-Menu $selected $scrollOffset
        }
    } finally {
        [Console]::CursorVisible = $true
        if ($outcome -eq 'abort') {
            # Ctrl+C / error: leave the menu on screen but put the prompt below it.
            try { [Console]::SetCursorPosition(0, [Math]::Min($ui.DrawTop + $ui.TotalLines, [Console]::BufferHeight - 1)) } catch { $null = $_ }
        }
    }

    Clear-Menu
    if ($outcome -eq 'cancel') { return }

    if ($selected -eq 0) {
        foreach ($var in 'AWS_PROFILE', 'AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY', 'AWS_SESSION_TOKEN', 'AWS_REGION', 'AWS_DEFAULT_REGION') {
            Remove-Item "Env:\$var" -ErrorAction SilentlyContinue
        }
        Write-Host "Disconnected — cleared AWS session variables." -ForegroundColor Yellow
        aws sso logout
        return
    }

    $selectedProfile = $menuItems[$selected]

    # Log in first: AWS_PROFILE only changes if the login succeeds.
    aws sso login --profile $selectedProfile
    if ($LASTEXITCODE -ne 0) {
        Write-Host "aws sso login failed (exit code $LASTEXITCODE); AWS_PROFILE left unchanged." -ForegroundColor Red
        return
    }

    $env:AWS_PROFILE = $selectedProfile
    Write-Host "Set AWS_PROFILE to: $selectedProfile" -ForegroundColor Green
}

# A function rather than Set-Alias: defining it is cheaper at shell startup.
function sap { Switch-AwsProfile @args }

# Run directly (`& Switch-AwsProfile.ps1`, as the lazy-load stub in $PROFILE does) -> launch the menu.
# Dot-sourced (`. Switch-AwsProfile.ps1`) -> only define the functions.
if ($MyInvocation.InvocationName -ne '.') { Switch-AwsProfile @args }
