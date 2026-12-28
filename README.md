# Acrobat PDF 双击打不开 / 卡十几秒？一键修复

Windows 上 Adobe Acrobat 常见问题：**双击 PDF 没反应、要等十几秒甚至半分钟才开、或者打开了别的 PDF**。
本工具一键修复，并自动装一个后台守护防止复发。**无需管理员权限，不改默认程序，不重装 Acrobat。**

---

## 非专业用户：30 秒搞定

1. 下载本仓库（点右上角绿色 `Code` → `Download ZIP`），解压。
2. **双击 `一键修复.bat`**，等它跑完。
3. 再双击任意 PDF —— 1 秒左右打开，完成。

> 期间会闪一下黑色窗口，属正常现象。

## 喜欢命令行：复制一行

在 PowerShell 里进入解压目录，执行：

```powershell
.\fix.ps1
```

如果系统拦截了脚本，改用这一行（等效，绕过执行策略）：

```powershell
powershell -ExecutionPolicy Bypass -File .\fix.ps1
```

---

## 它做了什么

| 步骤 | 作用 |
|---|---|
| 结束卡死的 Acrobat 进程 | 清掉吞掉双击请求的空壳实例 |
| 清空会话恢复队列 | 阻止启动时自动重载一堆卡死的图纸 |
| 关闭 2D 硬件加速 | 消除 CAD / 图纸类 PDF 的渲染卡顿 |
| 安装守护（每 1 分钟） | 自动检测并回收异常实例，防止复发 |

## 常用命令

```powershell
.\fix.ps1                 # 一键修复 + 安装守护（默认）
.\fix.ps1 -NoGuard        # 只修复，不装守护
.\fix.ps1 -Uninstall      # 卸载守护
.\diagnose.ps1            # 诊断：看状态、实测双击耗时
```

守护日志：`%LOCALAPPDATA%\AcrobatGuard\guard.log`

---

## 给专业用户

### 根因（四条，均来自实机排查）

1. **会话恢复死循环**：用任务管理器强杀 Acrobat 会把 `bNormalExit` 写成 `0`，下次启动自动恢复上次会话；若队列里有卡死的图纸 PDF，就会反复卡死 → 强杀 → 再恢复。
2. **单实例长驻劣化**：Acrobat DC 单实例随运行时长变慢（实测冷启动 0.6s → 26 分钟 1.7s → 38 分钟 15–30s），与内存、标签数无关。
3. **空壳 / 多进程**：异常时出现无窗口的 Acrobat 进程，吞掉双击的打开请求，典型表现是"点下去完全没反应"。
4. **守护自身死亡**：常驻后台进程会被休眠或清理工具杀掉。因此守护采用**计划任务每 1 分钟拉起一次性检查脚本**，无常驻进程，天然抗杀。

### 守护的七层判定

`guard-check.ps1` 每次执行依次检查：

1. `bNormalExit` 0→1 归一化
2. 空闲时清理 `cWindowsCurrent` / `cWindowsPrev` 标签
3. 标志被活进程写回 0（单轮即判定）→ 立即回收
4. 运行时长 ≥ 15 分钟 → 优雅关闭优先，否则强杀
5. 进程数 > 1 或 无窗口进程 → 单轮即回收
6. **空壳 + 标志写回同轮出现 → 立即回收**
7. **标签堆积 ≥ 10 → 回收**（防批量开图拖慢双击）

连续计数持久化在 `%LOCALAPPDATA%\AcrobatGuard\guard_state.txt`。

### 文件清单

| 文件 | 说明 |
|---|---|
| `一键修复.bat` | 双击入口，给非专业用户 |
| `fix.ps1` | 一键修复主脚本，含 `-NoGuard` / `-Uninstall` |
| `guard-check.ps1` | 守护检查逻辑（由 `fix.ps1` 装到 `%LOCALAPPDATA%\AcrobatGuard\`） |
| `diagnose.ps1` | 状态诊断 + 双击耗时实测 |
| `docs/技术原理.md` | 完整排查记录、注册表键、日志判读 |

### 手动核实

```powershell
schtasks /Query /TN "AcrobatGuard" /FO LIST     # 守护是否在线
Get-Content "$env:LOCALAPPDATA\AcrobatGuard\guard.log" -Tail 20
```

### 提权进程（Autodesk 等安装程序）`n`n某些安装程序会以管理员权限打开 Acrobat（如 `installHelp.pdf`），普通权限的守护杀不掉它，会在日志写 `ELEVATED PROCESS NOT KILLABLE`。此时以管理员身份运行 PowerShell 执行 `Stop-Process -Id <PID> -Force` 即可。`n`n### 注意事项

- 关闭 Acrobat 建议点窗口 `×`，少用任务管理器强杀（强杀会重新写污染标志，守护会兜底）。
- 若每天要批量打开大量图纸，考虑把 `.pdf` 默认程序改为 Edge（设置 → 应用 → 默认应用），Acrobat 留作编辑用，可彻底绕开单实例劣化。

---

MIT License
