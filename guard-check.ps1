#requires -Version 5.1
<#
.SYNOPSIS
    Acrobat guard check-once (v8). Invoked every 3 minutes by scheduled task
    "AcrobatGuard" installed by fix.ps1. Exits immediately after one check.

    No long-lived process => immune to sleep / cleanup tools killing it.
    Six layers: normalize flag, idle cleanup, stuck-kill, uptime cap,
    ghost/multi-process detection, combined fast trigger.
#>

$dir           = Join-Path $env:LOCALAPPDATA 'AcrobatGuard'
$log           = Join-Path $dir 'guard.log'
$stateFile     = Join-Path $dir 'guard_state.txt'
$sm            = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\SessionManagement'
$tray          = 'C:\Program Files (x86)\Adobe\Acrobat DC\Acrobat\acrotray.exe'
$killThreshold = 2
$shellThreshold= 2
$maxUptimeMin  = 20

function Write-Log($msg) {
    Add-Content -Path $log -Value ('[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg) -ErrorAction SilentlyContinue
}
function Read-Counters {
    if (Test-Path $stateFile) {
        $raw = Get-Content $stateFile -Raw -ErrorAction SilentlyContinue
        if ($raw -match '^(\d+),(\d+)$') { return @([int]$Matches[1], [int]$Matches[2]) }
    }
    return @(0, 0)
}
function Write-Counters($a, $b) {
    Set-Content -Path $stateFile -Value "$a,$b" -Encoding ASCII -ErrorAction SilentlyContinue
}
function Clear-Session {
    $deleted = $false
    foreach ($s in @('cWindowsCurrent', 'cWindowsPrev')) {
        $p = Join-Path $sm $s
        if (Test-Path $p) { Remove-Item $p -Recurse -Force; $deleted = $true }
    }
    Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
    return $deleted
}
function Reset-Acrobat($reason) {
    Write-Log ("RECYCLE ($reason): killing Acrobat, clearing session, restarting tray")
    Get-Process -Name Acrobat, AcroCEF -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    [void](Clear-Session)
    if (Test-Path $tray) { Start-Process $tray -ErrorAction SilentlyContinue }
    Write-Counters 0 0
    Write-Log 'recycle done'
}

try {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $c = Read-Counters
    $stuckTicks = $c[0]; $shellTicks = $c[1]
    $props = Get-ItemProperty -Path $sm -ErrorAction SilentlyContinue
    $acrobat = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
    $flagZero = ($props -and $props.bNormalExit -eq 0)
    $withWindow = @($acrobat | Where-Object { $_.MainWindowHandle -ne 0 })
    $ghostState = ($acrobat.Count -gt 1) -or ($withWindow.Count -eq 0)

    # 1 + 3: normalize flag; repeated rewrite by a live process = stuck
    if ($flagZero -and $acrobat.Count -gt 0) {
        $stuckTicks++
        Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
        Write-Log ("bNormalExit rewritten by live Acrobat ($stuckTicks/$killThreshold)")
        if ($stuckTicks -ge $killThreshold) { Reset-Acrobat 'stuck confirmed'; exit 0 }
    } elseif ($flagZero) {
        [void](Clear-Session)
        $stuckTicks = 0
        Write-Log 'idle: bNormalExit normalized, stale tabs removed'
    } else {
        $stuckTicks = 0
    }

    # 2: delete stale tabs when idle
    if ($acrobat.Count -eq 0) {
        if (Clear-Session) { Write-Log 'idle: stale session tabs removed' }
        Write-Counters 0 0
        exit 0
    }

    # 5 + 6: ghost/multi-process + combined fast trigger
    if ($ghostState) {
        $shellTicks++
        Write-Log ("ghost/multi-process state ($shellTicks/$shellThreshold)")
        if (($ghostState -and $flagZero) -or ($shellTicks -ge $shellThreshold)) {
            Reset-Acrobat 'ghost + dirty flag combined'
            exit 0
        }
    } else { $shellTicks = 0 }

    # 4: uptime cap (graceful close first, then force)
    $main = $withWindow | Select-Object -First 1
    if ($main) {
        $uptimeMin = ((Get-Date) - $main.StartTime).TotalMinutes
        if ($uptimeMin -ge $maxUptimeMin) {
            $main.CloseMainWindow() | Out-Null
            Start-Sleep -Seconds 3
            if (Get-Process -Name Acrobat -ErrorAction SilentlyContinue) {
                Reset-Acrobat ("uptime cap {0:N0}min (graceful close failed -> force)" -f $uptimeMin)
            } else {
                Write-Log ("uptime cap {0:N0}min: graceful close ok, clearing session" -f $uptimeMin)
                [void](Clear-Session)
                if (Test-Path $tray) { Start-Process $tray -ErrorAction SilentlyContinue }
                Write-Counters 0 0
            }
            exit 0
        }
    }
    Write-Counters $stuckTicks $shellTicks
} catch {
    Write-Log ('error: ' + $_.Exception.Message)
}
