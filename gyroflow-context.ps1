# =====================================================================
#  Gyroflow 右键批量稳定化（单文件 / 多选）
#
#  用法：
#    资源管理器里选中一个或多个视频 -> 右键 -> “Gyroflow 批量稳定化”
#    结果保存在原视频所在目录，文件名 = 原名 + _stabilized.mp4
#
#  也可命令行调用：
#    powershell -NoProfile -ExecutionPolicy Bypass -File gyroflow-context.ps1 -Files "a.mp4","b.mp4"
#    powershell -NoProfile -ExecutionPolicy Bypass -File gyroflow-context.ps1 -Files "a.mp4" -Codec "H.264" -Bitrate 80
#
#  说明：
#    1) 复用同一套 Gyroflow.exe（与 gyroflow-batch.ps1 相同的引擎）。
#    2) Gyroflow.exe 是 GUI 子系统程序，PowerShell 的 & 调用不等待它结束，
#       必须用 System.Diagnostics.Process + WaitForExit，否则会出现
#       “一条都没生成、exit= 为空”的现象。
#    3) 一次只启动一个 Gyroflow 进程（串行），避免多个渲染抢 GPU。
# =====================================================================

param(
    [string[]]$Files = @(),
    [string]$Preset = "",
    [int]$Parallel = 1,
    [string]$Codec = "H.265/HEVC",
    [int]$Bitrate = 100,
    [switch]$Overwrite,
    [switch]$DryRun,
    [switch]$PickFiles
)

$ErrorActionPreference = "Stop"
$root    = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$suffix  = "_stabilized"
$ansi    = "$([char]27)\[[0-9;]*m"

# -PickFiles：弹出文件选择对话框（给“拖进来.bat”无参数时使用）
if ($PickFiles -and $Files.Count -eq 0) {
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = "选择要稳定的视频（可多选）"
        $dlg.Filter = "视频文件|*.mp4;*.mov;*.mxf;*.mkv;*.webm"
        $dlg.Multiselect = $true
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            $Files = @($dlg.FileNames)
        }
    } catch {
        Write-Host "无法打开文件选择窗口：$($_.Exception.Message)" -ForegroundColor Red
    }
}

# ---------- 探测尼影 Gyroflow.exe（不随本工具分发内核，自动定位已安装的尼影） ----------
function Find-GyroflowExe {
    $found = @()
    # 1) 注册表卸载项（尼影官方安装器写入 Publisher=Niyien / DisplayName 含 NiYien）
    $uninstallRoots = @(
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    foreach ($ur in $uninstallRoots) {
        if (-not (Test-Path -LiteralPath $ur)) { continue }
        Get-ChildItem -LiteralPath $ur -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction Stop
                $disp = "$($p.DisplayName) $($p.Publisher)"
                if ($disp -match 'NiYien|尼影' -and $p.InstallLocation) {
                    $cand = Join-Path $p.InstallLocation 'Gyroflow.exe'
                    if (Test-Path -LiteralPath $cand) { $found += (Resolve-Path -LiteralPath $cand).Path }
                }
            } catch {}
        }
    }
    # 2) 尼影默认配置里的 exeLocation
    $settings = Join-Path $env:LOCALAPPDATA 'NiYien\GyroflowNiYien\settings.json'
    if (Test-Path -LiteralPath $settings) {
        try {
            $j = Get-Content -LiteralPath $settings -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.exeLocation -and (Test-Path -LiteralPath $j.exeLocation)) {
                $found += (Resolve-Path -LiteralPath $j.exeLocation).Path
            }
        } catch {}
    }
    # 3) 常见安装路径
    $common = @(
        'D:\gyroflow-niyien-win-setup\Gyroflow(NiYien)\Gyroflow.exe',
        "$env:LOCALAPPDATA\Programs\Gyroflow(NiYien)\Gyroflow.exe"
    )
    foreach ($c in $common) { if (Test-Path -LiteralPath $c) { $found += (Resolve-Path -LiteralPath $c).Path } }
    # 4) 兼容：若脚本旁自带 Gyroflow 内核（旧布局）则优先用自带
    foreach ($c in @((Join-Path $root 'Gyroflow\Gyroflow.exe'), (Join-Path $root 'Gyroflow.exe'))) {
        if (Test-Path -LiteralPath $c) { $found += (Resolve-Path -LiteralPath $c).Path }
    }
    return ($found | Select-Object -Unique | Select-Object -First 1)
}

$exe = Find-GyroflowExe

# ---------- 弹窗助手（非交互/无人值守时静默跳过） ----------
function Show-Notice {
    param([string]$Text, [string]$Icon = "Information")
    try {
        if (-not [Environment]::UserInteractive) { return }
        Add-Type -AssemblyName PresentationFramework -ErrorAction Stop
        [System.Windows.MessageBox]::Show($Text, "Gyroflow 批量稳定化", "OK", $Icon) | Out-Null
    } catch {
        # 无图形界面（如任务计划 / 服务）时忽略
    }
}

if (-not $exe) {
    Show-Notice -Text "找不到尼影 Gyroflow.exe。`n`n请先到尼影官网 https://www.niyien.com/v2/zh/download.html 下载并安装 NiYien A1（软件免费），安装后重新右键即可。" -Icon "Error"
    Write-Host "找不到尼影 Gyroflow.exe，请先安装尼影 NiYien A1。" -ForegroundColor Red
    exit 1
}

# ---------- 收集要处理的视频 ----------
$videoExt = @(".mp4", ".mov", ".mxf", ".mkv", ".webm")
$targets = New-Object System.Collections.Generic.List[object]
$skipped = 0
$notVideo = 0
foreach ($f in $Files) {
    if ([string]::IsNullOrWhiteSpace($f)) { continue }
    if (-not (Test-Path -LiteralPath $f)) { continue }
    $item = Get-Item -LiteralPath $f
    if ($item.PSIsContainer) { continue }
    if ($item.Extension.ToLower() -notin $videoExt) { $notVideo++; continue }
    if ($item.BaseName -match [regex]::Escape($suffix)) { $skipped++; continue }
    $out = Join-Path $item.DirectoryName ($item.BaseName + $suffix + ".mp4")
    if ((Test-Path -LiteralPath $out) -and (-not $Overwrite)) { $skipped++; continue }
    $targets.Add($item)
}

if ($targets.Count -eq 0) {
    $msg = if ($skipped -gt 0) {
        "没有需要处理的视频。`n`n已跳过 $skipped 个（文件带 _stabilized 后缀，或同目录已有结果）。`n要重新处理请加 -Overwrite 参数。"
    } elseif ($notVideo -gt 0) {
        "选中的文件不是视频，无法稳定。`n`n支持格式：mp4 / mov / mxf / mkv / webm"
    } else {
        "没有找到可处理的视频。`n`n支持格式：mp4 / mov / mxf / mkv / webm"
    }
    Write-Host $msg -ForegroundColor Yellow
    Show-Notice -Text $msg -Icon "Information"
    exit 0
}

# ---------- 控制台标题与输出 ----------
$host.UI.RawUI.WindowTitle = "Gyroflow 批量稳定化 - $($targets.Count) 个视频"

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host " Gyroflow 右键批量稳定化" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan
$exeVer = "未知"
try { $exeVer = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion } catch {}
Write-Host ("内核路径 : {0}" -f $exe) -ForegroundColor DarkGray
Write-Host ("内核版本 : {0}" -f $exeVer) -ForegroundColor DarkGray
Write-Host ("待处理 : {0} 个（跳过 {1} 个）" -f $targets.Count, $skipped)
Write-Host ("输出参数 : {0} @ {1} Mbps，后缀 {2}" -f $Codec, $Bitrate, $suffix)
Write-Host "输出位置 : 原视频所在目录"
Write-Host ""

if ($DryRun) {
    foreach ($t in $targets) { Write-Host ("  {0}" -f $t.FullName) }
    exit 0
}

# ---------- 日志 ----------
$stamp   = Get-Date -Format "yyyyMMdd_HHmmss"
$logPath = Join-Path $root ("右键稳定化日志-{0}.txt" -f $stamp)
$timer   = [System.Diagnostics.Stopwatch]::StartNew()

@"
Gyroflow 右键批量稳定化 $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
视频数量: $($targets.Count) 个
输出参数: codec=$Codec bitrate=$Bitrate
内核路径: $exe
内核版本: $exeVer
镜头预设: $(if ($Preset -ne "") { $Preset } else { "自动识别" })
"@ | Out-File -LiteralPath $logPath -Encoding utf8

# ---------- 单文件 Gyroflow 调用 ----------
function Invoke-GyroflowFile {
    param(
        [System.IO.FileInfo]$Video,
        [string]$ExePath,
        [string]$Suffix,
        [string]$OutParams,
        [string]$PresetPath,
        [switch]$Force,
        [string]$LogFile
    )

    $outPath = Join-Path $Video.DirectoryName ($Video.BaseName + $Suffix + ".mp4")

    $argList = @()
    $p = $Video.FullName
    if ($p -match '\s') { $p = '"' + $p + '"' }
    $argList += $p
    $argList += "-t `"$Suffix`""
    if ($Force) { $argList += "-f" }
    $argList += "-j 1"
    if ($PresetPath -ne "") { $argList += "--preset `"$PresetPath`"" }
    $argList += "-p $OutParams"
    $argList += "--stdout-progress"

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $ExePath
    $psi.Arguments              = ($argList -join " ")
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding  = [System.Text.UTF8Encoding]::new($false)
    $psi.CreateNoWindow         = $true
    $psi.WorkingDirectory       = Split-Path -Parent $ExePath

    $proc = [System.Diagnostics.Process]::Start($psi)
    $errTask = $proc.StandardError.ReadToEndAsync()

    $recent = New-Object System.Collections.Generic.Queue[string]
    $lastPct = -1
    while (-not $proc.StandardOutput.EndOfStream) {
        $line = $proc.StandardOutput.ReadLine()
        if ($null -eq $line) { continue }
        $clean = $line -replace $ansi, ""
        $recent.Enqueue($clean)
        if ($recent.Count -gt 6) { $null = $recent.Dequeue() }
        if ($clean -match 'Rendering progress:\s*(\d+)/(\d+)') {
            $cur = [int]$Matches[1]; $tot = [int]$Matches[2]
            $pct = if ($tot -gt 0) { [int]($cur * 100 / $tot) } else { 0 }
            if ($pct -ge $lastPct + 25 -or $cur -eq $tot) {
                Write-Host ("    进度 {0}%  ({1}/{2} 帧)" -f $pct, $cur, $tot)
                $lastPct = $pct
            }
        }
        if ($clean -match 'Rendering completed') {
            Write-Host ("    完成：" + ($clean -replace '^.*Rendering completed:?\s*','')) -ForegroundColor Green
        }
        if ($clean -match 'Rendering failed|Error:|No gyro data|file_exists|not found') {
            Write-Host ("    异常：" + $clean.Trim()) -ForegroundColor Yellow
            ($recent -join [Environment]::NewLine) | Out-File -LiteralPath $LogFile -Append -Encoding utf8
        }
    }
    $proc.WaitForExit()
    $code = $proc.ExitCode
    $stderr = $errTask.Result
    if ($stderr -and $stderr.Trim() -ne "") {
        "STDERR[$(Split-Path -Leaf $Video.Name)]: $($stderr.Trim())" | Out-File -LiteralPath $LogFile -Append -Encoding utf8
    }
    if ($stderr -and $stderr.Trim() -ne "") {
        $stderr.Trim() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 5 | ForEach-Object {
            Write-Host ("    STDERR: " + $_.Trim()) -ForegroundColor Yellow
        }
    }
    if ($code -ne 0) {
        Write-Host '    提示：渲染失败多为 GPU 编码器/驱动问题，可试 -Codec "H.264" -Bitrate 40，或先在 Gyroflow/尼影界面手动导出同一条做对比。' -ForegroundColor DarkGray
    }
    return $code
}

$outParams = "{{'codec':'{0}','bitrate':{1},'use_gpu':true,'audio':true}}" -f $Codec, $Bitrate

$done = 0
$failed = New-Object System.Collections.Generic.List[object]
$i = 0
foreach ($t in $targets) {
    $i++
    Write-Host ("[{0}/{1}] {2}" -f $i, $targets.Count, $t.Name) -ForegroundColor Cyan
    $code = Invoke-GyroflowFile -Video $t -ExePath $exe -Suffix $suffix -OutParams $outParams `
                              -PresetPath $Preset -Force:$Overwrite -LogFile $logPath
    $out = Join-Path $t.DirectoryName ($t.BaseName + $suffix + ".mp4")
    if (Test-Path -LiteralPath $out) {
        $done++
        Write-Host ("    -> {0}" -f (Split-Path -Leaf $out)) -ForegroundColor Green
    } else {
        $failed.Add([pscustomobject]@{ File = $t.FullName; ExitCode = $code })
        Write-Host ("    -> 失败（exit=$code）") -ForegroundColor Red
    }
}

# ---------- 汇总 ----------
$summary = "完成 $done / $($targets.Count)，失败 $($failed.Count)，耗时 $([Math]::Round($timer.Elapsed.TotalMinutes,1)) 分钟"
Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host " $summary" -ForegroundColor Cyan
Write-Host " 日志: $logPath"
Write-Host "=============================================" -ForegroundColor Cyan

if ($failed.Count -gt 0) {
    $failPath = [System.IO.Path]::ChangeExtension($logPath, ".失败清单.txt")
    foreach ($f in $failed) { $f.File | Out-File -LiteralPath $failPath -Append -Encoding utf8 }
    Write-Host ""
    Write-Host ("失败清单: {0}" -f $failPath) -ForegroundColor Yellow
    Write-Host "最常见原因是视频里没有陀螺仪数据（手机拍的多数没有，GoPro / DJI / Sony 部分有）。" -ForegroundColor Yellow
    Write-Host "这类视频需要在 Gyroflow 图形界面里手工处理。"
}

# 结果弹窗
Show-Notice -Text "$summary`n`n输出文件在原视频旁边，文件名带 _stabilized。"
Write-Host ""
