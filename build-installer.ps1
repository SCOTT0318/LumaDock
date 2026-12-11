param([switch]$Test, [string]$CompilerPath, [string]$ExpectedVersion)
$ErrorActionPreference = 'Stop'
$projectRoot = $PSScriptRoot
if (-not $CompilerPath) { $CompilerPath = Join-Path $projectRoot 'installer\tools\InnoSetup\ISCC.exe' }
if (-not (Test-Path -LiteralPath $CompilerPath)) {
    $availableCompiler = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($availableCompiler) { $CompilerPath = $availableCompiler.Source }
}
if (-not (Test-Path -LiteralPath $CompilerPath)) {
    throw 'Inno Setup 7 compiler is required. See installer/README.md for portable bootstrap instructions.'
}
foreach ($requiredFile in @('bin\LumaDock.exe','bin\LumaDock.exe.config','assets\MonitorControl.ico')) {
    if (-not (Test-Path -LiteralPath (Join-Path $projectRoot $requiredFile))) { throw "Missing build input: $requiredFile. Build the application first." }
}
$app = Join-Path $projectRoot 'bin\LumaDock.exe'
$metadata = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($app)
$version = $metadata.ProductVersion
if ($version -notmatch '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$' -or
    $metadata.FileVersion -ne "$version.0" -or [System.Reflection.AssemblyName]::GetAssemblyName($app).Version.ToString() -ne "$version.0") {
    throw "Windows application versions do not agree: $version / $($metadata.FileVersion)"
}
if ($ExpectedVersion -and $version -ne $ExpectedVersion) {
    throw "Windows version $version does not match release version $ExpectedVersion."
}
& (Join-Path $projectRoot 'installer\CreateArtwork.ps1') -AppVersion $version
$installerScript = Join-Path $projectRoot 'installer\LumaDock.iss'
& $CompilerPath /Qp "/DProjectRoot=$projectRoot" "/DAppVersion=$version" $installerScript
if ($LASTEXITCODE -ne 0) { throw 'Installer compilation failed.' }
$outputDirectory = Join-Path $projectRoot 'artifacts'
$installerName = "LumaDock-$version.exe"
$installer = Join-Path $outputDirectory $installerName
$installerMetadata = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($installer)
$installerVersion = '{0}.{1}.{2}.{3}' -f $installerMetadata.FileMajorPart, $installerMetadata.FileMinorPart, $installerMetadata.FileBuildPart, $installerMetadata.FilePrivatePart
if ($installerVersion -ne "$version.0") {
    throw "Expected installer file version $version.0, got $installerVersion (text: '$($installerMetadata.FileVersion)', product: '$($installerMetadata.ProductVersion)')."
}
$hash = (Get-FileHash -LiteralPath $installer -Algorithm SHA256).Hash.ToLowerInvariant()
"$hash  $installerName" | Set-Content -LiteralPath (Join-Path $outputDirectory 'SHA256SUMS.txt') -Encoding ASCII
Write-Output "Built: $installer"
if ($Test) {
    & (Join-Path $projectRoot 'installer\TestInstaller.ps1') -CompilerPath $CompilerPath -AppVersion $version
}
