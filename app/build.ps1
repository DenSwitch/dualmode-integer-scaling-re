param(
    [string]$OutDir = "",
    [switch]$SelfContained
)

$ErrorActionPreference = "Stop"
$appDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path $appDir "dist"
}

Get-Process -Name "DualModeScaler" -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue

$sc = if ($SelfContained) { "true" } else { "false" }
Write-Host "Publishing DualModeScaler.exe (SelfContained=$sc) -> $OutDir"
dotnet publish (Join-Path $appDir "DualModeScaler.csproj") `
    -c Release -r win-x64 `
    --self-contained $sc `
    -p:PublishSingleFile=true `
    -p:IncludeNativeLibrariesForSelfExtract=true `
    -p:DebugType=none -p:DebugSymbols=false `
    -o $OutDir

if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
$exe = Join-Path $OutDir "DualModeScaler.exe"
$sizeKb = [Math]::Round((Get-Item $exe).Length / 1KB, 1)
Write-Host "Done: $exe ($sizeKb KB)"
