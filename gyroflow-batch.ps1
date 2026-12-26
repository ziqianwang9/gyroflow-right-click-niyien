# =====================================================================
#  Gyroflow 批量视频稳定化脚本
#  
#  用法（新手）：把视频放进「待处理视频」文件夹，双击「一键稳定化.bat」
#  用法（进阶）：powershell -ExecutionPolicy Bypass -File gyroflow-batch.ps1 -Source "你的文件夹"
#
#  说明：
#  1) 本脚本自动定位已安装的尼影 Gyroflow.exe 并调用其命令行批量渲染功能。
#  2) Gyroflow.exe 是 GUI 子系统程序，PowerShell 的 & 调用不会等待它结束，
#     所以这里用 System.Diagnostics.Process + WaitForExit 的方式启动（否则会出现
#     "一条都没生成、日志里 exit= 为空" 的现象）。
#  3) 输出文件写在源视频旁边：原文件名 + _stabilized.mp4
# =====================================================================

param(
    [string]$Source = "",
    [string]$Preset = "",
    [int]$Parallel = 1,
    [string]$Codec = "H.265/HEVC",
    [int]$Bitrate = 100,
    [int]$Limit = 0,
    [int]$BatchSize = 10,
    [switch]$Recurse,
    [switch]$Overwrite,
    [switch]$DryRun
)

$ErrorActionPreference = "Stop"
$root    = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$suffix  = "_stabilized"
$ansi    = "$([char]27)\[[0-9;]*m"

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

Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host " Gyroflow 批量视频稳定化" -ForegroundColor Cyan
Write-Host "=============================================" -ForegroundColor Cyan

if (-not $exe) {
    Write-Host "找不到尼影 Gyroflow.exe。" -ForegroundColor Red
    Write-Host "请先到尼影官网 https://www.niyien.com/v2/zh/download.html 下载并安装 NiYien A1（软件免费），装好后本脚本会自动定位它。"
    Write-Host ""
    exit 1
}

# ---------- 确定要处理的文件夹 ----------
$defaultSource = Join-Path $root "待处理视频"
if ([string]::IsNullOrWhiteSpace($Source)) { $Source = $defaultSource }

if (-not (Test-Path -LiteralPath $Source)) {
    Write-Host "找不到这个文件夹：$Source" -ForegroundColor Red
    Write-Host "请把视频放进「待处理视频」文件夹后重试，或把文件夹拖到「一键稳定化.bat」上。"
    Write-Host ""
    exit 1
}

# ---------- 收集视频 ----------
$gciArgs = @{ LiteralPath = $Source; File = $true }
# 默认递归：待处理视频里可能还有子文件夹
$all = Get-ChildItem @gciArgs -Recurse -ErrorAction SilentlyContinue

$videos = $all | Where-Object {
    $_.Extension -in ".mp4", ".mov", ".mxf", ".mkv", ".webm" -and $_.Name -notmatch $suffix
}

$targets = New-Object System.Collections.Generic.List[object]
$skipped = 0
foreach ($v in $videos) {
    $out = Join-Path $v.DirectoryName ($v.BaseName + $suffix + ".mp4")
    if ((Test-Path -LiteralPath $out) -and (-not $Overwrite)) { $skipped++; continue }
    $targets.Add($v)
    if ($Limit -gt 0 -and $targets.Count -ge $Limit) { break }
}

$totalBytes = ($targets | Measure-Object Length -Sum).Sum
if (-not $totalBytes) { $totalBytes = 0 }

Write-Host ""
$exeVer = "未知"
try { $exeVer = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion } catch {}
Write-Host ("内核路径 : {0}" -f $exe) -ForegroundColor DarkGray
Write-Host ("内核版本 : {0}" -f $exeVer) -ForegroundColor DarkGray
Write-Host "处理目录 : $Source"
Write-Host ("找到视频 : {0} 个；待处理 {1} 个，跳过 {2} 个（已有结果）" -f $videos.Count, $targets.Count, $skipped)
Write-Host ("总大小   : {0:N1} GB" -f ($totalBytes / 1GB))
if ($Preset -ne "") {
    if (Test-Path -LiteralPath $Preset) { Write-Host "镜头预设 : $Preset" }
    else { Write-Host "提示：预设文件不存在，改为自动识别镜头：$Preset" -ForegroundColor Yellow; $Preset = "" }
} else {
    Write-Host "镜头预设 : 自动识别（每条视频按自己的相机/镜头参数处理）"
}
Write-Host ("输出格式 : {0} @ {1} Mbps，文件名后缀 {2}" -f $Codec, $Bitrate, $suffix)
Write-Host "输出位置 : 原视频所在的同一个文件夹里"
Write-Host ""

if ($targets.Count -eq 0) {
    Write-Host "没有需要处理的视频。" -ForegroundColor Green
    if ($videos.Count -eq 0) {
        Write-Host "请把视频文件（mp4 / mov / mxf / mkv / webm）放进「待处理视频」文件夹，然后重新双击 bat。"
    } else {
        Write-Host "这些视频都已经处理过了（同目录里已有 _stabilized 文件）。"
        Write-Host "如果要重新处理，删除旧的 _stabilized 文件，或加 -Overwrite 参数。"
    }
    Write-Host ""
    exit 0
}

if ($DryRun) {
    Write-Host "--- 只列出清单，不做实际处理 ---" -ForegroundColor Yellow
    foreach ($t in $targets) { Write-Host ("  {0}" -f $t.FullName) }
    Write-Host ""
    exit 0
}

# ---------- 开始处理 ----------
# 用单引号写 JSON：Gyroflow 内部会把 ' 替换成 "，这样可以避开 Windows 命令行的转义问题
$outParams = "{{'codec':'{0}','bitrate':{1},'use_gpu':true,'audio':true}}" -f $Codec, $Bitrate

$stamp   = Get-Date -Format "yyyyMMdd_HHmmss"
$logPath = Join-Path $root ("处理日志-{0}.txt" -f $stamp)
$timer   = [System.Diagnostics.Stopwatch]::StartNew()

@"
Gyroflow 批量处理开始 $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
处理目录: $Source
视频数量: $($targets.Count) 个, $([Math]::Round($totalBytes/1GB,2)) GB
输出参数: codec=$Codec bitrate=$Bitrate parallel=$Parallel
镜头预设: $(if ($Preset -ne "") { $Preset } else { "自动识别" })
"@ | Out-File -LiteralPath $logPath -Encoding utf8

$done = 0
$failed = New-Object System.Collections.Generic.List[object]
$batchIndex = 0
$totalBatches = [Math]::Ceiling($targets.Count / $BatchSize)

for ($i = 0; $i -lt $targets.Count; $i += $BatchSize) {
    $batchIndex++
    $end   = [Math]::Min($i + $BatchSize - 1, $targets.Count - 1)
    $batch = $targets[$i..$end]

    Write-Host ("[第 {0}/{1} 批] 第 {2}-{3} 条，共 {4} 条" -f $batchIndex, $totalBatches, ($i + 1), ($end + 1), $targets.Count) -ForegroundColor Cyan

    $argsList = @()
    foreach ($t in $batch) {
        $p = $t.FullName
        if ($p -match '\s') { $p = '"' + $p + '"' }
        $argsList += $p
    }
    $argsList += "-t `"$suffix`""
    if ($Overwrite) { $argsList += "-f" }
    $argsList += "-j $Parallel"
    if ($Preset -ne "") { $argsList += "--preset `"$Preset`"" }
    $argsList += "-p $outParams"
    $argsList += "--stdout-progress"
    $argString = $argsList -join " "

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName               = $exe
    $psi.Arguments              = $argString
    $psi.UseShellExecute        = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError  = $true
    $psi.StandardOutputEncoding = [System.Text.UTF8Encoding]::new($false)
    $psi.StandardErrorEncoding  = [System.Text.UTF8Encoding]::new($false)
    $psi.CreateNoWindow         = $true
    $psi.WorkingDirectory       = Split-Path -Parent $exe

    "[第 $batchIndex 批] 开始 $(Get-Date -Format 'HH:mm:ss')  内核=$exe ($exeVer)" | Out-File -LiteralPath $logPath -Append -Encoding utf8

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
            if ($pct -ge $lastPct + 10 -or $cur -eq $tot) {
                Write-Host ("  进度 {0}%  ({1}/{2} 帧)" -f $pct, $cur, $tot)
                $lastPct = $pct
            }
        }
        if ($clean -match 'Rendering completed') { Write-Host ("  完成：" + ($clean -replace '^.*Rendering completed:?\s*','' )) -ForegroundColor Green }
        if ($clean -match 'Rendering failed|Error:|No gyro data|file_exists|not found') {
            Write-Host ("  异常：" + $clean.Trim()) -ForegroundColor Yellow
            ($recent -join [Environment]::NewLine) | Out-File -LiteralPath $logPath -Append -Encoding utf8
        }
    }
    $proc.WaitForExit()
    $code = $proc.ExitCode
    $stderr = $errTask.Result
    if ($stderr -and $stderr.Trim() -ne "") {
        "STDERR: $($stderr.Trim())" | Out-File -LiteralPath $logPath -Append -Encoding utf8
    }
    if ($stderr -and $stderr.Trim() -ne "") {
        $stderr.Trim() -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 5 | ForEach-Object {
            Write-Host ("  STDERR: " + $_.Trim()) -ForegroundColor Yellow
        }
    }
    if ($code -ne 0) {
        Write-Host '  提示：渲染失败多为 GPU 编码器/驱动问题，可试 -Codec "H.264" -Bitrate 40，或先在 Gyroflow/尼影界面手动导出同一条做对比。' -ForegroundColor DarkGray
    }
    "[第 $batchIndex 批] 结束 exit=$code 累计 $([Math]::Round($timer.Elapsed.TotalMinutes,1)) 分钟" | Out-File -LiteralPath $logPath -Append -Encoding utf8

    foreach ($t in $batch) {
        $out = Join-Path $t.DirectoryName ($t.BaseName + $suffix + ".mp4")
        if (Test-Path -LiteralPath $out) { $done++ }
        else { $failed.Add([pscustomobject]@{ File = $t.FullName; Batch = $batchIndex; ExitCode = $code }) }
    }
}

# ---------- 汇总 ----------
Write-Host ""
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host " 处理结束"
Write-Host "=============================================" -ForegroundColor Cyan
Write-Host ("成功生成 : {0} / {1}" -f $done, $targets.Count)
Write-Host ("总耗时   : {0:N1} 分钟" -f ($timer.Elapsed.TotalMinutes))
Write-Host ("详细日志 : {0}" -f $logPath)

if ($failed.Count -gt 0) {
    $failPath = [System.IO.Path]::ChangeExtension($logPath, ".失败清单.txt")
    Write-Host ("失败 {0} 条：" -f $failed.Count) -ForegroundColor Red
    foreach ($f in $failed) {
        Write-Host ("  " + $f.File)
        $f.File | Out-File -LiteralPath $failPath -Append -Encoding utf8
    }
    Write-Host ""
    Write-Host ("失败清单已保存：{0}" -f $failPath)
    Write-Host "最常见的原因是视频里没有陀螺仪/运动数据（手机拍的多数没有，GoPro、DJI、Sony 部分有）。"
    Write-Host "这类视频无法用本脚本处理，需要在 Gyroflow 图形界面里手工做。"
} else {
    Write-Host "全部完成。" -ForegroundColor Green
}
Write-Host ""
Write-Host "输出文件就在原视频旁边，名字带 _stabilized。"
Write-Host ""
