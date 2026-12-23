#requires -Version 5.1
<#
.SYNOPSIS
    Acrobat PDF 双击故障诊断 —— 打印关联、进程、会话、守护状态，并实测双击耗时。
#>
$sm   = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\SessionManagement'
$uc   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts\.pdf\UserChoice'
$dir  = Join-Path $env:LOCALAPPDATA 'AcrobatGuard'

Write-Host '=== 1. 文件关联 ==='
Write-Host ('.pdf 默认程序 : ' + (Get-ItemProperty $uc -ErrorAction SilentlyContinue).ProgId)
Write-Host ('打开命令      : ' + (Get-ItemProperty 'Registry::HKEY_CLASSES_ROOT\Acrobat.Document.DC\shell\open\command' -ErrorAction SilentlyContinue).'(default)')

Write-Host '=== 2. 会话状态 ==='
$p = Get-ItemProperty $sm -ErrorAction SilentlyContinue
Write-Host ('bNormalExit   : ' + $p.bNormalExit + '  (应为 1)')
$tabs = (Get-ItemProperty (Join-Path $sm 'cWindowsCurrent\cWin0') -ErrorAction SilentlyContinue).iTabCount
Write-Host ('待恢复标签数  : ' + $tabs)

Write-Host '=== 3. Acrobat 进程 ==='
$ap = @(Get-Process -Name Acrobat -ErrorAction SilentlyContinue)
Write-Host ('进程数        : ' + $ap.Count + '  (应为 1)')
$ap | Select-Object Id, MainWindowTitle, MainWindowHandle, StartTime | Format-Table -AutoSize

Write-Host '=== 4. 防复发守护 ==='
schtasks /Query /TN 'AcrobatGuard' /FO LIST 2>&1 | Select-String 'TaskName|Next Run|Status'
$log = Join-Path $dir 'guard.log'
if (Test-Path $log) {
    Write-Host ('守护日志最后 5 行：')
    Get-Content $log -Tail 5
} else {
    Write-Host '守护日志不存在（可能未安装守护）'
}

Write-Host '=== 5. 双击实测 ==='
$test = Get-ChildItem "$env:USERPROFILE\Desktop" -Filter '*.pdf' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $test) {
    Write-Host '桌面没有 PDF，跳过实测'
} else {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $test.FullName
    $psi.UseShellExecute = $true
    $psi.Verb = 'Open'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    [void][System.Diagnostics.Process]::Start($psi)
    for ($i = 0; $i -lt 60; $i++) {
        Start-Sleep -Milliseconds 500
        $hit = Get-Process -Name Acrobat -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -like ('*' + $test.BaseName.Substring(0, [Math]::Min(10, $test.BaseName.Length)) + '*') }
        if ($hit) { break }
    }
    $sw.Stop()
    Write-Host ('双击「' + $test.Name + '」耗时 : ' + [math]::Round($sw.Elapsed.TotalSeconds, 1) + ' 秒  (正常 < 3 秒)')
}
