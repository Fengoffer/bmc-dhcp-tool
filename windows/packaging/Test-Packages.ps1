[CmdletBinding()]
param(
    # Called for the portable and installed executables. Return after both close.
    [scriptblock]$SmokeTest
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$baseName = 'DHCPTool-1.1.0-win-x64'
$dist = (Resolve-Path -LiteralPath "$PSScriptRoot\..\..\dist\windows").Path
$build = (Resolve-Path -LiteralPath "$PSScriptRoot\..\build").Path
$testRoot = Join-Path $build ("check-" + [guid]::NewGuid().ToString('N'))
$installDir = "$testRoot\安装 测试"
$portableDir = "$testRoot\绿色 测试"
$setup = "$dist\$baseName-Setup.exe"
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\BmcDhcpTool.Windows'
$links = foreach ($folder in 'DesktopDirectory', 'Programs') {
    Join-Path ([Environment]::GetFolderPath($folder)) 'DHCP 工具 (BMC).lnk'
}
foreach ($target in @($registry) + $links) {
    if (Test-Path -LiteralPath $target) { throw "Existing installation or shortcut. Test skipped to preserve $target" }
}
$sourceFiles = @("$build\DHCPTool.exe", "$PSScriptRoot\..\使用说明.txt", "$PSScriptRoot\..\..\LICENSE")

function Assert-PackageContent([string]$folder) {
    foreach ($file in $sourceFiles) {
        $original = Get-FileHash -LiteralPath $file
        $copy = Get-FileHash -LiteralPath (Join-Path $folder (Split-Path -Leaf $file))
        if ($copy.Hash -ne $original.Hash) { throw "Unexpected contents at $($copy.Path)" }
    }
}

function Invoke-TestInstaller([string]$exe, [string]$arguments) {
    $process = Start-Process -FilePath $exe -ArgumentList $arguments -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "$exe failed with exit code $($process.ExitCode)" }
}

$checksums = Get-Content -LiteralPath "$dist\SHA256SUMS.txt"
foreach ($file in "$baseName-Setup.exe", "$baseName-Portable.zip") {
    $hash = (Get-FileHash -LiteralPath "$dist\$file").Hash
    if ($checksums -notcontains "$hash  $file") { throw "Checksum mismatch for $file" }
}
try {
    [IO.Compression.ZipFile]::ExtractToDirectory("$dist\$baseName-Portable.zip", $portableDir)
    Assert-PackageContent $portableDir
    if ((Get-Item -LiteralPath "$portableDir\portable.flag").Length -ne 0) { throw 'Invalid portable flag' }
    if ($SmokeTest) { & $SmokeTest "$portableDir\DHCPTool.exe" 'portable' $testRoot }
    Write-Output 'PASS portable archive, marker and packaged file hashes'

    # Use a fresh destination, including spaces and non-ASCII characters.
    Invoke-TestInstaller $setup "/S /D=$installDir"
    Assert-PackageContent $installDir
    if (Test-Path -LiteralPath "$installDir\portable.flag") { throw 'Installed application must not have a portable flag' }
    $registered = Get-ItemProperty -LiteralPath $registry
    if ($registered.InstallLocation -ne $installDir -or
        $registered.UninstallString -ne ('"{0}\Uninstall.exe"' -f $installDir)) {
        throw 'Invalid uninstall registration'
    }
    $shell = New-Object -ComObject WScript.Shell
    foreach ($link in $links) {
        if ($shell.CreateShortcut($link).TargetPath -ne "$installDir\DHCPTool.exe") {
            throw "Unexpected shortcut target at $link"
        }
    }
    Write-Output 'PASS installation, registration, desktop and Start menu shortcuts'
    # A second installation must retain unrelated files and the registered location.
    [IO.File]::WriteAllText("$installDir\keep.txt", 'keep')
    Invoke-TestInstaller $setup "/S /D=$installDir"
    Assert-PackageContent $installDir
    if ($SmokeTest) { & $SmokeTest "$installDir\DHCPTool.exe" 'installed' $testRoot }
    Write-Output 'PASS reinstallation and installed file hashes'
} finally {
    if ((Test-Path -LiteralPath $registry) -and (Get-ItemProperty -LiteralPath $registry).InstallLocation -eq $installDir) {
        Invoke-TestInstaller "$installDir\Uninstall.exe" '/S'
    }
    foreach ($path in @($registry, "$installDir\Uninstall.exe", "$installDir\DHCPTool.exe",
            "$installDir\LICENSE", "$installDir\使用说明.txt") + $links) {
        if (Test-Path -LiteralPath $path) { throw "Uninstall did not clean up $path" }
    }
    if ((Test-Path -LiteralPath $testRoot) -and (Split-Path -Parent (Resolve-Path -LiteralPath $testRoot).Path) -eq $build) {
        $kept = Test-Path -LiteralPath "$installDir\keep.txt"
        Remove-Item -LiteralPath $testRoot -Recurse -Force
    }
}
if (-not $kept) { throw 'An unrelated file was deleted during the installation cycle' }
Write-Output 'PASS uninstallation and preservation of unrelated files'
