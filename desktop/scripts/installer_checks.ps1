# What check_winget.ps1 and check_installer_in_use.ps1 share. Dot-source it; it only defines things.
# Both install and uninstall babelscribe and write AI-app settings: for a throw-away GitHub runner only.
$dir = Join-Path $env:LOCALAPPDATA "babelscribe"
$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\babelscribe"
$engine = Join-Path $dir "babelscribe-engine.exe"
$scripts = $PSScriptRoot
$script:failed = @()

function Assert-NoInstall {
  if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") { throw "only on a GitHub-hosted runner" }
  if ((Test-Path $dir) -or (Test-Path $key)) { throw "babelscribe is already installed here: this check would remove it" }
}

function Check($ok, $what) {
  if ($ok) { Write-Host "ok    $what" } else { Write-Host "FAIL  $what"; $script:failed += $what }
}
function Need($ok, $what) { Check $ok $what; if (-not $ok) { Finish } }
function Finish {
  if ($script:failed.Count) { throw ("$($script:failed.Count) check(s) failed:`n  " + ($script:failed -join "`n  ")) }
}

function Save-Screen($path) {
  try {
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $b = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
    $bmp = New-Object System.Drawing.Bitmap $b.Width, $b.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size)
    $bmp.Save($path, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
  } catch { Write-Host "no screenshot: $_" }
}
# the uninstaller run in place is removed a few seconds after it returns
function Wait-FolderGone($folder = $dir, [int] $seconds = 30) {
  for ($i = 0; $i -lt $seconds * 2 -and (Test-Path $folder); $i++) { Start-Sleep -Milliseconds 500 }
  if (Test-Path $folder) {
    Write-Host "   left in ${folder}:"
    Get-ChildItem $folder -Recurse -Force | Select-Object -First 30 | ForEach-Object { Write-Host "      $($_.FullName)" }
  }
  -not (Test-Path $folder)
}

function Show-Windows {
  Get-Process | Where-Object { $_.MainWindowTitle } | ForEach-Object { Write-Host "   window of $($_.ProcessName): $($_.MainWindowTitle)" }
}

function Get-InstalledVersion { (Get-ItemProperty $key -ErrorAction SilentlyContinue).DisplayVersion }

# "" when the install in the default folder is complete, for this user only, and of this version
function Get-InstallProblem($version) {
  try { & (Join-Path $scripts "check_install.ps1") -Step installed -Version $version | Out-Host; "" } catch { "$_" }
}

function Wait-Gone($folder = $dir) {
  for ($i = 0; $i -lt 120 -and ((Test-Path $folder) -or (Test-Path $key)); $i++) { Start-Sleep -Milliseconds 500 }
  -not ((Test-Path $folder) -or (Test-Path $key))
}

# between scenarios: whatever the last one left, start from a computer without babelscribe
function Clear-Install {
  Get-Process babelscribe, babelscribe-engine, babelscribe-mcp -ErrorAction SilentlyContinue | Stop-Process -Force
  Start-Sleep -Seconds 1
  $un = Join-Path $dir "uninstall.exe"
  if (Test-Path $un) { Start-Process $un -ArgumentList "/S" -Wait; $null = Wait-Gone }
  if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
  if (Test-Path $key) { Remove-Item $key -Recurse -Force }
}

# every file in the install folder and its hash
function Get-Snapshot {
  $files = @{}
  Get-ChildItem $dir -Recurse -File -Force -ErrorAction SilentlyContinue | ForEach-Object {
    $files[$_.FullName.Substring($dir.Length + 1)] = (Get-FileHash -LiteralPath $_.FullName).Hash
  }
  $files
}

function Compare-Install($wanted, $what) {
  $now = Get-Snapshot
  $missing = @($wanted.Keys | Where-Object { -not $now.ContainsKey($_) } | Sort-Object)
  $changed = @($wanted.Keys | Where-Object { $now.ContainsKey($_) -and $now[$_] -ne $wanted[$_] } | Sort-Object)
  $extra = @($now.Keys | Where-Object { -not $wanted.ContainsKey($_) } | Sort-Object)
  Check ($missing.Count -eq 0) "${what}: no file is missing ($($missing.Count): $(($missing | Select-Object -First 8) -join ', '))"
  Check ($changed.Count -eq 0) "${what}: no file differs ($($changed.Count): $(($changed | Select-Object -First 8) -join ', '))"
  Check ($extra.Count -eq 0) "${what}: no other file is there ($($extra.Count): $(($extra | Select-Object -First 20) -join ', '))"
}

# AI-app settings of this runner's user: prepare (connect them), kept, verify (disconnected)
function Test-Connections($step, $what) {
  $script = Join-Path $scripts "check_connect_uninstall.py"
  if ($step -eq "prepare") { python $script prepare $engine | Out-Host } else { python $script $step | Out-Host }
  Check ($LASTEXITCODE -eq 0) $what
}

# babelscribe-mcp.exe as an AI app runs it: started, answered, and left running with its input open
function Start-McpServer($folder = $dir) {
  $psi = New-Object System.Diagnostics.ProcessStartInfo (Join-Path $folder "babelscribe-mcp.exe")
  $psi.UseShellExecute = $false; $psi.RedirectStandardInput = $true; $psi.RedirectStandardOutput = $true
  $mcp = [System.Diagnostics.Process]::Start($psi)
  $mcp.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"ci","version":"1"}}}')
  $mcp.StandardInput.Flush()
  $answer = $mcp.StandardOutput.ReadLineAsync()
  Need ($answer.Wait(90000) -and $answer.Result -match '"serverInfo"') "babelscribe-mcp.exe is running and answering"
  $mcp
}
function Stop-McpServer($mcp) {
  if ($mcp -and -not $mcp.HasExited) { $mcp.Kill(); $null = $mcp.WaitForExit(15000) }
  Start-Sleep -Seconds 2
}

# the sha256 of a released babelscribe-setup.exe, from that release's checksum file
function Get-ReleasedSha($version) {
  $sums = (Invoke-WebRequest "https://github.com/phonology024/babelscribe/releases/download/v$version/SHA256SUMS-desktop.txt" -UseBasicParsing).Content
  if ($sums -is [byte[]]) { $sums = [Text.Encoding]::ASCII.GetString($sums) }
  $sha = [regex]::Match($sums, "([0-9a-f]{64})\s+babelscribe-setup\.exe").Groups[1].Value.ToUpper()
  if ($sha.Length -ne 64) { throw "no checksum for the $version installer" }
  $sha
}
