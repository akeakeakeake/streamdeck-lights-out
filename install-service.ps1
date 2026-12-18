# Stream Deck Lights Out - Windows service installer
# STATUS: best-effort, UNTESTED on real hardware. Requires admin rights.
#
# Self-contained installer: fetches the code and dependencies when nothing
# is installed yet, then registers the Windows service. The daemon runs from
# BOOT, and the service catches SERVICE_CONTROL_SHUTDOWN so the deck darkens
# before power-off (via the daemon's one-shot mode, --darken-once).
# The small C# wrapper in windows\StreamDeckLightsOutService.cs is compiled
# locally with the .NET Framework compiler that ships with Windows 10/11;
# nothing third-party is downloaded.
#
# Usage (elevated PowerShell 5.1+, from a clone of this repo):
#   powershell -ExecutionPolicy Bypass -File install-service.ps1
#
# Safe to re-run: refreshes a git checkout, reinstalls missing dependencies
# and updates the compiled binary in place.

$ErrorActionPreference = 'Stop'

$Repo        = 'akeakeakeake/streamdeck-lights-out'
$Branch      = if ($env:SDLO_BRANCH) { $env:SDLO_BRANCH } else { 'main' }
$DefaultDir  = Join-Path $env:USERPROFILE '.local\share\streamdeck-lights-out'
$DataDir     = Join-Path $env:ProgramData 'streamdeck-lights-out'
$ServiceName = 'StreamDeckLightsOut'
$DisplayName = 'Stream Deck Lights Out'
$ExeName     = 'StreamDeckLightsOutService.exe'

function Log($m)  { Write-Host "==> $m" -ForegroundColor Cyan }
function Fail($m) { Write-Host "xx $m" -ForegroundColor Red; exit 1 }

# ---------------------------------------------------------------- admin check
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$isAdmin  = (New-Object Security.Principal.WindowsPrincipal($identity)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Fail 'this installer needs admin rights - re-run from an elevated PowerShell' }

if (-not (Get-Command node -ErrorAction SilentlyContinue)) {
    Fail 'node not found - install Node.js LTS first: winget install OpenJS.NodeJS.LTS'
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
    Fail 'npm not found - reinstall Node.js with npm included'
}

# ---------------------------------------------------------------- fetch source
function Fetch-Source($dest) {
    if (Get-Command git -ErrorAction SilentlyContinue) {
        Log "cloning https://github.com/$Repo"
        git clone --depth 1 --branch $Branch "https://github.com/$Repo" $dest
        if ($LASTEXITCODE -ne 0) { Fail "git clone failed (exit $LASTEXITCODE)" }
    } else {
        Log 'downloading source zip (git not found)'
        $zip = Join-Path $env:TEMP 'streamdeck-lights-out.zip'
        Invoke-WebRequest -UseBasicParsing -Uri "https://codeload.github.com/$Repo/zip/refs/heads/$Branch" -OutFile $zip
        $tmp = Join-Path $env:TEMP ("sdl-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
        Expand-Archive -Path $zip -DestinationPath $tmp
        $root = Get-ChildItem $tmp | Select-Object -First 1
        Move-Item -Path $root.FullName -Destination $dest
        Remove-Item $tmp, $zip -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------- locate sources
$SourceDir = $null
foreach ($candidate in @($DefaultDir, $PSScriptRoot)) {
    if ($candidate -and (Test-Path (Join-Path $candidate 'streamdeck-lights-out.mjs'))) {
        $SourceDir = $candidate
        break
    }
}

if (-not $SourceDir) {
    Log "no install found; fetching the code into $DefaultDir"
    if (Test-Path $DefaultDir) {
        $backup = "$DefaultDir.bak.$(Get-Date -Format 'yyyyMMdd-HHmmss')"
        Write-Warning "$DefaultDir exists but doesn't look like this project - moving it aside to $backup"
        Move-Item $DefaultDir $backup
    }
    Fetch-Source $DefaultDir
    $SourceDir = $DefaultDir
} elseif ($SourceDir -eq $DefaultDir -and (Test-Path (Join-Path $SourceDir '.git'))) {
    Log "updating existing checkout in $SourceDir"
    git -C $SourceDir pull --ff-only
}

if (-not (Test-Path (Join-Path $SourceDir 'streamdeck-lights-out.mjs'))) {
    Fail "daemon script missing: $(Join-Path $SourceDir 'streamdeck-lights-out.mjs')"
}

# ---------------------------------------------------------------- dependencies
if (-not (Test-Path (Join-Path $SourceDir 'node_modules\node-hid\package.json'))) {
    Log 'installing npm dependencies (node-hid)'
    Push-Location $SourceDir
    try {
        & npm install --omit=dev --no-audit --no-fund --loglevel=error
        if ($LASTEXITCODE -ne 0) { Fail "npm install failed (exit $LASTEXITCODE)" }
    } finally { Pop-Location }
}

$csFile = $null
foreach ($candidate in @($PSScriptRoot, $SourceDir)) {
    if (-not $candidate) { continue }
    $path = Join-Path $candidate 'windows\StreamDeckLightsOutService.cs'
    if (Test-Path $path) { $csFile = $path; break }
}
if (-not $csFile) {
    # irm|iex has no script root; fetch the single source file instead.
    # Note: this only works while the repo is public (or with git credentials).
    Log 'service source not found locally - downloading it'
    New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
    $csFile = Join-Path $DataDir 'StreamDeckLightsOutService.cs'
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/$Repo/$Branch/windows/StreamDeckLightsOutService.cs" -OutFile $csFile
    } catch { Fail "download failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------- locate csc.exe
$cscDir = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
if (-not (Test-Path (Join-Path $cscDir 'csc.exe'))) {
    $cscDir = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319'
}
$csc = Join-Path $cscDir 'csc.exe'
if (-not (Test-Path $csc)) { Fail '.NET Framework 4.x compiler (csc.exe) not found - unexpected on Windows 10/11' }

# ---------------------------------------------------------------- compile
$service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if ($service) {
    Log 'existing service found - stopping it before replacing the binary (deck goes dark briefly)'
    try { Stop-Service -Name $ServiceName -Force; Start-Sleep -Seconds 1 } catch { }
}

New-Item -ItemType Directory -Force -Path $DataDir | Out-Null
$exe = Join-Path $DataDir $ExeName
Log "compiling service wrapper: $csFile"
& $csc /nologo /target:exe "/out:$exe" "/reference:$cscDir\System.ServiceProcess.dll" $csFile
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $exe)) { Fail 'compilation failed - see the messages above' }

# Tell the service where the code lives.
Set-Content -Path (Join-Path $DataDir 'install-dir.txt') -Value $SourceDir -Encoding ASCII

# ---------------------------------------------------------------- register + start
if (-not $service) {
    Log "registering service: $ServiceName"
    New-Service -Name $ServiceName -DisplayName $DisplayName -StartupType Automatic `
        -BinaryPathName "`"$exe`"" `
        -Description 'Keeps an Elgato Stream Deck bright while the PC is on and dark at shutdown.'
}

Log 'starting the service (the deck should brighten right now)'
try { Start-Service -Name $ServiceName } catch { Fail "service failed to start: $($_.Exception.Message) - check $DataDir\service.log" }
Get-Service -Name $ServiceName | Format-Table Name, Status, StartType -AutoSize

# ---------------------------------------------------------------- done
Write-Host ''
Write-Host '==> Stream Deck Lights Out service installed (best-effort, untested).' -ForegroundColor Green
Write-Host ''
Write-Host '  INSTALLED: the daemon now runs from boot; the deck darkens at shutdown.'
Write-Host "             Logs live in $DataDir"
Write-Host ''
Write-Host '  TEST WITHOUT THE SERVICE:'
Write-Host "     Stop-Service $ServiceName"
Write-Host "     & `"$exe`" --console `"$SourceDir`"    (Ctrl+C darkens the deck and exits)"
Write-Host ''
Write-Host '  UNINSTALL:'
Write-Host "     Stop-Service $ServiceName; sc.exe delete $ServiceName"
Write-Host "     Remove-Item '$DataDir' -Recurse -Force"
Write-Host "     Remove-Item '$SourceDir' -Recurse -Force"
Write-Host ''