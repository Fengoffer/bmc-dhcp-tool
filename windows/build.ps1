[CmdletBinding()]
param([switch]$Test, [switch]$Package)
$ErrorActionPreference = 'Stop'
$framework = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319'
$compiler = Join-Path $framework 'csc.exe'
if (-not (Test-Path -LiteralPath $compiler)) { throw 'Requires .NET Framework 4.8 x64 (csc.exe).' }
Push-Location -LiteralPath $PSScriptRoot
try {
    [void][IO.Directory]::CreateDirectory("$PSScriptRoot\build")
    $options = @('/nologo','/codepage:65001','/optimize+','/platform:x64','/warn:4','/warnaserror+',
        '/r:System.Xaml.dll', '/r:System.Web.Extensions.dll', '/r:System.Xml.dll',
        "/r:$framework\WPF\WindowsBase.dll", "/r:$framework\WPF\PresentationCore.dll",
        "/r:$framework\WPF\PresentationFramework.dll", '/win32manifest:app.manifest',
        '/win32icon:assets\App.ico', '/resource:src\Main.xaml,Main.xaml',
        '/resource:..\Resources\VendorOUI.json,VendorOUI.json', 'src\*.cs')
    & $compiler /target:winexe /out:build\DHCPTool.exe /main:DhcpTool.Program @options
    if ($LASTEXITCODE) { throw 'Application compilation failed' }
    if ($Test -or $Package) {
        & $compiler /target:exe /out:build\Tests.exe /main:DhcpTool.Tests @options 'tests\*.cs'
        if ($LASTEXITCODE) { throw 'Test compilation failed' }
        & .\build\Tests.exe
        if ($LASTEXITCODE) { throw 'Tests failed' }
    }
    if ($Package) { & .\package.ps1 }
} finally { Pop-Location }
