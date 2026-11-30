# CI check of the winget manifests: validate, install, upgrade over an older release (with AI apps connected, and with
# babelscribe-mcp.exe running) and uninstall, all through winget.
#
#   check_winget.ps1 -Manifest packaging/winget                                   # the released installer they point at
#   check_winget.ps1 -Manifest packaging/winget -Setup out/babelscribe-setup.exe  # this build's installer instead
#
# With -Setup every check has to pass. Without it, a released installer that writes no QuietUninstallString yet cannot
# pass the checks of what came with that entry; those are reported as warnings.
#
# FOR A THROW-AWAY GITHUB RUNNER ONLY: it installs and uninstalls babelscribe and writes AI-app settings in the user's
# folders. It refuses to run anywhere else, and where babelscribe is already installed.
param(
  [Parameter(Mandatory)] [string] $Manifest,
  [string] $Setup,
  [string] $OldVersion = "0.6.0"          # any earlier release with babelscribe-setup.exe: what people upgrade from
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "installer_checks.ps1")
Assert-NoInstall
$work = Join-Path $env:RUNNER_TEMP "winget-check"
New-Item -ItemType Directory -Force $work | Out-Null
$script:fixed = [bool]$Setup             # does the installer under test have to pass everything?

function Expect($ok, $what) {
  if ($script:fixed) { Check $ok $what }
  elseif ($ok) { Write-Host "ok    $what" }
  else { Write-Host "::warning::the released installer fails this: $what" }
}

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
    Show-Windows
    Save-Screen (Join-Path $work "stuck-$([DateTime]::Now.ToString('HHmmss')).png")
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    Get-Process | Where-Object { $_.ProcessName -match "^(Un_[A-Z]|uninstall|babelscribe-setup)" } | Stop-Process -Force -ErrorAction SilentlyContinue
  }
  $said = @(Get-Content $out, $err -ErrorAction SilentlyContinue | Where-Object { $_ -match "\w{3}" })
  $said | ForEach-Object { Write-Host "   $_" }
  [pscustomobject]@{ Done = $done; Code = $(if ($done) { $p.ExitCode } else { $null }); Said = ($said -join "`n") }
}
$quiet = @("--silent", "--accept-source-agreements", "--disable-interactivity")
function Invoke-Install($from) { Invoke-Winget (@("install", "--manifest", $from, "--accept-package-agreements") + $quiet) }
function Invoke-Upgrade($from, [string[]] $more = @()) { Invoke-Winget (@("upgrade", "--manifest", $from, "--accept-package-agreements") + $quiet + $more) }
function Invoke-Uninstall($from) { Invoke-Winget (@("uninstall", "--manifest", $from) + $quiet) 180 }

# a copy of the manifests for another installer
function Copy-Manifest($name, $version, $url, $sha) {
  $to = Join-Path $work $name
  New-Item -ItemType Directory -Force $to | Out-Null
  Get-ChildItem $source -Filter *.yaml | ForEach-Object {
    $text = (Get-Content $_.FullName -Raw).Replace($released, $version)
    $text = $text -replace "InstallerUrl: \S+", "InstallerUrl: $url"
    $text = $text -replace "InstallerSha256: [0-9A-Fa-f]{64}", "InstallerSha256: $sha"
    Set-Content (Join-Path $to $_.Name) $text -Encoding ascii
  }
  $to
}

$server = $null
try {
  # ---- winget itself, and the manifests ----------------------------------------------------------------------------
  if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw "this runner has no winget" }
  Write-Host "winget $(winget --version)"
  winget settings --enable LocalManifestFiles --disable-interactivity        # this runner only; needs an administrator
  Need ($LASTEXITCODE -eq 0) "local manifests are allowed on this runner"
  $source = (Resolve-Path $Manifest).Path
  winget validate --manifest $source --disable-interactivity
  Need ($LASTEXITCODE -eq 0) "winget validate accepts $Manifest"
  $released = [regex]::Match((Get-Content (Join-Path $source "phonology024.babelscribe.yaml") -Raw), "(?m)^PackageVersion: (\S+)").Groups[1].Value
  Need ($released -and $released -ne $OldVersion) "the manifest is for $released, the upgrade test starts from $OldVersion"
  $new = $source
  if ($Setup) {
    # this build's installer, from a web server on this runner (a manifest takes only a web address)
    $served = Join-Path $work "served"
    New-Item -ItemType Directory -Force $served | Out-Null
    Copy-Item $Setup (Join-Path $served "babelscribe-setup.exe")
    $server = Start-Process python -ArgumentList "-m", "http.server", "8765", "--bind", "127.0.0.1", "--directory", $served `
      -PassThru -WindowStyle Hidden
    Start-Sleep -Seconds 3
    $new = Copy-Manifest "this-build" $released "http://127.0.0.1:8765/babelscribe-setup.exe" (Get-FileHash $Setup -Algorithm SHA256).Hash
    winget validate --manifest $new --disable-interactivity
    Need ($LASTEXITCODE -eq 0) "winget validate accepts the manifests for this build"
  }
  $old = Copy-Manifest "old" $OldVersion "https://github.com/phonology024/babelscribe/releases/download/v$OldVersion/babelscribe-setup.exe" (Get-ReleasedSha $OldVersion)

  if (-not $Setup) {
    # ---- 0. what Windows does with a local manifest -----------------------------------------------------------------
    Write-Host "`n== 0. install from the local manifest with Windows as it comes"
    $r = Invoke-Winget (@("install", "--manifest", $new, "--accept-package-agreements") + $quiet) 90
    Write-Host "result: finished $($r.Done), exit $($r.Code), Apps list '$(Get-InstalledVersion)'"
    Clear-Install
  }
  # winget marks the installer of a local manifest as downloaded from the internet, and Windows then asks before
  # starting it. Nobody can answer here: not asked on this throw-away runner (this process and what it starts).
  $env:SEE_MASK_NOZONECHECKS = "1"

  # ---- 1. a clean install ------------------------------------------------------------------------------------------
  Write-Host "`n== 1. clean install of $released"
  $r = Invoke-Install $new                  # winget checks the download against InstallerSha256
  Need ($r.Done -and $r.Code -eq 0) "winget install succeeds ($($r.Code))"
  $why = Get-InstallProblem $released
  Check (-not $why) "the files, shortcuts and Apps list entry are as expected, for this user only $why"
  Check (-not (Get-Process babelscribe -ErrorAction SilentlyContinue)) "a winget install does not start the app"
  $list = winget list --id ARP\User\X64\babelscribe --accept-source-agreements --disable-interactivity | Out-String
  Check ($list -match [regex]::Escape($released)) "winget list sees babelscribe $released"
  $hasQuiet = [bool](Get-ItemProperty $key).QuietUninstallString
  if ($Setup) { Need $hasQuiet "this build writes QuietUninstallString" } else { $script:fixed = $hasQuiet }
  Write-Host "the installer under test writes QuietUninstallString: $hasQuiet"
  $clean = Get-Snapshot

  # ---- 2. winget uninstall, first while an AI app has the MCP server running ---------------------------------------
  Write-Host "`n== 2. winget uninstall"
  Test-Connections "prepare" "AI apps connected before the uninstall"
  if ($script:fixed) {
    $mcp = Start-McpServer
    $r = Invoke-Uninstall $new
    Check ($r.Done -and $r.Code -ne 0) "with the MCP server running, winget uninstall does not report success ($($r.Code))"
    Check (-not $mcp.HasExited) "the AI app's MCP server was not ended"
    Compare-Install $clean "refused uninstall"
    Test-Connections "kept" "a refused uninstall leaves every AI app connected"
    Stop-McpServer $mcp
  }
  $r = Invoke-Uninstall $new
  Expect ($r.Done -and $r.Code -eq 0) "winget uninstall finishes by itself (finished: $($r.Done), exit $($r.Code))"
  $goneAtOnce = -not ((Test-Path $dir) -or (Test-Path $key))
  Expect $goneAtOnce "the program, its folder and the Apps list entry are gone when winget returns"
  if ($goneAtOnce) { Test-Connections "verify" "a real uninstall takes babelscribe out of the AI apps" }
  else { Show-Windows; Save-Screen (Join-Path $work "after-uninstall.png") }
  Get-Process | Where-Object { $_.ProcessName -match "^Un_[A-Z]" } | Stop-Process -Force
  Clear-Install

  # ---- 3. upgrade over the older release, with AI apps connected ---------------------------------------------------
  Write-Host "`n== 3. winget upgrade $OldVersion -> $released with AI apps connected"
  $r = Invoke-Install $old
  Need ($r.Done -and $r.Code -eq 0 -and (Get-InstalledVersion) -eq $OldVersion) "$OldVersion installed through winget"
  Test-Connections "prepare" "AI apps connected to $OldVersion"
  $r = Invoke-Upgrade $new
  Check ($r.Done -and $r.Code -eq 0) "winget upgrade succeeds ($($r.Code))"
  Check ((Get-InstalledVersion) -eq $released) "the Apps list says $released ($(Get-InstalledVersion))"
  Test-Connections "kept" "the upgrade left every AI app connected"
  Compare-Install $clean "upgrade against a clean install"
  Clear-Install

  # ---- 4. upgrade while an AI app has babelscribe-mcp.exe running --------------------------------------------------
  Write-Host "`n== 4. winget upgrade while babelscribe-mcp.exe is running"
  $r = Invoke-Install $old
  Need ($r.Done -and $r.Code -eq 0) "$OldVersion installed again"
  $before = Get-Snapshot
  $mcp = Start-McpServer
  $r = Invoke-Upgrade $new
  Write-Host "result: finished $($r.Done), exit $($r.Code), Apps list $(Get-InstalledVersion), MCP server still running: $(-not $mcp.HasExited)"
  Expect ($r.Done -and $r.Code -ne 0) "the upgrade does not report success"
  Expect ($r.Said -match "(?i)currently running|in use") "winget says the application is in use"
  Check (-not $mcp.HasExited) "the AI app's MCP server was not ended"
  if ($script:fixed) {
    Check ((Get-InstalledVersion) -eq $OldVersion) "the Apps list still says $OldVersion ($(Get-InstalledVersion))"
    Compare-Install $before "refused upgrade (still wholly $OldVersion)"
  } else {
    $now = Get-Snapshot
    $stale = @($clean.Keys | Where-Object { $now.ContainsKey($_) -and $now[$_] -ne $clean[$_] })
    Expect ($stale.Count -eq 0) "no mix of two versions (files left old: $($stale -join ', '))"
  }
  Stop-McpServer $mcp
  if ($script:fixed) {
    $r = Invoke-Upgrade $new
    Check ($r.Done -and $r.Code -eq 0) "once the AI app is closed the same upgrade succeeds ($($r.Code))"
    Compare-Install $clean "upgrade after closing the AI app"
  }
  Clear-Install

  # ---- 5. an upgrade that uninstalls first (winget upgrade --uninstall-previous) -----------------------------------
  # The flag asks for a real uninstall and then an install, so the AI apps are disconnected, as by any uninstall. What
  # must hold: the new version is whole. It needs an installed version that has QuietUninstallString.
  if ($script:fixed) {
    Write-Host "`n== 5. winget upgrade --uninstall-previous"
    $r = Invoke-Install $new
    Need ($r.Done -and $r.Code -eq 0) "$released installed again"
    Set-ItemProperty $key DisplayVersion $OldVersion        # stands for an older release with the same uninstall entry
    $r = Invoke-Upgrade $new @("--uninstall-previous")
    Check ($r.Done -and $r.Code -eq 0) "it succeeds ($($r.Code))"
    Start-Sleep -Seconds 20                                 # time for anything still running to remove files
    Check ((Get-InstalledVersion) -eq $released) "the Apps list says $released ($(Get-InstalledVersion))"
    Compare-Install $clean "after --uninstall-previous"
    Clear-Install
  }

  Finish
  Write-Host "`nall winget checks passed"
} finally {
  if ($server -and -not $server.HasExited) { $server.Kill() }
  Copy-Item "$env:LOCALAPPDATA\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir\*.log" $work -ErrorAction SilentlyContinue
}
