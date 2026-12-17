# Regenerate the Windows icon from the app's original PNG representations.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing
$source = [IO.File]::ReadAllBytes((Resolve-Path "$PSScriptRoot\..\..\Resources\AppIcon.icns").Path)
$images = @{}
for ($offset = 8; $offset + 8 -le $source.Length; $offset += $length) {
    $length = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($source, $offset+4))
    if ($length -lt 8 -or $offset + $length -gt $source.Length) { throw 'Invalid icns entry' }
    if ($length -lt 32 -or [BitConverter]::ToUInt32($source, $offset+8) -ne 0x474E5089) { continue }
    $size = [Net.IPAddress]::NetworkToHostOrder([BitConverter]::ToInt32($source, $offset+24))
    if ($size -gt 256) { continue }
    $images[$size] = [byte[]]::new($length - 8)
    [Buffer]::BlockCopy($source, $offset + 8, $images[$size], 0, $length - 8)
}
foreach ($size in 16,20,24,40,48,96) {
    $inputStream = [IO.MemoryStream]::new($images[128])
    $inputImage = [Drawing.Image]::FromStream($inputStream)
    $icon = [Drawing.Bitmap]::new($size, $size)
    $graphics = [Drawing.Graphics]::FromImage($icon)
    $outputStream = [IO.MemoryStream]::new()
    try {
        $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
        $graphics.PixelOffsetMode = [Drawing.Drawing2D.PixelOffsetMode]::HighQuality
        $graphics.DrawImage($inputImage, 0, 0, $size, $size)
        $icon.Save($outputStream, [Drawing.Imaging.ImageFormat]::Png)
        $images[$size] = $outputStream.ToArray()
    } finally {
        $graphics.Dispose()
        $icon.Dispose()
        $inputImage.Dispose()
        $inputStream.Dispose()
        $outputStream.Dispose()
    }
}
$target = [IO.Directory]::CreateDirectory("$PSScriptRoot\..\assets")
$writer = [IO.BinaryWriter]::new([IO.File]::Create("$($target.FullName)\App.ico"))
try {
    $writer.Write([uint16]0)
    $writer.Write([uint16]1)
    $writer.Write([uint16]$images.Count)
    $offset = 6 + 16 * $images.Count
    $sizes = $images.Keys | Sort-Object
    foreach ($size in $sizes) {
        $writer.Write([byte]($size % 256))
        $writer.Write([byte]($size % 256))
        $writer.Write([uint16]0)
        $writer.Write([uint16]1)
        $writer.Write([uint16]32)
        $writer.Write([int]$images[$size].Length)
        $writer.Write([int]$offset)
        $offset += $images[$size].Length
    }
    foreach ($size in $sizes) { $writer.Write($images[$size]) }
} finally {
    $writer.Dispose()
}
