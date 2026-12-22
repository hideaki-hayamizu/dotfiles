#Requires -Version 5.1

param([switch]$Restarted)

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

$WingetPackages = @(
    @{ Id = "Microsoft.VCRedist.2015+.x64" }
    @{ Id = "jdx.mise";    Extra = "--scope", "machine" }
    @{ Id = "PHP.PHP.8.5"; Extra = "--scope", "machine" }
)

# Source: path in this repository / Path: where the symlink is created
function Get-Links {
    $docs = [Environment]::GetFolderPath("MyDocuments")
    @(
        @{ Source = "dot_config\mise";       Path = "$env:XDG_CONFIG_HOME\mise" }
        @{ Source = "dot_config\nvim";       Path = "$env:XDG_CONFIG_HOME\nvim" }
        @{ Source = "dot_config\wezterm";    Path = "$env:XDG_CONFIG_HOME\wezterm" }
        @{ Source = "dot_config\yazi";       Path = $env:YAZI_CONFIG_HOME }
        @{ Source = "dot_config\lazygit";    Path = "$env:XDG_CONFIG_HOME\lazygit" }
        @{ Source = "dot_config\lazydocker"; Path = "$env:XDG_CONFIG_HOME\lazydocker" }
        @{ Source = "profile\Microsoft.PowerShell_profile.ps1"; Path = "$docs\PowerShell\Microsoft.PowerShell_profile.ps1" }
    )
}

function Wait-Key {
    Write-Host "Press any key to exit..." -ForegroundColor Cyan
    try {
        $Host.UI.RawUI.FlushInputBuffer()
        [void][Console]::ReadKey($true)
    }
    catch { [void](Read-Host "Press Enter") }
}

trap {
    Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host $_.InvocationInfo.PositionMessage -ForegroundColor DarkGray
    if ($LogPath) { Write-Host "Log: $LogPath" -ForegroundColor DarkGray }
    Wait-Key
    exit 1
}

# Utils
function IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Update-Path {
    param([string[]]$ExtraPaths = @())

    $machinePath = [Environment]::GetEnvironmentVariable("Path", "Machine")
    $userPath    = [Environment]::GetEnvironmentVariable("Path", "User")
    $combined    = (@($machinePath, $userPath, $env:Path) + $ExtraPaths) -join ";"

    $entries = @(
        $combined -split ";" |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ -and (Test-Path -LiteralPath $_) } |
            Select-Object -Unique
    )
    $env:Path = $entries -join ";"
}

function Ensure-PhpOnPath {
    if (Get-Command php -ErrorAction SilentlyContinue) { return }

    # winget portable packages: machine scope (elevated) or user scope
    $roots = @(
        "$env:ProgramFiles\WinGet\Links",
        "$env:ProgramFiles\WinGet\Packages",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Packages",
        "C:\php",
        "C:\tools\php",
        "$env:ProgramFiles\PHP"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) }

    $found = @(
        foreach ($root in $roots) {
            Get-ChildItem -LiteralPath $root -Filter "php.exe" -Recurse -ErrorAction SilentlyContinue |
                Select-Object -First 1 -ExpandProperty DirectoryName
        }
    ) | Select-Object -Unique

    if ($found) {
        Update-Path -ExtraPaths $found
        Write-Host "Added PHP to current session PATH: $($found -join "; ")" -ForegroundColor Green
    }
    else {
        Write-Warning "php.exe was not found automatically after installation. Restart the terminal or add the PHP folder to PATH."
    }
}

function Sync-MiseEnv {
    Update-Path
    if (-not (Get-Command mise -ErrorAction SilentlyContinue)) { return }

    $shims    = "$env:XDG_DATA_HOME\mise\shims"
    $oldShims = "$env:LOCALAPPDATA\mise\shims"

    if ($shims) {
        $userEntries = @(
            [Environment]::GetEnvironmentVariable("Path", "User") -split ";" |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -and $_ -ine $shims -and $_ -ine $oldShims } |
                Select-Object -Unique
        )
        [Environment]::SetEnvironmentVariable("Path", (@($shims) + $userEntries | Select-Object -Unique) -join ";", "User")

        $processEntries = @(
            $env:Path -split ";" |
                ForEach-Object { $_.Trim() } |
                Where-Object { $_ -and $_ -ine $shims -and $_ -ine $oldShims }
        )
        $env:Path = (@($shims) + $processEntries | Select-Object -Unique) -join ";"
    }

    mise reshim | Out-Null
}

# Keep an existing user value, otherwise use the default. Applies to this process too.
function Set-UserEnv {
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][string]$Default)
    $value = [Environment]::GetEnvironmentVariable($Name, "User")
    if (-not $value) {
        $value = $Default
        [Environment]::SetEnvironmentVariable($Name, $value, "User")
        Write-Host "Set $Name=$value" -ForegroundColor Green
    }
    Set-Item -Path "Env:$Name" -Value $value
}

function Install-WingetPackage {
    param([Parameter(Mandatory)][string]$Id, [string[]]$Extra = @())

    # Native stderr must not stop the script (with 2>&1, Windows PowerShell 5.1 turns it into an error)
    $ErrorActionPreference = "Continue"
    $common = "--id", $Id, "--exact", "--accept-source-agreements", "--disable-interactivity"

    $listOutput = (& winget list @common 2>&1 | Out-String)
    if ($LASTEXITCODE -eq 0 -and $listOutput -match [regex]::Escape($Id)) {
        Write-Host "Already installed: $Id" -ForegroundColor DarkGray
        return
    }

    Write-Host "Installing $Id" -ForegroundColor Cyan
    $install = @("install") + $common + "--source", "winget", "--accept-package-agreements"
    & winget @install @Extra
    $code = $LASTEXITCODE

    if ($code -ne 0 -and $Extra -contains "--scope") {
        Write-Warning ("winget exited with {0} (0x{1:X8}) for {2} with '{3}'. Retrying without --scope." -f $code, $code, $Id, ($Extra -join " "))
        & winget @install
        $code = $LASTEXITCODE
    }
    if ($code -ne 0) {
        Write-Warning ("Installation failed: {0} (exit code: {1} / 0x{1:X8})" -f $Id, $code)
    }
}

function Install-WezTerm {
    if (Test-Path "$env:ProgramFiles\WezTerm\wezterm.exe") { return }

    Write-Host "Installing WezTerm nightly" -ForegroundColor Cyan
    $url = "https://github.com/wezterm/wezterm/releases/download/nightly/WezTerm-nightly-setup.exe"
    $setup = Join-Path $env:TEMP "WezTerm-nightly-setup.exe"
    $checksumFile = "$setup.sha256"

    try {
        Invoke-WebRequest $url -OutFile $setup -UseBasicParsing
        Invoke-WebRequest "$url.sha256" -OutFile $checksumFile -UseBasicParsing

        $expected = ((Get-Content $checksumFile -Raw).Trim() -split "\s+")[0]
        $actual = (Get-FileHash $setup -Algorithm SHA256).Hash
        if ($actual -ne $expected) {
            Write-Warning "WezTerm hash mismatch: installation skipped."
            return
        }

        $p = Start-Process $setup -Wait -PassThru -ArgumentList "/VERYSILENT /NORESTART"
        if ($p.ExitCode -ne 0) {
            Write-Warning "WezTerm setup exited with code $($p.ExitCode)"
        }
    }
    finally {
        Remove-Item $setup, $checksumFile -Force -ErrorAction SilentlyContinue
    }
}

function New-Symlink {
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Source)) { Write-Warning "Skip (not in repo): $Source"; return }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($item) {
        if ($item.LinkType -eq "SymbolicLink") {
            try {
                $existingTarget = [IO.Path]::GetFullPath([string]@($item.Target)[0])
                $sourcePath = [IO.Path]::GetFullPath($Source)
                if ($existingTarget.Equals($sourcePath, [StringComparison]::OrdinalIgnoreCase)) { return }
            }
            catch {
                # If the target cannot be resolved, preserve it by backing it up below.
            }
        }
        $backup = "$Path.bak-$(Get-Date -Format yyyyMMddHHmmss)"
        Move-Item -LiteralPath $Path -Destination $backup
        Write-Host "Backup: $backup" -ForegroundColor Yellow
    }
    New-Item -ItemType Directory -Force -Path (Split-Path $Path) | Out-Null
    New-Item -ItemType SymbolicLink -Path $Path -Target $Source | Out-Null
    Write-Host "Linked: $Path -> $Source" -ForegroundColor Green
}

function Install-BuildTools {
    $config = Join-Path $PSScriptRoot ".vsconfig"
    if (-not (Test-Path -LiteralPath $config)) {
        Write-Warning ".vsconfig not found: $config"
        return
    }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $path = $null
    if (Test-Path $vswhere) {
        # First line only: more than one instance would break the quoted argument below
        $path = & $vswhere -products Microsoft.VisualStudio.Product.BuildTools -version "[18.0,19.0)" -property installationPath | Select-Object -First 1
    }
    if ($path) {
        # Already installed: apply .vsconfig
        $setup = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\setup.exe"
        $p = Start-Process $setup -Wait -PassThru -ArgumentList "modify --installPath `"$path`" --config `"$config`" --passive --norestart"
        $code = $p.ExitCode
    }
    else {
        Write-Host "Installing MSVC Build Tools" -ForegroundColor Cyan
        winget install --id Microsoft.VisualStudio.BuildTools --exact --source winget --accept-source-agreements --accept-package-agreements --override "--wait --passive --norestart --config `"$config`""
        $code = $LASTEXITCODE
    }
    if ($code -eq 3010) { Write-Warning "Reboot required to finish MSVC setup." }
    elseif ($code -ne 0) { Write-Warning "MSVC Build Tools setup exited with code $code" }
}

# Put cl.exe / link.exe / rc.exe on the user PATH and save INCLUDE / LIB / LIBPATH.
# CC is intentionally not set. Run this script again after a Visual Studio update.
function Set-MsvcEnv {
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    $vs = $null
    if (Test-Path $vswhere) {
        $vs = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    }
    if (-not $vs) { Write-Warning "MSVC not found: cl.exe was not added to PATH."; return }

    # Drop values saved by a previous run so that old versions do not pile up
    $pattern = "\\VC\\Tools\\MSVC\\|\\Windows Kits\\10\\bin\\"
    $env:Path = @($env:Path -split ";" | Where-Object { $_ -and $_ -notmatch $pattern }) -join ";"
    Remove-Item Env:INCLUDE, Env:LIB, Env:LIBPATH, Env:VSCMD_VER -ErrorAction SilentlyContinue

    Import-Module "$vs\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
    Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments "-arch=x64 -host_arch=x64 -no_logo" | Out-Null
    if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) { Write-Warning "cl.exe not found in the developer shell."; return }

    foreach ($name in "INCLUDE", "LIB", "LIBPATH") {
        $value = [Environment]::GetEnvironmentVariable($name, "Process")
        if ($value) { [Environment]::SetEnvironmentVariable($name, $value, "User") }
    }
    $msvc = @($env:Path -split ";" | Where-Object { $_ -match $pattern })
    $user = @([Environment]::GetEnvironmentVariable("Path", "User") -split ";" | Where-Object { $_ -and $_ -notmatch $pattern })
    # Appended at the end so that mise shims keep priority
    [Environment]::SetEnvironmentVariable("Path", (@($user + $msvc) | Select-Object -Unique) -join ";", "User")
    Write-Host "MSVC: $((Get-Command cl.exe).Source)" -ForegroundColor Green
}

# Move old data to the new XDG location; never overwrite
function Move-IfNeeded {
    param([Parameter(Mandatory)][string]$Old, [Parameter(Mandatory)][string]$New)
    if (-not (Test-Path -LiteralPath $Old)) { return }
    if (Test-Path -LiteralPath $New) { Write-Warning "Not moved (both exist): $Old / $New"; return }
    try {
        New-Item -ItemType Directory -Force -Path (Split-Path $New) | Out-Null
        Move-Item -LiteralPath $Old -Destination $New
        Write-Host "Moved: $Old -> $New" -ForegroundColor Yellow
    }
    catch { Write-Warning "Move failed: $Old ($($_.Exception.Message))" }
}

function Get-MiseMissing {
    $json = mise ls --missing --json | Out-String
    if ($LASTEXITCODE -ne 0 -or -not $json.Trim()) { throw "Could not list missing mise tools." }
    ($json | ConvertFrom-Json).PSObject.Properties | ForEach-Object Name
}

# Repeat until everything is installed, or a round makes no progress
function Install-MiseTools {
    param([int]$MaxRounds = 5)
    mise install --yes
    Sync-MiseEnv
    try { $missing = @(Get-MiseMissing) }
    catch { Write-Host "Skipped the retries: $($_.Exception.Message)" -ForegroundColor Yellow; return }

    for ($round = 1; $missing.Count -gt 0 -and $round -le $MaxRounds; $round++) {
        Write-Host "Retry $round : $($missing -join ", ")" -ForegroundColor Yellow
        # One by one, so that a single failure does not block the others
        foreach ($tool in $missing) { mise install --yes $tool }
        Sync-MiseEnv
        $before = $missing.Count
        try { $missing = @(Get-MiseMissing) }
        catch { Write-Host "Stopped the retries: $($_.Exception.Message)" -ForegroundColor Yellow; return }
        if ($missing.Count -ge $before) { break }
    }
    if ($missing.Count -gt 0) { Write-Warning "Still missing: $($missing -join ", ")" }
}

function Test-MiseCommand {
    param([Parameter(Mandatory)][string]$Name)
    $ErrorActionPreference = "Continue"
    mise which $Name *> $null
    $LASTEXITCODE -eq 0
}

function Install-Font {
    $dir = Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
    $families = "Neon", "Argon", "Xenon", "Radon", "Krypton"
    $missingFonts = @($families | Where-Object {
        -not (Test-Path -LiteralPath (Join-Path $dir "Moralerspace$_-Regular.ttf"))
    })
    if ($missingFonts.Count -eq 0) { return }

    Write-Host "Installing Moralerspace (missing: $($missingFonts -join ", "))" -ForegroundColor Cyan

    $headers = @{ "User-Agent" = "PowerShell-Setup-Script" }
    $downloadUrl = $null

    try {
        $release = Invoke-RestMethod "https://api.github.com/repos/yuru7/moralerspace/releases/latest" -Headers $headers
        $asset = $release.assets | Where-Object name -match "^Moralerspace_v.*\.zip$" | Select-Object -First 1
        if ($asset) { $downloadUrl = $asset.browser_download_url }
    }
    catch {
        Write-Warning "GitHub API failed ($($_.Exception.Message)). Falling back to web redirect..."
    }

    if (-not $downloadUrl) {
        try {
            # curl.exe: do not follow the redirect, print only the Location header value
            $location = & curl.exe -sS --max-time 30 -A "PowerShell-Setup-Script" -o NUL -w "%{redirect_url}" "https://github.com/yuru7/moralerspace/releases/latest"
            if ($LASTEXITCODE -ne 0) { throw "curl.exe exited with code $LASTEXITCODE" }
            if ($location -match "/tag/(v[\d\.]+)$") {
                $tag = $Matches[1]
                $downloadUrl = "https://github.com/yuru7/moralerspace/releases/download/$tag/Moralerspace_$tag.zip"
            }
        }
        catch {
            Write-Warning "Fallback redirect check failed: $($_.Exception.Message)"
        }
    }

    if (-not $downloadUrl) {
        Write-Warning "Font download URL could not be resolved. Skipping font installation."
        return
    }

    $tmp = Join-Path $env:TEMP "moralerspace-$(Get-Random)"
    New-Item -ItemType Directory -Force -Path $tmp, $dir | Out-Null
    try {
        Invoke-WebRequest $downloadUrl -OutFile "$tmp\font.zip" -UseBasicParsing -Headers $headers
        Expand-Archive "$tmp\font.zip" $tmp -Force
        $key = "HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts"
        if (-not (Test-Path $key)) { New-Item -Path $key -Force | Out-Null }

        foreach ($font in Get-ChildItem $tmp -Recurse -Filter "Moralerspace*-*.ttf") {
            $dest = Join-Path $dir $font.Name
            # Leave installed fonts alone (they may be in use); copy only what is missing
            if (Test-Path -LiteralPath $dest) { continue }
            try {
                Copy-Item $font.FullName $dest -Force
                New-ItemProperty -Path $key -Name "$($font.BaseName) (TrueType)" -Value $dest -PropertyType String -Force | Out-Null
            }
            catch { Write-Warning "Font skipped: $($font.Name) ($($_.Exception.Message))" }
        }
        Write-Host "Installed Moralerspace fonts." -ForegroundColor Green
    }
    finally {
        Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Ensure-MiseOnPath {
    param([switch]$Deep)
    if (Get-Command mise -ErrorAction SilentlyContinue) { return $true }

    # Known winget locations first (machine scope, then user scope)
    $roots = @(
        "$env:ProgramFiles\WinGet\Links",
        "$env:ProgramFiles\WinGet\Packages",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links",
        "$env:LOCALAPPDATA\Microsoft\WinGet\Packages",
        "$env:XDG_DATA_HOME\mise"
    )
    if ($Deep) {
        Write-Host "Searching for mise.exe (this can take a while)..." -ForegroundColor Yellow
        $roots += $env:ProgramFiles, ${env:ProgramFiles(x86)}, $env:ProgramData, "$env:LOCALAPPDATA\Programs", "$env:LOCALAPPDATA\mise"
    }

    foreach ($root in @($roots | Where-Object { $_ -and (Test-Path -LiteralPath $_) })) {
        $exe = Get-ChildItem -LiteralPath $root -Filter "mise.exe" -Recurse -ErrorAction SilentlyContinue |
            Select-Object -First 1 -ExpandProperty FullName
        if (-not $exe) { continue }

        $foundDir = Split-Path $exe -Parent
        Update-Path -ExtraPaths @($foundDir)

        # Save to the user PATH only when neither the machine nor the user PATH has it yet
        $known = @(
            foreach ($scope in "Machine", "User") {
                [Environment]::GetEnvironmentVariable("Path", $scope) -split ";" | ForEach-Object { $_.Trim().TrimEnd("\") }
            }
        )
        if ($known -notcontains $foundDir.TrimEnd("\")) {
            $userParts = @([Environment]::GetEnvironmentVariable("Path", "User") -split ";" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            [Environment]::SetEnvironmentVariable("Path", (@($userParts + $foundDir) | Select-Object -Unique) -join ";", "User")
            Write-Host "Added mise directory to PATH: $foundDir" -ForegroundColor Green
        }
        return [bool](Get-Command mise -ErrorAction SilentlyContinue)
    }
    return $false
}

# winget may list jdx.mise as installed although mise.exe is gone: search wider, then reinstall
function Resolve-Mise {
    if (Ensure-MiseOnPath) { return $true }
    if (Ensure-MiseOnPath -Deep) { return $true }

    Write-Host "mise.exe not found. Reinstalling jdx.mise with winget --force." -ForegroundColor Yellow
    $ErrorActionPreference = "Continue"
    $install = "install", "--id", "jdx.mise", "--exact", "--source", "winget", "--accept-source-agreements", "--accept-package-agreements", "--disable-interactivity", "--force"
    & winget @install --scope machine
    if ($LASTEXITCODE -ne 0) { & winget @install }
    Update-Path
    if (Ensure-MiseOnPath) { return $true }

    Write-Warning "mise.exe is still missing. Details for debugging:"
    & winget list --id jdx.mise --exact --accept-source-agreements --disable-interactivity
    foreach ($dir in "$env:ProgramFiles\WinGet\Links", "$env:ProgramFiles\WinGet\Packages", "$env:LOCALAPPDATA\Microsoft\WinGet\Links", "$env:LOCALAPPDATA\Microsoft\WinGet\Packages") {
        Write-Host ("  {0} exists: {1}" -f $dir, (Test-Path -LiteralPath $dir)) -ForegroundColor Yellow
    }
    return $false
}

# Neovim Python environment: a failure is shown in yellow and the script goes on
function Install-NvimPythonEnv {
    try {
        if (-not (Test-MiseCommand uv)) { throw "uv is not available" }
        $venv = "$HOME\.venvs\nvim"
        $python = "$venv\Scripts\python.exe"

        # python.exe can exist while its base Python is gone: run it to check, and rebuild if broken
        $healthy = $false
        if (Test-Path $python) {
            & $python -c "pass" 2>$null
            $healthy = ($LASTEXITCODE -eq 0)
        }
        if (-not $healthy) {
            if (Test-Path $venv) { Remove-Item $venv -Recurse -Force }
            mise exec -- uv venv $venv
            if ($LASTEXITCODE -ne 0) { throw "uv venv failed (exit code $LASTEXITCODE)" }
        }
        mise exec -- uv pip install --python $python pynvim ipykernel jupytext
        if ($LASTEXITCODE -ne 0) { throw "uv pip install failed (exit code $LASTEXITCODE)" }
        Sync-MiseEnv
    }
    catch {
        Write-Host "Neovim Python environment was not set up: $($_.Exception.Message)" -ForegroundColor Yellow
    }
}

# Symlinks need admin rights: relaunch elevated
if (-not (IsAdmin)) {
    if (-not $PSCommandPath) { throw "Save this script to a file, then run it with -File." }
    # Full path to Windows PowerShell: also works when started from ISE or pwsh
    $shell = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    try {
        Start-Process $shell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    }
    catch {
        Write-Warning "Could not start as administrator: $($_.Exception.Message)"
        Write-Warning "Right-click Start > 'Terminal (Admin)', then run:"
        Write-Warning "powershell -ExecutionPolicy Bypass -File `"$PSCommandPath`""
        Wait-Key
    }
    return
}

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
    throw "winget not found. Install 'App Installer' from the Microsoft Store."
}

# Windows PowerShell 5.1: only install PowerShell 7 and hand over to it
if ($PSVersionTable.PSVersion.Major -lt 7) {
    Install-WingetPackage "Microsoft.PowerShell"
    Update-Path
    $pwsh = (Get-Command pwsh -ErrorAction SilentlyContinue).Source
    if (-not $pwsh) { throw "pwsh not found. Restart the terminal and run again." }
    # New window (inherits admin rights), then close Windows PowerShell
    Start-Process $pwsh -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    exit
}

# From here on: elevated PowerShell 7 (everything else, MSVC included, is installed here)
Write-Host "Running in PowerShell $($PSVersionTable.PSVersion)" -ForegroundColor Cyan

# Keep a log of everything shown here, to share when something fails
try {
    $LogPath = Join-Path $env:TEMP "dotfiles-setup.log"
    Start-Transcript -Path $LogPath -Append | Out-Null
    Write-Host "Log: $LogPath" -ForegroundColor DarkGray
}
catch { $LogPath = $null }

# XDG Base Directory
Set-UserEnv XDG_CONFIG_HOME "$HOME\.config"
Set-UserEnv XDG_DATA_HOME   "$HOME\.local\share"
Set-UserEnv XDG_STATE_HOME  "$HOME\.local\state"
Set-UserEnv XDG_CACHE_HOME  "$HOME\.cache"
# yazi ignores XDG_CONFIG_HOME on Windows
Set-UserEnv YAZI_CONFIG_HOME "$env:XDG_CONFIG_HOME\yazi"
# zoxide
Set-UserEnv _ZO_DATA_DIR          "$env:XDG_DATA_HOME\zoxide"
Set-UserEnv UV_CACHE_DIR          "$env:XDG_CACHE_HOME\uv"
Set-UserEnv UV_PYTHON_INSTALL_DIR "$env:XDG_DATA_HOME\uv\python"
Set-UserEnv UV_TOOL_DIR           "$env:XDG_DATA_HOME\uv\tools"
Set-UserEnv NPM_CONFIG_USERCONFIG "$env:XDG_CONFIG_HOME\npm\npmrc"
Set-UserEnv NPM_CONFIG_CACHE      "$env:XDG_CACHE_HOME\npm"
# rustup, cargo
Set-UserEnv CARGO_HOME  "$env:XDG_DATA_HOME\cargo"
Set-UserEnv RUSTUP_HOME "$env:XDG_DATA_HOME\rustup"

Move-IfNeeded "$env:APPDATA\GitHub CLI" "$env:XDG_CONFIG_HOME\gh"
Move-IfNeeded "$env:LOCALAPPDATA\GitHub CLI\extensions" "$env:XDG_DATA_HOME\gh\extensions"
Move-IfNeeded "$HOME\.npmrc" $env:NPM_CONFIG_USERCONFIG
Move-IfNeeded "$env:LOCALAPPDATA\nvim-data" "$env:XDG_DATA_HOME\nvim-data"
foreach ($d in "shada", "undo", "view", "swap") {
    Move-IfNeeded "$env:XDG_DATA_HOME\nvim-data\$d" "$env:XDG_STATE_HOME\nvim-data\$d"
}

$oldDb = "$env:LOCALAPPDATA\zoxide\db.zo"
$newDb = "$env:_ZO_DATA_DIR\db.zo"
if ((Test-Path $oldDb) -and -not (Test-Path $newDb)) {
    New-Item -ItemType Directory -Force -Path $env:_ZO_DATA_DIR | Out-Null
    Move-Item $oldDb $newDb
}

# Execution policy
try {
    Set-ExecutionPolicy -ExecutionPolicy RemoteSigned -Scope CurrentUser -Force
}
catch {
    # Saved, but overridden in this process by "-ExecutionPolicy Bypass"
    if ($_.FullyQualifiedErrorId -notlike "ExecutionPolicyOverride*") { throw }
}

# winget packages
$hadMise = [bool](Get-Command mise -ErrorAction SilentlyContinue)
foreach ($package in $WingetPackages) { Install-WingetPackage @package }
Update-Path

# Restart the shell once after installing mise, then continue in the new window.
# Done before WezTerm / MSVC so that those are installed only once, in the final session.
if (-not $hadMise -and -not $Restarted) {
    Write-Host "Restarting PowerShell to load mise" -ForegroundColor Cyan
    # Release the log file so that the new window can append to it
    try { Stop-Transcript | Out-Null } catch {}
    Start-Process (Join-Path $PSHOME "pwsh.exe") -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -Restarted"
    exit
}

# WezTerm nightly, MSVC
Install-WezTerm
Install-BuildTools
Update-Path
Ensure-PhpOnPath

# Symlinks
foreach ($link in @(Get-Links)) {
    New-Symlink -Source (Join-Path $PSScriptRoot $link.Source) -Path $link.Path
}

# MSVC environment: before mise install, because some tools may need cl.exe
Set-MsvcEnv

# mise tools
Set-Location $HOME
if (-not (Resolve-Mise)) {
    throw "mise not found on PATH. Restart the terminal and run again."
}

Sync-MiseEnv
Install-MiseTools
Set-UserEnv MISE_DISABLE_TOOLS php

# Rust: MSVC host (rustup comes from mise, so this runs after the tools are installed)
if (-not (Test-Path -LiteralPath "$env:CARGO_HOME\bin\rustup.exe")) {
    mise install --force --yes rust
    if ($LASTEXITCODE -ne 0) { Write-Warning "Rust reinstall failed." }
    Sync-MiseEnv
}
if (Get-Command rustup -ErrorAction SilentlyContinue) {
    rustup set default-host x86_64-pc-windows-msvc
    if ($LASTEXITCODE -ne 0) { Write-Warning "rustup set default-host failed." }
}

Install-NvimPythonEnv

Install-Font

Write-Host "Done. Check the warnings above, then restart your terminal." -ForegroundColor Green
if ($LogPath) { Write-Host "Log: $LogPath" -ForegroundColor DarkGray }
Wait-Key
