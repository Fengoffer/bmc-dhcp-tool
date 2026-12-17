[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
if (Test-Path -LiteralPath "$env:LOCALAPPDATA\BmcDhcpTool\settings.json") {
    throw 'Existing settings detected. Run the smoke test under a clean Windows user profile.'
}
function Get-UiControl($window, [string]$id) {
    $condition = New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::AutomationIdProperty, $id)
    for ($i = 0; $i -lt 25; $i++) {
        $element = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $condition)
        if ($null -ne $element) { return $element }
        Start-Sleep -Milliseconds 100
    }
    throw "Missing UI control $id"
}
function Select-UiRadio($window, [string]$id) {
    $radio = Get-UiControl $window $id
    $radio.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    Start-Sleep -Milliseconds 120
}
& "$PSScriptRoot\Test-Packages.ps1" -SmokeTest {
    param($exe,$mode,$testRoot)
    $process = Start-Process -WindowStyle Hidden -FilePath $exe -PassThru
    try {
        for ($i=0; $i -lt 100; $i++) {
            Start-Sleep -Milliseconds 100
            $process.Refresh()
            if ($process.HasExited) { throw "$mode closed unexpectedly" }
            if ($process.MainWindowHandle -ne [IntPtr]::Zero) { break }
        }
        if ($process.MainWindowHandle -eq [IntPtr]::Zero) { throw "$mode did not show a window" }
        $ui = [System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle)
        [void](Get-UiControl $ui 'StartService')
        $refresh = Get-UiControl $ui 'Refresh'
        $refresh.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
        Start-Sleep -Milliseconds 250
        Select-UiRadio $ui 'DiscoveryTab'
        Select-UiRadio $ui 'Passive'
        $probe = Get-UiControl $ui 'Discover'
        if ($probe.Current.IsEnabled) {
            # Exercise only passive neighbor-table reads. Never click an active scan.
            if ($probe.Current.Name -ne '开始被动监听') { throw 'Incorrect discovery mode' }
            $invoke = $probe.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)
            $invoke.Invoke()
            Start-Sleep -Milliseconds 650
            if ($probe.Current.Name -ne '停止探测') { throw 'Passive mode exited prematurely' }
            $invoke.Invoke()
            Start-Sleep -Milliseconds 500
            if ($probe.Current.Name -ne '开始被动监听') { throw 'Failed to stop passive mode' }
            Write-Output "PASS $mode passive start and stop"
        }
        Select-UiRadio $ui 'DhcpTab'
        $minutes = Get-UiControl $ui 'Minutes'
        $value = $minutes.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)
        if ($value.Current.Value -ne '0') { throw "$mode settings leaked" }
        if ($mode -eq 'portable') {
            $value.SetValue('12')
            Start-Sleep -Milliseconds 800
            $path = Join-Path (Split-Path -Parent $exe) 'data\settings.json'
            if ((Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json).Minutes -ne '12') {
                throw 'Portable settings not saved'
            }
        }
        $ui.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close()
        if (-not $process.WaitForExit(8000) -or $process.ExitCode -ne 0) { throw "Closing failed for $mode" }
        Write-Output "PASS $mode startup, adapter refresh, navigation, settings and shutdown"
    } finally {
        if (-not $process.HasExited) {
            [void]$process.CloseMainWindow()
            if (-not $process.WaitForExit(3000)) { $process.Kill(); $process.WaitForExit() }
        }
        $process.Dispose()
    }
}
