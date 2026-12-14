<#
.SYNOPSIS
Windows PowerShell host-side SBA6 LuCI bootstrap installer.
Downloads and verifies OpenWrt 21.02.7 packages from packages.lock,
uploads them via scp -O, and runs target.sh on the router.
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Target,
    [string]$IdentityFile = "",
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$SelfDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$LockFile = Join-Path $SelfDir "packages.lock"
$TargetScript = Join-Path $SelfDir "target.sh"
$CacheDir = Join-Path $env:TEMP "sba6-luci-bootstrap-cache"
$RemoteStage = "/tmp/sba6-luci-bootstrap"

if (-not (Test-Path $LockFile)) { throw "Missing packages.lock: $LockFile" }
if (-not (Test-Path $TargetScript)) { throw "Missing target.sh: $TargetScript" }

New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null

$sshArgs = @("-o", "StrictHostKeyChecking=accept-new")
$scpArgs = @("-O", "-o", "StrictHostKeyChecking=accept-new")
if ($IdentityFile -ne "") {
    $sshArgs += @("-i", $IdentityFile)
    $scpArgs += @("-i", $IdentityFile)
}

Write-Host "[1/4] Parsing packages.lock and downloading packages..."
$packages = @()
foreach ($line in Get-Content $LockFile -Encoding UTF8) {
    if ($line -match '^\s*#' -or $line -match '^\s*$' -or $line -match '^[A-Z0-9_]+=') { continue }
    $cols = $line -split "`t"
    if ($cols.Count -lt 4) { continue }
    $pkg = $cols[0].Trim()
    $fname = $cols[1].Trim()
    $url = $cols[2].Trim()
    $sha = $cols[3].Trim().ToLower()
    $dest = Join-Path $CacheDir $fname

    if (-not (Test-Path $dest)) {
        Write-Host "  fetching: $pkg"
        Invoke-WebRequest -Uri $url -OutFile $dest -UseBasicParsing
    }
    $actual = (Get-FileHash -Path $dest -Algorithm SHA256).Hash.ToLower()
    if ($actual -ne $sha) {
        Remove-Item -Force $dest
        throw "SHA256 mismatch for $fname (expected $sha, got $actual)"
    }
    $packages += $dest
}
Write-Host "[2/4] Verified $($packages.Count) packages."

if ($DryRun) {
    Write-Host "[DryRun] Skipping upload and remote install."
    exit 0
}

Write-Host "[3/4] Uploading packages and target.sh to $Target..."
& ssh @sshArgs $Target "rm -rf $RemoteStage && mkdir -p $RemoteStage"
if ($LASTEXITCODE -ne 0) { throw "Failed to prepare remote stage on $Target" }

& scp @scpArgs $TargetScript "${Target}:$RemoteStage/target.sh"
if ($LASTEXITCODE -ne 0) { throw "Failed to upload target.sh" }

foreach ($p in $packages) {
    & scp @scpArgs $p "${Target}:$RemoteStage/"
    if ($LASTEXITCODE -ne 0) { throw "Failed to upload $p" }
}

Write-Host "[4/4] Running target.sh on $Target..."
& ssh @sshArgs $Target "sh $RemoteStage/target.sh $RemoteStage"
if ($LASTEXITCODE -ne 0) { throw "Remote target.sh failed with exit code $LASTEXITCODE" }

Write-Host "[OK] LuCI bootstrap completed on $Target."
