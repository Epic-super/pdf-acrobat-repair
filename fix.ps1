#requires -Version 5.1
<#
.SYNOPSIS
    Adobe Acrobat 双击 PDF 无反应 / 延迟十几秒 —— 一键修复（无需管理员权限）

.DESCRIPTION
    1) 结束卡死的 Acrobat 进程
    2) 清空会话恢复队列，归一化正常退出标志
    3) 关闭 2D 硬件加速（图纸类 PDF 渲染卡死诱因）
    4) 重启托盘
    5) 默认安装防复发守护（计划任务每 3 分钟检查一次）
    参数 -NoGuard 可跳过安装守护，-Uninstall 可卸载守护。
#>
param(
    [switch]$NoGuard,
    [switch]$Uninstall
)

$ErrorActionPreference = 'SilentlyContinue'
$sm   = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\SessionManagement'
$av   = 'HKCU:\Software\Adobe\Adobe Acrobat\DC\AVDisplay'
$tray = 'C:\Program Files (x86)\Adobe\Acrobat DC\Acrobat\acrotray.exe'
$task = 'AcrobatGuard'
$dir  = Join-Path $env:LOCALAPPDATA 'AcrobatGuard'

function Stop-Acrobat {
    Get-Process -Name Acrobat, AcroCEF, AcroRd32 -ErrorAction SilentlyContinue |
        Stop-Process -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
}
function Clear-Session {
    foreach ($s in @('cWindowsCurrent', 'cWindowsPrev')) {
        $p = Join-Path $sm $s
        if (Test-Path $p) { Remove-Item $p -Recurse -Force }
    }
    Set-ItemProperty -Path $sm -Name bNormalExit -Value 1 -Type DWord -ErrorAction SilentlyContinue
}
function Install-Guard {
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    Copy-Item -Path (Join-Path $PSScriptRoot 'guard-check.ps1') `
              -Destination (Join-Path $dir 'guard-check.ps1') -Force
    $check = Join-Path $dir 'guard-check.ps1'
    $content = [IO.File]::ReadAllText($check, [Text.Encoding]::UTF8)
    [IO.File]::WriteAllText($check, $content, (New-Object Text.UTF8Encoding($true)))
    $cmd = 'powershell.exe -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $check
    schtasks /Create /TN $task /TR $cmd /SC MINUTE /MO 3 /F | Out-Null
    Write-Host '[OK] 防复发守护已安装（每 3 分钟自动检查）'
}

if ($Uninstall) {
    schtasks /Delete /TN $task /F | Out-Null
    Write-Host '[OK] 防复发守护已卸载'
    exit 0
}

Write-Host '=== Acrobat PDF 一键修复 ==='
Write-Host '[1/5] 结束卡死的 Acrobat 进程...'
Stop-Acrobat
Write-Host '[2/5] 清空会话恢复队列...'
Clear-Session
Write-Host '[3/5] 关闭 2D 硬件加速...'
if (Test-Path $av) {
    Set-ItemProperty -Path $av -Name iCompatLevel2DGPU -Value 0 -Type DWord -ErrorAction SilentlyContinue
}
Write-Host '[4/5] 重启托盘...'
if (Test-Path $tray) { Start-Process $tray }
if (-not $NoGuard) {
    Write-Host '[5/5] 安装防复发守护...'
    Install-Guard
} else {
    Write-Host '[5/5] 已跳过守护安装'
}
Write-Host ''
Write-Host '修复完成！现在双击任意 PDF 试试，应在 1 秒左右打开。'
Write-Host '若仍有问题，运行同目录下的 diagnose.ps1 并把输出发出来。'
