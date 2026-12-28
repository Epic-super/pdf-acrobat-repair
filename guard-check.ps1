<#
.SYNOPSIS
    Acrobat guard v8 - one-shot check, invoked every 3 minutes by Task Scheduler.

.DESCRIPTION
    No long-lived process: each invocation checks once and exits. This makes it
    immune to the hidden PowerShell process being killed by sleep/cleanup tools
    (v7 died silently after 09:24 and left the machine unprotected for hours).

    State counters persist in guard_state.txt so "consecutive ticks" semantics
    survive across invocations. Six layers from v7 are preserved.
#>

$dir      = 'C:\Users\JS20250721\AppData\Local\AcrobatGuard'
$log      = Join-Path $dir 'guard.log'
$stateFile = Join-Path $dir 'guard_state.txt'
$sm       = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\SessionManagement'
$tray     = 'C:\Program Files (x86)\Adobe\Acrobat DC\Acrobat\acrotray.exe'
$killThreshold   = 1
$shellThreshold  = 1
$maxUptimeMin    = 15
$maxTabs         = 10

function Write-GuardLog($msg) {
    $line = '[{0}] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $msg
    Add-Content -Path $log -Value $line -ErrorAction SilentlyContinue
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
        if (Test-Path $p) { Remove-Item -Path $p -Recurse -Force; $deleted = $true }
    }
    Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
    return $deleted
}
function Reset-Acrobat($reason) {
    Write-GuardLog ("RECYCLE ($reason): killing Acrobat, clearing session, restarting tray")
    Get-Process -Name Acrobat, AcroCEF -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    $survivors = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
    if ($survivors.Count -gt 0) {
        # ELEVATED / protected process: normal user has no permission to kill it.
        # Do not spin restarting tray every minute; log a clear actionable hint.
        Write-GuardLog ("ELEVATED PROCESS NOT KILLABLE (PID {0}) - run an elevated PowerShell: Stop-Process -Id {0} -Force" -f ($survivors[0].Id))
        Write-Counters 0 0
        return
    }
    [void](Clear-Session)
    if (Test-Path $tray) { Start-Process $tray -ErrorAction SilentlyContinue }
    Write-Counters 0 0
    Write-GuardLog 'recycle done'
}

try {
    $c = Read-Counters
    $stuckTicks = $c[0]; $shellTicks = $c[1]
    $props = Get-ItemProperty -Path $sm -ErrorAction SilentlyContinue
    $acrobat = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
    $flagZero = ($props -and $props.bNormalExit -eq 0)
    $withWindow = @($acrobat | Where-Object { $_.MainWindowHandle -ne 0 })
    $ghostState = ($acrobat.Count -gt 1) -or ($withWindow.Count -eq 0)

    # Layer 1 + 3: normalize flag; repeated rewrite by a live process = stuck.
    if ($flagZero -and $acrobat.Count -gt 0) {
        $stuckTicks++
        Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
        Write-GuardLog ("bNormalExit rewritten by live Acrobat ($stuckTicks/$killThreshold)")
        if ($stuckTicks -ge $killThreshold) {
            Reset-Acrobat 'stuck confirmed'
            exit 0
        }
    } elseif ($flagZero) {
        [void](Clear-Session)
        $stuckTicks = 0
        Write-GuardLog 'idle: bNormalExit normalized, stale tabs removed'
    } else {
        $stuckTicks = 0
    }

    # Layer 2: delete stale tabs when idle.
    if ($acrobat.Count -eq 0) {
        if (Clear-Session) { Write-GuardLog 'idle: stale session tabs removed' }
        Write-Counters 0 0
        exit 0
    }

    # Layer 5 + 6: ghost/multi-process + combined fast trigger.
    if ($ghostState) {
        $shellTicks++
        Write-GuardLog ("ghost/multi-process state ($shellTicks/$shellThreshold)")
        if (($ghostState -and $flagZero) -or ($shellTicks -ge $shellThreshold)) {
            Reset-Acrobat 'ghost + dirty flag combined'
            exit 0
        }
    } else {
        $shellTicks = 0
    }

    # Layer 7: tab accumulation cap. A batch of PDFs opening in one instance
    # piles up tabs (17 seen) and slows double-click forwarding to 16s.
    $tabCount = (Get-ItemProperty (Join-Path $sm 'cWindowsCurrent\cWin0') -ErrorAction SilentlyContinue).iTabCount
    if ($tabCount -ge $maxTabs) {
        Reset-Acrobat ("tab backlog {0} >= {1}" -f $tabCount, $maxTabs)
        exit 0
    }

    # Layer 4: uptime cap (graceful close first, then force).
    $main = $withWindow | Select-Object -First 1
    if ($main) {
        $uptimeMin = ((Get-Date) - $main.StartTime).TotalMinutes
        if ($uptimeMin -ge $maxUptimeMin) {
            $main.CloseMainWindow() | Out-Null
            Start-Sleep -Seconds 3
            if (Get-Process -Name Acrobat -ErrorAction SilentlyContinue) {
                Reset-Acrobat ("uptime cap {0:N0}min (graceful close failed -> force)" -f $uptimeMin)
            } else {
                Write-GuardLog ("uptime cap {0:N0}min: graceful close ok, clearing session" -f $uptimeMin)
                [void](Clear-Session)
                if (Test-Path $tray) { Start-Process $tray -ErrorAction SilentlyContinue }
                Write-Counters 0 0
            }
            exit 0
        }
    }
    Write-Counters $stuckTicks $shellTicks
} catch {
    Write-GuardLog ('error: ' + $_.Exception.Message)
}
