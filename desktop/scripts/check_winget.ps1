# CI check of the winget manifests (see .github/workflows/winget.yml): validate, install, upgrade over an older
# release (with AI apps connected, and with babelscribe-mcp.exe running) and uninstall, all through winget.
#
#   check_winget.ps1 -Manifest packaging/winget
#
# FOR A THROW-AWAY GITHUB RUNNER ONLY: it installs and uninstalls babelscribe and writes AI-app settings in the user's
# folders. It refuses to run anywhere else, and where babelscribe is already installed.
param(
  [Parameter(Mandatory)] [string] $Manifest,
  [string] $OldVersion = "0.6.0"          # any earlier release with babelscribe-setup.exe: what people upgrade from
)
$ErrorActionPreference = "Stop"
if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") {
  throw "check_winget.ps1 runs only on a GitHub-hosted runner: it installs and uninstalls babelscribe"
}
$dir = Join-Path $env:LOCALAPPDATA "babelscribe"
$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\babelscribe"
if ((Test-Path $dir) -or (Test-Path $key)) { throw "babelscribe is already installed here: this check would remove it" }
$here = $PSScriptRoot
$engine = Join-Path $dir "babelscribe-engine.exe"
$work = Join-Path $env:RUNNER_TEMP "winget-check"
New-Item -ItemType Directory -Force $work | Out-Null
$script:failed = @()

function Check($ok, $what) {
  if ($ok) { Write-Host "ok    $what" } else { Write-Host "FAIL  $what"; $script:failed += $what }
}
function Need($ok, $what) { Check $ok $what; if (-not $ok) { Finish } }
function Finish {
  if ($script:failed.Count) { throw ("$($script:failed.Count) check(s) failed:`n  " + ($script:failed -join "`n  ")) }
}

function Save-Screen($path) {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
  $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose(); $bmp.Dispose()
}
$script:shots = 0

# winget with a time limit: a window nobody can click must fail the check, not hang the job
function Invoke-Winget([string[]] $arguments, [int] $seconds = 600) {
  $out = Join-Path $work "winget.out"; $err = Join-Path $work "winget.err"
  Write-Host "> winget $($arguments -join ' ')"
  $p = Start-Process (Get-Command winget).Source -ArgumentList $arguments -PassThru -NoNewWindow `
    -RedirectStandardOutput $out -RedirectStandardError $err
  $null = $p.Handle                        # without this PowerShell loses the exit code
  $done = $p.WaitForExit($seconds * 1000)
  if (-not $done) {
    Write-Host "winget did not finish in $seconds s. Windows open:"
    Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object { Write-Host "   $($_.ProcessName): $($_.MainWindowTitle)" }
    $script:shots++
    try { Save-Screen (Join-Path $work "stuck-$($script:shots).png") } catch { Write-Host "no screenshot: $_" }
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    Get-Process | Where-Object { $_.ProcessName -match "^(Un_[A-Z]|uninstall|babelscribe-setup)" } | Stop-Process -Force -ErrorAction SilentlyContinue
  }
  Get-Content $out, $err -ErrorAction SilentlyContinue | Where-Object { $_ -match "\w{3}" } | ForEach-Object { Write-Host "   $_" }
  [pscustomobject]@{ Done = $done; Code = $(if ($done) { $p.ExitCode } else { $null }) }
}
$quiet = @("--silent", "--accept-source-agreements", "--disable-interactivity")
function Invoke-Install($from) { Invoke-Winget (@("install", "--manifest", $from, "--accept-package-agreements") + $quiet) }
function Invoke-Upgrade($from, [string[]] $more = @()) { Invoke-Winget (@("upgrade", "--manifest", $from, "--accept-package-agreements") + $quiet + $more) }
function Invoke-Uninstall($from) { Invoke-Winget (@("uninstall", "--manifest", $from) + $quiet) 180 }

function Installed-Version { (Get-ItemProperty $key -ErrorAction SilentlyContinue).DisplayVersion }
function Wait-Gone {
  for ($i = 0; $i -lt 120 -and ((Test-Path $dir) -or (Test-Path $key)); $i++) { Start-Sleep -Milliseconds 500 }
  -not ((Test-Path $dir) -or (Test-Path $key))
}
# between scenarios: whatever the last one left, start from a computer without babelscribe
function Clear-Install {
  Get-Process babelscribe, babelscribe-engine, babelscribe-mcp -ErrorAction SilentlyContinue | Stop-Process -Force
  $un = Join-Path $dir "uninstall.exe"
  if (Test-Path $un) { Start-Process $un -ArgumentList "/S" -Wait; $null = Wait-Gone }
  if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
  if (Test-Path $key) { Remove-Item $key -Recurse -Force }
}
function Snapshot {
  $files = @{}
  Get-ChildItem $dir -Recurse -File | ForEach-Object { $files[$_.FullName.Substring($dir.Length + 1)] = (Get-FileHash $_.FullName).Hash }
  $files
}
# the installed folder against a clean install of the new version
function Compare-Install($clean, $what) {
  $now = Snapshot
  $missing = @($clean.Keys | Where-Object { -not $now.ContainsKey($_) })
  $changed = @($clean.Keys | Where-Object { $now.ContainsKey($_) -and $now[$_] -ne $clean[$_] })
  $extra = @($now.Keys | Where-Object { -not $clean.ContainsKey($_) })
  Check ($missing.Count -eq 0) "${what}: no file of the new version is missing ($($missing.Count): $(($missing | Sort-Object | Select-Object -First 8) -join ', '))"
  Check ($changed.Count -eq 0) "${what}: every file is the new version's ($($changed.Count) are not: $(($changed | Sort-Object | Select-Object -First 8) -join ', '))"
  Check ($extra.Count -eq 0) "${what}: no file of the old version is left over ($($extra.Count): $(($extra | Sort-Object | Select-Object -First 20) -join ', '))"
}
function Connections($step, $what) {
  if ($step -eq "prepare") { python (Join-Path $here "check_connect_uninstall.py") prepare $engine }
  else { python (Join-Path $here "check_connect_uninstall.py") $step }
  Check ($LASTEXITCODE -eq 0) $what
}

# ---- winget itself, and the manifests ------------------------------------------------------------------------------
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "this runner has no winget" }
Write-Host "winget $(winget --version)"
winget settings --enable LocalManifestFiles --disable-interactivity        # this runner only; needs an administrator
Need ($LASTEXITCODE -eq 0) "local manifests are allowed on this runner"
$new = (Resolve-Path $Manifest).Path
winget validate --manifest $new --disable-interactivity
Need ($LASTEXITCODE -eq 0) "winget validate accepts $Manifest"
$version = [regex]::Match((Get-Content (Join-Path $new "phonology024.babelscribe.yaml") -Raw), "(?m)^PackageVersion: (\S+)").Groups[1].Value
Need ($version -and $version -ne $OldVersion) "the manifest is for $version, the upgrade test starts from $OldVersion"

# the same manifests, pointing at the older release
$old = Join-Path $work "old"
New-Item -ItemType Directory -Force $old | Out-Null
$sums = (Invoke-WebRequest "https://github.com/phonology024/babelscribe/releases/download/v$OldVersion/SHA256SUMS-desktop.txt" -UseBasicParsing).Content
if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
$oldSha = [regex]::Match($sums, "([0-9a-f]{64})\s+babelscribe-setup\.exe").Groups[1].Value.ToUpper()
Need ($oldSha.Length -eq 64) "the checksum of the $OldVersion installer"
Get-ChildItem $new -Filter *.yaml | ForEach-Object {
  $text = (Get-Content $_.FullName -Raw).Replace($version, $OldVersion)
  $text = $text -replace "InstallerSha256: [0-9A-Fa-f]{64}", "InstallerSha256: $oldSha"
  Set-Content (Join-Path $old $_.Name) $text -Encoding ascii
}

# ---- 0. what Windows does with a local manifest -----------------------------------------------------------------------
Write-Host "`n== 0. install from the local manifest with Windows as it comes"
$r = Invoke-Winget (@("install", "--manifest", $new, "--accept-package-agreements") + $quiet) 150
Write-Host "result: finished $($r.Done), exit $($r.Code), Apps list '$(Installed-Version)'"
Clear-Install
$env:SEE_MASK_NOZONECHECKS = "1"           # this process and what it starts, on this throw-away runner

# ---- 1. a clean install --------------------------------------------------------------------------------------------
Write-Host "`n== 1. clean install of $version"
$r = Invoke-Install $new                          # winget checks the download against InstallerSha256
Need ($r.Done -and $r.Code -eq 0) "winget install succeeds ($($r.Code))"
$why = $null
try { & (Join-Path $here "check_install.ps1") -Step installed -Version $version } catch { $why = "$_" }
Check (-not $why) "the files, shortcuts and Apps list entry are as expected, for this user only $why"
Check (-not (Get-Process babelscribe -ErrorAction SilentlyContinue)) "a winget install does not start the app"
$list = winget list --id ARP\User\X64\babelscribe --accept-source-agreements --disable-interactivity | Out-String
Check ($list -match [regex]::Escape($version)) "winget list sees babelscribe $version"
$clean = Snapshot

Write-Host "`n== 2. winget uninstall"
Connections "prepare" "AI apps connected before the uninstall"
$r = Invoke-Uninstall $new
Check ($r.Done -and $r.Code -eq 0) "winget uninstall finishes by itself, with no window to click (finished: $($r.Done), exit $($r.Code))"
Check (Wait-Gone) "it removed the program and the Apps list entry"
if ($r.Done -and -not (Test-Path $engine)) { Connections "verify" "a real uninstall takes babelscribe out of the AI apps" }
Clear-Install

# ---- 3. upgrade over the older release, with AI apps connected -----------------------------------------------------
Write-Host "`n== 3. winget upgrade $OldVersion -> $version with AI apps connected"
$r = Invoke-Install $old
Need ($r.Done -and $r.Code -eq 0 -and (Installed-Version) -eq $OldVersion) "$OldVersion installed through winget"
Connections "prepare" "AI apps connected to $OldVersion"
$r = Invoke-Upgrade $new
Check ($r.Done -and $r.Code -eq 0) "winget upgrade succeeds ($($r.Code))"
Check ((Installed-Version) -eq $version) "the Apps list says $version ($(Installed-Version))"
Connections "kept" "the upgrade left every AI app connected"
Compare-Install $clean "upgrade"
Clear-Install

# ---- 4. upgrade while an AI app has babelscribe-mcp.exe running ----------------------------------------------------
Write-Host "`n== 4. winget upgrade while babelscribe-mcp.exe is running"
$r = Invoke-Install $old
Need ($r.Done -and $r.Code -eq 0) "$OldVersion installed again"
$psi = New-Object System.Diagnostics.ProcessStartInfo (Join-Path $dir "babelscribe-mcp.exe")
$psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true
$mcp = [System.Diagnostics.Process]::Start($psi)
$mcp.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"ci","version":"1"}}}')
$mcp.StandardInput.Flush()
$answer = $mcp.StandardOutput.ReadLineAsync()
Need ($answer.Wait(90000) -and $answer.Result -match '"serverInfo"') "babelscribe-mcp.exe $OldVersion is running and answering"
$r = Invoke-Upgrade $new
Write-Host "result: finished $($r.Done), exit $($r.Code), Apps list $(Installed-Version), MCP server still running: $(-not $mcp.HasExited)"
$ok = $r.Done -and $r.Code -eq 0
if ($ok) {
  Check ((Installed-Version) -eq $version) "an upgrade that reports success is registered as $version"
  Compare-Install $clean "upgrade with the MCP server running"
} else {
  Check ((Installed-Version) -eq $OldVersion) "an upgrade that fails leaves $OldVersion registered ($(Installed-Version))"
  $v = & $engine --version 2>&1 | Out-String
  Check ($LASTEXITCODE -eq 0 -and $v -match [regex]::Escape($OldVersion)) "and $OldVersion still runs ($($v.Trim()))"
}
if (-not $mcp.HasExited) { $mcp.Kill(); $null = $mcp.WaitForExit(15000) }
Clear-Install

# ---- 5. upgrade that uninstalls first (winget upgrade --uninstall-previous) ----------------------------------------
Write-Host "`n== 5. winget upgrade --uninstall-previous with AI apps connected"
$r = Invoke-Install $old
Need ($r.Done -and $r.Code -eq 0) "$OldVersion installed again"
Connections "prepare" "AI apps connected to $OldVersion"
$r = Invoke-Upgrade $new @("--uninstall-previous")
Check ($r.Done -and $r.Code -eq 0) "it finishes by itself ($($r.Done), $($r.Code))"
Check ((Installed-Version) -eq $version) "the Apps list says $version ($(Installed-Version))"
if (Test-Path $engine) { Connections "kept" "an upgrade that uninstalls first leaves every AI app connected" }
Clear-Install

Finish
Write-Host "`nall winget checks passed"
