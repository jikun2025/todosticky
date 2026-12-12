# ==============================================================
#  桌面便签待办 (Sticky Todo) v4
#  - 仅依赖 Windows 自带的 PowerShell 5.1 + WPF，无需安装任何东西
#  - 左侧边栏（可收缩）：待办事项 / 已完事项 / 设置（二级：外观色彩、开机自启、备份、还原）
#  - 右侧正文：按分类分组展示；每个分类右侧"＋新建"按钮弹出对话框新建事项
#  - 每条待办两行：第一行 事项内容 + 节点日期；第二行 进展描述（点击即编辑）
#  - 紧急等级 1~5：矢量小图标徽标（横杠/箭头/双箭头/感叹号/闪电）+ 文字等级色背景填充，新建与编辑对话框中可选改
#  - 待办排序：默认 / 按节点日期 / 按紧急等级（顶栏切换，持久化）；待办第二行末尾显示节点倒计时（剩N天/逾期）
#  - 待办/已完分类均可收缩/展开：标题行 ▼/▶ 箭头或点击分类名切换，收缩时显示项数，状态记住；已完分类收缩后标题行深蓝填充
#  - 已完事项：通过左侧"已完事项"切换查看（置灰、删除线、显示完成日期）
#  - 设置页：外观色彩（5 套主题）、开机自启、备份 / 还原（JSON 或 Markdown）
#  - 云同步（WebDAV）：推拉 sync.json；任务 id + updatedAt + 删除墓碑的增/改/删三方合并；手动或每 5 分钟自动
#  - 数据自动保存于 %APPDATA%\TodoSticky\tasks.json
#  - 建议用同目录的 Start-Sticky.vbs 静默启动（无黑窗口）
# ==============================================================

$ErrorActionPreference = 'Stop'

# ---------- 单实例保护：重复启动时自动退出 ----------
$global:Mutex = New-Object System.Threading.Mutex($false, 'TodoSticky_SingleInstance')
if (-not $global:Mutex.WaitOne(0)) { exit }

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# 脚本根目录：普通 .ps1 运行为脚本所在目录；打包成 EXE（ps2exe）后为 EXE 所在目录
$global:ScriptRoot = $null
try {
    $cmdPath = [string]$MyInvocation.MyCommand.Path
    if ($cmdPath) { $global:ScriptRoot = Split-Path -Parent $cmdPath }
} catch { }
if ([string]::IsNullOrEmpty($global:ScriptRoot)) {
    try {
        $global:ExePath = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        if ([string]$global:ExePath -match '\.exe$' -and [string]$global:ExePath -notmatch 'powershell') {
            $global:ScriptRoot = Split-Path -Parent $global:ExePath
        }
    } catch { }
}
if ([string]::IsNullOrEmpty($global:ScriptRoot)) { $global:ScriptRoot = (Get-Location).Path }

# ==============================================================
#  重要：WPF 事件回调在独立的作用域中执行，看不到脚本局部函数与变量。
#  因此所有被事件处理器调用的函数必须声明为 global，
#  且函数体内引用的变量必须使用 $global: 前缀；
#  需要引用局部变量的处理器一律用 .GetNewClosure()。
# ==============================================================

# ---------- 数据读写 ----------
$global:DataDir  = Join-Path $env:APPDATA 'TodoSticky'
$global:DataFile = Join-Path $global:DataDir 'tasks.json'
if (-not (Test-Path $global:DataDir)) { New-Item -ItemType Directory -Path $global:DataDir -Force | Out-Null }

$global:Tasks     = New-Object System.Collections.ArrayList
$global:Cats      = [System.Collections.ArrayList]@('未分类')
$global:View      = 'todo'          # todo | done | settings
$global:SortMode  = 'none'          # none | due(节点日期) | urg(紧急等级)
$global:setExpanded = $true
$global:sideCollapsed = $false
$global:CollapsedCats = @{}      # 待办视图收缩的分类：@{ 分类名 = $true }
$global:CollapsedDoneCats = @{}  # 已完视图收缩的分类：@{ 分类名 = $true }
$global:Topmost   = $true
$global:SavedLeft = $null
$global:SavedTop  = $null
$global:SavedWidth = 430
$global:SavedHeight = 560
$global:BackupDir = [Environment]::GetFolderPath('MyDocuments')
$global:ThemeName = '柠檬黄'

# ---------- 云同步（WebDAV）----------
$global:SyncUrl  = ''        # WebDAV 同步文件完整地址（以 sync.json 结尾）
$global:SyncUser = ''
$global:SyncPass = ''
$global:SyncAuto = $false    # 每 5 分钟自动同步
$global:SyncLast = ''        # 上次成功同步时间（yyyy-MM-dd HH:mm:ss）
$global:Deleted  = New-Object System.Collections.ArrayList   # 删除墓碑：@{ id; updatedAt }
$global:TombstoneDays = 30   # 墓碑保留天数，过期清除
$global:DeviceId = ('{0}-{1}' -f $env:COMPUTERNAME, (Get-Date -Format 'yyyyMMdd'))  # 本机标识（写入 sync.json 便于排查）
$global:SyncBusy = $false    # 同步进行中标志（防重入）
$global:SyncTimer = $null    # 自动同步定时器

function global:Normalize-Task($t) {
    $get = {
        param($obj, $name)
        if ($obj.PSObject.Properties.Name -contains $name) { [string]$obj.$name } else { '' }
    }
    $cat = & $get $t 'cat'
    if ([string]::IsNullOrWhiteSpace($cat)) { $cat = '未分类' }
    $urg = 3
    if ($t.PSObject.Properties.Name -contains 'urg') {
        $uv = 0
        if ([int]::TryParse([string]$t.urg, [ref]$uv) -and $uv -ge 1 -and $uv -le 5) { $urg = $uv }
    }
    # 同步身份：稳定 id（旧数据自动补 GUID）+ 最后修改时间（UTC，ISO 格式，可字典序比较）
    $id = & $get $t 'id'
    if ([string]::IsNullOrWhiteSpace($id)) { $id = [guid]::NewGuid().ToString('N') }
    $upd = & $get $t 'updatedAt'
    if ([string]::IsNullOrWhiteSpace($upd)) { $upd = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss') }
    return [pscustomobject]@{
        text      = [string]$t.text
        done      = [bool]$t.done
        due       = & $get $t 'due'
        progress  = & $get $t 'progress'
        doneDate  = & $get $t 'doneDate'
        cat       = $cat
        urg       = $urg
        id        = $id
        updatedAt = $upd
    }
}

if (Test-Path $global:DataFile) {
    try {
        $raw = Get-Content -Path $global:DataFile -Raw -Encoding UTF8
        if ($raw) {
            $obj = $raw | ConvertFrom-Json
            foreach ($t in @($obj.tasks)) {
                if ($null -eq $t -or [string]::IsNullOrWhiteSpace([string]$t.text)) { continue }
                $nt = Normalize-Task $t   # 兼容旧版数据（无 cat 等字段）
                [void]$global:Tasks.Add($nt)
                if (-not $global:Cats.Contains($nt.cat)) { [void]$global:Cats.Add($nt.cat) }
            }
            if ($null -ne $obj.cats) {
                foreach ($c in @($obj.cats)) {
                    $c = [string]$c
                    if (-not [string]::IsNullOrWhiteSpace($c) -and -not $global:Cats.Contains($c)) { [void]$global:Cats.Add($c) }
                }
            }
            if ($null -ne $obj.topmost) { $global:Topmost = [bool]$obj.topmost }
            if ($null -ne $obj.left -and $null -ne $obj.top) {
                $global:SavedLeft = [double]$obj.left
                $global:SavedTop  = [double]$obj.top
            }
            if ($null -ne $obj.width -and $null -ne $obj.height) {
                $wv = [double]$obj.width; $hv = [double]$obj.height
                if ($wv -ge 200 -and $hv -ge 200) { $global:SavedWidth = $wv; $global:SavedHeight = $hv }
            }
            if ($null -ne $obj.backupDir -and [string]$obj.backupDir) { $global:BackupDir = [string]$obj.backupDir }
            if ($null -ne $obj.theme -and [string]$obj.theme) { $global:ThemeName = [string]$obj.theme }
            if ($null -ne $obj.sort -and (@('none','due','urg') -contains [string]$obj.sort)) { $global:SortMode = [string]$obj.sort }
            if ($null -ne $obj.sideCollapsed) { $global:sideCollapsed = [bool]$obj.sideCollapsed }
            if ($null -ne $obj.collapsedCats) {
                foreach ($c in @($obj.collapsedCats)) { if ([string]$c) { $global:CollapsedCats[[string]$c] = $true } }
            }
            if ($null -ne $obj.collapsedDoneCats) {
                foreach ($c in @($obj.collapsedDoneCats)) { if ([string]$c) { $global:CollapsedDoneCats[[string]$c] = $true } }
            }
            if ($null -ne $obj.syncUrl)  { $global:SyncUrl  = [string]$obj.syncUrl }
            if ($null -ne $obj.syncUser) { $global:SyncUser = [string]$obj.syncUser }
            if ($null -ne $obj.syncPass) { $global:SyncPass = [string]$obj.syncPass }
            if ($null -ne $obj.syncAuto) { $global:SyncAuto = [bool]$obj.syncAuto }
            if ($null -ne $obj.syncLast) { $global:SyncLast = [string]$obj.syncLast }
            if ($null -ne $obj.deleted) {
                foreach ($d in @($obj.deleted)) {
                    if ($null -ne $d -and [string]$d.id) { [void]$global:Deleted.Add([pscustomobject]@{ id = [string]$d.id; updatedAt = [string]$d.updatedAt }) }
                }
            }
        }
    } catch { }
}

# 同步时间戳：UTC ISO 格式（字典序即时间序，跨端比较安全）
function global:Now-Utc { return (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss') }
function global:Touch-Task($t) { $t.updatedAt = (Now-Utc) }
function global:Add-Tombstone([string]$id) {
    if ([string]::IsNullOrWhiteSpace($id)) { return }
    [void]$global:Deleted.Add([pscustomobject]@{ id = $id; updatedAt = (Now-Utc) })
}

function global:Save-Data {
    if ($null -eq $global:Window) { return }
    # 清理过期墓碑（默认保留 30 天，保证删除能在多端间可靠传播）
    $cutoff = (Get-Date).ToUniversalTime().AddDays(-$global:TombstoneDays).ToString('yyyy-MM-ddTHH:mm:ss')
    $alive = New-Object System.Collections.ArrayList
    foreach ($d in $global:Deleted) { if ([string]$d.updatedAt -ge $cutoff) { [void]$alive.Add($d) } }
    $global:Deleted = $alive
    $left = $global:Window.Left; $top = $global:Window.Top
    if ([double]::IsNaN($left) -or [double]::IsNaN($top)) { $left = -1; $top = -1 }
    $payload = [pscustomobject]@{
        tasks = @($global:Tasks | ForEach-Object {
            [pscustomobject]@{ text = $_.text; done = [bool]$_.done; due = [string]$_.due; progress = [string]$_.progress; doneDate = [string]$_.doneDate; cat = [string]$_.cat; urg = [int]$_.urg; id = [string]$_.id; updatedAt = [string]$_.updatedAt }
        })
        deleted = @($global:Deleted | ForEach-Object { [pscustomobject]@{ id = [string]$_.id; updatedAt = [string]$_.updatedAt } })
        deviceId = [string]$global:DeviceId
        syncUrl = [string]$global:SyncUrl
        syncUser = [string]$global:SyncUser
        syncPass = [string]$global:SyncPass
        syncAuto = [bool]$global:SyncAuto
        syncLast = [string]$global:SyncLast
        cats          = @($global:Cats)
        topmost       = [bool]$global:Window.Topmost
        left          = $left
        top           = $top
        width         = [double]$global:Window.Width
        height        = [double]$global:Window.Height
        backupDir     = [string]$global:BackupDir
        theme         = [string]$global:ThemeName
        sort          = [string]$global:SortMode
        sideCollapsed = [bool]$global:sideCollapsed
        collapsedCats = @($global:CollapsedCats.Keys | Where-Object { $global:CollapsedCats[$_] })
        collapsedDoneCats = @($global:CollapsedDoneCats.Keys | Where-Object { $global:CollapsedDoneCats[$_] })
    }
    try { $payload | ConvertTo-Json -Depth 5 | Set-Content -Path $global:DataFile -Encoding UTF8 } catch { }
}

# ---------- 备份 / 导入核心（不依赖 UI，便于单独测试） ----------
function global:Build-MdText {
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# 待办便签备份 ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 待办')
    foreach ($t in $global:Tasks) {
        if ($t.done) { continue }
        $line = '- [ ] ' + $t.text
        if ($t.due)      { $line += ' | 截止: ' + $t.due }
        if ($t.cat)      { $line += ' | 分类: ' + $t.cat }
        if ($t.progress) { $line += ' | 进展: ' + $t.progress }
        $line += ' | 紧急: ' + [int]$t.urg
        [void]$sb.AppendLine($line)
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## 已完成')
    foreach ($t in $global:Tasks) {
        if (-not $t.done) { continue }
        $line = '- [x] ' + $t.text
        if ($t.due)      { $line += ' | 截止: ' + $t.due }
        if ($t.doneDate) { $line += ' | 完成: ' + $t.doneDate }
        if ($t.cat)      { $line += ' | 分类: ' + $t.cat }
        if ($t.progress) { $line += ' | 进展: ' + $t.progress }
        $line += ' | 紧急: ' + [int]$t.urg
        [void]$sb.AppendLine($line)
    }
    return $sb.ToString()
}

function global:Export-Backup([string]$path) {
    if ($path -match '(?i)\.md$') {
        [System.IO.File]::WriteAllText($path, (Build-MdText), (New-Object System.Text.UTF8Encoding($true)))
    } else {
        if ($path -notmatch '(?i)\.(json)$') { $path += '.json' }
        $payload = [pscustomobject]@{
            tasks = @($global:Tasks | ForEach-Object {
                [pscustomobject]@{ text = $_.text; done = [bool]$_.done; due = [string]$_.due; progress = [string]$_.progress; doneDate = [string]$_.doneDate; cat = [string]$_.cat; urg = [int]$_.urg; id = [string]$_.id; updatedAt = [string]$_.updatedAt }
            })
            cats = @($global:Cats)
            deleted = @($global:Deleted | ForEach-Object { [pscustomobject]@{ id = [string]$_.id; updatedAt = [string]$_.updatedAt } })
            exportedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')
        }
        [System.IO.File]::WriteAllText($path, ($payload | ConvertTo-Json -Depth 5), (New-Object System.Text.UTF8Encoding($true)))
    }
    return $path
}

function global:Parse-Backup([string]$path) {
    $result = New-Object System.Collections.ArrayList
    $ext = [System.IO.Path]::GetExtension($path).ToLower()
    if ($ext -eq '.json') {
        $raw = Get-Content -Path $path -Raw -Encoding UTF8
        if (-not $raw) { return $result }
        $obj = $raw | ConvertFrom-Json
        $arr = if ($obj -is [array]) { $obj } else { @($obj.tasks) }
        foreach ($t in $arr) {
            if ($null -eq $t -or [string]::IsNullOrWhiteSpace([string]$t.text)) { continue }
            [void]$result.Add((Normalize-Task $t))
        }
    } else {
        foreach ($ln in (Get-Content -Path $path -Encoding UTF8)) {
            $s = $ln.Trim()
            if ($s -notmatch '^- \[[ xX]\] ') { continue }
            $done = ($s -match '^- \[[xX]\]')
            $body = $s.Substring(6).Trim()
            $parts = $body -split '\s*\|\s*'
            $t = [pscustomobject]@{ text = $parts[0]; done = $done; due = ''; progress = ''; doneDate = ''; cat = '未分类'; urg = 3 }
            for ($i = 1; $i -lt $parts.Count; $i++) {
                $kv = $parts[$i]
                if     ($kv -match '^截止[:：]\s*(.*)$') { $t.due      = $Matches[1] }
                elseif ($kv -match '^完成[:：]\s*(.*)$') { $t.doneDate = $Matches[1] }
                elseif ($kv -match '^分类[:：]\s*(.*)$') { if ($Matches[1]) { $t.cat = $Matches[1] } }
                elseif ($kv -match '^进展[:：]\s*(.*)$') { $t.progress = $Matches[1] }
                elseif ($kv -match '^紧急[:：]\s*(\d).*$') { $t.urg = [int]$Matches[1] }
            }
            if ([string]::IsNullOrWhiteSpace($t.text)) { continue }
            [void]$result.Add((Normalize-Task $t))
        }
    }
    return $result
}

# ---------- 开机启动 ----------
$global:AutostartLnk = Join-Path ([Environment]::GetFolderPath('Startup')) '桌面便签待办.lnk'

function global:Test-Autostart { return (Test-Path $global:AutostartLnk) }

function global:Set-Autostart([bool]$enable) {
    try {
        if ($enable) {
            $shell = New-Object -ComObject WScript.Shell
            $sc = $shell.CreateShortcut($global:AutostartLnk)
            # 打包 EXE 直接运行：开机启动指向 EXE 本身
            $selfExe = $null
            try {
                $mp = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
                if ([string]$mp -match '\.exe$' -and [string]$mp -notmatch 'powershell') { $selfExe = $mp }
            } catch { }
            if ($selfExe) {
                $sc.TargetPath       = $selfExe
                $sc.Arguments        = ''
                $sc.WorkingDirectory = Split-Path -Parent $selfExe
            } else {
                $vbs = Join-Path $global:ScriptRoot 'Start-Sticky.vbs'
                $ps1 = Join-Path $global:ScriptRoot 'TodoSticky.ps1'
                if (Test-Path $vbs) {
                    $sc.TargetPath  = Join-Path $env:WINDIR 'System32\wscript.exe'
                    $sc.Arguments   = '"' + $vbs + '"'
                } else {
                    $sc.TargetPath  = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
                    $sc.Arguments   = '-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' + $ps1 + '"'
                }
                $sc.WorkingDirectory = $global:ScriptRoot
            }
            $sc.Description      = '桌面便签待办'
            $sc.Save()
        } else {
            Remove-Item -Path $global:AutostartLnk -Force -ErrorAction SilentlyContinue
        }
    } catch { }
}

# ---------- 主题色彩 ----------
$global:bc = New-Object Windows.Media.BrushConverter

$global:Themes = [ordered]@{
    '柠檬黄' = @{ bg='#FFFBEA'; side='#F6EFD6'; sideSel='#EFE4BD'; border='#EADFA9'; accent='#E8A33D'; text='#3D3A2E'; gray='#9A9484'; done='#B5AF99'; due='#C07A28' }
    '薄荷绿' = @{ bg='#F1F9F2'; side='#E0EFE2'; sideSel='#CDE7D2'; border='#CDE8D2'; accent='#47A06F'; text='#2E3D32'; gray='#7D9484'; done='#A9BFAF'; due='#2F855A' }
    '天空蓝' = @{ bg='#F1F7FD'; side='#E0EBF5'; sideSel='#CCE0F1'; border='#CFE3F3'; accent='#4A90D9'; text='#2E3640'; gray='#7A8A99'; done='#A7B6C4'; due='#2C6FB3' }
    '樱花粉' = @{ bg='#FDF3F6'; side='#F5E1E8'; sideSel='#EFD0DB'; border='#F3D5DD'; accent='#D96A8C'; text='#402E34'; gray='#A07D87'; done='#C4A7B0'; due='#B85573' }
    '雾霭灰' = @{ bg='#F5F5F2'; side='#E7E7E1'; sideSel='#D8D8CF'; border='#DEDED7'; accent='#607D8B'; text='#33352F'; gray='#8A8D85'; done='#B3B5AC'; due='#546E7A' }
}

# 画刷对象全局持有，切主题时直接改 Color，所有引用处自动更新
$global:accentBrush = $global:bc.ConvertFrom('#E8A33D')
$global:textBrush   = $global:bc.ConvertFrom('#3D3A2E')
$global:grayBrush   = $global:bc.ConvertFrom('#9A9484')
$global:doneBrush   = $global:bc.ConvertFrom('#B5AF99')
$global:bgBrush     = $global:bc.ConvertFrom('#FFFBEA')
$global:borderBrush = $global:bc.ConvertFrom('#EADFA9')
$global:dueBrush    = $global:bc.ConvertFrom('#C07A28')
$global:sideBrush   = $global:bc.ConvertFrom('#F6EFD6')
$global:sideSelBrush= $global:bc.ConvertFrom('#EFE4BD')
$global:delBrush    = $global:bc.ConvertFrom('#C0504D')
# 已完分类收缩标题行的深蓝填充（固定色，不随主题变化）
$global:doneCollapseBrush = $global:bc.ConvertFrom('#1F4E79')
$global:doneCollapseText  = $global:bc.ConvertFrom('#CFE0F5')

# ---------- 紧急等级（1~5）：矢量图标徽标 + 文字背景填充色 ----------
$global:UrgNames = @{ 1='较低'; 2='偏低'; 3='中等'; 4='紧急'; 5='最紧急' }
$global:UrgFills = @{ 1='#90A4AE'; 2='#42A5F1'; 3='#E8912D'; 4='#F2622E'; 5='#E53935' }
$global:UrgTints = @{ 1='#DFE6E9'; 2='#D2E7FB'; 3='#FBE8CB'; 4='#FBDAC6'; 5='#F9D3D0' }
$global:UrgItems = @('1 - 较低', '2 - 偏低', '3 - 中等', '4 - 紧急', '5 - 最紧急')

function global:Get-UrgOf($task) {
    $u = 3
    if ($task.PSObject.Properties.Name -contains 'urg') {
        $uv = 0
        if ([int]::TryParse([string]$task.urg, [ref]$uv) -and $uv -ge 1 -and $uv -le 5) { $u = $uv }
    }
    return $u
}

# 各等级矢量图标几何（24x24 坐标系）：
# 1 较低=短横  2 偏低=单上箭头  3 中等=双上箭头  4 紧急=感叹号  5 最紧急=闪电
function global:Get-UrgIconGeometry([int]$u) {
    switch ($u) {
        1 { return 'M6,10.8 L18,10.8 L18,13.2 L6,13.2 Z' }
        2 { return 'M12,7.5 L18,15.5 L15.4,15.5 L12,11.4 L8.6,15.5 L6,15.5 Z' }
        3 { return 'M12,4.2 L18,12 L15.4,12 L12,8 L8.6,12 L6,12 Z M12,11.8 L18,19.6 L15.4,19.6 L12,15.6 L8.6,19.6 L6,19.6 Z' }
        4 { return 'M10.5,4 L13.5,4 L12.95,14 L11.05,14 Z M10.85,16 L13.15,16 L13.15,18.6 L10.85,18.6 Z' }
        5 { return 'M13.4,2.4 L6,13.2 L10.7,13.2 L9.6,21.6 L18,9.6 L13.1,9.6 Z' }
    }
}

# 圆形矢量图标徽标：白图标 + 等级色圆底（1 灰蓝 → 5 大红），悬停显示等级名
function global:New-UrgBadge($task) {
    $u = Get-UrgOf $task
    $b = New-Object Windows.Controls.Border
    $b.Background = $global:bc.ConvertFrom($global:UrgFills[$u])
    $b.CornerRadius = New-Object Windows.CornerRadius(9)
    $b.Width = 18
    $b.Height = 18
    $b.VerticalAlignment = 'Top'
    $b.Margin = New-Object Windows.Thickness(0, 2, 7, 0)
    $b.ToolTip = ('紧急等级：' + $u + '（' + $global:UrgNames[$u] + '）')
    $p = New-Object Windows.Shapes.Path
    $p.Data = [Windows.Media.Geometry]::Parse((Get-UrgIconGeometry $u))
    $p.Fill = [Windows.Media.Brushes]::White
    $p.Stretch = [System.Windows.Media.Stretch]::Uniform
    $p.Margin = New-Object Windows.Thickness(4)
    $b.Child = $p
    return $b
}

$global:SwatchBtns = @{}

function global:Update-SwatchHighlight {
    if ($null -eq $global:SwatchBtns -or $global:SwatchBtns.Count -eq 0) { return }
    foreach ($name in @($global:SwatchBtns.Keys)) {
        $b = $global:SwatchBtns[$name]
        if ($name -eq $global:ThemeName) {
            $b.BorderThickness = New-Object Windows.Thickness(2.5)
            $b.Content = ([char]0x2713) + ' ' + $name
        } else {
            $b.BorderThickness = New-Object Windows.Thickness(1)
            $b.Content = $name
        }
    }
}

function global:Set-Theme([string]$name) {
    if (-not $global:Themes.Contains($name)) { $name = '柠檬黄' }
    $global:ThemeName = $name
    $t = $global:Themes[$name]
    $map = [ordered]@{
        bg      = $global:bgBrush
        side    = $global:sideBrush
        sideSel = $global:sideSelBrush
        border  = $global:borderBrush
        accent  = $global:accentBrush
        text    = $global:textBrush
        gray    = $global:grayBrush
        done    = $global:doneBrush
        due     = $global:dueBrush
    }
    foreach ($k in $map.Keys) { $map[$k].Color = $global:bc.ConvertFrom($t[$k]).Color }
    Update-SwatchHighlight
}
Set-Theme $global:ThemeName

# ---------- 按钮模板 ----------
$global:flatTpl = [Windows.Markup.XamlReader]::Parse(@'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="Button">
  <Border Background="{TemplateBinding Background}" CornerRadius="4" Padding="{TemplateBinding Padding}">
    <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
  <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True">
      <Setter Property="Background" Value="#2E000000"/>
    </Trigger>
  </ControlTemplate.Triggers>
</ControlTemplate>
'@)

$global:accentTpl = [Windows.Markup.XamlReader]::Parse(@'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="Button">
  <Border Background="{TemplateBinding Background}" CornerRadius="5" Padding="{TemplateBinding Padding}">
    <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
  </Border>
  <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True">
      <Setter Property="Opacity" Value="0.82"/>
    </Trigger>
  </ControlTemplate.Triggers>
</ControlTemplate>
'@)

# 侧栏条目模板（左对齐、圆角、悬停反馈）
$global:sideTpl = [Windows.Markup.XamlReader]::Parse(@'
<ControlTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" TargetType="Button">
  <Border Background="{TemplateBinding Background}" CornerRadius="6" Padding="{TemplateBinding Padding}">
    <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
  </Border>
  <ControlTemplate.Triggers>
    <Trigger Property="IsMouseOver" Value="True">
      <Setter Property="Background" Value="#1A000000"/>
    </Trigger>
  </ControlTemplate.Triggers>
</ControlTemplate>
'@)

$global:glAuto = New-Object System.Windows.GridLength(0, [System.Windows.GridUnitType]::Auto)
$global:glStar = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)

function global:New-CapButton([string]$glyph) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $glyph
    $b.Template = $global:flatTpl
    $b.Background = [Windows.Media.Brushes]::Transparent
    $b.BorderThickness = New-Object Windows.Thickness(0)
    $b.Foreground = $global:grayBrush
    $b.Width = 26
    $b.Height = 22
    $b.FontSize = 13
    $b.Cursor = [Windows.Input.Cursors]::Hand
    return $b
}

function global:New-MiniButton([string]$content, [double]$fontSize) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $content
    $b.Template = $global:flatTpl
    $b.Background = [Windows.Media.Brushes]::Transparent
    $b.BorderThickness = New-Object Windows.Thickness(0)
    $b.Foreground = $global:grayBrush
    $b.FontSize = $fontSize
    $b.Padding = New-Object Windows.Thickness(6, 2, 6, 2)
    $b.Cursor = [Windows.Input.Cursors]::Hand
    return $b
}

function global:New-AccentButton([string]$content, [double]$fontSize) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $content
    $b.Template = $global:accentTpl
    $b.Background = $global:accentBrush
    $b.Foreground = [Windows.Media.Brushes]::White
    $b.BorderThickness = New-Object Windows.Thickness(0)
    $b.FontSize = $fontSize
    $b.Padding = New-Object Windows.Thickness(10, 3, 10, 3)
    $b.Cursor = [Windows.Input.Cursors]::Hand
    return $b
}

# ---------- 窗口 ----------
$global:app = New-Object Windows.Application

$global:Window = New-Object Windows.Window
$global:Window.WindowStyle = 'None'
$global:Window.ResizeMode = 'NoResize'
$global:Window.AllowsTransparency = $true
$global:Window.ShowInTaskbar = $true

# ---------- 窗口/任务栏图标（PNG 以 base64 内嵌，ps1 与 EXE 模式均生效，无外部文件依赖） ----------
$global:IconB64 = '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'
try {
    $iconMs = New-Object IO.MemoryStream(,[Convert]::FromBase64String($global:IconB64))
    $iconImg = New-Object Windows.Media.Imaging.BitmapImage
    $iconImg.BeginInit()
    $iconImg.StreamSource = $iconMs
    $iconImg.CacheOption = 'OnLoad'
    $iconImg.EndInit()
    $iconImg.Freeze()
    $global:Window.Icon = $iconImg
} catch { }
$global:Window.Background = [Windows.Media.Brushes]::Transparent
$global:Window.MinWidth  = 320
$global:Window.MinHeight = 380
$global:Window.Width  = $global:SavedWidth
$global:Window.Height = $global:SavedHeight
$global:Window.Title = '待办便签'
$global:Window.FontFamily = New-Object Windows.Media.FontFamily('Microsoft YaHei UI')
$global:Window.FontSize = 13
$global:Window.Topmost = $global:Topmost

# 恢复上次窗口位置（越界则回到屏幕中央）
$restored = $false
if ($null -ne $global:SavedLeft -and $global:SavedLeft -ge 0) {
    $vl = [System.Windows.SystemParameters]::VirtualScreenLeft
    $vt = [System.Windows.SystemParameters]::VirtualScreenTop
    $vw = [System.Windows.SystemParameters]::VirtualScreenWidth
    $vht = [System.Windows.SystemParameters]::VirtualScreenHeight
    if ($global:SavedLeft -gt ($vl - 100) -and $global:SavedLeft -lt ($vl + $vw - 60) -and
        $global:SavedTop -gt ($vt - 100) -and $global:SavedTop -lt ($vt + $vht - 60)) {
        $global:Window.WindowStartupLocation = 'Manual'
        $global:Window.Left = $global:SavedLeft
        $global:Window.Top  = $global:SavedTop
        $restored = $true
    }
}
if (-not $restored) { $global:Window.WindowStartupLocation = 'CenterScreen' }

# ---------- 布局 ----------
$root = New-Object Windows.Controls.Border
$root.Background = $global:bgBrush
$root.BorderBrush = $global:borderBrush
$root.BorderThickness = New-Object Windows.Thickness(1)
$root.CornerRadius = New-Object Windows.CornerRadius(10)
$root.Margin = New-Object Windows.Thickness(8)
$shadow = New-Object Windows.Media.Effects.DropShadowEffect
$shadow.BlurRadius = 12
$shadow.ShadowDepth = 2
$shadow.Opacity = 0.28
$root.Effect = $shadow

$outer = New-Object Windows.Controls.Grid
$outer.Margin = New-Object Windows.Thickness(10, 6, 10, 8)
foreach ($h in @($global:glAuto, $global:glStar)) {
    $rd = New-Object Windows.Controls.RowDefinition
    $rd.Height = $h
    [void]$outer.RowDefinitions.Add($rd)
}

# --- 标题栏 ---
$titleBar = New-Object Windows.Controls.Grid
foreach ($w in @($global:glStar, $global:glAuto, $global:glAuto, $global:glAuto)) {
    $cd = New-Object Windows.Controls.ColumnDefinition
    $cd.Width = $w
    [void]$titleBar.ColumnDefinitions.Add($cd)
}

$global:title = New-Object Windows.Controls.TextBlock
$global:title.Text = '待办便签'
$global:title.FontSize = 14
$global:title.FontWeight = [System.Windows.FontWeights]::Bold
$global:title.Foreground = $global:textBrush
$global:title.VerticalAlignment = 'Center'

$global:pinBtn = New-CapButton '置顶'
$global:pinBtn.Width = [double]::NaN
$global:pinBtn.Padding = New-Object Windows.Thickness(6, 2, 6, 2)
$global:pinBtn.FontSize = 12
if ($global:Topmost) { $global:pinBtn.Foreground = $global:accentBrush }

$global:minBtn = New-CapButton '—'
$global:closeBtn = New-CapButton '✕'

[void]$titleBar.Children.Add($global:title)
[void]$titleBar.Children.Add($global:pinBtn);  [Windows.Controls.Grid]::SetColumn($global:pinBtn, 1)
[void]$titleBar.Children.Add($global:minBtn);  [Windows.Controls.Grid]::SetColumn($global:minBtn, 2)
[void]$titleBar.Children.Add($global:closeBtn);[Windows.Controls.Grid]::SetColumn($global:closeBtn, 3)
$global:titleBar = $titleBar

# --- 主体：左侧栏 + 右侧正文 ---
$body = New-Object Windows.Controls.Grid
$body.Margin = New-Object Windows.Thickness(0, 6, 0, 0)
$bc0 = New-Object Windows.Controls.ColumnDefinition; $bc0.Width = $global:glAuto
$bc1 = New-Object Windows.Controls.ColumnDefinition; $bc1.Width = $global:glStar
[void]$body.ColumnDefinitions.Add($bc0)
[void]$body.ColumnDefinitions.Add($bc1)

# 左侧边栏
$global:sideBorder = New-Object Windows.Controls.Border
$global:sideBorder.Background = $global:sideBrush
$global:sideBorder.CornerRadius = New-Object Windows.CornerRadius(8, 0, 0, 8)
$global:sideBorder.MinWidth = 92
$global:sideBorder.VerticalAlignment = 'Stretch'

$sideStack = New-Object Windows.Controls.StackPanel
$sideStack.Margin = New-Object Windows.Thickness(4, 6, 4, 6)

$global:sideToggle = New-Object Windows.Controls.Button
$global:sideToggle.Content = ([char]0x00AB)   # «
$global:sideToggle.Template = $global:flatTpl
$global:sideToggle.Background = [Windows.Media.Brushes]::Transparent
$global:sideToggle.BorderThickness = New-Object Windows.Thickness(0)
$global:sideToggle.Foreground = $global:grayBrush
$global:sideToggle.Width = 24
$global:sideToggle.Height = 22
$global:sideToggle.HorizontalAlignment = 'Right'
$global:sideToggle.Cursor = [Windows.Input.Cursors]::Hand
$global:sideToggle.ToolTip = '收缩 / 展开侧栏'

function global:New-SideButton([string]$text, [double]$fontSize) {
    $b = New-Object Windows.Controls.Button
    $b.Content = $text
    $b.Template = $global:sideTpl
    $b.Background = [Windows.Media.Brushes]::Transparent
    $b.BorderThickness = New-Object Windows.Thickness(0)
    $b.Foreground = $global:textBrush
    $b.FontSize = $fontSize
    $b.HorizontalContentAlignment = 'Left'
    $b.Padding = New-Object Windows.Thickness(10, 7, 10, 7)
    $b.Margin = New-Object Windows.Thickness(0, 2, 0, 2)
    $b.Cursor = [Windows.Input.Cursors]::Hand
    return $b
}

$global:sideTodoBtn = New-SideButton '待办事项' 13
$global:sideDoneBtn = New-SideButton '已完事项' 13
$global:sideSetBtn  = New-SideButton '设置'     13

# 设置二级菜单
$global:subStack = New-Object Windows.Controls.StackPanel
$global:subStack.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
$global:subAppearance = New-SideButton '外观色彩' 12
$global:subAppearance.Padding = New-Object Windows.Thickness(8, 4, 8, 4)
$global:subAutostart  = New-SideButton '开机自启' 12
$global:subAutostart.Padding = New-Object Windows.Thickness(8, 4, 8, 4)
$global:subBackup     = New-SideButton '备份' 12
$global:subBackup.Padding = New-Object Windows.Thickness(8, 4, 8, 4)
$global:subRestore    = New-SideButton '还原' 12
$global:subRestore.Padding = New-Object Windows.Thickness(8, 4, 8, 4)
[void]$global:subStack.Children.Add($global:subAppearance)
[void]$global:subStack.Children.Add($global:subAutostart)
[void]$global:subStack.Children.Add($global:subBackup)
[void]$global:subStack.Children.Add($global:subRestore)

[void]$sideStack.Children.Add($global:sideToggle)
[void]$sideStack.Children.Add($global:sideTodoBtn)
[void]$sideStack.Children.Add($global:sideDoneBtn)
[void]$sideStack.Children.Add($global:sideSetBtn)
[void]$sideStack.Children.Add($global:subStack)
$global:sideBorder.Child = $sideStack

# 右侧正文（三个视图面板，切换可见性）
$sv = New-Object Windows.Controls.ScrollViewer
$sv.VerticalScrollBarVisibility = 'Auto'
$sv.Margin = New-Object Windows.Thickness(10, 0, 2, 0)
$sv.BorderThickness = New-Object Windows.Thickness(0)
$sv.Background = [Windows.Media.Brushes]::Transparent

$contentStack = New-Object Windows.Controls.StackPanel

# 排序工具条（仅待办视图显示）
$global:sortBar = New-Object Windows.Controls.StackPanel
$global:sortBar.Orientation = 'Horizontal'
$global:sortBar.Margin = New-Object Windows.Thickness(2, 4, 0, 0)
$lblSort = New-Object Windows.Controls.TextBlock
$lblSort.Text = '排序'
$lblSort.FontSize = 11
$lblSort.Foreground = $global:grayBrush
$lblSort.VerticalAlignment = 'Center'
$lblSort.Margin = New-Object Windows.Thickness(2, 0, 6, 0)
[void]$global:sortBar.Children.Add($lblSort)
$global:SortBtns = @{}
foreach ($sp in @(@('none', '默认'), @('due', '节点日期'), @('urg', '紧急等级'))) {
    $sb = New-MiniButton $sp[1] 11
    $sb.Tag = $sp[0]
    $sb.Margin = New-Object Windows.Thickness(0, 0, 2, 0)
    $sb.Add_Click({
        param($s, $e)
        $m = [string]$s.Tag
        if ($m -ne $global:SortMode) {
            $global:SortMode = $m
            Save-Data
            Update-SortBar
            Render-Tasks
        }
    }.GetNewClosure())
    $global:SortBtns[$sp[0]] = $sb
    [void]$global:sortBar.Children.Add($sb)
}

$global:todoStack     = New-Object Windows.Controls.StackPanel
$global:doneStack     = New-Object Windows.Controls.StackPanel
$global:settingsStack = New-Object Windows.Controls.StackPanel
$global:doneStack.Visibility = 'Collapsed'
$global:settingsStack.Visibility = 'Collapsed'
[void]$contentStack.Children.Add($global:sortBar)
[void]$contentStack.Children.Add($global:todoStack)
[void]$contentStack.Children.Add($global:doneStack)
[void]$contentStack.Children.Add($global:settingsStack)
$sv.Content = $contentStack

[void]$body.Children.Add($global:sideBorder); [Windows.Controls.Grid]::SetColumn($global:sideBorder, 0)
[void]$body.Children.Add($sv);               [Windows.Controls.Grid]::SetColumn($sv, 1)

[void]$outer.Children.Add($titleBar); [Windows.Controls.Grid]::SetRow($titleBar, 0)
[void]$outer.Children.Add($body);     [Windows.Controls.Grid]::SetRow($body, 1)
$root.Child = $outer
$global:rootGrid = New-Object Windows.Controls.Grid
[void]$global:rootGrid.Children.Add($root)
$global:Window.Content = $global:rootGrid

# ---------- 边缘拖拽调整大小（无边框窗口手动实现 8 向拉伸） ----------
# 在窗口四边/四角覆盖透明感应条：悬停显示拉伸光标，按住拖动实时改变
# 窗口宽高（左/上边拉伸时同步平移对侧），松手后持久化尺寸。
function global:New-ResizeGrip([string]$edge, [double]$thick) {
    $b = New-Object Windows.Controls.Border
    # 极淡 alpha（1/255）：AllowsTransparency 窗口下纯透明像素会点击穿透，
    # 带 1 个 alpha 单位既肉眼不可见又能命中鼠标。
    $b.Background = New-Object Windows.Media.SolidColorBrush ([Windows.Media.Color]::FromArgb(1, 0, 0, 0))
    $b.Tag = $edge
    $cb = $thick + 6   # 角感应区略大
    switch ($edge) {
        'l'  { $b.HorizontalAlignment = 'Left';   $b.VerticalAlignment = 'Stretch'; $b.Width = $thick;        $b.Cursor = [Windows.Input.Cursors]::SizeWestEast }
        'r'  { $b.HorizontalAlignment = 'Right';  $b.VerticalAlignment = 'Stretch'; $b.Width = $thick;        $b.Cursor = [Windows.Input.Cursors]::SizeWestEast }
        't'  { $b.HorizontalAlignment = 'Stretch'; $b.VerticalAlignment = 'Top';    $b.Height = $thick;       $b.Cursor = [Windows.Input.Cursors]::SizeNorthSouth }
        'b'  { $b.HorizontalAlignment = 'Stretch'; $b.VerticalAlignment = 'Bottom'; $b.Height = $thick;       $b.Cursor = [Windows.Input.Cursors]::SizeNorthSouth }
        'lt' { $b.HorizontalAlignment = 'Left';   $b.VerticalAlignment = 'Top';    $b.Width = $cb;           $b.Height = $cb; $b.Cursor = [Windows.Input.Cursors]::SizeNorthWestSoutheast }
        'rb' { $b.HorizontalAlignment = 'Right';  $b.VerticalAlignment = 'Bottom'; $b.Width = $cb;           $b.Height = $cb; $b.Cursor = [Windows.Input.Cursors]::SizeNorthWestSoutheast }
        'rt' { $b.HorizontalAlignment = 'Right';  $b.VerticalAlignment = 'Top';    $b.Width = $cb;           $b.Height = $cb; $b.Cursor = [Windows.Input.Cursors]::SizeNorthEastSouthwest }
        'lb' { $b.HorizontalAlignment = 'Left';   $b.VerticalAlignment = 'Bottom'; $b.Width = $cb;           $b.Height = $cb; $b.Cursor = [Windows.Input.Cursors]::SizeNorthEastSouthwest }
    }
    return $b
}

function global:Start-Resize($edge, $e) {
    $src = $e.OriginalSource
    [void]$src.CaptureMouse()   # 捕获鼠标：拖出感应条后仍能持续收到 MouseMove/MouseUp
    $p = [Windows.Input.Mouse]::GetPosition($null)
    $global:rzActive = [pscustomobject]@{
        edge = $edge; sx = $p.X; sy = $p.Y; cap = $src
        left = $global:Window.Left; top = $global:Window.Top
        w    = $global:Window.Width; h = $global:Window.Height
    }
}

function global:Do-Resize($e) {
    if ($null -eq $global:rzActive) { return }
    $a = $global:rzActive
    $p = [Windows.Input.Mouse]::GetPosition($null)
    $dx = $p.X - $a.sx; $dy = $p.Y - $a.sy
    $minW = $global:Window.MinWidth; $minH = $global:Window.MinHeight
    $L = $a.left; $T = $a.top; $W = $a.w; $H = $a.h
    if ($a.edge -match 'r') { $W = [Math]::Max($minW, $a.w + $dx) }
    if ($a.edge -match 'l') {
        $nw = $a.w - $dx
        if ($nw -lt $minW) { $dx = $a.w - $minW; $nw = $minW }
        $W = $nw; $L = $a.left + $dx
    }
    if ($a.edge -match 'b') { $H = [Math]::Max($minH, $a.h + $dy) }
    if ($a.edge -match 't') {
        $nh = $a.h - $dy
        if ($nh -lt $minH) { $dy = $a.h - $minH; $nh = $minH }
        $H = $nh; $T = $a.top + $dy
    }
    $global:Window.Left = $L; $global:Window.Top = $T
    $global:Window.Width = $W; $global:Window.Height = $H
}

function global:End-Resize {
    if ($null -ne $global:rzActive) {
        # 必须释放鼠标捕获，否则后续所有鼠标事件仍被上一次按住的感应条劫持，
        # 导致第二次起在任何边缘拖动都错乱（只影响上一次的边）。
        try { [void]$global:rzActive.cap.ReleaseMouseCapture() } catch { }
        $global:rzActive = $null; Save-Data
    }
}

foreach ($edge in @('l', 'r', 't', 'b', 'lt', 'rb', 'rt', 'lb')) {
    # 感应条宽 10：覆盖 8px 透明外边距并内收到卡片可见边框，
    # 鼠标放到"看得见的边"上即出现拉伸光标，与普通窗口手感一致。
    $grip = New-ResizeGrip $edge 10
    $grip.Add_MouseLeftButtonDown({ param($s, $e) Start-Resize ([string]$s.Tag) $e })
    [void]$global:rootGrid.Children.Add($grip)
}

# 移动/抬起挂在窗口级：事件从感应条冒泡到窗口，即使光标移出感应条也能继续拉伸
$global:Window.Add_MouseMove({
    param($s, $e)
    if ($null -ne $global:rzActive -and $e.LeftButton -eq [Windows.Input.MouseButtonState]::Pressed) { Do-Resize $e }
})
$global:Window.Add_MouseLeftButtonUp({
    param($s, $e)
    if ($null -ne $global:rzActive) { End-Resize }
})

# ---------- 已完成视图顶部工具行 ----------
$doneToolRow = New-Object Windows.Controls.Grid
$doneToolRow.Margin = New-Object Windows.Thickness(0, 2, 0, 4)
$dt0 = New-Object Windows.Controls.ColumnDefinition; $dt0.Width = $global:glStar
$dt1 = New-Object Windows.Controls.ColumnDefinition; $dt1.Width = $global:glAuto
[void]$doneToolRow.ColumnDefinitions.Add($dt0)
[void]$doneToolRow.ColumnDefinitions.Add($dt1)
$global:doneCountText = New-Object Windows.Controls.TextBlock
$global:doneCountText.Foreground = $global:grayBrush
$global:doneCountText.FontSize = 12
$global:doneCountText.VerticalAlignment = 'Center'
$global:clearBtn = New-MiniButton '清除已完成' 11
[void]$doneToolRow.Children.Add($global:doneCountText)
[void]$doneToolRow.Children.Add($global:clearBtn); [Windows.Controls.Grid]::SetColumn($global:clearBtn, 1)
[void]$global:doneStack.Children.Add($doneToolRow)
$global:doneListPanel = New-Object Windows.Controls.StackPanel
[void]$global:doneStack.Children.Add($global:doneListPanel)

# ---------- 设置视图 ----------
function global:New-SectionTitle([string]$txt) {
    $t = New-Object Windows.Controls.TextBlock
    $t.Text = $txt
    $t.FontSize = 13
    $t.FontWeight = [System.Windows.FontWeights]::Bold
    $t.Foreground = $global:accentBrush
    $t.Margin = New-Object Windows.Thickness(2, 10, 0, 6)
    return $t
}

[void]$global:settingsStack.Children.Add((New-SectionTitle '外观色彩'))
$swrap = New-Object Windows.Controls.WrapPanel
foreach ($name in $global:Themes.Keys) {
    $t = $global:Themes[$name]
    $b = New-Object Windows.Controls.Button
    $b.Content = $name
    $b.Template = $global:flatTpl
    $b.Background = $global:bc.ConvertFrom($t.bg)
    $b.Foreground = $global:bc.ConvertFrom($t.text)
    $b.BorderBrush = $global:bc.ConvertFrom($t.accent)
    $b.BorderThickness = New-Object Windows.Thickness(1)
    $b.Width = 66
    $b.Height = 42
    $b.Margin = New-Object Windows.Thickness(0, 0, 8, 8)
    $b.FontSize = 11
    $b.Cursor = [Windows.Input.Cursors]::Hand
    $b.Add_Click({ Set-Theme $name; Save-Data }.GetNewClosure())
    [void]$swrap.Children.Add($b)
    $global:SwatchBtns[$name] = $b
}
[void]$global:settingsStack.Children.Add($swrap)

$sepA = New-Object Windows.Controls.Separator
$sepA.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
$sepA.Background = $global:borderBrush
$sepA.Height = 1
[void]$global:settingsStack.Children.Add($sepA)

[void]$global:settingsStack.Children.Add((New-SectionTitle '开机自启'))
$global:autoCb = New-Object Windows.Controls.CheckBox
$global:autoCb.Content = '登录 Windows 时自动启动便签'
$global:autoCb.Foreground = $global:textBrush
$global:autoCb.FontSize = 12
$global:autoCb.IsChecked = Test-Autostart
$global:autoCb.Margin = New-Object Windows.Thickness(4, 0, 0, 4)
[void]$global:settingsStack.Children.Add($global:autoCb)

$sepB = New-Object Windows.Controls.Separator
$sepB.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
$sepB.Background = $global:borderBrush
$sepB.Height = 1
[void]$global:settingsStack.Children.Add($sepB)

[void]$global:settingsStack.Children.Add((New-SectionTitle '数据备份与还原'))
$bkRow = New-Object Windows.Controls.StackPanel
$bkRow.Orientation = 'Horizontal'
$bkRow.Margin = New-Object Windows.Thickness(2, 0, 0, 4)
$global:backupBtn = New-AccentButton '备份数据…' 12
$global:backupBtn.ToolTip = '把全部数据备份为 JSON 或 Markdown 文件（可指定保存路径）'
$global:importBtn = New-MiniButton '还原数据…' 12
$global:importBtn.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
$global:importBtn.VerticalAlignment = 'Center'
$global:importBtn.ToolTip = '从 JSON 或 Markdown 备份文件还原（可指定路径）'
[void]$bkRow.Children.Add($global:backupBtn)
[void]$bkRow.Children.Add($global:importBtn)
[void]$global:settingsStack.Children.Add($bkRow)
$bkNote = New-Object Windows.Controls.TextBlock
$bkNote.Text = '备份格式为通用 JSON 或 Markdown，可自由选择保存位置；还原时可选替换或合并。'
$bkNote.FontSize = 11
$bkNote.Foreground = $global:grayBrush
$bkNote.TextWrapping = 'Wrap'
$bkNote.Margin = New-Object Windows.Thickness(4, 2, 0, 6)
[void]$global:settingsStack.Children.Add($bkNote)

$sepC = New-Object Windows.Controls.Separator
$sepC.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
$sepC.Background = $global:borderBrush
$sepC.Height = 1
[void]$global:settingsStack.Children.Add($sepC)

# ---------- 设置视图：云同步（WebDAV） ----------
[void]$global:settingsStack.Children.Add((New-SectionTitle '云同步（WebDAV）'))
$mkSyncLabel = {
    param($txt)
    $l = New-Object Windows.Controls.TextBlock
    $l.Text = $txt
    $l.FontSize = 11
    $l.Foreground = $global:grayBrush
    $l.Margin = New-Object Windows.Thickness(4, 4, 0, 1)
    return $l
}
[void]$global:settingsStack.Children.Add((& $mkSyncLabel '同步地址（WebDAV 上 sync.json 的完整 URL）'))
$global:syncUrlTb = New-Object Windows.Controls.TextBox
$global:syncUrlTb.Height = 26
$global:syncUrlTb.Padding = New-Object Windows.Thickness(6, 3, 6, 3)
$global:syncUrlTb.FontSize = 11
$global:syncUrlTb.BorderBrush = $global:borderBrush
$global:syncUrlTb.Text = [string]$global:SyncUrl
$global:syncUrlTb.ToolTip = '例：https://dav.jianguoyun.com/dav/TodoSticky/sync.json（不以 .json 结尾会自动补）'
[void]$global:settingsStack.Children.Add($global:syncUrlTb)

$credRow = New-Object Windows.Controls.Grid
$credRow.Margin = New-Object Windows.Thickness(0, 2, 0, 0)
$cr0 = New-Object Windows.Controls.ColumnDefinition; $cr0.Width = $global:glStar
$cr1 = New-Object Windows.Controls.ColumnDefinition; $cr1.Width = $global:glStar
[void]$credRow.ColumnDefinitions.Add($cr0)
[void]$credRow.ColumnDefinitions.Add($cr1)
$uw = New-Object Windows.Controls.StackPanel
[void]$uw.Children.Add((& $mkSyncLabel '账号'))
$global:syncUserTb = New-Object Windows.Controls.TextBox
$global:syncUserTb.Height = 26
$global:syncUserTb.Padding = New-Object Windows.Thickness(6, 3, 6, 3)
$global:syncUserTb.FontSize = 11
$global:syncUserTb.BorderBrush = $global:borderBrush
$global:syncUserTb.Text = [string]$global:SyncUser
[void]$uw.Children.Add($global:syncUserTb)
$pw = New-Object Windows.Controls.StackPanel
$pw.Margin = New-Object Windows.Thickness(8, 0, 0, 0)
[void]$pw.Children.Add((& $mkSyncLabel '密码'))
$global:syncPassPb = New-Object Windows.Controls.PasswordBox
$global:syncPassPb.Height = 26
$global:syncPassPb.FontSize = 11
$global:syncPassPb.BorderBrush = $global:borderBrush
try { $global:syncPassPb.Password = [string]$global:SyncPass } catch { }
[void]$pw.Children.Add($global:syncPassPb)
[void]$credRow.Children.Add($uw)
[void]$credRow.Children.Add($pw); [Windows.Controls.Grid]::SetColumn($pw, 1)
[void]$global:settingsStack.Children.Add($credRow)

$global:syncAutoCb = New-Object Windows.Controls.CheckBox
$global:syncAutoCb.Content = '每 5 分钟自动同步'
$global:syncAutoCb.Foreground = $global:textBrush
$global:syncAutoCb.FontSize = 12
$global:syncAutoCb.IsChecked = [bool]$global:SyncAuto
$global:syncAutoCb.Margin = New-Object Windows.Thickness(4, 6, 0, 0)
[void]$global:settingsStack.Children.Add($global:syncAutoCb)

$syncBtnRow = New-Object Windows.Controls.StackPanel
$syncBtnRow.Orientation = 'Horizontal'
$syncBtnRow.Margin = New-Object Windows.Thickness(2, 6, 0, 2)
$global:syncNowBtn = New-AccentButton '立即同步' 12
$global:syncNowBtn.ToolTip = '拉取远端 → 按增/改/删规则合并 → 推送回远端'
$global:syncTestBtn = New-MiniButton '测试连接' 12
$global:syncTestBtn.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
$global:syncTestBtn.VerticalAlignment = 'Center'
$global:syncSaveCfgBtn = New-MiniButton '保存配置' 12
$global:syncSaveCfgBtn.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
$global:syncSaveCfgBtn.VerticalAlignment = 'Center'
[void]$syncBtnRow.Children.Add($global:syncNowBtn)
[void]$syncBtnRow.Children.Add($global:syncTestBtn)
[void]$syncBtnRow.Children.Add($global:syncSaveCfgBtn)
[void]$global:settingsStack.Children.Add($syncBtnRow)

$global:syncStatusTb = New-Object Windows.Controls.TextBlock
$initSyncMsg = $(if ($global:SyncLast) { '上次同步：' + $global:SyncLast } elseif ($global:SyncUrl) { '已配置，等待同步' } else { '未配置同步地址' })
$global:syncStatusTb.Text = $initSyncMsg
$global:syncStatusTb.FontSize = 11
$global:syncStatusTb.Foreground = $global:grayBrush
$global:syncStatusTb.TextWrapping = 'Wrap'
$global:syncStatusTb.Margin = New-Object Windows.Thickness(4, 2, 0, 4)
[void]$global:settingsStack.Children.Add($global:syncStatusTb)

$syncNote = New-Object Windows.Controls.TextBlock
$syncNote.Text = '与手机端共用同一 sync.json：新增两端互拉；修改按最后编辑时间胜出；删除记入 30 天墓碑，不会"复活"。'
$syncNote.FontSize = 11
$syncNote.Foreground = $global:grayBrush
$syncNote.TextWrapping = 'Wrap'
$syncNote.Margin = New-Object Windows.Thickness(4, 0, 0, 6)
[void]$global:settingsStack.Children.Add($syncNote)

# ---------- 列表渲染 ----------
function global:New-TaskRow($task) {
    $row = New-Object Windows.Controls.Grid
    $row.Margin = New-Object Windows.Thickness(0, 3, 0, 3)
    $c0 = New-Object Windows.Controls.ColumnDefinition; $c0.Width = $global:glAuto
    $cU = New-Object Windows.Controls.ColumnDefinition; $cU.Width = $global:glAuto
    $c1 = New-Object Windows.Controls.ColumnDefinition; $c1.Width = $global:glStar
    $c2 = New-Object Windows.Controls.ColumnDefinition; $c2.Width = $global:glAuto
    $c3 = New-Object Windows.Controls.ColumnDefinition; $c3.Width = $global:glAuto
    $c4 = New-Object Windows.Controls.ColumnDefinition; $c4.Width = $global:glAuto
    [void]$row.ColumnDefinitions.Add($c0)
    [void]$row.ColumnDefinitions.Add($cU)
    [void]$row.ColumnDefinitions.Add($c1)
    [void]$row.ColumnDefinitions.Add($c2)
    [void]$row.ColumnDefinitions.Add($c3)
    [void]$row.ColumnDefinitions.Add($c4)

    # 勾选框
    $cb = New-Object Windows.Controls.CheckBox
    $cb.IsChecked = [bool]$task.done
    $cb.VerticalAlignment = 'Top'
    $cb.Margin = New-Object Windows.Thickness(2, 3, 8, 0)
    if ($task.done) {
        $cb.IsEnabled = $false   # 已完成栏保持勾选状态
    } else {
        $cb.Tag = $task
        $cb.Add_Checked({
            param($sender, $e)
            $t = $sender.Tag
            $r = [System.Windows.MessageBox]::Show(
                ('确认完成该事项并归档到已完成吗？' + [Environment]::NewLine + [Environment]::NewLine + $t.text),
                '归档确认', 'YesNo', 'Question')
            if ($r -eq [System.Windows.MessageBoxResult]::Yes) {
                $t.done = $true
                $t.doneDate = (Get-Date -Format 'yyyy-MM-dd')
                Touch-Task $t
                Save-Data
                Render-Tasks
            } else {
                $sender.IsChecked = $false
            }
        })
    }

    # 左侧两行：第一行内容，第二行进展（待办可直接编辑）/ 完成日期
    $left = New-Object Windows.Controls.StackPanel

    $tb = New-Object Windows.Controls.TextBlock
    $tb.Text = $task.text
    $tb.TextWrapping = 'Wrap'
    if ($task.done) {
        $tb.Foreground = $global:doneBrush
        $tb.TextDecorations = [System.Windows.TextDecorations]::Strikethrough
    } else {
        $tb.Foreground = $global:textBrush
    }
    # 待办文字按紧急等级加浅色背景填充（已归档事项不再高亮）
    if (-not $task.done) {
        $uBg = Get-UrgOf $task
        $tbHost = New-Object Windows.Controls.Border
        $tbHost.Background = $global:bc.ConvertFrom($global:UrgTints[$uBg])
        $tbHost.CornerRadius = New-Object Windows.CornerRadius(3)
        $tbHost.Padding = New-Object Windows.Thickness(5, 2, 5, 2)
        $tbHost.Margin = New-Object Windows.Thickness(0, 0, 0, 1)
        $tbHost.HorizontalAlignment = 'Left'
        $tbHost.Child = $tb
        [void]$left.Children.Add($tbHost)
    } else {
        [void]$left.Children.Add($tb)
    }

    if ($task.done) {
        $donePart = '完成于 ' + $(if ($task.doneDate) { $task.doneDate } else { '—' })
        $subText = $(if ($task.progress) { $task.progress + '  ·  ' + $donePart } else { $donePart })
        $sub = New-Object Windows.Controls.TextBlock
        $sub.Text = $subText
        $sub.TextWrapping = 'Wrap'
        $sub.FontSize = 11
        $sub.Foreground = $global:doneBrush
        $sub.Margin = New-Object Windows.Thickness(0, 2, 0, 0)
        [void]$left.Children.Add($sub)
    } else {
        # 进展描述：直接在条目上点击编辑，失焦或回车即保存；行末加节点日期倒计时
        $progHost2 = New-Object Windows.Controls.Grid
        $progHost2.Margin = New-Object Windows.Thickness(0, 2, 0, 0)
        $ph0 = New-Object Windows.Controls.ColumnDefinition; $ph0.Width = $global:glStar
        $ph1 = New-Object Windows.Controls.ColumnDefinition; $ph1.Width = $global:glAuto
        [void]$progHost2.ColumnDefinitions.Add($ph0)
        [void]$progHost2.ColumnDefinitions.Add($ph1)

        $progEdit = New-Object Windows.Controls.TextBox
        $progEdit.Text = [string]$task.progress
        $progEdit.FontSize = 11
        $progEdit.Background = [Windows.Media.Brushes]::Transparent
        $progEdit.BorderThickness = New-Object Windows.Thickness(0)
        $progEdit.Foreground = $global:grayBrush
        $progEdit.Padding = New-Object Windows.Thickness(0)
        $progEdit.TextWrapping = 'Wrap'
        $progEdit.ToolTip = '进展描述：点击编辑，失焦或回车保存'

        $progPh = New-Object Windows.Controls.TextBlock
        $progPh.Text = '进展描述（点击编辑）'
        $progPh.FontSize = 11
        $progPh.Foreground = $global:doneBrush
        $progPh.IsHitTestVisible = $false
        $progPh.VerticalAlignment = 'Center'
        $progPh.Visibility = $(if ([string]$task.progress) { 'Collapsed' } else { 'Visible' })

        $progEdit.Add_TextChanged({ param($s, $e)
            if ([string]::IsNullOrEmpty($s.Text)) { $progPh.Visibility = 'Visible' } else { $progPh.Visibility = 'Collapsed' }
        }.GetNewClosure())
        $progEdit.Add_LostFocus({ param($s, $e)
            $v = $s.Text.Trim()
            if ($v -ne [string]$task.progress) { $task.progress = $v; Touch-Task $task; Save-Data }
        }.GetNewClosure())
        $progEdit.Add_KeyDown({ param($s, $e)
            if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
                $v = $s.Text.Trim()
                if ($v -ne [string]$task.progress) { $task.progress = $v; Touch-Task $task; Save-Data }
                try { [void]$s.MoveFocus([System.Windows.Input.FocusNavigationDirection]::Next) } catch { }
                $e.Handled = $true
            }
        }.GetNewClosure())

        [Windows.Controls.Grid]::SetColumn($progEdit, 0)
        [Windows.Controls.Grid]::SetColumn($progPh, 0)
        [void]$progHost2.Children.Add($progEdit)
        [void]$progHost2.Children.Add($progPh)

        # 天数倒计时：节点日期 - 当天（逾期红色 / 今天或明天橙色 / 其余灰色）
        if ($task.due) {
            $cd = New-Object Windows.Controls.TextBlock
            $cd.FontSize = 11
            $cd.VerticalAlignment = 'Center'
            $cd.HorizontalAlignment = 'Right'
            $cd.Margin = New-Object Windows.Thickness(8, 0, 2, 0)
            try {
                $dueD = [datetime]::ParseExact([string]$task.due, 'yyyy-MM-dd', $null).Date
                $days = [int]($dueD - (Get-Date).Date).TotalDays
                if ($days -lt 0) {
                    $cd.Text = ('逾期 ' + (-$days) + ' 天')
                    $cd.Foreground = $global:bc.ConvertFrom('#E53935')
                    $cd.FontWeight = [System.Windows.FontWeights]::Bold
                } elseif ($days -eq 0) {
                    $cd.Text = '今天截止'
                    $cd.Foreground = $global:bc.ConvertFrom('#F2622E')
                    $cd.FontWeight = [System.Windows.FontWeights]::Bold
                } elseif ($days -eq 1) {
                    $cd.Text = '明天截止'
                    $cd.Foreground = $global:bc.ConvertFrom('#F2622E')
                } else {
                    $cd.Text = ('剩 ' + $days + ' 天')
                    $cd.Foreground = $global:grayBrush
                }
                $cd.ToolTip = ('节点日期：' + $task.due)
                [Windows.Controls.Grid]::SetColumn($cd, 1)
                [void]$progHost2.Children.Add($cd)
            } catch { }
        }
        [void]$left.Children.Add($progHost2)
    }

    # 右侧：节点日期
    $due = New-Object Windows.Controls.TextBlock
    $due.Text = $(if ($task.due) { $task.due } else { '' })
    $due.FontSize = 11
    $due.HorizontalAlignment = 'Right'
    $due.VerticalAlignment = 'Top'
    $due.Margin = New-Object Windows.Thickness(8, 2, 4, 0)
    $due.Foreground = $(if ($task.done) { $global:doneBrush } else { $global:dueBrush })

    # 编辑按钮（待办归档前可编辑：内容/日期/分类/进展）
    if (-not $task.done) {
        $edit = New-Object Windows.Controls.Button
        $edit.Content = '✎'
        $edit.Template = $global:flatTpl
        $edit.Background = [Windows.Media.Brushes]::Transparent
        $edit.BorderThickness = New-Object Windows.Thickness(0)
        $edit.Foreground = $global:grayBrush
        $edit.Width = 20
        $edit.Height = 20
        $edit.FontSize = 11
        $edit.VerticalAlignment = 'Top'
        $edit.Cursor = [Windows.Input.Cursors]::Hand
        $edit.ToolTip = '编辑该待办（内容 / 节点日期 / 分类 / 紧急等级 / 进展描述）'
        $edit.Add_Click({ Show-EditTaskDialog $task }.GetNewClosure())
        [Windows.Controls.Grid]::SetColumn($edit, 4)
        [void]$row.Children.Add($edit)
    }

    # 删除按钮（悬停显示）
    $del = New-Object Windows.Controls.Button
    $del.Content = '✕'
    $del.Template = $global:flatTpl
    $del.Background = [Windows.Media.Brushes]::Transparent
    $del.BorderThickness = New-Object Windows.Thickness(0)
    $del.Foreground = $global:delBrush
    $del.Width = 20
    $del.Height = 20
    $del.FontSize = 11
    $del.VerticalAlignment = 'Top'
    $del.Cursor = [Windows.Input.Cursors]::Hand
    $del.Visibility = 'Hidden'
    $row.Add_MouseEnter({ $del.Visibility = 'Visible' }.GetNewClosure())
    $row.Add_MouseLeave({ $del.Visibility = 'Hidden' }.GetNewClosure())
    $del.Add_Click({ Add-Tombstone ([string]$task.id); [void]$global:Tasks.Remove($task); Save-Data; Render-Tasks }.GetNewClosure())

    # 紧急等级徽标（醒目颜色圆点 + 数字）
    $badge = New-UrgBadge $task

    [Windows.Controls.Grid]::SetColumn($cb, 0)
    [Windows.Controls.Grid]::SetColumn($badge, 1)
    [Windows.Controls.Grid]::SetColumn($left, 2)
    [Windows.Controls.Grid]::SetColumn($due, 3)
    [Windows.Controls.Grid]::SetColumn($del, 5)
    [void]$row.Children.Add($cb)
    [void]$row.Children.Add($badge)
    [void]$row.Children.Add($left)
    [void]$row.Children.Add($due)
    [void]$row.Children.Add($del)
    return $row
}

# 分类分组标题行：收缩箭头 ▼/▶ + 编号 + 分类名（待办视图另有 ✎ 重命名 / ＋新建）
# 待办视图收缩存 $global:CollapsedCats；已完视图收缩存 $global:CollapsedDoneCats
# 已完视图分类收缩时，标题行加深蓝填充
function global:New-CatHeader([string]$cat, [int]$idx, [bool]$withNew) {
    $h = New-Object Windows.Controls.Grid
    $h.Margin = New-Object Windows.Thickness(0, 8, 0, 2)
    $hc0 = New-Object Windows.Controls.ColumnDefinition; $hc0.Width = $global:glAuto
    $hc1 = New-Object Windows.Controls.ColumnDefinition; $hc1.Width = $global:glAuto
    $hc2 = New-Object Windows.Controls.ColumnDefinition; $hc2.Width = $global:glAuto
    $hc3 = New-Object Windows.Controls.ColumnDefinition; $hc3.Width = $global:glAuto
    $hc4 = New-Object Windows.Controls.ColumnDefinition; $hc4.Width = $global:glStar
    $hc5 = New-Object Windows.Controls.ColumnDefinition; $hc5.Width = $global:glAuto
    foreach ($cd in @($hc0, $hc1, $hc2, $hc3, $hc4, $hc5)) { [void]$h.ColumnDefinitions.Add($cd) }

    $map = $(if ($withNew) { $global:CollapsedCats } else { $global:CollapsedDoneCats })
    $collapsed = [bool]$map[$cat]
    # 已完视图分类收缩时：标题行加深蓝填充，文字转浅色
    $fillBar = ($collapsed -and (-not $withNew))
    $fg = $(if ($fillBar) { $global:doneCollapseText } else { $global:accentBrush })

    # 收缩/展开箭头：▼ 展开 / ▶ 收缩（待办、已完视图都有）
    $tog = New-Object Windows.Controls.Button
    $tog.Content = $(if ($collapsed) { '▶' } else { '▼' })
    $tog.Template = $global:flatTpl
    $tog.Background = [Windows.Media.Brushes]::Transparent
    $tog.BorderThickness = New-Object Windows.Thickness(0)
    $tog.Foreground = $fg
    $tog.FontSize = 9
    $tog.Padding = New-Object Windows.Thickness(3, 1, 3, 1)
    $tog.Cursor = [Windows.Input.Cursors]::Hand
    $tog.VerticalAlignment = 'Center'
    $tog.ToolTip = $(if ($collapsed) { '展开该分类' } else { '收缩该分类' })
    $tog.Add_Click({
        if ([bool]$map[$cat]) { $map.Remove($cat) } else { $map[$cat] = $true }
        Save-Data
        Render-Tasks
    }.GetNewClosure())
    [void]$h.Children.Add($tog); [Windows.Controls.Grid]::SetColumn($tog, 0)

    $num = New-Object Windows.Controls.TextBlock
    $num.Text = "$idx"
    $num.FontSize = 12
    $num.FontWeight = [System.Windows.FontWeights]::Bold
    $num.Foreground = $fg
    $num.VerticalAlignment = 'Center'
    $num.Margin = New-Object Windows.Thickness(2, 0, 6, 0)

    $name = New-Object Windows.Controls.TextBlock
    $name.Text = $cat
    $name.FontSize = 13
    $name.FontWeight = [System.Windows.FontWeights]::Bold
    $name.Foreground = $fg
    $name.VerticalAlignment = 'Center'
    $name.Cursor = [Windows.Input.Cursors]::Hand
    $name.ToolTip = '点击收缩/展开该分类'
    $name.Add_MouseLeftButtonUp({
        if ([bool]$map[$cat]) { $map.Remove($cat) } else { $map[$cat] = $true }
        Save-Data
        Render-Tasks
    }.GetNewClosure())

    [void]$h.Children.Add($num);  [Windows.Controls.Grid]::SetColumn($num, 1)
    [void]$h.Children.Add($name); [Windows.Controls.Grid]::SetColumn($name, 2)

    if ($collapsed) {
        # 收缩时显示该分类事项数量（待办视图数待办，已完视图数已完）
        if ($withNew) { $cnt = @($global:Tasks | Where-Object { (-not $_.done) -and ([string]$_.cat -eq $cat) }).Count }
        else          { $cnt = @($global:Tasks | Where-Object { $_.done       -and ([string]$_.cat -eq $cat) }).Count }
        $cntTb = New-Object Windows.Controls.TextBlock
        $cntTb.Text = "（$cnt 项）"
        $cntTb.FontSize = 12
        $cntTb.Foreground = $(if ($fillBar) { [Windows.Media.Brushes]::White } else { $global:grayBrush })
        $cntTb.VerticalAlignment = 'Center'
        $cntTb.Margin = New-Object Windows.Thickness(6, 0, 0, 0)
        [void]$h.Children.Add($cntTb); [Windows.Controls.Grid]::SetColumn($cntTb, 3)
    }

    if ($withNew) {
        $ren = New-MiniButton '✎' 12
        $ren.ToolTip = '重命名分类'
        $ren.Margin = New-Object Windows.Thickness(6, 0, 0, 0)
        $ren.VerticalAlignment = 'Center'
        $ren.Add_Click({
            $old = $cat
            $new = Show-InputDialog '重命名分类' ('把分类"' + $old + '"重命名为：') $old
            if ([string]::IsNullOrEmpty($new) -or $new -eq $old) { return }
            if (-not $global:Cats.Contains($new)) {
                $i = $global:Cats.IndexOf($old)
                if ($i -ge 0) { $global:Cats[$i] = $new } else { [void]$global:Cats.Add($new) }
            }
            $global:Cats.Remove($old) | Out-Null
            foreach ($t in $global:Tasks) { if ([string]$t.cat -eq $old) { $t.cat = $new; Touch-Task $t } }
            if ([bool]$global:CollapsedCats[$old]) { $global:CollapsedCats.Remove($old); $global:CollapsedCats[$new] = $true }
            if ([bool]$global:CollapsedDoneCats[$old]) { $global:CollapsedDoneCats.Remove($old); $global:CollapsedDoneCats[$new] = $true }
            Save-Data
            Render-Tasks
        }.GetNewClosure())
        [void]$h.Children.Add($ren); [Windows.Controls.Grid]::SetColumn($ren, 4)

        $nb = New-AccentButton '＋新建' 12
        $nb.ToolTip = '在"' + $cat + '"分类下新建待办'
        $nb.Add_Click({ Show-NewTaskDialog $cat }.GetNewClosure())
        [void]$h.Children.Add($nb); [Windows.Controls.Grid]::SetColumn($nb, 5)
    }

    if ($fillBar) {
        # 已完分类收缩：整条标题行加深蓝圆角填充
        $bd = New-Object Windows.Controls.Border
        $bd.Background = $global:doneCollapseBrush
        $bd.CornerRadius = New-Object Windows.CornerRadius(5)
        $bd.Padding = New-Object Windows.Thickness(8, 4, 8, 4)
        $bd.Margin = New-Object Windows.Thickness(0, 8, 0, 2)
        $h.Margin = New-Object Windows.Thickness(0)
        $bd.Child = $h
        return $bd
    }
    return $h
}

# 排序按钮高亮当前模式
function global:Update-SortBar {
    foreach ($k in @('none', 'due', 'urg')) {
        $b = $global:SortBtns[$k]
        if ($k -eq $global:SortMode) {
            $b.Foreground = $global:accentBrush
            $b.FontWeight = [System.Windows.FontWeights]::Bold
        } else {
            $b.Foreground = $global:grayBrush
            $b.FontWeight = [System.Windows.FontWeights]::Normal
        }
    }
}

# 按当前排序模式对一组待办排序（组内排序，分类分组不变）
# due：节点日期升序，无日期排最后；urg：等级降序（5 最紧急在前）
function global:Sort-TaskList($items) {
    if ($global:SortMode -eq 'due') {
        return @($items | Sort-Object -Property @{ Expression = { if ($_.due) { [datetime]$_.due } else { [datetime]::MaxValue } } }, @{ Expression = { $_.text } })
    }
    if ($global:SortMode -eq 'urg') {
        return @($items | Sort-Object -Property @{ Expression = { -[int](Get-UrgOf $_) } }, @{ Expression = { if ($_.due) { [datetime]$_.due } else { [datetime]::MaxValue } } })
    }
    return @($items)
}

function global:Render-Tasks {
    $global:todoStack.Children.Clear()
    $global:doneListPanel.Children.Clear()

    # ---- 待办视图：按分类分组（组内按当前排序模式） ----
    $pending = 0
    $doneCount = 0
    $idx = 0
    foreach ($cat in $global:Cats) {
        $items = Sort-TaskList @($global:Tasks | Where-Object { (-not $_.done) -and ([string]$_.cat -eq $cat) })
        if ($items.Count -eq 0) { continue }
        $idx++
        $pending += $items.Count
        [void]$global:todoStack.Children.Add((New-CatHeader $cat $idx $true))
        # 任务行包一层面板：分类收缩时整组隐藏
        $body = New-Object Windows.Controls.StackPanel
        if ([bool]$global:CollapsedCats[$cat]) { $body.Visibility = 'Collapsed' }
        foreach ($task in $items) {
            [void]$body.Children.Add((New-TaskRow $task))
        }
        [void]$global:todoStack.Children.Add($body)
    }
    if ($pending -eq 0) {
        $empty = New-Object Windows.Controls.TextBlock
        $empty.Text = '暂无待办，点击分类右侧的"＋新建"添加事项'
        $empty.Foreground = $global:grayBrush
        $empty.FontSize = 12
        $empty.HorizontalAlignment = 'Center'
        $empty.Margin = New-Object Windows.Thickness(0, 14, 0, 4)
        [void]$global:todoStack.Children.Add($empty)
    }

    # ---- 已完视图：按分类分组（可收缩，收缩后标题行深蓝填充） ----
    $didx = 0
    foreach ($cat in $global:Cats) {
        $items = @($global:Tasks | Where-Object { $_.done -and ([string]$_.cat -eq $cat) })
        if ($items.Count -eq 0) { continue }
        $didx++
        $doneCount += $items.Count
        [void]$global:doneListPanel.Children.Add((New-CatHeader $cat $didx $false))
        # 任务行包一层面板：分类收缩时整组隐藏
        $dbody = New-Object Windows.Controls.StackPanel
        if ([bool]$global:CollapsedDoneCats[$cat]) { $dbody.Visibility = 'Collapsed' }
        foreach ($task in $items) {
            [void]$dbody.Children.Add((New-TaskRow $task))
        }
        [void]$global:doneListPanel.Children.Add($dbody)
    }
    if ($doneCount -eq 0) {
        $empty = New-Object Windows.Controls.TextBlock
        $empty.Text = '暂无已完成事项'
        $empty.Foreground = $global:grayBrush
        $empty.FontSize = 12
        $empty.HorizontalAlignment = 'Center'
        $empty.Margin = New-Object Windows.Thickness(0, 14, 0, 4)
        [void]$global:doneListPanel.Children.Add($empty)
    }
    $global:doneCountText.Text = "已完成 $doneCount 项"
    $global:clearBtn.Visibility = $(if ($doneCount -gt 0) { 'Visible' } else { 'Collapsed' })

    # ---- 侧栏计数 ----
    Update-SideLabels
}

# ---------- 侧栏状态 ----------
function global:Update-SideLabels {
    $p = @($global:Tasks | Where-Object { -not $_.done }).Count
    $d = @($global:Tasks | Where-Object { $_.done }).Count
    if (-not $global:sideCollapsed) {
        $global:sideTodoBtn.Content = "待办事项 ($p)"
        $global:sideDoneBtn.Content = "已完事项 ($d)"
    }
}

function global:Update-SideSel {
    $v = $global:View
    $items = @(
        @($global:sideTodoBtn, 'todo'),
        @($global:sideDoneBtn, 'done'),
        @($global:sideSetBtn,  'settings')
    )
    foreach ($pair in $items) {
        $b = $pair[0]
        if ($pair[1] -eq $v) {
            $b.Background = $global:sideSelBrush
            $b.Foreground = $global:accentBrush
            $b.FontWeight = [System.Windows.FontWeights]::Bold
        } else {
            $b.Background = [Windows.Media.Brushes]::Transparent
            $b.Foreground = $global:textBrush
            $b.FontWeight = [System.Windows.FontWeights]::Normal
        }
    }
    $global:subStack.Visibility = $(if ($v -eq 'settings' -and $global:setExpanded -and -not $global:sideCollapsed) { 'Visible' } else { 'Collapsed' })
}

function global:Show-View([string]$v) {
    $global:View = $v
    $global:sortBar.Visibility       = $(if ($v -eq 'todo')     { 'Visible' } else { 'Collapsed' })
    $global:todoStack.Visibility     = $(if ($v -eq 'todo')     { 'Visible' } else { 'Collapsed' })
    $global:doneStack.Visibility     = $(if ($v -eq 'done')     { 'Visible' } else { 'Collapsed' })
    $global:settingsStack.Visibility = $(if ($v -eq 'settings') { 'Visible' } else { 'Collapsed' })
    if ($v -eq 'settings') {
        Update-SwatchHighlight
        $global:autoCb.IsChecked = Test-Autostart
    }
    Update-SideSel
}

function global:Apply-SideState {
    if ($global:sideCollapsed) {
        $global:sideBorder.MinWidth = 40
        $global:sideToggle.Content = ([char]0x00BB)   # »
        $global:sideTodoBtn.Content = ([char]0x25A1)  # □
        $global:sideDoneBtn.Content = ([char]0x2713)  # ✓
        $global:sideSetBtn.Content  = ([char]0x2699)  # ⚙
        foreach ($b in @($global:sideTodoBtn, $global:sideDoneBtn, $global:sideSetBtn)) {
            $b.HorizontalContentAlignment = 'Center'
            $b.FontSize = 15
        }
        $global:subStack.Visibility = 'Collapsed'
    } else {
        $global:sideBorder.MinWidth = 92
        $global:sideToggle.Content = ([char]0x00AB)   # «
        $global:sideSetBtn.Content = '设置'
        foreach ($b in @($global:sideTodoBtn, $global:sideDoneBtn, $global:sideSetBtn)) {
            $b.HorizontalContentAlignment = 'Left'
            $b.FontSize = 13
        }
        Update-SideLabels
    }
    Update-SideSel
    Save-Data
}

# ---------- 对话框中的紧急等级下拉选择器（带颜色圆点预览） ----------
function global:New-UrgCombo([int]$cur) {
    if ($cur -lt 1 -or $cur -gt 5) { $cur = 3 }
    $cmb = New-Object Windows.Controls.ComboBox
    $cmb.Height = 28
    $cmb.Width = 150
    $cmb.BorderBrush = $global:borderBrush
    $cmb.HorizontalAlignment = 'Left'
    for ($u = 1; $u -le 5; $u++) {
        $item = New-Object Windows.Controls.ComboBoxItem
        $rowU = New-Object Windows.Controls.StackPanel
        $rowU.Orientation = 'Horizontal'
        $dot = New-Object Windows.Controls.Border
        $dot.Background = $global:bc.ConvertFrom($global:UrgFills[$u])
        $dot.CornerRadius = New-Object Windows.CornerRadius(7)
        $dot.Width = 13
        $dot.Height = 13
        $dot.Margin = New-Object Windows.Thickness(0, 0, 7, 0)
        $dot.VerticalAlignment = 'Center'
        $pU = New-Object Windows.Shapes.Path
        $pU.Data = [Windows.Media.Geometry]::Parse((Get-UrgIconGeometry $u))
        $pU.Fill = [Windows.Media.Brushes]::White
        $pU.Stretch = [System.Windows.Media.Stretch]::Uniform
        $pU.Margin = New-Object Windows.Thickness(2.5)
        $dot.Child = $pU
        $txtU = New-Object Windows.Controls.TextBlock
        $txtU.Text = $global:UrgItems[$u - 1]
        $txtU.VerticalAlignment = 'Center'
        [void]$rowU.Children.Add($dot)
        [void]$rowU.Children.Add($txtU)
        $item.Content = $rowU
        $item.Tag = $u
        [void]$cmb.Items.Add($item)
    }
    $cmb.SelectedIndex = $cur - 1
    return $cmb
}

function global:Get-UrgFromCombo($cmb) {
    $sel = $cmb.SelectedItem
    if ($null -ne $sel -and $null -ne $sel.Tag) { return [int]$sel.Tag }
    return 3
}

# ---------- 弹出对话框：新建待办 ----------
function global:Show-NewTaskDialog([string]$preCat) {
    $w = New-Object Windows.Window
    $w.WindowStyle = 'SingleBorderWindow'
    $w.ResizeMode = 'NoResize'
    $w.ShowInTaskbar = $false
    $w.Title = '新建待办'
    $w.Width = 330
    $w.Height = 306
    $w.WindowStartupLocation = 'CenterOwner'
    $w.Owner = $global:Window
    $w.Background = $global:bgBrush
    $w.FontFamily = $global:Window.FontFamily
    $w.FontSize = 13

    $sp = New-Object Windows.Controls.StackPanel
    $sp.Margin = New-Object Windows.Thickness(14, 12, 14, 12)

    $mkLabel = {
        param($txt)
        $l = New-Object Windows.Controls.TextBlock
        $l.Text = $txt
        $l.FontSize = 12
        $l.Foreground = $global:grayBrush
        $l.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
        return $l
    }

    [void]$sp.Children.Add((& $mkLabel '事项内容'))
    $tbContent = New-Object Windows.Controls.TextBox
    $tbContent.Height = 30
    $tbContent.Padding = New-Object Windows.Thickness(6, 4, 6, 4)
    $tbContent.BorderBrush = $global:borderBrush
    [void]$sp.Children.Add($tbContent)

    $row1 = New-Object Windows.Controls.Grid
    $rc0 = New-Object Windows.Controls.ColumnDefinition; $rc0.Width = $global:glAuto
    $rc1 = New-Object Windows.Controls.ColumnDefinition; $rc1.Width = $global:glStar
    [void]$row1.ColumnDefinitions.Add($rc0)
    [void]$row1.ColumnDefinitions.Add($rc1)
    $lblDue = & $mkLabel '节点日期'
    $lblDue.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
    $dp = New-Object Windows.Controls.DatePicker
    $dp.Height = 28
    $dp.Width = 130
    $dp.FontSize = 12
    $dp.BorderBrush = $global:borderBrush
    $dp.HorizontalAlignment = 'Left'
    $lblCat = & $mkLabel '分类（可直接输入新分类名）'
    $lblCat.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
    $catCombo = New-Object Windows.Controls.ComboBox
    $catCombo.Height = 28
    $catCombo.IsEditable = $true
    $catCombo.BorderBrush = $global:borderBrush
    foreach ($c in $global:Cats) { [void]$catCombo.Items.Add($c) }
    if ($preCat) { $catCombo.Text = $preCat } else { $catCombo.Text = '未分类' }
    $catWrap = New-Object Windows.Controls.StackPanel
    [void]$catWrap.Children.Add($lblCat)
    [void]$catWrap.Children.Add($catCombo)
    $dueWrap = New-Object Windows.Controls.StackPanel
    [void]$dueWrap.Children.Add($lblDue)
    [void]$dueWrap.Children.Add($dp)
    [void]$row1.Children.Add($dueWrap)
    [void]$row1.Children.Add($catWrap); [Windows.Controls.Grid]::SetColumn($catWrap, 1)
    [void]$sp.Children.Add($row1)

    $lblUrg = & $mkLabel '紧急等级（1 较低 ~ 5 最紧急，颜色区分）'
    $urgCombo = New-UrgCombo 3
    $urgWrap = New-Object Windows.Controls.StackPanel
    [void]$urgWrap.Children.Add($lblUrg)
    [void]$urgWrap.Children.Add($urgCombo)
    [void]$sp.Children.Add($urgWrap)

    $btnRow = New-Object Windows.Controls.StackPanel
    $btnRow.Orientation = 'Horizontal'
    $btnRow.HorizontalAlignment = 'Right'
    $btnRow.Margin = New-Object Windows.Thickness(0, 14, 0, 0)
    $btnSave = New-Object Windows.Controls.Button
    $btnSave.Content = '保存'
    $btnSave.Template = $global:accentTpl
    $btnSave.Background = $global:accentBrush
    $btnSave.Foreground = [Windows.Media.Brushes]::White
    $btnSave.BorderThickness = New-Object Windows.Thickness(0)
    $btnSave.Padding = New-Object Windows.Thickness(16, 5, 16, 5)
    $btnSave.Cursor = [Windows.Input.Cursors]::Hand
    $btnCancel = New-MiniButton '取消' 13
    $btnCancel.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
    [void]$btnRow.Children.Add($btnSave)
    [void]$btnRow.Children.Add($btnCancel)
    [void]$sp.Children.Add($btnRow)

    $w.Content = $sp

    $addTask = {
        $txt = $tbContent.Text.Trim()
        if ([string]::IsNullOrEmpty($txt)) { [void]$tbContent.Focus(); return }
        $cat = [string]$catCombo.Text
        if ([string]::IsNullOrWhiteSpace($cat)) { $cat = '未分类' } else { $cat = $cat.Trim() }
        if (-not $global:Cats.Contains($cat)) { [void]$global:Cats.Add($cat) }
        $due = ''
        if ($null -ne $dp.SelectedDate) { $due = $dp.SelectedDate.ToString('yyyy-MM-dd') }
        [void]$global:Tasks.Add([pscustomobject]@{
            text = $txt; done = $false
            due = $due; progress = ''; doneDate = ''; cat = $cat; urg = Get-UrgFromCombo $urgCombo
            id = [guid]::NewGuid().ToString('N'); updatedAt = (Now-Utc)
        })
        Save-Data
        Render-Tasks
        $w.Close()
    }.GetNewClosure()

    $btnSave.Add_Click({ & $addTask }.GetNewClosure())
    $btnCancel.Add_Click({ $w.Close() }.GetNewClosure())
    $tbContent.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) { & $addTask; $e.Handled = $true }
    }.GetNewClosure())

    $w.Add_ContentRendered({ [void]$tbContent.Focus() }.GetNewClosure())
    [void]$w.ShowDialog()
}

# ---------- 弹出对话框：编辑已有待办（归档前可编辑） ----------
function global:Show-EditTaskDialog($task) {
    $w = New-Object Windows.Window
    $w.WindowStyle = 'SingleBorderWindow'
    $w.ResizeMode = 'NoResize'
    $w.ShowInTaskbar = $false
    $w.Title = '编辑待办'
    $w.Width = 330
    $w.Height = 376
    $w.WindowStartupLocation = 'CenterOwner'
    $w.Owner = $global:Window
    $w.Background = $global:bgBrush
    $w.FontFamily = $global:Window.FontFamily
    $w.FontSize = 13

    $sp = New-Object Windows.Controls.StackPanel
    $sp.Margin = New-Object Windows.Thickness(14, 12, 14, 12)

    $mkLabel = {
        param($txt)
        $l = New-Object Windows.Controls.TextBlock
        $l.Text = $txt
        $l.FontSize = 12
        $l.Foreground = $global:grayBrush
        $l.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
        return $l
    }

    [void]$sp.Children.Add((& $mkLabel '事项内容'))
    $tbContent = New-Object Windows.Controls.TextBox
    $tbContent.Height = 30
    $tbContent.Padding = New-Object Windows.Thickness(6, 4, 6, 4)
    $tbContent.BorderBrush = $global:borderBrush
    $tbContent.Text = [string]$task.text
    [void]$sp.Children.Add($tbContent)

    $row1 = New-Object Windows.Controls.Grid
    $rc0 = New-Object Windows.Controls.ColumnDefinition; $rc0.Width = $global:glAuto
    $rc1 = New-Object Windows.Controls.ColumnDefinition; $rc1.Width = $global:glStar
    [void]$row1.ColumnDefinitions.Add($rc0)
    [void]$row1.ColumnDefinitions.Add($rc1)
    $lblDue = & $mkLabel '节点日期'
    $lblDue.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
    $dp = New-Object Windows.Controls.DatePicker
    $dp.Height = 28
    $dp.Width = 130
    $dp.FontSize = 12
    $dp.BorderBrush = $global:borderBrush
    $dp.HorizontalAlignment = 'Left'
    if ($task.due) { try { $dp.SelectedDate = [datetime]$task.due } catch { } }
    $lblCat = & $mkLabel '分类（可直接输入新分类名）'
    $lblCat.Margin = New-Object Windows.Thickness(0, 6, 0, 2)
    $catCombo = New-Object Windows.Controls.ComboBox
    $catCombo.Height = 28
    $catCombo.IsEditable = $true
    $catCombo.BorderBrush = $global:borderBrush
    foreach ($c in $global:Cats) { [void]$catCombo.Items.Add($c) }
    $catCombo.Text = [string]$task.cat
    $catWrap = New-Object Windows.Controls.StackPanel
    [void]$catWrap.Children.Add($lblCat)
    [void]$catWrap.Children.Add($catCombo)
    $dueWrap = New-Object Windows.Controls.StackPanel
    [void]$dueWrap.Children.Add($lblDue)
    [void]$dueWrap.Children.Add($dp)
    [void]$row1.Children.Add($dueWrap)
    [void]$row1.Children.Add($catWrap); [Windows.Controls.Grid]::SetColumn($catWrap, 1)
    [void]$sp.Children.Add($row1)

    $lblUrg = & $mkLabel '紧急等级（1 较低 ~ 5 最紧急，颜色区分）'
    $urgCombo = New-UrgCombo (Get-UrgOf $task)
    $urgWrap = New-Object Windows.Controls.StackPanel
    [void]$urgWrap.Children.Add($lblUrg)
    [void]$urgWrap.Children.Add($urgCombo)
    [void]$sp.Children.Add($urgWrap)

    [void]$sp.Children.Add((& $mkLabel '进展描述'))
    $tbProg = New-Object Windows.Controls.TextBox
    $tbProg.Height = 28
    $tbProg.Padding = New-Object Windows.Thickness(6, 3, 6, 3)
    $tbProg.BorderBrush = $global:borderBrush
    $tbProg.Text = [string]$task.progress
    [void]$sp.Children.Add($tbProg)

    $btnRow = New-Object Windows.Controls.StackPanel
    $btnRow.Orientation = 'Horizontal'
    $btnRow.HorizontalAlignment = 'Right'
    $btnRow.Margin = New-Object Windows.Thickness(0, 14, 0, 0)
    $btnSave = New-Object Windows.Controls.Button
    $btnSave.Content = '保存'
    $btnSave.Template = $global:accentTpl
    $btnSave.Background = $global:accentBrush
    $btnSave.Foreground = [Windows.Media.Brushes]::White
    $btnSave.BorderThickness = New-Object Windows.Thickness(0)
    $btnSave.Padding = New-Object Windows.Thickness(16, 5, 16, 5)
    $btnSave.Cursor = [Windows.Input.Cursors]::Hand
    $btnCancel = New-MiniButton '取消' 13
    $btnCancel.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
    [void]$btnRow.Children.Add($btnSave)
    [void]$btnRow.Children.Add($btnCancel)
    [void]$sp.Children.Add($btnRow)

    $w.Content = $sp

    $apply = {
        $txt = $tbContent.Text.Trim()
        if ([string]::IsNullOrEmpty($txt)) { [void]$tbContent.Focus(); return $false }
        $cat = [string]$catCombo.Text
        if ([string]::IsNullOrWhiteSpace($cat)) { $cat = '未分类' } else { $cat = $cat.Trim() }
        if ($cat -ne [string]$task.cat -and -not $global:Cats.Contains($cat)) { [void]$global:Cats.Add($cat) }
        $task.text = $txt
        $task.cat = $cat
        $task.due = $(if ($null -ne $dp.SelectedDate) { $dp.SelectedDate.ToString('yyyy-MM-dd') } else { '' })
        $task.progress = $tbProg.Text.Trim()
        $task.urg = Get-UrgFromCombo $urgCombo
        Touch-Task $task
        Save-Data
        Render-Tasks
        return $true
    }.GetNewClosure()

    $btnSave.Add_Click({
        if (& $apply) { $w.Close() }
    }.GetNewClosure())
    $btnCancel.Add_Click({ $w.Close() }.GetNewClosure())
    $tbContent.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
            if (& $apply) { $w.Close() }
            $e.Handled = $true
        }
    }.GetNewClosure())

    $w.Add_ContentRendered({ $tbContent.SelectAll(); [void]$tbContent.Focus() }.GetNewClosure())
    [void]$w.ShowDialog()
}

# ---------- 弹出对话框：输入文本（分类重命名用） ----------
function global:Show-InputDialog([string]$title, [string]$label, [string]$default) {
    $global:dlgResult = $null
    $w = New-Object Windows.Window
    $w.WindowStyle = 'SingleBorderWindow'
    $w.ResizeMode = 'NoResize'
    $w.ShowInTaskbar = $false
    $w.Title = $title
    $w.Width = 300
    $w.Height = 150
    $w.WindowStartupLocation = 'CenterOwner'
    $w.Owner = $global:Window
    $w.Background = $global:bgBrush
    $w.FontFamily = $global:Window.FontFamily
    $w.FontSize = 13

    $sp = New-Object Windows.Controls.StackPanel
    $sp.Margin = New-Object Windows.Thickness(14, 12, 14, 12)
    $lbl = New-Object Windows.Controls.TextBlock
    $lbl.Text = $label
    $lbl.FontSize = 12
    $lbl.Foreground = $global:grayBrush
    $lbl.Margin = New-Object Windows.Thickness(0, 0, 0, 6)
    $tb = New-Object Windows.Controls.TextBox
    $tb.Height = 30
    $tb.Padding = New-Object Windows.Thickness(6, 4, 6, 4)
    $tb.Text = $default
    $tb.BorderBrush = $global:borderBrush
    [void]$sp.Children.Add($lbl)
    [void]$sp.Children.Add($tb)

    $btnRow = New-Object Windows.Controls.StackPanel
    $btnRow.Orientation = 'Horizontal'
    $btnRow.HorizontalAlignment = 'Right'
    $btnRow.Margin = New-Object Windows.Thickness(0, 14, 0, 0)
    $btnOk = New-Object Windows.Controls.Button
    $btnOk.Content = '确定'
    $btnOk.Template = $global:accentTpl
    $btnOk.Background = $global:accentBrush
    $btnOk.Foreground = [Windows.Media.Brushes]::White
    $btnOk.BorderThickness = New-Object Windows.Thickness(0)
    $btnOk.Padding = New-Object Windows.Thickness(16, 5, 16, 5)
    $btnOk.Cursor = [Windows.Input.Cursors]::Hand
    $btnCancel = New-MiniButton '取消' 13
    $btnCancel.Margin = New-Object Windows.Thickness(10, 0, 0, 0)
    [void]$btnRow.Children.Add($btnOk)
    [void]$btnRow.Children.Add($btnCancel)
    [void]$sp.Children.Add($btnRow)
    $w.Content = $sp

    $btnOk.Add_Click({
        $v = $tb.Text.Trim()
        if ([string]::IsNullOrEmpty($v)) { [void]$tb.Focus(); return }
        $global:dlgResult = $v
        $w.Close()
    }.GetNewClosure())
    $btnCancel.Add_Click({ $w.Close() }.GetNewClosure())
    $tb.Add_KeyDown({
        param($s, $e)
        if ($e.Key -eq [System.Windows.Input.Key]::Enter) {
            $v = $tb.Text.Trim()
            if ([string]::IsNullOrEmpty($v)) { return }
            $global:dlgResult = $v
            $w.Close()
            $e.Handled = $true
        }
    }.GetNewClosure())
    $w.Add_ContentRendered({ $tb.SelectAll(); [void]$tb.Focus() }.GetNewClosure())
    [void]$w.ShowDialog()
    return $global:dlgResult
}

# ---------- 备份 / 还原动作 ----------
function global:Do-Backup {
    $dlg = New-Object Microsoft.Win32.SaveFileDialog
    $dlg.Title = '备份数据（JSON 或 Markdown）'
    $dlg.FileName = 'todo-backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '.json'
    $dlg.Filter = 'JSON 备份 (*.json)|*.json|Markdown 备份 (*.md)|*.md'
    if ($global:BackupDir -and (Test-Path $global:BackupDir)) { $dlg.InitialDirectory = $global:BackupDir }
    if (-not $dlg.ShowDialog()) { return }
    try {
        $saved = Export-Backup $dlg.FileName
        $global:BackupDir = Split-Path -Parent $saved
        Save-Data
        [void][System.Windows.MessageBox]::Show('备份已保存到：' + [Environment]::NewLine + $saved, '备份成功', 'OK', 'Information')
    } catch {
        [void][System.Windows.MessageBox]::Show('备份失败：' + $_.Exception.Message, '备份失败', 'OK', 'Warning')
    }
}

function global:Do-Restore {
    $dlg = New-Object Microsoft.Win32.OpenFileDialog
    $dlg.Title = '还原备份（JSON 或 Markdown）'
    $dlg.Filter = '备份文件 (*.json;*.md)|*.json;*.md|JSON (*.json)|*.json|Markdown (*.md)|*.md|所有文件 (*.*)|*.*'
    if ($global:BackupDir -and (Test-Path $global:BackupDir)) { $dlg.InitialDirectory = $global:BackupDir }
    if (-not $dlg.ShowDialog()) { return }
    try {
        $imported = Parse-Backup $dlg.FileName
        if ($null -eq $imported -or $imported.Count -eq 0) {
            [void][System.Windows.MessageBox]::Show('文件里没有可还原的事项。', '还原失败', 'OK', 'Warning')
            return
        }
        $r = [System.Windows.MessageBox]::Show(
            ('共解析到 ' + $imported.Count + ' 条事项。' + [Environment]::NewLine + [Environment]::NewLine +
             '【是】替换当前全部数据' + [Environment]::NewLine + '【否】合并追加到现有数据'),
            '还原方式', 'YesNoCancel', 'Question')
        if ($r -eq [System.Windows.MessageBoxResult]::Cancel) { return }
        if ($r -eq [System.Windows.MessageBoxResult]::Yes) {
            $global:Tasks = [System.Collections.ArrayList]@($imported)
            $global:Cats  = [System.Collections.ArrayList]@('未分类')
        } else {
            foreach ($t in $imported) { [void]$global:Tasks.Add($t) }
        }
        foreach ($t in $global:Tasks) { if (-not $global:Cats.Contains([string]$t.cat)) { [void]$global:Cats.Add([string]$t.cat) } }
        $global:BackupDir = Split-Path -Parent $dlg.FileName
        Save-Data
        Render-Tasks
        [void][System.Windows.MessageBox]::Show('还原完成，共 ' + $imported.Count + ' 条。', '还原成功', 'OK', 'Information')
    } catch {
        [void][System.Windows.MessageBox]::Show('还原失败：' + $_.Exception.Message, '还原失败', 'OK', 'Warning')
    }
}

# ==============================================================
#  云同步（WebDAV）
#  多端"增/改/删"合并规则（三方合并，last-writer-wins + 删除墓碑）：
#   · 每条任务带稳定 id 与 updatedAt（UTC，字典序即时间序）
#   · 删除不直接抹掉，记入墓碑 { id, updatedAt }，保留 30 天
#   · 合并时逐 id 对比本地与远端 sync.json：
#       - 远端有该 id 的墓碑且时间 >= 本地任务 → 本地删除（远端删赢）
#       - 两端都有该 id → updatedAt 大的一方字段覆盖另一方（改赢；相等保本地）
#       - 只有一端有 → 保留并推给对方（新增合并）
#       - 本地墓碑时间 >= 远端任务时间 → 不拉回（本地删赢）
#   · 分类取两端并集；墓碑取并集（同 id 保留较晚时间），过期自动清理
#   · 合并结果写回远端，实现多端收敛
# ==============================================================

# 在独立运行空间执行 HTTP（不阻塞 UI 线程），完成后经回调回到 UI
function global:Begin-WebDAV([string]$method, [string]$url, [string]$user, [string]$pass, [string]$bodyText, $onDone) {
    if ($global:SyncBusy) { return }
    $global:SyncBusy = $true
    $ps = [powershell]::Create()
    $sb = {
        param($method, $url, $user, $pass, $bodyText)
        $r = [pscustomobject]@{ status = 0; body = ''; error = '' }
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11 -bor [Net.SecurityProtocolType]::Tls
            $req = [System.Net.WebRequest]::Create($url)
            $req.Method = $method
            $req.Timeout = 15000
            $req.AllowAutoRedirect = $true
            $req.UserAgent = 'TodoSticky/7.2'
            if ($user) {
                $cred = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes(('{0}:{1}' -f $user, $pass)))
                $req.Headers.Add('Authorization', ('Basic {0}' -f $cred))
            }
            if ($method -eq 'PUT') {
                $bytes = [Text.Encoding]::UTF8.GetBytes($bodyText)
                $req.ContentLength = $bytes.Length
                $req.ContentType = 'application/json; charset=utf-8'
                $st = $req.GetRequestStream()
                $st.Write($bytes, 0, $bytes.Length)
                $st.Close()
            }
            try {
                $resp = $req.GetResponse()
                $r.status = [int]$resp.StatusCode
                if ($method -eq 'GET') {
                    $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
                    $r.body = $sr.ReadToEnd(); $sr.Close()
                }
                $resp.Close()
            } catch [System.Net.WebException] {
                $we = $_.Exception
                if ($we.Response) {
                    $r.status = [int]$we.Response.StatusCode
                    try {
                        $sr = New-Object IO.StreamReader($we.Response.GetResponseStream(), [Text.Encoding]::UTF8)
                        $r.body = $sr.ReadToEnd(); $sr.Close()
                    } catch { }
                    $we.Response.Close()
                } else {
                    $r.error = [string]$we.Message
                }
            }
        } catch {
            $r.error = $_.Exception.Message
        }
        return ,$r
    }
    [void]$ps.AddScript($sb).AddArgument($method).AddArgument($url).AddArgument($user).AddArgument($pass).AddArgument($bodyText)
    $iar = $ps.BeginInvoke()
    $state = @{ ps = $ps; iar = $iar }
    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds(300)
    $state.timer = $timer
    $timer.Add_Tick({
        if ($state.iar.IsCompleted) {
            $state.timer.Stop()
            $res = $null
            try { $res = $state.ps.EndInvoke($state.iar) } catch { }
            try { $state.ps.Dispose() } catch { }
            $global:SyncBusy = $false
            if ($null -ne $res -and @($res).Count -gt 0) { & $onDone @($res)[0] }
            else { & $onDone ([pscustomobject]@{ status = 0; body = ''; error = '同步请求执行失败' }) }
        }
    }.GetNewClosure())
    $timer.Start()
}

# 生成要推送到远端的 sync.json 文本
function global:Build-SyncPayload {
    $payload = [pscustomobject]@{
        version  = 1
        deviceId = [string]$global:DeviceId
        syncedAt = (Now-Utc)
        tasks = @($global:Tasks | ForEach-Object {
            [pscustomobject]@{ id = [string]$_.id; text = $_.text; done = [bool]$_.done; due = [string]$_.due; progress = [string]$_.progress; doneDate = [string]$_.doneDate; cat = [string]$_.cat; urg = [int]$_.urg; updatedAt = [string]$_.updatedAt }
        })
        cats = @($global:Cats)
        deleted = @($global:Deleted | ForEach-Object { [pscustomobject]@{ id = [string]$_.id; updatedAt = [string]$_.updatedAt } })
    }
    return ($payload | ConvertTo-Json -Depth 5)
}

# 按合并规则把远端数据并入本地；返回统计 @{ added; updated; removed }
function global:Merge-SyncData([string]$remoteJson) {
    $stat = [pscustomobject]@{ added = 0; updated = 0; removed = 0 }
    $robj = $null
    try { $robj = $remoteJson | ConvertFrom-Json } catch { }
    if ($null -eq $robj) { return $stat }   # 远端内容解析失败：不动本地，稍后用本地覆盖

    $rmap = @{};  $rtdel = @{}
    foreach ($rt in @($robj.tasks)) { if ($null -ne $rt -and [string]$rt.id) { $rmap[[string]$rt.id] = $rt } }
    foreach ($rd in @($robj.deleted)) { if ($null -ne $rd -and [string]$rd.id) { $rtdel[[string]$rd.id] = [string]$rd.updatedAt } }
    $ltdel = @{}
    foreach ($d in $global:Deleted) { $ltdel[[string]$d.id] = [string]$d.updatedAt }

    # 1) 本地任务：本地/远端删除胜出；两端都有则 updatedAt 新者覆盖
    $keep = New-Object System.Collections.ArrayList
    foreach ($t in $global:Tasks) {
        $rid = [string]$t.id
        if ($ltdel.ContainsKey($rid) -and ([string]$ltdel[$rid] -ge [string]$t.updatedAt)) {
            $stat.removed++
            continue
        }
        if ($rtdel.ContainsKey($rid) -and ([string]$rtdel[$rid] -ge [string]$t.updatedAt)) {
            $stat.removed++
            if (-not $ltdel.ContainsKey($rid)) { [void]$global:Deleted.Add([pscustomobject]@{ id = $rid; updatedAt = [string]$rtdel[$rid] }) }
            continue
        }
        if ($rmap.ContainsKey($rid)) {
            $rt = $rmap[$rid]
            if ([string]$rt.updatedAt -gt [string]$t.updatedAt) {
                [void]$keep.Add((Normalize-Task $rt))
                $stat.updated++
                continue
            }
        }
        [void]$keep.Add($t)
    }
    $global:Tasks = $keep

    # 2) 远端新增任务：本地没有，且未被本地墓碑或远端自身墓碑压制 → 拉回
    $lmap = @{}
    foreach ($t in $global:Tasks) { $lmap[[string]$t.id] = $true }
    foreach ($rid in $rmap.Keys) {
        if ($lmap.ContainsKey($rid)) { continue }
        if ($ltdel.ContainsKey($rid) -and ([string]$ltdel[$rid] -ge [string]$rmap[$rid].updatedAt)) { continue }
        if ($rtdel.ContainsKey($rid) -and ([string]$rtdel[$rid] -ge [string]$rmap[$rid].updatedAt)) { continue }
        $nt = Normalize-Task $rmap[$rid]
        [void]$global:Tasks.Add($nt)
        if (-not $global:Cats.Contains([string]$nt.cat)) { [void]$global:Cats.Add([string]$nt.cat) }
        $stat.added++
    }

    # 3) 墓碑并集（同 id 保留较晚时间）
    foreach ($rid in $rtdel.Keys) {
        if (-not $ltdel.ContainsKey($rid) -or ([string]$rtdel[$rid] -gt [string]$ltdel[$rid])) {
            $global:Deleted = [System.Collections.ArrayList]@($global:Deleted | Where-Object { [string]$_.id -ne $rid })
            [void]$global:Deleted.Add([pscustomobject]@{ id = $rid; updatedAt = [string]$rtdel[$rid] })
        }
    }

    # 4) 分类并集
    foreach ($c in @($robj.cats)) {
        $c = [string]$c
        if (-not [string]::IsNullOrWhiteSpace($c) -and -not $global:Cats.Contains($c)) { [void]$global:Cats.Add($c) }
    }
    return $stat
}

function global:Update-SyncStatus([string]$text, $ok) {
    if ($null -eq $global:syncStatusTb) { return }
    $global:syncStatusTb.Text = $text
    if ($null -eq $ok) { $global:syncStatusTb.Foreground = $global:grayBrush }
    elseif ($ok)       { $global:syncStatusTb.Foreground = $global:bc.ConvertFrom('#2E9E5B') }
    else               { $global:syncStatusTb.Foreground = $global:bc.ConvertFrom('#E53935') }
}

function global:Show-SyncResult([string]$msg, [bool]$ok) {
    $stamp = (Get-Date).ToString('HH:mm:ss')
    Update-SyncStatus ('[' + $stamp + '] ' + $msg) $ok
}

# 推送本地数据到远端（合并完成后调用）
function global:Push-Sync([bool]$silent, [string]$prefix) {
    Begin-WebDAV 'PUT' $global:SyncUrl $global:SyncUser $global:SyncPass (Build-SyncPayload) ({
        param($res)
        if ($res.error) {
            Show-SyncResult ('推送失败：' + $res.error) $false
            return
        }
        if ($res.status -ge 200 -and $res.status -lt 300) {
            $global:SyncLast = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            Save-Data
            Render-Tasks
            Show-SyncResult ($prefix + '同步完成') $true
        } else {
            Show-SyncResult ('推送失败：HTTP ' + $res.status) $false
        }
    }.GetNewClosure())
}

# 完整同步：GET 远端 → 合并 → PUT 回写
function global:Do-Sync([bool]$silent) {
    if ([string]::IsNullOrWhiteSpace($global:SyncUrl)) {
        if (-not $silent) { [void][System.Windows.MessageBox]::Show('请先在下方填写 WebDAV 同步地址并保存配置。', '未配置同步', 'OK', 'Warning') }
        return
    }
    if ($global:SyncBusy) { return }
    Update-SyncStatus '同步中…' $null
    Begin-WebDAV 'GET' $global:SyncUrl $global:SyncUser $global:SyncPass $null ({
        param($res)
        if ($res.error) {
            Show-SyncResult ('连接失败：' + $res.error) $false
            return
        }
        if ($res.status -eq 404) {
            # 远端还没有同步文件：以本地数据建立
            Push-Sync $true '远端新建，'
            return
        }
        if ($res.status -lt 200 -or $res.status -ge 300) {
            Show-SyncResult ('读取失败：HTTP ' + $res.status) $false
            return
        }
        $stat = Merge-SyncData $res.body
        $parts = @()
        if ($stat.added   -gt 0) { $parts += ('拉回 '   + $stat.added) }
        if ($stat.updated -gt 0) { $parts += ('更新 '   + $stat.updated) }
        if ($stat.removed -gt 0) { $parts += ('删除 '   + $stat.removed) }
        $prefix = $(if ($parts.Count -gt 0) { ('合并（' + ($parts -join '，') + '）；') } else { '' })
        Push-Sync $true $prefix
    }.GetNewClosure())
}

# 保存设置页里的同步配置输入框
function global:Save-SyncConfig {
    $url = [string]$global:syncUrlTb.Text
    $url = $url.Trim()
    if ($url -and $url -notmatch '(?i)/[\w.\-]*\.json$') {
        if ($url -notmatch '/$') { $url += '/' }
        $url += 'sync.json'
        $global:syncUrlTb.Text = $url
    }
    $global:SyncUrl  = $url
    $global:SyncUser = [string]$global:syncUserTb.Text.Trim()
    $global:SyncPass = [string]$global:syncPassPb.Password
    $global:SyncAuto = ($global:syncAutoCb.IsChecked -eq $true)
    Save-Data
    return $url
}

function global:Do-SyncTest {
    $url = Save-SyncConfig
    if ([string]::IsNullOrWhiteSpace($url)) { Show-SyncResult '未填写地址' $false; return }
    if ($global:SyncBusy) { return }
    Update-SyncStatus '测试连接…' $null
    Begin-WebDAV 'GET' $url $global:SyncUser $global:SyncPass $null ({
        param($res)
        if ($res.error) { Show-SyncResult ('连接失败：' + $res.error) $false; return }
        if ($res.status -eq 404) { Show-SyncResult '连接成功（远端尚无同步文件，首次同步将自动创建）' $true }
        elseif ($res.status -ge 200 -and $res.status -lt 300) { Show-SyncResult ('连接成功（HTTP ' + $res.status + '）') $true }
        else { Show-SyncResult ('连接异常：HTTP ' + $res.status) $false }
    }.GetNewClosure())
}

# ---------- 事件 ----------
$global:sideToggle.Add_Click({ $global:sideCollapsed = -not $global:sideCollapsed; Apply-SideState })
$global:sideTodoBtn.Add_Click({ Show-View 'todo' })
$global:sideDoneBtn.Add_Click({ Show-View 'done' })
$global:sideSetBtn.Add_Click({
    if ($global:View -eq 'settings') {
        $global:setExpanded = -not $global:setExpanded
    } else {
        $global:setExpanded = $true
    }
    Show-View 'settings'
})
$global:subAppearance.Add_Click({ Show-View 'settings' })
$global:subAutostart.Add_Click({ Show-View 'settings' })
$global:subBackup.Add_Click({ Do-Backup })
$global:subRestore.Add_Click({ Do-Restore })

$global:pinBtn.Add_Click({
    $global:Window.Topmost = -not $global:Window.Topmost
    if ($global:Window.Topmost) { $global:pinBtn.Foreground = $global:accentBrush } else { $global:pinBtn.Foreground = $global:grayBrush }
    Save-Data
})

$global:minBtn.Add_Click({ $global:Window.WindowState = 'Minimized' })
$global:closeBtn.Add_Click({ $global:Window.Close() })

$global:clearBtn.Add_Click({
    $r = [System.Windows.MessageBox]::Show($global:Window, '确定清除所有已完成事项吗？', '清除确认', 'YesNo', 'Question')
    if ($r -eq [System.Windows.MessageBoxResult]::Yes) {
        foreach ($t in $global:Tasks) { if ($t.done) { Add-Tombstone ([string]$t.id) } }
        $global:Tasks = [System.Collections.ArrayList]@($global:Tasks | Where-Object { -not $_.done })
        Save-Data
        Render-Tasks
    }
})

$global:backupBtn.Add_Click({ Do-Backup })
$global:importBtn.Add_Click({ Do-Restore })

$global:autoCb.Add_Click({ Set-Autostart ($global:autoCb.IsChecked -eq $true) })

# 云同步按钮
$global:syncNowBtn.Add_Click({
    $null = Save-SyncConfig
    Do-Sync $false
})
$global:syncTestBtn.Add_Click({ Do-SyncTest })
$global:syncSaveCfgBtn.Add_Click({
    $url = Save-SyncConfig
    if ([string]::IsNullOrWhiteSpace($url)) { Show-SyncResult '未填写地址，未保存' $false }
    else { Show-SyncResult '配置已保存' $true }
})
$global:syncAutoCb.Add_Click({ $global:SyncAuto = ($global:syncAutoCb.IsChecked -eq $true); Save-Data; Start-SyncTimer })

# 自动同步定时器（5 分钟）
function global:Start-SyncTimer {
    if ($null -ne $global:SyncTimer) { $global:SyncTimer.Stop() }
    if (-not $global:SyncAuto -or [string]::IsNullOrWhiteSpace($global:SyncUrl)) { return }
    $t = New-Object Windows.Threading.DispatcherTimer
    $t.Interval = [TimeSpan]::FromMinutes(5)
    $t.Add_Tick({ if (-not $global:SyncBusy) { Do-Sync $true } })
    $t.Start()
    $global:SyncTimer = $t
}

# 按住标题栏拖动窗口
$global:titleBar.Add_MouseLeftButtonDown({
    param($sender, $e)
    if ($e.ButtonState -eq [System.Windows.Input.MouseButtonState]::Pressed) {
        try { [void]$global:Window.DragMove() } catch { }
    }
})

$global:Window.Add_Closing({ Save-Data })

$global:Window.Add_ContentRendered({
    Apply-SideState
    Update-SortBar
    Render-Tasks
    Show-View 'todo'
    Start-SyncTimer
    # 启动后若已开启自动同步，延迟几秒先同步一次（避开窗口初始化）
    if ($global:SyncAuto -and -not [string]::IsNullOrWhiteSpace($global:SyncUrl)) {
        $boot = New-Object Windows.Threading.DispatcherTimer
        $boot.Interval = [TimeSpan]::FromSeconds(4)
        $boot.Add_Tick({ $boot.Stop(); if (-not $global:SyncBusy) { Do-Sync $true } }.GetNewClosure())
        $boot.Start()
    }
})

# UI 异常不崩溃，记录日志后继续运行（保证稳定）
$global:app.Add_DispatcherUnhandledException({
    param($sender, $e)
    try {
        ("[{0}] {1}" -f (Get-Date -Format 's'), $e.Exception) | Out-File (Join-Path $global:DataDir 'error.log') -Encoding UTF8 -Append
    } catch { }
    $e.Handled = $true
})

# ---------- 运行 ----------
try {
    [void]$global:app.Run($global:Window)
} catch {
    try { $_ | Out-File (Join-Path $global:DataDir 'error.log') -Encoding UTF8 -Append } catch { }
}

try {
    [void]$global:Mutex.ReleaseMutex()
    $global:Mutex.Dispose()
} catch { }
