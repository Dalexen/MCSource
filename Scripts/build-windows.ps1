# Builds dist\MCSource-windows-x64.zip or dist\MCSource-windows-arm64.zip. Runs in Windows PowerShell and PowerShell 7.
param([ValidateSet('x64', 'arm64')][string]$Arch = 'x64', [string]$Version = '1.0.0')
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot)
$folder = "dist/windows-$Arch/MCSource"
if (Test-Path $folder) { Remove-Item $folder -Recurse }
dotnet publish windows/MCSource.App -c Release -r "win-$Arch" --self-contained -o $folder `
    -p:Version=$Version -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:DebugType=none
if ($LASTEXITCODE -ne 0) { throw 'The build failed.' }
Copy-Item LICENSE, THIRD-PARTY-NOTICES.md $folder
Compress-Archive $folder "dist/MCSource-windows-$Arch.zip" -Force
Write-Host "Built dist/MCSource-windows-$Arch.zip"
