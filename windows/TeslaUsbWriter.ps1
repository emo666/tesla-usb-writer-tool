
# TeslaUsbWriter.ps1 - Tesla 车机 U 盘刷写工具（Windows 版 GUI）
# 双击 TeslaUsbWriter.bat 运行（自动请求管理员权限）
$ErrorActionPreference = 'Stop'
try { & chcp.com 65001 | Out-Null } catch {}
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$Res  = Join-Path $Root 'resources'

# ---- 自提权 ----
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-WindowStyle','Hidden','-File',('"' + $PSCommandPath + '"')) | Out-Null
    exit 0
}

$script:Log = {
    param([string]$m)
    $ts = Get-Date -Format 'HH:mm:ss'
    $script:logBox.AppendText("[$ts] $m`r`n")
    $script:logBox.SelectionStart = $script:logBox.TextLength
    $script:logBox.ScrollToCaret()
    [System.Windows.Forms.Application]::DoEvents()
}

function Get-UsbList {
    Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsSystem -and -not $_.IsBoot } | Sort-Object Number
}

function Get-Tutorial([bool]$is200, [bool]$verify) {
    $L = New-Object System.Collections.Generic.List[string]
    if ($is200) {
        $L.Add('上车操作（2026.26.200.11 及以下 · N-2 触发）：')
        $L.Add('1) 车辆 P 档，车机屏幕亮着')
        $L.Add('2) U 盘插手套箱里的 USB 数据口，等 5 秒')
        $L.Add('3) 拔出 U 盘（拔出瞬间车机开始执行启动命令）')
        $L.Add('4) 马上插回 U 盘并保持插着（插回后别再拔）')
        $L.Add('5) 等 3~6 分钟，黑屏/重启属正常')
        if ($verify) {
            $L.Add('6) 验证：车机日志 /home/tesla/root-verify.log 出现 MARKER_OK 即 root 成功')
            $L.Add('（确认成功后，再做完整一键盘即可安装 EAP / 召唤 / PlaidBox）')
        } else {
            $L.Add('6) 完成：EAP 出现、PlaidBox 出现（首次安装需车机有网；没网会跳过，有网后再插拔一次重试）')
            $L.Add('以后车机重启后恢复：插 5 秒 → 拔出 → 不用插回，等约 1 分钟自动重做')
        }
    } else {
        $L.Add('上车操作（2026.26.300.12 · LVM 触发镜像）：')
        $L.Add('1) 车辆 P 档，车机屏幕亮起')
        $L.Add('2) U 盘插手套箱里的 USB 数据口（不要用只供电的口 / 转接头）')
        $L.Add('3) 等 1~2 分钟：屏幕会闪一下 / 短暂黑屏（UI 重启，属正常）')
        if ($verify) {
            $L.Add('4) 验证：车机日志 /home/tesla/root-verify.log 出现 MARKER_OK 即 root 成功')
            $L.Add('（确认成功后，再做完整一键盘即可）')
        } else {
            $L.Add('4) 完成：EAP 出现；PlaidBox 出现（首次安装需车机有网，没网会跳过，有网后再插一次即可）')
            $L.Add('补丁在内存里：车机重启 / 休眠后失效，把 U 盘再插一次即可恢复；不拔就一直有效')
        }
    }
    return ($L -join "`r`n")
}

# ---- UI ----
$form = New-Object System.Windows.Forms.Form
$form.Text = 'Tesla 车机 U 盘刷写工具'
$form.Size = New-Object System.Drawing.Size(680, 800)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)

$lblTitle = New-Object System.Windows.Forms.Label
$lblTitle.Text = 'Tesla 车机 U 盘刷写工具'
$lblTitle.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 15, [System.Drawing.FontStyle]::Bold)
$lblTitle.Location = New-Object System.Drawing.Point(20, 14)
$lblTitle.Size = New-Object System.Drawing.Size(620, 30)
$form.Controls.Add($lblTitle)

$lblSub = New-Object System.Windows.Forms.Label
$lblSub.Text = '平台/版本怎么看：车机屏幕 → 设置 → 软件 → 额外车辆信息（处理器 / 固件版本）'
$lblSub.ForeColor = 'Gray'
$lblSub.Location = New-Object System.Drawing.Point(20, 46)
$lblSub.Size = New-Object System.Drawing.Size(620, 22)
$form.Controls.Add($lblSub)

function New-Group([string]$title, [int]$y, [int]$h) {
    $g = New-Object System.Windows.Forms.GroupBox
    $g.Text = $title
    $g.Location = New-Object System.Drawing.Point(20, $y)
    $g.Size = New-Object System.Drawing.Size(620, $h)
    $form.Controls.Add($g)
    return $g
}

$g1 = New-Group '1. 选择车机平台' 76 84
$rbAmd = New-Object System.Windows.Forms.RadioButton
$rbAmd.Text = 'Tesla INFOZ · AMD Ryzen — 已验证'
$rbAmd.Location = New-Object System.Drawing.Point(18, 24); $rbAmd.Size = New-Object System.Drawing.Size(580, 22); $rbAmd.Checked = $true
$g1.Controls.Add($rbAmd)
$rbMcu = New-Object System.Windows.Forms.RadioButton
$rbMcu.Text = 'Tesla MCU2 · Intel Atom — 实验性，未实车验证'
$rbMcu.Location = New-Object System.Drawing.Point(18, 50); $rbMcu.Size = New-Object System.Drawing.Size(580, 22)
$g1.Controls.Add($rbMcu)

$g2 = New-Group '2. 选择固件版本' 168 84
$rb300 = New-Object System.Windows.Forms.RadioButton
$rb300.Text = '2026.26.300.12 —— LVM 触发 · 已验证'
$rb300.Location = New-Object System.Drawing.Point(18, 24); $rb300.Size = New-Object System.Drawing.Size(580, 22); $rb300.Checked = $true
$g2.Controls.Add($rb300)
$rb200 = New-Object System.Windows.Forms.RadioButton
$rb200.Text = '2026.26.200.11 以下 —— N-2 触发（U 盘做成 FAT32 安装盘，会格式化）'
$rb200.Location = New-Object System.Drawing.Point(18, 50); $rb200.Size = New-Object System.Drawing.Size(580, 22)
$g2.Controls.Add($rb200)

$g3 = New-Group '3. 选择动作' 260 84
$rbFull = New-Object System.Windows.Forms.RadioButton
$rbFull.Text = '安装 PlaidBox + EAP + 召唤 1000m（推荐）'
$rbFull.Location = New-Object System.Drawing.Point(18, 24); $rbFull.Size = New-Object System.Drawing.Size(580, 22); $rbFull.Checked = $true
$g3.Controls.Add($rbFull)
$rbVerify = New-Object System.Windows.Forms.RadioButton
$rbVerify.Text = '仅验证 root（不安装任何东西）'
$rbVerify.Location = New-Object System.Drawing.Point(18, 50); $rbVerify.Size = New-Object System.Drawing.Size(580, 22)
$g3.Controls.Add($rbVerify)

$g4 = New-Group '4. 选择 U 盘（只列出 USB 磁盘）' 352 74
$cbDisk = New-Object System.Windows.Forms.ComboBox
$cbDisk.DropDownStyle = 'DropDownList'
$cbDisk.Location = New-Object System.Drawing.Point(18, 30); $cbDisk.Size = New-Object System.Drawing.Size(470, 24)
$g4.Controls.Add($cbDisk)
$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = '刷新'
$btnRefresh.Location = New-Object System.Drawing.Point(500, 28); $btnRefresh.Size = New-Object System.Drawing.Size(95, 26)
$g4.Controls.Add($btnRefresh)

$lblWarn = New-Object System.Windows.Forms.Label
$lblWarn.Text = '⚠ 写入会清空整块 U 盘；写入后 Windows 提示"需要格式化"属正常现象，请勿格式化。'
$lblWarn.ForeColor = [System.Drawing.Color]::DarkOrange
$lblWarn.Location = New-Object System.Drawing.Point(20, 434)
$lblWarn.Size = New-Object System.Drawing.Size(620, 22)
$form.Controls.Add($lblWarn)

$btnWrite = New-Object System.Windows.Forms.Button
$btnWrite.Text = '开始写入 U 盘'
$btnWrite.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 12, [System.Drawing.FontStyle]::Bold)
$btnWrite.BackColor = [System.Drawing.Color]::Firebrick
$btnWrite.ForeColor = [System.Drawing.Color]::White
$btnWrite.FlatStyle = 'Flat'
$btnWrite.Location = New-Object System.Drawing.Point(20, 462)
$btnWrite.Size = New-Object System.Drawing.Size(620, 42)
$form.Controls.Add($btnWrite)

$btnTut = New-Object System.Windows.Forms.Button
$btnTut.Text = '📖 上车操作教程（按当前所选版本 / 动作显示）'
$btnTut.Location = New-Object System.Drawing.Point(20, 510)
$btnTut.Size = New-Object System.Drawing.Size(620, 28)
$form.Controls.Add($btnTut)

$lblState = New-Object System.Windows.Forms.Label
$lblState.Text = '就绪'
$lblState.ForeColor = 'Gray'
$lblState.Location = New-Object System.Drawing.Point(20, 544)
$lblState.Size = New-Object System.Drawing.Size(620, 20)
$form.Controls.Add($lblState)

$script:logBox = New-Object System.Windows.Forms.TextBox
$script:logBox.Multiline = $true
$script:logBox.ReadOnly = $true
$script:logBox.ScrollBars = 'Vertical'
$script:logBox.Font = New-Object System.Drawing.Font('Consolas', 9)
$script:logBox.Location = New-Object System.Drawing.Point(20, 568)
$script:logBox.Size = New-Object System.Drawing.Size(620, 190)
$form.Controls.Add($script:logBox)

$btnTut.Add_Click({
    $is200 = $rb200.Checked
    $verify = $rbVerify.Checked
    $txt = Get-Tutorial ([bool]$is200) ([bool]$verify)
    [System.Windows.Forms.MessageBox]::Show($txt, '上车操作教程', 'OK', 'Information') | Out-Null
})

$script:disks = @()

$btnRefresh.Add_Click({
    $cbDisk.Items.Clear(); $script:disks = @()
    try { $script:disks = @(Get-UsbList) } catch { $script:disks = @() }
    if ($script:disks.Count -eq 0) {
        [void]$cbDisk.Items.Add('未发现 USB 磁盘。请插入 U 盘后点"刷新"。')
        $cbDisk.SelectedIndex = 0; $cbDisk.Enabled = $false
    } else {
        $cbDisk.Enabled = $true
        foreach ($d in $script:disks) {
            $gb = [math]::Round($d.Size / 1GB, 1)
            [void]$cbDisk.Items.Add(('磁盘 {0} · {1} GB · {2}' -f $d.Number, $gb, $d.FriendlyName))
        }
        $cbDisk.SelectedIndex = 0
    }
    & $script:Log ('发现 ' + $script:disks.Count + ' 支 USB 磁盘')
})
$btnRefresh.PerformClick()

$btnWrite.Add_Click({
    if ($cbDisk.Enabled -eq $false -or $script:disks.Count -eq 0) { & $script:Log '✗ 请先选择一支 U 盘'; return }
    $num = [int]($cbDisk.SelectedIndex)
    $disk = $script:disks[$num]
    $isMcu = $rbMcu.Checked
    $is200 = $rb200.Checked
    $verify = $rbVerify.Checked
    $fw = if ($is200) { '2026.26.200.11 及以下（N-2 触发，FAT32 安装盘）' } else { '2026.26.300.12（LVM 触发镜像）' }
    $act = if ($verify) { '仅验证 root' } else { '安装 PlaidBox + EAP + 召唤 1000m' }
    $extra = if ($isMcu) { "所选平台为 MCU2（Intel Atom）：该方案未实车验证，本工具仍按所选固件版本写入。`r`n" } else { '' }
    $ans = [System.Windows.Forms.MessageBox]::Show(
        ($extra + '固件版本：' + $fw + "`r`n动作：" + $act + "`r`n`r`n将清空 磁盘 " + $disk.Number + " 的全部数据，不可恢复。确认写入？"),
        '确认写入', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { & $script:Log '已取消'; return }

    $btnWrite.Enabled = $false
    $lblState.Text = '写入中…'
    try {
        if ($is200) { & $script:DoWrite200 $disk $verify } else { & $script:DoWrite300 $disk $verify }
    } catch {
        & $script:Log ('✗ 失败：' + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show(('写入失败：' + $_.Exception.Message), '错误', 'OK', 'Error') | Out-Null
    }
    $btnWrite.Enabled = $true
    $lblState.Text = '就绪'
})

$script:DoWrite300 = {
    param($disk, [bool]$verify)
    $resName = if ($verify) { 'usb-30012-verify.img.gz' } else { 'usb-30012-full.img.gz' }
    $gz = Join-Path $Res $resName
    if (-not (Test-Path -LiteralPath $gz)) { throw ('缺少资源文件 ' + $resName) }
    & $script:Log ('→ 解压镜像 ' + $resName + ' …')
    $img = Join-Path $env:TEMP 'tesla-usb-30012.img'
    $in = [System.IO.File]::OpenRead($gz)
    $gzs = New-Object System.IO.Compression.GZipStream($in, [System.IO.Compression.CompressionMode]::Decompress)
    $out = [System.IO.File]::Create($img)
    $buf = New-Object byte[] (1MB)
    $total = 0
    while ($true) {
        $n = $gzs.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        $out.Write($buf, 0, $n); $total += $n
        if (($total % (16MB)) -lt 1MB) { & $script:Log ('   已解压 ' + [math]::Round($total / 1MB) + ' MiB') }
    }
    $out.Close(); $gzs.Close(); $in.Close()
    if ($total -ne 134217728) { throw ('解压后镜像大小异常：' + $total + ' B（应为 134217728 B）') }
    & $script:Log ('→ 镜像就绪（128 MiB），开始写入 磁盘 ' + $disk.Number + ' …（约 1~3 分钟，请勿拔盘）')

    # diskpart clean：清掉旧分区表，避免卷占用
    $dp = Join-Path $env:TEMP ('tesla_clean_' + [guid]::NewGuid().ToString('N') + '.txt')
    [System.IO.File]::WriteAllText($dp, ("select disk " + $disk.Number + "`r`nclean`r`nexit`r`n"), [System.Text.Encoding]::ASCII)
    $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $null = (& diskpart /s $dp 2>&1 | Out-String); $code = $LASTEXITCODE
    $ErrorActionPreference = $oldEap
    Remove-Item -LiteralPath $dp -Force -ErrorAction SilentlyContinue
    if ($code -ne 0) { throw ('diskpart clean 失败（退出码 ' + $code + '）') }

    $raw = '\\.\PhysicalDrive' + $disk.Number
    $fs = [System.IO.File]::Open($raw, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
    $data = New-Object byte[] (1MB)
    $src = [System.IO.File]::OpenRead($img)
    $done = 0
    while ($true) {
        $n = $src.Read($data, 0, $data.Length)
        if ($n -le 0) { break }
        $fs.Write($data, 0, $n); $done += $n
        if (($done % (16MB)) -lt 1MB) { & $script:Log ('   已写入 ' + [math]::Round($done / 1MB) + ' / 128 MiB') }
    }
    $fs.Flush($true); $fs.Close(); $src.Close()
    Remove-Item -LiteralPath $img -Force -ErrorAction SilentlyContinue
    $null = (& diskpart /s (Write-Rescan) 2>&1 | Out-String)
    $tut = Get-Tutorial $false $verify
    foreach ($ln in ($tut -split "`r`n")) { & $script:Log $ln }
    [System.Windows.Forms.MessageBox]::Show(('✓ 写入完成，弹出 U 盘后上车。`r`n`r`n' + $tut), '完成 - 上车操作', 'OK', 'Information') | Out-Null
}

function Write-Rescan {
    $f = Join-Path $env:TEMP ('tesla_rescan_' + [guid]::NewGuid().ToString('N') + '.txt')
    [System.IO.File]::WriteAllText($f, "rescan`r`nexit`r`n", [System.Text.Encoding]::ASCII)
    return $f
}

$script:DoWrite200 = {
    param($disk, [bool]$verify)
    $devId = [int]$disk.Number
    $totalBytes = [int64]$disk.Size
    $sectorSize = [int]$disk.LogicalSectorSize
    if ($sectorSize -ne 512) { throw ('该 U 盘逻辑扇区 ' + $sectorSize + ' 字节，需要 512，请换一支 U 盘') }
    if ($totalBytes -lt 320MB -or $totalBytes -gt 600GB) { throw '该盘容量不在允许范围（320MB ~ 600GB）' }
    $payloadDir = if ($verify) { Join-Path $Res 'payload20011-verify' } else { Join-Path $Res 'payload20011-full' }
    $n2File = Join-Path $Res 'n2_payload.bin'
    if (-not (Test-Path -LiteralPath $payloadDir)) { throw ('缺少 payload：' + $payloadDir) }
    if (-not (Test-Path -LiteralPath $n2File)) { throw ('缺少 ' + $n2File) }
    $payloadBytes = [System.IO.File]::ReadAllBytes($n2File)
    if ($payloadBytes.Length -ne 512) { throw 'n2_payload.bin 必须为 512 字节' }

    $totalMb = [int64][math]::Floor($totalBytes / 1MB)
    $partMb  = [int64][math]::Min([int64]512, [math]::Max([int64]256, ($totalMb - 128)))
    if (($totalMb - $partMb) -lt 64) { throw 'U 盘容量太小，尾部无法保留未分配区' }

    & $script:Log '→ 正在格式化（diskpart：MBR + FAT32 卷标 TESLA，尾部留空）…'
    $dp = Join-Path $env:TEMP ('tesla_dp_' + [guid]::NewGuid().ToString('N') + '.txt')
    $dpLines = @('select disk ' + $devId, 'clean', 'convert mbr', ('create partition primary size=' + $partMb), 'format fs=fat32 quick label=TESLA', 'assign', 'exit')
    [System.IO.File]::WriteAllText($dp, (($dpLines -join "`r`n") + "`r`n"), [System.Text.Encoding]::ASCII)
    $oldEap = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    $dpOut = (& diskpart /s $dp 2>&1 | Out-String); $dpCode = $LASTEXITCODE
    $ErrorActionPreference = $oldEap
    Remove-Item -LiteralPath $dp -Force -ErrorAction SilentlyContinue
    if ($dpCode -ne 0) { & $script:Log $dpOut; throw ('diskpart 格式化失败（退出码 ' + $dpCode + '）') }

    $letter = ''; $partNo = 1
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        $p = @(Get-Partition -DiskNumber $devId -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter } | Sort-Object PartitionNumber)
        if ($p.Count -gt 0) { $letter = [string]$p[0].DriveLetter; $partNo = [int]$p[0].PartitionNumber; break }
    }
    if (-not $letter) { throw '格式化后没等到盘符，请重新插拔 U 盘后再试' }
    $mount = $letter + ':\'
    & $script:Log ('  已挂载：' + $mount)

    & $script:Log '→ 复制脚本到 U 盘并校验…'
    $dst = Join-Path $mount 'tesla-eap'
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Recurse -Force }
    New-Item -ItemType Directory -Path $dst -Force | Out-Null
    $srcRootLen = (Resolve-Path -LiteralPath $payloadDir).Path.Length + 1
    Get-ChildItem -LiteralPath $payloadDir -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($srcRootLen)
        $target = Join-Path $dst $rel
        $tdir = Split-Path -Parent $target
        if (-not (Test-Path -LiteralPath $tdir)) { New-Item -ItemType Directory -Path $tdir -Force | Out-Null }
        Copy-Item -LiteralPath $_.FullName -Destination $target -Force
        $h1 = (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash
        $h2 = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash
        if ($h1 -ne $h2) { throw ('复制校验失败：' + $rel) }
        & $script:Log ('  ' + $rel + '  OK')
    }

    & $script:Log '→ 写入 N-2 触发扇区并回读校验…'
    try { Remove-PartitionAccessPath -DiskNumber $devId -PartitionNumber $partNo -AccessPath $mount -ErrorAction SilentlyContinue } catch {}
    Start-Sleep -Seconds 2
    $rawPath = '\\.\PhysicalDrive' + $devId
    $totalSectors = [int64][math]::Floor($totalBytes / 512)
    $sector = $totalSectors - 2
    $offset = [int64]($sector * 512)
    $backupDir = Join-Path $env:TEMP 'tesla-n2-backups'
    if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Path $backupDir -Force | Out-Null }
    $ok = $false; $lastErr = ''
    for ($attempt = 1; $attempt -le 3 -and -not $ok; $attempt++) {
        $fs = $null
        try {
            $fs = [System.IO.FileStream]::new($rawPath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None, 512)
            $orig = New-Object byte[] 512
            [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin)
            $read = 0
            while ($read -lt 512) { $n = $fs.Read($orig, $read, 512 - $read); if ($n -le 0) { break }; $read += $n }
            if ($read -ne 512) { throw '读取原扇区失败' }
            $stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
            [System.IO.File]::WriteAllBytes((Join-Path $backupDir ('n2-orig_disk' + $devId + '_' + $stamp + '.bin')), $orig)
            [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin)
            $fs.Write($payloadBytes, 0, 512)
            $fs.Flush($true)
            $check = New-Object byte[] 512
            [void]$fs.Seek($offset, [System.IO.SeekOrigin]::Begin)
            $read = 0
            while ($read -lt 512) { $n = $fs.Read($check, $read, 512 - $read); if ($n -le 0) { break }; $read += $n }
            if ($read -ne 512) { throw '回读失败' }
            for ($j = 0; $j -lt 512; $j++) { if ($check[$j] -ne $payloadBytes[$j]) { throw ('回读不一致（偏移 ' + $j + '）') } }
            $fs.Close(); $fs = $null
            $ok = $true
        } catch {
            $lastErr = $_.Exception.Message
            if ($fs) { try { $fs.Close() } catch {}; $fs = $null }
            if ($attempt -lt 3) { Start-Sleep -Milliseconds 1500 }
        }
    }
    if (-not $ok) {
        try { Add-PartitionAccessPath -DiskNumber $devId -PartitionNumber $partNo -AssignDriveLetter -ErrorAction SilentlyContinue } catch {}
        throw ('写入 N-2 扇区失败（扇区 ' + $sector + '）：' + $lastErr + '；请关闭资源管理器/杀毒软件的 U 盘扫描，重新插拔后再试')
    }
    try { Add-PartitionAccessPath -DiskNumber $devId -PartitionNumber $partNo -AssignDriveLetter -ErrorAction SilentlyContinue; Start-Sleep -Seconds 2 } catch {}
    & $script:Log ('✓ 制作完成（N-2 扇区 LBA ' + $sector + ' 已写入并回读一致）')
    $tut = Get-Tutorial $true $verify
    foreach ($ln in ($tut -split "`r`n")) { & $script:Log $ln }
    [System.Windows.Forms.MessageBox]::Show(('✓ 制作完成，弹出 U 盘后上车。`r`n`r`n' + $tut), '完成 - 上车操作', 'OK', 'Information') | Out-Null
}

& $script:Log '就绪。选择平台 / 固件版本 / 动作，插入 U 盘后点"刷新"。'
$form.Topmost = $false
[void]$form.ShowDialog()
