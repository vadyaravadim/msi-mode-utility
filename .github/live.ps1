param(
    [Parameter(Mandatory)][string]$Script,
    [Parameter(Mandatory)][string]$Root,
    [Parameter(Mandatory)][string]$Ps
)

$ErrorActionPreference = 'Stop'
$Script = (Resolve-Path -LiteralPath $Script).Path
$folder = Split-Path -Parent $Script
$problems = [System.Collections.Generic.List[string]]::new()
$label = 'start'

function Write-Note([string[]]$Lines) { foreach ($l in $Lines) { Write-Host $l } }
function Add-Problem([string]$Text) { $problems.Add("$label - $Text"); Write-Host "PROBLEM: $Text" }
function Get-UndoFiles { @(Get-ChildItem -LiteralPath $folder -Filter 'msi_undo_*.reg' | ForEach-Object Name | Sort-Object) }
function Get-RootFiles { @(Get-ChildItem -LiteralPath $Root | ForEach-Object Name | Sort-Object) }

function Get-Devices {
    foreach ($d in @(Get-PnpDevice -PresentOnly)) {
        if ($d.InstanceId -notlike 'PCI\*' -or -not $d.FriendlyName) { continue }
        $im = "Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Enum\$($d.InstanceId)\Device Parameters\Interrupt Management"
        if (Test-Path -LiteralPath $im) {
            [pscustomobject]@{ Id = $d.InstanceId; Name = $d.FriendlyName; Path = "$im\MessageSignaledInterruptProperties" }
        }
    }
}

function Get-Setting([string]$Path) {
    $v = (Get-ItemProperty -LiteralPath $Path -Name 'MSISupported' -ErrorAction SilentlyContinue).MSISupported
    if ($v -eq 1) { 'Enabled' } elseif ($v -eq 0) { 'Disabled' } else { 'Default' }
}

function Get-Mode([string]$Id) {
    $vectors = @($script:irqs[$Id] | Where-Object { $null -ne $_ })
    if (-not $vectors.Count) { '-' }
    elseif (@($vectors | Where-Object { $_ -ge 0 }).Count) { 'Line IRQ' }
    else { 'MSI' }
}

function Get-State {
    foreach ($d in $devices) {
        $exists = Test-Path -LiteralPath $d.Path
        $v = (Get-ItemProperty -LiteralPath $d.Path -Name 'MSISupported' -ErrorAction SilentlyContinue).MSISupported
        "$($d.Id) | key=$exists | MSISupported=$v"
    }
}

function Invoke-Utility([string[]]$Switches) {
    $ErrorActionPreference = 'Continue'
    $out = & $Ps -NoProfile -ExecutionPolicy Bypass -File $Script @Switches 2>&1 | ForEach-Object { "$_" -replace '\x1b\[[0-9;]*m', '' }
    $code = $LASTEXITCODE
    Write-Note "> msi-mode-utility.ps1 $($Switches -join ' ')"
    $out | ForEach-Object { Write-Host "  $_" }
    if ($code -ne 0) { Add-Problem "exit code $code" }
    if (@($out | Where-Object { $_ -match '^ERROR:' }).Count) { Add-Problem 'the run printed an ERROR: line' }
    return ,@($out)
}

function Get-Rows([string[]]$Out) {
    $rows = [System.Collections.Generic.List[object]]::new()
    $msiAt = -1
    $modeAt = -1
    foreach ($line in $Out) {
        if ($msiAt -lt 0) {
            if ($line -match '^\s*Name\s+(MSI)\s+(Mode)') {
                $msiAt = $line.IndexOf('MSI')
                $modeAt = $line.IndexOf('Mode')
            }
            continue
        }
        if ($line -match '^\s*-+\s+-+\s+-+\s*$') { continue }
        if ($line.Length -le $modeAt -or $line.Trim() -eq '') { break }
        $setting = $line.Substring($msiAt, $modeAt - $msiAt).Trim()
        if ($setting -notin 'Default', 'Enabled', 'Disabled') { continue }
        $rows.Add([pscustomobject]@{ Name = $line.Substring(0, $msiAt).Trim(); Setting = $setting; Mode = $line.Substring($modeAt).Trim() })
    }
    $rows.ToArray()
}

$nt = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$psv = (& $Ps -NoProfile -Command '$PSVersionTable.PSVersion.ToString()')
Write-Note "$($nt.ProductName) $($nt.DisplayVersion), build $($nt.CurrentBuild).$($nt.UBR), $env:PROCESSOR_ARCHITECTURE"
Write-Note "PowerShell $($PSVersionTable.PSVersion) runs the check, $psv runs the script"
Write-Note "Elevated: $(([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))"

$devices = @(Get-Devices)
$script:irqs = @{}
foreach ($r in Get-CimInstance Win32_PNPAllocatedResource) {
    if ($r.Antecedent.CimClass.CimClassName -ne 'Win32_IRQResource') { continue }
    $n = [int64]$r.Antecedent.IRQNumber
    if ($n -gt 2147483647) { $n -= 4294967296 }
    $script:irqs[$r.Dependent.DeviceID] += @($n)
}
Write-Note "PCI devices with an Interrupt Management key on this machine: $($devices.Count)"
foreach ($d in $devices) { Write-Note "  $($d.Name) | $(Get-Setting $d.Path) | $(Get-Mode $d.Id)" }
if (-not $devices.Count) { Write-Note 'NOTE: nothing to compare the table with on this machine' }

$before = @(Get-State)
$undoBefore = @(Get-UndoFiles)
$rootBefore = @(Get-RootFiles)

$label = '-Status'
$status = Invoke-Utility @('-Status')
$label = '-Status -ShowAll'
$all = Invoke-Utility @('-Status', '-ShowAll')
$label = 'after the runs'

foreach ($run in @(@{ Name = '-Status'; Out = $status }, @{ Name = '-Status -ShowAll'; Out = $all })) {
    $label = $run.Name
    if (@($run.Out | Where-Object { $_ -match '^\s*MSI MODE UTILITY ' }).Count -ne 1) { Add-Problem 'the banner is printed exactly once' }
    $rows = @(Get-Rows $run.Out)
    $hiddenLine = @($run.Out | Where-Object { $_ -match '^(\d+) more device\(s\) with an Interrupt Management key' })
    $hidden = if ($hiddenLine.Count -eq 1) { [int]([regex]::Match($hiddenLine[0], '^(\d+) ').Groups[1].Value) } else { -1 }
    $none = @($run.Out | Where-Object { $_ -match '^No matching devices found' })
    $ruled = @($run.Out | Where-Object { $_ -match '^\s*-{3,}\s+-{3,}\s' })
    Write-Note "rows: $($rows.Count), hidden: $hidden, empty note: $($none.Count)"
    if (-not $rows.Count -and $ruled.Count) {
        Write-Note "NOTE: the table of $($run.Name) has no readable MSI and Mode columns at this width, so its rows are not checked"
        continue
    }
    if ($none.Count) {
        if ($run.Name -eq '-Status -ShowAll' -and $devices.Count) { Add-Problem "-ShowAll found no matching device for $($devices.Count) PCI devices" }
        elseif ($rows.Count -ne 0) { Add-Problem 'a run that found no matching devices still prints device rows' }
    } elseif ($run.Name -eq '-Status' -and $hidden -ge 0) {
        if ($rows.Count + $hidden -ne $devices.Count) { Add-Problem "$($rows.Count) rows and $hidden hidden devices do not add up to the $($devices.Count) PCI devices with an Interrupt Management key" }
    } elseif ($rows.Count -ne $devices.Count) {
        Add-Problem "$($rows.Count) rows for $($devices.Count) PCI devices with an Interrupt Management key"
    }
    $unmatched = 0
    foreach ($row in $rows) {
        $d = @($devices | Where-Object { $_.Name -eq $row.Name })
        if ($d.Count -ne 1) { $unmatched++; continue }
        $setting = Get-Setting $d[0].Path
        $mode = Get-Mode $d[0].Id
        $modeMatches = if ($mode -eq 'Line IRQ') { $row.Mode -like 'Line IRQ*' } else { $row.Mode -eq $mode }
        if ($row.Setting -ne $setting) { Add-Problem "$($row.Name): the table says $($row.Setting), the registry says $setting" }
        if (-not $modeMatches) { Add-Problem "$($row.Name): the table says '$($row.Mode)', the IRQs Windows assigned say $mode" }
    }
    if ($unmatched) { Write-Note "NOTE: $unmatched row(s) of $($run.Name) have a name that belongs to no single device, so their MSI and Mode are not checked" }
}

$label = 'after the runs'
$after = @(Get-State)
if (@(Compare-Object $before $after).Count) { Add-Problem 'MSISupported changed between before and after' }
if (@(Compare-Object $undoBefore @(Get-UndoFiles)).Count) { Add-Problem 'an undo file appeared or disappeared' }
if (@(Compare-Object $rootBefore @(Get-RootFiles)).Count) { Add-Problem 'a file appeared in the root folder' }

Write-Note ''
Write-Note "Problems: $($problems.Count)"
$problems | ForEach-Object { Write-Host "  $_" }
exit ([int]($problems.Count -gt 0))
