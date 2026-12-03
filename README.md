# Switch-AwsProfile.ps1 (aka "sap")

Interactive PowerShell tool for switching between AWS SSO profiles.

[![Build](https://github.com/michaelsanford/Switch-AwsProfile/actions/workflows/lint.yml/badge.svg)](https://github.com/michaelsanford/Switch-AwsProfile/actions/workflows/lint.yml)
[![Release](https://github.com/michaelsanford/Switch-AwsProfile/actions/workflows/release.yml/badge.svg)](https://github.com/michaelsanford/Switch-AwsProfile/actions/workflows/release.yml)
[![Latest Release](https://img.shields.io/github/v/release/michaelsanford/Switch-AwsProfile)](https://github.com/michaelsanford/Switch-AwsProfile/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](https://opensource.org/licenses/MIT)
[![Attestation](https://img.shields.io/badge/attestation-verified-blue?logo=github)](https://github.com/michaelsanford/Switch-AwsProfile/attestations)

## Features

- Reads profiles from `~/.aws/config` (or the file named by `AWS_CONFIG_FILE`) in file order, with optional A→Z / Z→A sort
- Arrow key, Page Up/Down, Home/End navigation with a scrolling viewport; `▲ N more` / `▼ N more` markers show when items are hidden above or below
- Type-to-filter: press `/` and type to narrow the list (case-insensitive substring)
- Opens on your currently active profile (`AWS_PROFILE`), and redraws if the terminal is resized
- Bordered interactive menu with key hints
- Automatically triggers `aws sso login`; `AWS_PROFILE` is set in the current shell only if the login succeeds
- Top-of-list `❌ Disconnect [profile@region]` entry clears the local AWS session variables and runs `aws sso logout`

## Usage

```powershell
sap
```

| Key | Action |
|-----|--------|
| `↑` / `↓` | Move selection (wraps around top/bottom) |
| `PgUp` / `PgDn` | Jump half a page |
| `Home` / `End` | Jump to the first / last entry |
| Mouse wheel | Scroll (bash version only; terminals must report mouse events) |
| `/` | Start filtering; type to narrow, `Backspace` to edit |
| `S` | Cycle sort mode (file order → A→Z → Z→A) |
| `Enter` | Select profile and login (or disconnect the current session) |
| `Esc` | Clear the filter if one is active, otherwise cancel |

While filtering, every printable key (including `S`) is typed into the filter. If nothing matches, `Enter` does nothing, so it can never fall through to *Disconnect*.

![screenshot](screenshot.png)

## Installation

The script defines `Switch-AwsProfile` and the short alias-function `sap`. It can also be run directly, which launches the menu.

To keep shell startup fast, put a two-line **stub** in `$PROFILE` instead of dot-sourcing the script. The script is then only read when you first run `sap` (about 2 ms at startup, versus about 24 ms for dot-sourcing).

### Quick Setup (PowerShell)

```powershell
# Copy script to a persistent location
$scriptsDir = "$env:LOCALAPPDATA\Scripts"
New-Item -ItemType Directory -Path $scriptsDir -Force
Copy-Item .\Switch-AwsProfile.ps1 $scriptsDir\

# Append the lazy-load stub to $PROFILE
Add-Content -Path $PROFILE -Value @"

# AWS Profile Switcher (lazy-loaded: the script is only read when first used)
function Switch-AwsProfile { & "$scriptsDir\Switch-AwsProfile.ps1" @args }
function sap { Switch-AwsProfile @args }
"@

# Load it now without restarting the shell
. $PROFILE
```

### Manual Installation

1. Copy `Switch-AwsProfile.ps1` to any permanent location, e.g. `%LOCALAPPDATA%\Scripts\`.
2. Add these lines to your PowerShell profile (`$PROFILE`):

   ```powershell
   function Switch-AwsProfile { & "$env:LOCALAPPDATA\Scripts\Switch-AwsProfile.ps1" @args }
   function sap { Switch-AwsProfile @args }
   ```

3. Reload: `. $PROFILE`

`Switch-AwsProfile` and `sap` are now available in every new shell session.

> **Dot-sourcing still works** (`. "$env:LOCALAPPDATA\Scripts\Switch-AwsProfile.ps1"`) and defines both commands without launching the menu,
> but it parses the whole script on every shell start.

## Requirements

- [PowerShell 7+](https://learn.microsoft.com/en-us/powershell/scripting/install/installing-powershell-on-windows)
- [AWS CLI](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html) installed
- Configured AWS SSO profiles in `~/.aws/config` (override the location with `AWS_CONFIG_FILE`)

PowerShell 7 on Linux and macOS works too: the config path is resolved from `$HOME`.

## Recommended

[Oh My Posh](https://ohmypo.sh/docs/installation/windows) enhances your PowerShell prompt with themes and AWS profile display.

[Here's my configuration](https://gist.github.com/michaelsanford/0ff562591a78f6815bb72fc879aead01).

---

## Bash/Zsh Version

A bash/zsh port is available as `switch-aws-profile.sh`.

### Installation

```bash
# Copy to a directory in your PATH
mkdir -p ~/.local/bin
cp switch-aws-profile.sh ~/.local/bin/sap
chmod +x ~/.local/bin/sap

# Add a sourcing wrapper to ~/.bashrc or ~/.zshrc
echo 'sap() { source ~/.local/bin/sap; }' >> ~/.bashrc  # or ~/.zshrc
source ~/.bashrc  # or source ~/.zshrc
```

The wrapper sources the script so `AWS_PROFILE` persists in the current shell. Run directly (not sourced), it still works but
`AWS_PROFILE` is lost when it exits.

If `aws sso login` fails or is cancelled, your current `AWS_PROFILE` is left unchanged.

> **Note:** Natural number sorting (`Admin-2` before `Admin-10`) requires GNU coreutils
> `sort -V`, available by default on Linux and via Homebrew (`brew install coreutils`) on macOS.

---

## Development

The menu logic that doesn't need a terminal (profile parsing, natural sort, filtering, border rows, key hints)
is covered by tests, and CI runs them alongside the linters:

```powershell
# PowerShell (Pester 5)
Invoke-Pester -Path tests
```

```bash
# Bash (bats-core)
bats tests
```

The bash helpers are testable because `SAP_TESTING=1 source switch-aws-profile.sh` returns right after defining them.
