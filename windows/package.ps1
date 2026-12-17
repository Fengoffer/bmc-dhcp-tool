[CmdletBinding()]
param(
    # Optionally use a local, trusted NSIS 3.x compiler for offline builds.
    [string]$MakeNsis
)
$ErrorActionPreference = 'Stop'
$version = '1.1.0'
$baseName = "DHCPTool-$version-win-x64"
$build = (Resolve-Path -LiteralPath "$PSScriptRoot\build").Path
$binary = Get-Item -LiteralPath "$build\DHCPTool.exe"
$guide = Get-Item -LiteralPath "$PSScriptRoot\使用说明.txt"
$license = Get-Item -LiteralPath "$PSScriptRoot\..\LICENSE"
$destination = [IO.Directory]::CreateDirectory("$PSScriptRoot\..\dist\windows").FullName
$stage = Join-Path $build ("stage-" + [guid]::NewGuid().ToString('N'))
$setup = Join-Path $stage "$baseName-Setup.exe"
$portable = Join-Path $stage "$baseName-Portable.zip"
Add-Type -AssemblyName System.IO.Compression.FileSystem

try {
    $app = [IO.Directory]::CreateDirectory("$stage\app").FullName
    foreach ($source in $binary, $guide, $license) {
        Copy-Item -LiteralPath $source.FullName -Destination $app
    }
    # NSIS reads a UTF-16 license page. Both packages retain the original LICENSE.
    $text = [IO.File]::ReadAllText($license.FullName).Replace("`r`n", "`n").Replace("`n", "`r`n")
    [IO.File]::WriteAllText("$stage\license-unicode.txt", $text, [Text.Encoding]::Unicode)

    if (-not $MakeNsis) {
        $hash = '56581F90DB321581C5381193D796FFFCF2D24B2F8FED2160A6C6A3BAA67F2C4F'
        $archive = Join-Path ([IO.Path]::GetTempPath()) 'BmcDhcpTool-nsis-3.12.zip'
        if (-not (Test-Path -LiteralPath $archive -PathType Leaf) -or
            (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $hash) {
            $url = 'https://downloads.sourceforge.net/project/nsis/NSIS%203/3.12/nsis-3.12.zip'
            Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile "$stage\nsis.zip"
        } else {
            Copy-Item -LiteralPath $archive -Destination "$stage\nsis.zip"
        }
        if ((Get-FileHash -LiteralPath "$stage\nsis.zip" -Algorithm SHA256).Hash -ne $hash) {
            throw 'NSIS archive SHA-256 mismatch. Provide a verified makensis.exe using -MakeNsis.'
        }
        if (-not (Test-Path -LiteralPath $archive)) {
            Copy-Item -LiteralPath "$stage\nsis.zip" -Destination $archive
        }
        [IO.Compression.ZipFile]::ExtractToDirectory("$stage\nsis.zip", $stage)
        $MakeNsis = "$stage\nsis-3.12\makensis.exe"
    }

    $size = [Math]::Ceiling(($binary.Length + $license.Length + $guide.Length) / 1024) + 200
    & $MakeNsis /V2 /WX "/DVERSION=$version" "/DSTAGE=$stage" "/DOUTPUT=$setup" "/DSIZE_KB=$size" "$PSScriptRoot\packaging\Installer.nsi"
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $setup)) {
        throw "NSIS failed ($LASTEXITCODE)"
    }

    [IO.File]::WriteAllBytes("$app\portable.flag", [byte[]]@())
    [IO.Compression.ZipFile]::CreateFromDirectory($app, $portable,
        [IO.Compression.CompressionLevel]::Optimal, $false, [Text.Encoding]::UTF8)
    $checksums = foreach ($file in $setup, $portable) {
        $sum = Get-FileHash -Algorithm SHA256 -LiteralPath $file
        '{0}  {1}' -f $sum.Hash.ToLowerInvariant(), [IO.Path]::GetFileName($file)
    }
    [IO.File]::WriteAllLines("$stage\SHA256SUMS.txt", [string[]]$checksums, [Text.Encoding]::ASCII)
    foreach ($file in $setup, $portable, "$stage\SHA256SUMS.txt") {
        Copy-Item -LiteralPath $file -Destination $destination -Force -PassThru
    }
} finally {
    if ((Test-Path -LiteralPath $stage) -and (Split-Path -Parent (Resolve-Path -LiteralPath $stage).Path) -eq $build) {
        Remove-Item -LiteralPath $stage -Recurse -Force
    }
}
