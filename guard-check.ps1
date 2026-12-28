#requires -Version 5.1
<#
.SYNOPSIS
    Acrobat guard v13 - detect & ASK, never kill automatically.

.DESCRIPTION
    One-shot check invoked by scheduled task "AcrobatGuard" every 1 minute.
    When an anomaly is detected, it shows a Yes/No popup with a 60s timeout.
    ONLY if the user clicks "Yes" does it restart Acrobat; "No" or timeout
    means NO action at all. A 10-minute cooldown prevents repeated popups.

    bNormalExit is NEVER used as a kill trigger (Acrobat rewrites it to 0
    during normal use). Session flags are normalized only when Acrobat is
    not running.
#>

$dir            = Join-Path $env:LOCALAPPDATA 'AcrobatGuard'
$log            = Join-Path $dir 'guard.log'
$stateFile      = Join-Path $dir 'guard_state.txt'
$cooldownFile   = Join-Path $dir 'last_ask.txt'
$sm             = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\SessionManagement'
$tray           = 'C:\Program Files (x86)\Adobe\Acrobat DC\Acrobat\acrotray.exe'
$shellThreshold = 2      # ghost/multi-process for 2 consecutive minutes
$maxUptimeMin   = 30
$maxTabs        = 15
$idleTitleMin   = 3      # title unchanged for 3 min => user idle
$askCooldownMin = 10     # no more than one popup per 10 minutes
$popupTimeout   = 60     # seconds; timeout = no action

function Write-GuardLog($msg) {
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
        if (Test-Path $p) { Remove-Item -Path $p -Recurse -Force; $deleted = $true }
    }
    Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
    return $deleted
}
function Stop-AcrobatOnApproval($reason) {
    Write-GuardLog ("USER APPROVED ($reason): closing Acrobat gracefully")
    $main = Get-Process -Name Acrobat -ErrorAction SilentlyContinue |
        Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    if ($main) { $main.CloseMainWindow() | Out-Null }
    Start-Sleep -Seconds 3
    if (Get-Process -Name Acrobat -ErrorAction SilentlyContinue) {
        Get-Process -Name Acrobat, AcroCEF -ErrorAction SilentlyContinue |
            Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
    }
    $survivors = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
    if ($survivors.Count -gt 0) {
        Write-GuardLog ("ELEVATED PROCESS NOT KILLABLE (PID {0}) - run elevated PowerShell: Stop-Process -Id {0} -Force" -f $survivors[0].Id)
        Write-Counters 0 0
        return
    }
    [void](Clear-Session)
    if (Test-Path $tray) { Start-Process $tray -ErrorAction SilentlyContinue }
    Write-Counters 0 0
    Write-GuardLog 'user-approved restart done'
}
function Ask-User($reason) {
    # Cooldown: never nag more than once per 10 minutes.
    if (Test-Path $cooldownFile) {
        $raw = Get-Content $cooldownFile -Raw -ErrorAction SilentlyContinue
        $last = $null
        if ($raw) { try { $last = [datetime]::Parse($raw) } catch {} }
        if ($last -and (((Get-Date) - $last).TotalMinutes -lt $askCooldownMin)) {
            Write-GuardLog ("cooldown: skipped popup for $reason")
            return
        }
    }
    Set-Content -Path $cooldownFile -Value (Get-Date -Format 'o') -Encoding ASCII -ErrorAction SilentlyContinue
    $msg = "检测到 Acrobat 可能出现异常：`n`n原因：$reason`n`n是否重启 Acrobat 以恢复双击打开？`n`n[是] 重启（会关闭当前打开的 PDF）`n[否] 或 $popupTimeout 秒不操作 = 不做任何操作"
    $ws = New-Object -ComObject WScript.Shell
    $r = $ws.Popup($msg, $popupTimeout, 'Acrobat 维护询问', 4 + 32 + 4096)
    if ($r -eq 6) {
        Stop-AcrobatOnApproval $reason
    } else {
        Write-GuardLog ("ASK ($reason): user declined or timeout -> NO ACTION")
        Write-Counters 0 0
    }
}

try {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $c = Read-Counters
    $shellTicks = $c[1]
    $props = Get-ItemProperty -Path $sm -ErrorAction SilentlyContinue
    $acrobat = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
    $flagZero = ($props -and $props.bNormalExit -eq 0)
    $withWindow = @($acrobat | Where-Object { $_.MainWindowHandle -ne 0 })
    $ghostState = ($acrobat.Count -gt 1) -or ($withWindow.Count -eq 0)

    # Normalize flag ONLY when Acrobat is not running. Never kill on this flag.
    if ($acrobat.Count -eq 0) {
        if ($flagZero) { [void](Clear-Session); Write-GuardLog 'idle: bNormalExit normalized' }
        if (Clear-Session) { Write-GuardLog 'idle: stale session tabs removed' }
        Write-Counters 0 0
        exit 0
    }

    # Idle detection: main window title unchanged for >= idleTitleMin.
    $main = $withWindow | Select-Object -First 1
    $userIdle = $false
    $lastTitleFile = Join-Path $dir 'last_title.txt'
    $changedAtFile = Join-Path $dir 'title_changed_at.txt'
    if ($main) {
        $title = $main.MainWindowTitle
        $prev = Get-Content $lastTitleFile -Raw -ErrorAction SilentlyContinue
        $changedAt = Get-Content $changedAtFile -Raw -ErrorAction SilentlyContinue
        $ts = $null
        if ($changedAt) { try { $ts = [datetime]::Parse($changedAt) } catch {} }
        if ($prev -ne $title -or -not $ts) {
            Set-Content $lastTitleFile $title -Encoding UTF8 -ErrorAction SilentlyContinue
            Set-Content $changedAtFile (Get-Date -Format 'o') -Encoding ASCII -ErrorAction SilentlyContinue
        } elseif (((Get-Date) - $ts).TotalMinutes -ge $idleTitleMin) {
            $userIdle = $true
        }
    }

    # Ghost / multi-process for 2 consecutive minutes -> ask user.
    if ($ghostState) {
        $shellTicks++
        Write-GuardLog ("ghost/multi-process state ($shellTicks/$shellThreshold)")
        if ($shellTicks -ge $shellThreshold) {
            Ask-User '检测到无窗口空壳进程或多个 Acrobat 进程（可能导致双击无反应）'
            exit 0
        }
    } else { $shellTicks = 0 }

    # Tab backlog / uptime cap -> ask user ONLY when idle.
    $tabCount = (Get-ItemProperty (Join-Path $sm 'cWindowsCurrent\cWin0') -ErrorAction SilentlyContinue).iTabCount
    if ($userIdle -and $tabCount -ge $maxTabs) {
        Ask-User ("空闲状态下累积了 $tabCount 个标签，可能影响双击速度")
        exit 0
    }
    if ($main -and $userIdle) {
        $uptimeMin = ((Get-Date) - $main.StartTime).TotalMinutes
        if ($uptimeMin -ge $maxUptimeMin) {
            Ask-User ("Acrobat 已连续运行 $uptimeMin 分钟且处于空闲，建议重启恢复响应速度")
            exit 0
        }
    }
    Write-Counters 0 $shellTicks
} catch {
    Write-GuardLog ('error: ' + $_.Exception.Message)
}
