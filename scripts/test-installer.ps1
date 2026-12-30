# A throwaway GitHub runner owns the entire profile, including the Start menu.
$ErrorActionPreference = 'Stop'
if ($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true') {
    throw 'Requires a disposable hosted Windows runner'
}
$compiler = "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe"
$version = python scripts/release_identity.py
if ($LASTEXITCODE -ne 0) { throw 'Invalid version' }
& $compiler /Qp "/DAppVersion=$version" packaging/windows.iss
if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed' }

$root = Join-Path $env:RUNNER_TEMP "AMT preview $([guid]::NewGuid())"
$source = (Resolve-Path build/windows/x64/runner/Release).Path
function Invoke-PreviewInstaller($program, $options) {
    $result = Start-Process -FilePath $program -ArgumentList $options -PassThru -Wait
    if ($result.ExitCode -ne 0) { throw "Installer exited with $($result.ExitCode)" }
}
$quiet = '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
foreach ($phase in 'install', 'replace') {
    Invoke-PreviewInstaller 'build/amt-manager-preview.exe' "$quiet /DIR=`"$root`""
    foreach ($file in Get-ChildItem -File -Recurse $source) {
        $copy = Join-Path $root ([IO.Path]::GetRelativePath($source, $file.FullName))
        if ((Get-FileHash -LiteralPath $copy).Hash -ne (Get-FileHash -LiteralPath $file.FullName).Hash) {
            throw "Installed file differs during $phase"
        }
    }
    if ($phase -eq 'install') { Set-Content "$root/unrelated.txt" 'preserve' }
}
Invoke-PreviewInstaller "$root/unins000.exe" $quiet
if ((Test-Path "$root/amt_manager.exe") -or (Get-Content "$root/unrelated.txt") -ne 'preserve') {
    throw 'Uninstall did not preserve the expected boundary'
}
Write-Output 'Per-user install, replacement and removal passed'
