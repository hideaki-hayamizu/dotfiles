Set-PSReadLineOption -HistorySaveStyle SaveNothing

if (Get-Command mise -ErrorAction SilentlyContinue) {
    (&mise activate pwsh --shims) | Out-String | Invoke-Expression
}

# yazi uses file.exe bundled with Git for Windows
$fileExe = "$env:ProgramFiles\Git\usr\bin\file.exe"
if (Test-Path $fileExe) { $env:YAZI_FILE_ONE = $fileExe }

$env:EDITOR = "nvim"
$env:GIT_PAGER = "delta"
$env:FZF_DEFAULT_COMMAND = "fd --type f --hidden --follow --exclude .git"

# Completions
$completions = [ordered]@{
    gh     = { gh completion -s powershell }
    rg     = { rg --generate complete-powershell }
    fd     = { fd --gen-completions powershell }
    delta  = { delta --generate-completion powershell }
    uv     = { uv generate-shell-completion powershell }
    uvx    = { uvx --generate-shell-completion powershell }
    rustup = { rustup completions powershell }
    pnpm   = { pnpm completion pwsh }
}
foreach ($name in $completions.Keys) {
    if (Get-Command $name -ErrorAction SilentlyContinue) {
        & $completions[$name] | Out-String | Where-Object { $_.Trim() } | Invoke-Expression
    }
}

if (Get-Command zoxide -ErrorAction SilentlyContinue) {
    Invoke-Expression (& { (zoxide init powershell | Out-String) })
}