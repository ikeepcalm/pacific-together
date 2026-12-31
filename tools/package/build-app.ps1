# Compiles PacificTogether.exe with the .NET Framework C# compiler every Windows has (no SDK, no runtime install).
param([Parameter(Mandatory)][string]$Out)
$ErrorActionPreference = "Stop"
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path $csc)) { throw "csc.exe not found: $csc" }
$sources = @("$PSScriptRoot\app\Launcher.cs", "$PSScriptRoot\app\Loc.cs") +
    @(Get-ChildItem -LiteralPath "$PSScriptRoot\app\i18n" -Filter '*.cs' -File | Sort-Object Name | ForEach-Object { $_.FullName })
& $csc /nologo /target:winexe /optimize+ /codepage:65001 /out:$Out /win32manifest:"$PSScriptRoot\app\app.manifest" `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll `
    @sources
if ($LASTEXITCODE) { throw "csc failed ($LASTEXITCODE)" }
