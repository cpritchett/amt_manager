# A throwaway GitHub runner owns the entire profile, including the Start menu.
param([string]$PreviousRoot)
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true') {
    throw 'Requires a disposable hosted Windows runner'
}
$compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
$version = python scripts/release_identity.py
if ($LASTEXITCODE -ne 0) { throw 'Invalid version' }
$root = Join-Path $env:RUNNER_TEMP "AMT preview $([guid]::NewGuid())"
$bundle = 'build/windows/x64/runner/Release'
$quiet = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'

function New-PreviewInstaller($checkout, $label) {
    Push-Location -LiteralPath $checkout
    try {
        & $compiler /Qp "/DAppVersion=$label" packaging/windows.iss | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed' }
        return @{
            Program = (Resolve-Path build/amt-manager-preview.exe).Path
            Source = (Resolve-Path $bundle).Path
        }
    } finally {
        Pop-Location
    }
}

function Invoke-PreviewInstaller($program, $options) {
    $result = Start-Process -FilePath $program -ArgumentList $options -PassThru -Wait
    if ($result.ExitCode -ne 0) { throw "Installer exited with $($result.ExitCode)" }
}

function Install-CheckedPreview($package, $phase) {
    Invoke-PreviewInstaller $package.Program "$quiet /DIR=`"$root`""
    foreach ($file in Get-ChildItem -File -Recurse $package.Source) {
        $copy = Join-Path $root ([IO.Path]::GetRelativePath($package.Source, $file.FullName))
        if ((Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "Installed file differs during $phase"
        }
    }
    if ($phase -ne 'install' -and (Get-Content "$root/unrelated.txt") -ne 'preserve') {
        throw "Unrelated file changed during $phase"
    }
    Write-Output "$phase passed"
}

$current = New-PreviewInstaller $PWD.Path $version
$first = $current
if ($PreviousRoot) {
    $first = New-PreviewInstaller $PreviousRoot "$version-baseline"
    if ($first.Source -eq $current.Source) { throw 'Use two distinct builds' }
}
Install-CheckedPreview $first 'install'
Set-Content "$root/unrelated.txt" 'preserve'
if ($PreviousRoot) {
    $snapshot = "$root first"
    Copy-Item -LiteralPath $root -Destination $snapshot -Recurse
}
Install-CheckedPreview $current 'replace'
if ($PreviousRoot) {
    # The launch probe copies the installed files into disposable directories.
    python scripts/check-desktop-launch.py $snapshot $root
    if ($LASTEXITCODE -ne 0) { throw 'Installed profile upgrade failed' }
    Install-CheckedPreview $first 'rollback'
}
Invoke-PreviewInstaller "$root/unins000.exe" $quiet
foreach ($package in $first, $current) {
    foreach ($file in Get-ChildItem -File -Recurse $package.Source) {
        $copy = Join-Path $root ([IO.Path]::GetRelativePath($package.Source, $file.FullName))
        if (Test-Path -LiteralPath $copy) { throw 'An installed file survived removal' }
    }
}
if ((Get-Content "$root/unrelated.txt") -ne 'preserve') {
    throw 'Uninstall did not preserve the unrelated file'
}
Write-Output 'Removal passed'
