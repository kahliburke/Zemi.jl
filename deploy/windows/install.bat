@echo off
rem Installs Zemi and what it uses on Windows, for this account only: no administrator rights needed.
rem
rem   install.bat               the released Zemi
rem   install.bat BRANCH        Zemi from a branch of github.com/kahliburke/Zemi.jl
rem   install.bat C:\path\Zemi  Zemi from a checkout on this machine
rem
rem Each of these is skipped where this account already has it: Julia, Ollama (search by meaning),
rem Git and Claude Code (agents that summarize). Kaimon and Zemi are installed or updated to their
rem latest releases (Zemi as named, when a branch or checkout is given), and Kaimon sets itself up to
rem run Zemi on one person's machine.
rem Programs go in %LOCALAPPDATA%\Programs, and their folders on this account's PATH.
rem The rest of this file is PowerShell, run as a command rather than a script file, which policies
rem against running scripts leave alone.
set "ZEMI_SOURCE=%~1"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$t = [IO.File]::ReadAllText('%~f0'); iex $t.Substring($t.IndexOf('#' + '#POWERSHELL'))"
exit /b %errorlevel%

##POWERSHELL
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'                  # downloads are many times slower with it
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$Programs = Join-Path $env:LOCALAPPDATA 'Programs'
$Work = Join-Path $env:TEMP 'zemi-install'
New-Item -ItemType Directory -Force $Programs, $Work | Out-Null
$Done = @()

function Step($text) { Write-Host "`n== $text" -ForegroundColor Cyan }
function Have($command) { [bool](Get-Command $command -ErrorAction SilentlyContinue) }
function Get-File($url, $name) {
    $out = Join-Path $Work $name
    Write-Host "Downloading $url"
    Invoke-WebRequest -UseBasicParsing $url -OutFile $out
    return $out
}
# This account's PATH, for new terminals, and this one's, for the steps after.
function Add-Path($dir) {
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    if (-not $user) { $user = '' }
    if (($user -split ';') -notcontains $dir) {
        [Environment]::SetEnvironmentVariable('Path', (($dir, $user) -join ';').TrimEnd(';'), 'User')
    }
    if (($env:Path -split ';') -notcontains $dir) { $env:Path = "$dir;$env:Path" }
}
# The one folder a zip holds, moved to $Programs.
function Install-Zip($zip, $name) {
    $tmp = Join-Path $Work $name
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    Expand-Archive $zip $tmp
    $inner = Get-ChildItem $tmp | Select-Object -First 1
    $dest = Join-Path $Programs $inner.Name
    Remove-Item -Recurse -Force $dest -ErrorAction SilentlyContinue
    Move-Item $inner.FullName $dest
    return $dest
}

Step 'Julia'
if (Have julia) { Write-Host "Found $((Get-Command julia).Source)" } else {
    $versions = Invoke-RestMethod https://julialang-s3.julialang.org/bin/versions.json
    $latest = $versions.PSObject.Properties | Where-Object { $_.Value.stable } |
        Sort-Object { [version]$_.Name } | Select-Object -Last 1
    $file = $latest.Value.files | Where-Object { $_.os -eq 'winnt' -and $_.arch -eq 'x86_64' -and $_.extension -eq 'zip' } |
        Select-Object -First 1
    $dir = Install-Zip (Get-File $file.url 'julia.zip') 'julia'
    Add-Path (Join-Path $dir 'bin')
    $Done += "Julia $($latest.Name)"
}

Step 'Ollama'
if (Have ollama) { Write-Host "Found $((Get-Command ollama).Source)" } else {
    # Its installer installs for this account when it has no administrator rights, and starts it.
    $setup = Get-File https://ollama.com/download/OllamaSetup.exe 'OllamaSetup.exe'
    Start-Process -Wait $setup '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES'
    Add-Path (Join-Path $Programs 'Ollama')
    $Done += 'Ollama'
}
# Ollama serves from its tray program: started now, and at each sign-in from this account's Startup folder.
$app = Join-Path (Split-Path (Get-Command ollama).Source) 'ollama app.exe'
if (Test-Path $app) {
    $startup = Join-Path ([Environment]::GetFolderPath('Startup')) 'Ollama.lnk'
    if (-not (Test-Path $startup)) {
        $link = (New-Object -ComObject WScript.Shell).CreateShortcut($startup)
        $link.TargetPath = $app
        $link.Save()
    }
    if (-not (Get-Process 'ollama app' -ErrorAction SilentlyContinue)) { Start-Process $app }
}
# The embedding model Zemi's search uses by default, which Kaimon's code search is set to use too.
# Ollama's own server serves the download when its tray program has not started one.
function Ollama-Up { try { Invoke-RestMethod http://127.0.0.1:11434/api/version | Out-Null; $true } catch { $false } }
for ($i = 0; $i -lt 15 -and -not (Ollama-Up); $i++) { Start-Sleep 2 }
if (-not (Ollama-Up)) { Start-Process -WindowStyle Hidden ollama serve; for ($i = 0; $i -lt 15 -and -not (Ollama-Up); $i++) { Start-Sleep 2 } }
foreach ($model in 'qwen3-embedding:4b') {
    & ollama pull $model
    if ($LASTEXITCODE -ne 0) { throw "Downloading $model failed" }
}

Step 'Git'
# Claude Code runs its commands in Git's bash.
if (Have git) { $git = Split-Path (Split-Path (Get-Command git).Source) } else {
    $release = Invoke-RestMethod https://api.github.com/repos/git-for-windows/git/releases/latest
    $asset = $release.assets | Where-Object { $_.name -match '^PortableGit-.*-64-bit\.7z\.exe$' } | Select-Object -First 1
    $exe = Get-File $asset.browser_download_url 'PortableGit.7z.exe'
    $git = Join-Path $Programs 'PortableGit'
    Start-Process -Wait $exe "-o`"$git`"", '-y'
    Add-Path (Join-Path $git 'cmd')
    $Done += $asset.name -replace '\.7z\.exe$'
}
$bash = Join-Path $git 'bin\bash.exe'
if (Test-Path $bash) {
    [Environment]::SetEnvironmentVariable('CLAUDE_CODE_GIT_BASH_PATH', $bash, 'User')
    $env:CLAUDE_CODE_GIT_BASH_PATH = $bash
}

Step 'Claude Code'
Add-Path (Join-Path $HOME '.local\bin')
if (Have claude) { Write-Host "Found $((Get-Command claude).Source)" } else {
    # In a PowerShell of its own, which its exit on a failure ends rather than this one.
    & powershell -NoProfile -Command 'irm https://claude.ai/install.ps1 | iex'
    if ($LASTEXITCODE -ne 0) { throw 'Installing Claude Code failed' }
    $Done += 'Claude Code'
}

Step 'Kaimon and Zemi'
Add-Path (Join-Path $HOME '.julia\bin')
$source = $env:ZEMI_SOURCE
$zemi = if (-not $source) { 'Pkg.Apps.add("Zemi"); Pkg.Apps.update("Zemi")' }
        elseif (Test-Path $source) { "Pkg.Apps.develop(path = raw`"$((Resolve-Path $source).Path)`")" }
        else { "Pkg.Apps.add(PackageSpec(url = `"https://github.com/kahliburke/Zemi.jl`", rev = raw`"$source`"))" }
$script = Join-Path $Work 'apps.jl'
# Kaimon, and Zemi unless a source is named, at their latest releases: installs already here are
# brought up to them.
Set-Content $script "using Pkg`nPkg.Apps.add(`"Kaimon`")`nPkg.Apps.update(`"Kaimon`")`n$zemi`n"
& julia $script
if ($LASTEXITCODE -ne 0) { throw "Installing Kaimon and Zemi failed" }
$Done += 'Kaimon', 'Zemi'

Step 'Kaimon settings'
# Kaimon sets itself up for one person on their own machine: only this account's programs reach it,
# with no keys; it searches code through Ollama, with the model Zemi uses, and a Qdrant it runs;
# Claude Code reaches its tools, the knowledge base's among them. Settings already there are kept.
$help = & cmd /c 'kaimon --help 2>&1' | Out-String
if ($help -notmatch '--setup-defaults') {
    throw "The Kaimon installed can't set itself up (it is older than 2.15). Update it with: julia -e 'using Pkg; Pkg.Apps.update(`"Kaimon`")', then run this again."
}
& cmd /c 'kaimon --setup-defaults --embedding-model qwen3-embedding:4b'
if ($LASTEXITCODE -ne 0) { throw 'Setting Kaimon up failed' }
# A KaimonGate added to Julia's global environment, which connects every REPL to Kaimon, is updated as
# Kaimon offers when started by hand. A dev or path install is left as it is.
Remove-Item Env:JULIA_PROJECT, Env:JULIA_LOAD_PATH -ErrorAction SilentlyContinue
$script = Join-Path $Work 'gate.jl'
Set-Content $script @'
using Pkg
g = get(Pkg.dependencies(), Base.UUID("5ee84a8c-75bd-412f-a7b8-4e6463aa635f"), nothing)
if g !== nothing && g.is_direct_dep && !g.is_tracking_path
    try Pkg.update("KaimonGate") catch e
        @warn "KaimonGate in the global environment was not updated: run ]update KaimonGate there" exception = e
    end
end
'@
& julia --startup-file=no $script
& zemi kaimon
if ($LASTEXITCODE -ne 0) { throw "Adding Zemi to Kaimon failed" }

Write-Host "`nInstalled: $(if ($Done) { $Done -join ', ' } else { 'nothing new' })" -ForegroundColor Green
Write-Host @"

In a new terminal, which has the PATH this set:
  claude        once, to sign in to Claude Code, for agents that summarize
  kaimon        to run Kaimon, which runs the knowledge base
"@
