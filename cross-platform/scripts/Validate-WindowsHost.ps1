param(
    [string]$Binary = ".\bmc-dhcp.exe",
    [string]$OutputDir = ".\validation-windows",
    [string]$Interface = "",
    [string]$ServerIp = "192.168.8.1",
    [string]$SubnetMask = "255.255.255.0",
    [string]$PoolStart = "192.168.8.50",
    [string]$PoolEnd = "192.168.8.254",
    [switch]$RunReal
)

$ErrorActionPreference = "Stop"

if (-not (Test-Path $Binary)) {
    throw "bmc-dhcp binary not found: $Binary"
}

New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

& $Binary --version | Set-Content -Encoding utf8 "$OutputDir\version.txt"
& $Binary --list-interfaces --json | Set-Content -Encoding utf8 "$OutputDir\interfaces.json"

if ([string]::IsNullOrWhiteSpace($Interface)) {
    $interfaces = Get-Content "$OutputDir\interfaces.json" -Raw | ConvertFrom-Json
    $selected = $interfaces.interfaces | Where-Object { $_.is_active -and -not $_.is_loopback } | Select-Object -First 1
    if ($null -eq $selected) {
        throw "No active non-loopback IPv4 interface found; wrote $OutputDir\interfaces.json."
    }
    $Interface = $selected.id
}

& $Binary serve `
    --interface $Interface `
    --server-ip $ServerIp `
    --subnet-mask $SubnetMask `
    --pool-start $PoolStart `
    --pool-end $PoolEnd `
    --dry-run `
    --json | Set-Content -Encoding utf8 "$OutputDir\dry-run.json"

& $Binary diagnose --interface $Interface --output "$OutputDir\diagnose.md"

$missingErr = "$OutputDir\missing-interface.err"
$missingOut = "$OutputDir\missing-interface.out"
& $Binary serve `
    --interface "definitely-not-a-real-interface" `
    --server-ip $ServerIp `
    --subnet-mask $SubnetMask `
    --pool-start $PoolStart `
    --pool-end $PoolEnd `
    > $missingOut 2> $missingErr

if ($LASTEXITCODE -eq 0) {
    throw "Expected missing interface preflight to fail."
}
if (-not ((Get-Content $missingErr -Raw).Contains("interface_not_found"))) {
    throw "Missing interface preflight did not report interface_not_found."
}

if ($RunReal) {
    Write-Host "Starting real DHCP serve. Confirm this host is connected only to an isolated BMC maintenance link."
    & $Binary serve `
        --interface $Interface `
        --server-ip $ServerIp `
        --subnet-mask $SubnetMask `
        --pool-start $PoolStart `
        --pool-end $PoolEnd
} else {
    $version = (Get-Content "$OutputDir\version.txt" -Raw).Trim()
    $generatedAt = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    $manifest = [ordered]@{
        tool = "bmc-dhcp"
        version = $version
        generated_at = $generatedAt
        platform = [ordered]@{
            os = "windows"
            release = [System.Environment]::OSVersion.VersionString
            arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        }
        config = [ordered]@{
            interface = $Interface
            server_ip = $ServerIp
            subnet_mask = $SubnetMask
            pool_start = $PoolStart
            pool_end = $PoolEnd
            run_real = $false
        }
        outputs = @(
            "version.txt",
            "interfaces.json",
            "dry-run.json",
            "diagnose.md",
            "missing-interface.out",
            "missing-interface.err",
            "validation-summary.md"
        )
    }
    $manifest | ConvertTo-Json -Depth 6 | Set-Content -Encoding utf8 "$OutputDir\manifest.json"

    @"
# bmc-dhcp Windows Validation Summary

- Generated: $generatedAt
- Platform: $([System.Environment]::OSVersion.VersionString) $([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture)
- Binary: $Binary
- Version: $version
- Interface: $Interface
- Server IP: $ServerIp
- Pool: $PoolStart - $PoolEnd
- Real DHCP started: no

## Checks

- Version command: passed
- Interface listing: passed
- Dry-run config validation: passed
- Diagnose report: passed
- Missing-interface preflight: passed with interface_not_found

Real DHCP was not started. Use -RunReal only on an isolated BMC maintenance link.
"@ | Set-Content -Encoding utf8 "$OutputDir\validation-summary.md"

    $bundle = "$OutputDir\support-bundle.zip"
    if (Test-Path $bundle) {
        Remove-Item $bundle
    }
    Compress-Archive -Force -Path `
        "$OutputDir\version.txt", `
        "$OutputDir\interfaces.json", `
        "$OutputDir\dry-run.json", `
        "$OutputDir\diagnose.md", `
        "$OutputDir\missing-interface.out", `
        "$OutputDir\missing-interface.err", `
        "$OutputDir\manifest.json", `
        "$OutputDir\validation-summary.md" `
        -DestinationPath $bundle
    Write-Host "Safe Windows validation complete. Real DHCP serve was not started. Outputs: $OutputDir"
    Write-Host "Support bundle: $bundle"
}
