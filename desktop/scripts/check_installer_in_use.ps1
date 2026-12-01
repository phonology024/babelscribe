# CI checks of this build's Windows installer when things are not simple: a file in use (babelscribe-mcp.exe, as a
# connected AI app runs it), the Retry / Cancel box, an install that fails half way, one that was stopped half way, the
# quiet uninstall command winget runs, the uninstall from Apps & features, and a folder with a space in its name.
#
#   check_installer_in_use.ps1 -Setup out/babelscribe-setup.exe
#
# FOR A THROW-AWAY GITHUB RUNNER ONLY (see installer_checks.ps1).
param(
  [Parameter(Mandatory)] [string] $Setup,
  [string] $OldVersion = "0.6.0",
  [string] $Shots = "shots-in-use"
)
$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "installer_checks.ps1")
Assert-NoInstall
$Setup = (Resolve-Path $Setup).Path
New-Item -ItemType Directory -Force $Shots | Out-Null
$Shots = (Resolve-Path $Shots).Path
$IN_USE = 32

Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
public class Win {
  public IntPtr Handle; public string Title; public string Text;
  delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern IntPtr GetDlgItem(IntPtr h, int id);
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr h, uint msg, IntPtr w, IntPtr l);
  public static string TextOf(IntPtr h) { var s = new StringBuilder(4096); GetWindowTextW(h, s, s.Capacity); return s.ToString(); }
  public static Win[] Visible() {
    var found = new List<Win>();
    EnumWindows((h, l) => {
      if (!IsWindowVisible(h)) return true;
      var text = new StringBuilder();
      EnumChildWindows(h, (c, m) => { text.Append(TextOf(c)).Append('\n'); return true; }, IntPtr.Zero);
      found.Add(new Win { Handle = h, Title = TextOf(h), Text = text.ToString() });
      return true;
    }, IntPtr.Zero);
    return found.ToArray();
  }
}
"@
function Wait-Window([scriptblock] $match, [int] $seconds = 90) {
  for ($i = 0; $i -lt $seconds * 2; $i++) {
    $w = [Win]::Visible() | Where-Object $match | Select-Object -First 1
    if ($w) { return $w }
    Start-Sleep -Milliseconds 500
  }
  $null
}
function Push-Button($window, [int] $id) {          # BM_CLICK
  $null = [Win]::PostMessageW([Win]::GetDlgItem($window.Handle, $id), 0x00F5, [IntPtr]::Zero, [IntPtr]::Zero)
}
$inUseBox = { $_.Text -match "Another program is using babelscribe" }

# runs the installer as a double-click does, expects the box, answers Cancel, closes what is left; returns the exit code
function Invoke-SetupAndCancel($shot) {
  $p = Start-Process $Setup -PassThru
  $null = $p.Handle
  $box = Wait-Window $inUseBox
  Check ($null -ne $box) "the installer says another program is using babelscribe"
  Start-Sleep -Seconds 2                            # time to be drawn, for the picture
  Save-Screen (Join-Path $Shots "$shot.png")
  if ($box) {
    Check ($box.Text -match "babelscribe-mcp\.exe|_internal") "the box names a file in use"
    Check (($box.Text -match "Retry") -and ($box.Text -match "Cancel")) "the box offers Retry and Cancel"
    Push-Button $box 2
  }
  if (-not $p.WaitForExit(10000)) {                # the page that says it was not installed stays until it is closed
    Get-Process -Id $p.Id | ForEach-Object { $null = $_.CloseMainWindow() }
  }
  $closed = $p.WaitForExit(30000)
  Check $closed "the installer ends after Cancel"
  if (-not $closed) { $p.Kill(); return $null }
  $p.ExitCode
}
function Invoke-Silent($file, [string] $arguments) {
  $p = Start-Process $file -ArgumentList $arguments -PassThru
  $null = $p.Handle
  if (-not $p.WaitForExit(300000)) { $p.Kill(); throw "$file $arguments did not finish" }
  $p.ExitCode
}
# QuietUninstallString taken apart the way winget does: the program, then everything after it, untouched
function Invoke-QuietUninstall {
  $command = (Get-ItemProperty $key).QuietUninstallString
  if ($command -notmatch '^"([^"]+)"\s+(.*)$') { throw "unexpected QuietUninstallString: $command" }
  Invoke-Silent $Matches[1] $Matches[2]
}

# the old release's installer, checked against its release's checksum
$oldSetup = Join-Path $env:RUNNER_TEMP "babelscribe-setup-$OldVersion.exe"
Invoke-WebRequest "https://github.com/phonology024/babelscribe/releases/download/v$OldVersion/babelscribe-setup.exe" -OutFile $oldSetup -UseBasicParsing
Need ((Get-FileHash $oldSetup -Algorithm SHA256).Hash -eq (Get-ReleasedSha $OldVersion)) "the $OldVersion installer is the released one"
function Install-Old {
  Check ((Invoke-Silent $oldSetup "/S") -eq 0) "$OldVersion installed"
  Need ((Get-InstalledVersion) -eq $OldVersion) "the Apps list says $OldVersion"
}

Write-Host "`n== a clean install of this build"
Need ((Invoke-Silent $Setup "/S") -eq 0) "silent install"
$version = Get-InstalledVersion
$why = Get-InstallProblem $version
Need (-not $why) "the install is complete $why"
$clean = Get-Snapshot
$quietCommand = (Get-ItemProperty $key).QuietUninstallString
Need ($quietCommand -eq "`"$dir\uninstall.exe`" /S _?=$dir") "QuietUninstallString is the quiet uninstall ($quietCommand)"
Check (-not (Test-Path (Join-Path $dir "_rollback"))) "no set-aside folder is left"

Write-Host "`n== silent setup over it while the MCP server is running"
$mcp = Start-McpServer
$code = Invoke-Silent $Setup "/S"
Check ($code -eq $IN_USE) "exit code $IN_USE, files in use ($code)"
Check (-not $mcp.HasExited) "the MCP server was not ended"
Compare-Install $clean "after the refused silent setup"

Write-Host "`n== a double-click on the same version while the MCP server is running, then Cancel"
$code = Invoke-SetupAndCancel "same-version-in-use"
Check ($code -eq $IN_USE) "exit code $IN_USE ($code)"
Check (-not $mcp.HasExited) "the MCP server was not ended"
Compare-Install $clean "after Cancel (nothing was uninstalled first)"
Check ((Get-InstalledVersion) -eq $version) "the Apps list entry is still there"

Write-Host "`n== the quiet uninstall while the MCP server is running"
Test-Connections "prepare" "AI apps connected"
$code = Invoke-QuietUninstall
Check ($code -eq $IN_USE) "exit code $IN_USE ($code)"
Check (-not $mcp.HasExited) "the MCP server was not ended"
Compare-Install $clean "after the refused uninstall"
Test-Connections "kept" "a refused uninstall leaves every AI app connected"
Stop-McpServer $mcp

Write-Host "`n== the quiet uninstall"
$code = Invoke-QuietUninstall
Check ($code -eq 0) "exit code 0 ($code)"
Check (-not ((Test-Path $engine) -or (Test-Path $key))) "the program and the Apps list entry are gone the moment it returns"
Check (Wait-FolderGone) "and its folder, with the uninstaller, a few seconds later"
Test-Connections "verify" "uninstalling takes babelscribe out of the AI apps"
Clear-Install

Write-Host "`n== an upgrade from $OldVersion by double-click while the MCP server is running: Cancel, then Retry"
Install-Old
$before = Get-Snapshot
$mcp = Start-McpServer
$code = Invoke-SetupAndCancel "upgrade-in-use"
Check ($code -eq $IN_USE) "exit code $IN_USE ($code)"
Compare-Install $before "after Cancel (still wholly $OldVersion)"
$p = Start-Process $Setup -PassThru
$null = $p.Handle
$box = Wait-Window $inUseBox
Need ($null -ne $box) "the box is back"
Stop-McpServer $mcp                                   # the user quits the AI app ...
Push-Button $box 4                                    # ... and clicks Retry
Check ($p.WaitForExit(240000)) "the install goes on and ends"
Check ($p.ExitCode -eq 0) "exit code 0 ($($p.ExitCode))"
Start-Sleep -Seconds 8
Check ($null -ne (Get-Process babelscribe -ErrorAction SilentlyContinue)) "the app starts, as after any double-click install"
Get-Process babelscribe -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Seconds 2
Compare-Install $clean "after Retry, against a clean install"
Clear-Install

Write-Host "`n== a file that cannot be written: the old version stays, whole"
Install-Old
$blocked = Join-Path $dir "babelscribe-mcp.exe"        # a folder where a file has to go: not in use, and not writable
Remove-Item $blocked -Force
New-Item -ItemType Directory $blocked | Out-Null
Set-Content (Join-Path $blocked "keep") "x"
$before = Get-Snapshot
$code = Invoke-Silent $Setup "/S"
Check (($code -ne 0) -and ($null -ne $code)) "the setup does not report success ($code)"
Compare-Install $before "after the failed setup (rolled back to $OldVersion)"
Check ((Get-InstalledVersion) -eq $OldVersion) "the Apps list still says $OldVersion ($(Get-InstalledVersion))"
$says = & $engine --version 2>&1 | Out-String
Check ($says -match [regex]::Escape($OldVersion)) "and $OldVersion still runs ($($says.Trim()))"
Clear-Install

Write-Host "`n== a first install that fails leaves nothing behind"
New-Item -ItemType Directory -Force (Join-Path $dir "babelscribe-mcp.exe") | Out-Null
Set-Content (Join-Path $dir "babelscribe-mcp.exe\keep") "x"
$before = Get-Snapshot
$code = Invoke-Silent $Setup "/S"
Check ($code -ne 0) "the setup does not report success ($code)"
Compare-Install $before "only what was there before"
$left = @(Get-ChildItem $dir -Recurse -Force | ForEach-Object { $_.FullName.Substring($dir.Length + 1) } | Sort-Object)
Check (($left -join ";") -eq "babelscribe-mcp.exe;babelscribe-mcp.exe\keep") "no folder of the failed install stays either ($($left -join ', '))"
Check (-not (Test-Path $key)) "no Apps list entry"
Clear-Install

Write-Host "`n== a setup that was stopped half way, then run again"
Install-Old
New-Item -ItemType Directory (Join-Path $dir "_rollback") | Out-Null
Set-Content (Join-Path $dir "_rollback\unfinished") ""
Move-Item (Join-Path $dir "babelscribe-mcp.exe") (Join-Path $dir "_rollback\babelscribe-mcp.exe")
Check ((Invoke-Silent $Setup "/S") -eq 0) "the next setup succeeds"
Compare-Install $clean "afterwards, against a clean install"
Clear-Install

Write-Host "`n== read-only files are not files in use"
Install-Old
Set-ItemProperty (Join-Path $dir "babelscribe-mcp.exe") IsReadOnly $true
$library = Get-ChildItem (Join-Path $dir "_internal") -Filter *.dll | Select-Object -First 1
Set-ItemProperty $library.FullName IsReadOnly $true
$code = Invoke-Silent $Setup "/S"
Check ($code -eq 0) "the setup replaces them ($code)"
Compare-Install $clean "afterwards, against a clean install"
Set-ItemProperty (Join-Path $dir "babelscribe-mcp.exe") IsReadOnly $true
$mcp = Start-McpServer
$code = Invoke-Silent $Setup "/S"
Check ($code -eq $IN_USE) "read-only and running is still in use ($code)"
Stop-McpServer $mcp
Set-ItemProperty (Join-Path $dir "babelscribe-mcp.exe") IsReadOnly $true
$code = Invoke-QuietUninstall
Check ($code -eq 0) "a read-only file does not stop the uninstall ($code)"
Check (Wait-FolderGone) "and nothing is left"
Clear-Install

Write-Host "`n== a file this user may not move: not 'in use', and the old version stays"
Install-Old
$mine = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$held = Join-Path $dir "babelscribe-mcp.exe"
icacls $held /deny "${mine}:(DE)" | Out-Null         # may not delete or move the file (it can still be read) ...
icacls $dir /deny "${mine}:(DC)" | Out-Null          # ... nor remove what is in its folder
$before = Get-Snapshot
$code = Invoke-Silent $Setup "/S"
Check ($code -eq 2) "exit code 2, not $IN_USE ($code)"
Compare-Install $before "afterwards (still wholly $OldVersion)"
Check ((Get-InstalledVersion) -eq $OldVersion) "the Apps list still says $OldVersion"
$p = Start-Process $Setup -PassThru                    # by double-click: it says what is wrong, and does not loop
$null = $p.Handle
$box = Wait-Window { $_.Text -match "could not be written" }
Check ($null -ne $box) "the installer says a file could not be written"
Start-Sleep -Seconds 2
Save-Screen (Join-Path $Shots "cannot-write.png")
if ($box) { Push-Button $box 2 }                       # the one button of the box (OK answers to Cancel's number)
if (-not $p.WaitForExit(10000)) { Get-Process -Id $p.Id | ForEach-Object { $null = $_.CloseMainWindow() } }
$closed = $p.WaitForExit(30000)
Check $closed "it ends"
if ($closed) { Check ($p.ExitCode -eq 2) "with exit code 2 ($($p.ExitCode))" } else { $p.Kill() }
Compare-Install $before "afterwards"
icacls $held /remove:d "$mine" | Out-Null
icacls $dir /remove:d "$mine" | Out-Null
Clear-Install

Write-Host "`n== another program's _internal and licenses in a chosen folder are not touched"
$shared = Join-Path $env:RUNNER_TEMP "shared folder"
New-Item -ItemType Directory -Force (Join-Path $shared "_internal"), (Join-Path $shared "licenses") | Out-Null
Set-Content (Join-Path $shared "_internal\theirs.txt") "theirs"
Set-Content (Join-Path $shared "licenses\theirs.txt") "theirs"
Check ((Invoke-Silent $Setup "/S /D=$shared") -eq 0) "installed into a folder that already held both"
Check ((Test-Path (Join-Path $shared "_internal\theirs.txt")) -and (Test-Path (Join-Path $shared "licenses\theirs.txt"))) "their files are still there"
Get-Process babelscribe-engine, babelscribe-mcp -ErrorAction SilentlyContinue | Stop-Process -Force
Remove-Item $shared -Recurse -Force
Remove-Item $key -Recurse -Force
Remove-Item "HKCU:\Software\babelscribe" -Recurse -Force -ErrorAction SilentlyContinue
Clear-Install

Write-Host "`n== uninstall from Apps & features (the window a person sees)"
Need ((Invoke-Silent $Setup "/S") -eq 0) "installed"
Test-Connections "prepare" "AI apps connected"
$un = (Get-ItemProperty $key).UninstallString.Trim('"')      # what Settings runs
Start-Process $un
$ask = Wait-Window { $_.Title -match "^babelscribe" -and $_.Text -match "(?m)^&?Uninstall$" }
Need ($null -ne $ask) "the uninstaller opens a window and asks first"
Save-Screen (Join-Path $Shots "uninstall-asks.png")
Start-Sleep -Seconds 3
Check (Test-Path $engine) "nothing is removed before Uninstall is clicked"
Push-Button $ask 1
Check (Wait-Gone) "clicking Uninstall removes the program and the Apps list entry"
$done = Wait-Window { $_.Title -match "^babelscribe" -and $_.Text -match "(?m)^&?Close$" } 30
if ($done) { Push-Button $done 1 }
Test-Connections "verify" "uninstalling takes babelscribe out of the AI apps"
Clear-Install

Write-Host "`n== a chosen folder with a space in its name"
$elsewhere = Join-Path $env:RUNNER_TEMP "a folder\babelscribe"
Need ((Invoke-Silent $Setup "/S /D=$elsewhere") -eq 0) "installed to $elsewhere"
Check (Test-Path (Join-Path $elsewhere "babelscribe-mcp.exe")) "the files are there"
$mcp = Start-McpServer $elsewhere
Check ((Invoke-QuietUninstall) -eq $IN_USE) "the quiet uninstall refuses while a file there is in use"
Stop-McpServer $mcp
Check ((Invoke-QuietUninstall) -eq 0) "then it succeeds"
Check (Wait-FolderGone $elsewhere) "and the folder is gone"
Remove-Item "HKCU:\Software\babelscribe" -Recurse -Force -ErrorAction SilentlyContinue   # it remembers the chosen folder
Clear-Install

Write-Host "`n== folders whose names cmd could read as something else"
$symbols = Join-Path $env:RUNNER_TEMP "a (x86) & b ^ c !d\babelscribe"
Need ((Invoke-Silent $Setup "/S /D=$symbols") -eq 0) "installed to $symbols"
Check ((Invoke-QuietUninstall) -eq 0) "quiet uninstall"
Check (Wait-FolderGone $symbols) "the folder is gone"
Remove-Item "HKCU:\Software\babelscribe" -Recurse -Force -ErrorAction SilentlyContinue
Clear-Install
$percent = Join-Path $env:RUNNER_TEMP "100% %USERNAME% done\babelscribe"
Need ((Invoke-Silent $Setup "/S /D=$percent") -eq 0) "installed to $percent"
$code = Invoke-QuietUninstall
Check ($code -eq 0) "quiet uninstall ($code)"
Check (-not (Test-Path (Join-Path $percent "babelscribe-engine.exe"))) "the program is gone"
Start-Sleep -Seconds 15
$left = @(Get-ChildItem -LiteralPath $percent -Recurse -Force | ForEach-Object { $_.Name })
Check (($left -join ",") -eq "uninstall.exe") "with a % in the path only the uninstaller's file is left ($($left -join ', '))"
Remove-Item -LiteralPath $percent -Recurse -Force
Remove-Item "HKCU:\Software\babelscribe" -Recurse -Force -ErrorAction SilentlyContinue
Clear-Install

Finish
Write-Host "`nall installer checks passed"
