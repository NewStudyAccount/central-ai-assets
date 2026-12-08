#Requires -Version 5.1
<#
.SYNOPSIS
  纯指针模式一键配置（对应 CHANGE-2026-12-07-纯指针模式.md 与 SETUP.md §3）

.DESCRIPTION
  一次跑完原来要手抄的 A/B/C + 验证：
    1. 前置检查：node / npm / openspec CLI(>=2.0)，缺了可自动 npm install -g
    2. 机器级：注册资产仓为 Store、清掉残留 defaultStore
    3. 代码仓级：写 3 行指针 openspec/config.yaml + 修正 .gitignore（docs/、*.sql 等过程产物不入库）
    4. 文档/SQL 落位：docs、SQL 的权威位置是资产仓
       -InitDocs    建 <ASSET>\docs\<项目>\ 与 <ASSET>\script\<项目>\sql\ 目录骨架
       -MigrateDocs 把代码仓 docs/ 副本拷进资产仓（资产仓已有且不同则跳过，源文件不动）
       -DocsLink    把代码仓 docs 变成指向资产仓的 junction（仅适合无冻结 docs 副本的新仓）
    5. （可选）DSH / WorkBuddy 技能 junction 挂载
    6. 验证：defaultStore 为空、source=declared、doctor healthy、git 干净

  所有动作幂等：已正确的跳过，不匹配的备份后重写；openspec/ 下的残留默认只告警，
  加 -CleanStale 时移入 openspec\.stale-<时间戳>\（只移动、不删除）。

.EXAMPLE
  # 首次装机（含第二个资产仓 + 挂技能）
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -ExtraStore 'project-ai-v2-assets=D:\bj\project_ai_v2_assets' -MountSkills

.EXAMPLE
  # 给代码仓补指针（默认指向 central-assets）
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\central-control-project'

.EXAMPLE
  # v2 项目：指针指向专属资产仓
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\project_ai_v2=project-ai-v2-assets'

.EXAMPLE
  # 接线 + 文档落位：建资产仓 docs/<项目>/ 骨架，并把代码仓 docs/ 副本拷进去
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\central-control-project' -InitDocs -MigrateDocs

.EXAMPLE
  # 新仓接线 + docs 直接“写在代码仓、落在资产仓”（docs -> 资产仓 junction）
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\new-project' -InitDocs -DocsLink

.EXAMPLE
  # 补指针 + 把 openspec/ 里残留的旧 specs/changes 挪走（不删除）
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\x' -CleanStale

.EXAMPLE
  # 先看看会做什么，不落地
  powershell -ExecutionPolicy Bypass -File script\setup-pure-pointer.ps1 `
    -Code 'D:\bj\x' -DryRun
#>
[CmdletBinding()]
param(
    # 资产仓根目录；默认取脚本所在仓（script\ 的上一级）
    [string]$Asset = '',
    [string]$AssetId = 'central-assets',
    # 额外注册的 Store，形如 'id=路径'，可多个
    [string[]]$ExtraStore = @(),
    # 要接线的代码仓，形如 '路径'、'路径=storeId' 或 '路径=storeId=项目名'；
    # 项目名默认取目录名（文档分层 docs/<项目>/<模块>/ 用）
    [string[]]$Code = @(),
    # 挂载 DSH / WorkBuddy 技能 junction（新机器用；已在挂的会自动跳过）
    [switch]$MountSkills,
    # 在资产仓建 docs/<项目>/ 与 script/<项目>/sql/ 目录骨架
    [switch]$InitDocs,
    # 把代码仓 docs/ 拷贝到 <ASSET>/docs/<项目>/（资产仓已有且内容不同则跳过；源文件一律不动）
    [switch]$MigrateDocs,
    # 把代码仓 docs 变成指向 <ASSET>/docs/<项目>/ 的 junction（仅适合无冻结 docs 副本的新仓）
    [switch]$DocsLink,
    # openspec/ 下残留的旧 specs/changes 移入 openspec\.stale-<时间戳>\（只移动不删除）
    [switch]$CleanStale,
    # 跳过 openspec CLI 自动安装/升级
    [switch]$SkipCliInstall,
    # 演练模式：只打印动作，不落地
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$script:PassCount = 0
$script:FailCount = 0

# $PSScriptRoot 在参数默认值里取不到，放到脚本体解析
if (-not $Asset) { $Asset = Split-Path -Parent $PSScriptRoot }
if (-not $Asset) { $Asset = (Get-Location).Path }

function Write-Step  ([string]$m) { Write-Host "`n==> $m" -ForegroundColor Cyan }
function Write-Ok    ([string]$m) { Write-Host "  [ OK ] $m" -ForegroundColor Green; $script:PassCount++ }
function Write-Note  ([string]$m) { Write-Host "  [ .. ] $m" }
function Write-WarnX ([string]$m) { Write-Host "  [WARN] $m" -ForegroundColor Yellow }
function Write-FailX ([string]$m) { Write-Host "  [FAIL] $m" -ForegroundColor Red; $script:FailCount++ }
function Write-Dry   ([string]$m) { Write-Host "  [DRY ] $m" -ForegroundColor Magenta }

function Invoke-Tool {
    param([string]$Exe, [string[]]$ArgList = @(), [string]$WorkDir)
    $out = @(); $code = 0
    $pushed = $false
    if ($WorkDir) { Push-Location $WorkDir; $pushed = $true }
    try {
        $eap = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try {
            $out = @(& $Exe @ArgList 2>&1 | ForEach-Object { "$_" })
            $code = $LASTEXITCODE
        } catch {
            $out = @("$_"); $code = -1
        }
        $ErrorActionPreference = $eap
    } finally {
        if ($pushed) { Pop-Location }
    }
    [pscustomobject]@{ Code = $code; Output = ($out -join "`n"); Lines = $out }
}

function Norm-Path ([string]$p) {
    if (-not $p) { return '' }
    try { return [System.IO.Path]::GetFullPath($p).TrimEnd('\', '/') } catch { return $p.TrimEnd('\', '/') }
}

# 读文本：优先严格 UTF-8（git 仓库惯例），非法字节序列再退回系统默认编码（GBK）
function Read-TextFile ([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    try {
        $enc = New-Object System.Text.UTF8Encoding($false, $true)
        $txt = $enc.GetString($bytes)
    } catch {
        $txt = [System.Text.Encoding]::Default.GetString($bytes)
    }
    if ($txt.Length -gt 0 -and $txt[0] -eq [char]0xFEFF) { $txt = $txt.Substring(1) }
    return $txt
}

# CLI 输出可能带 Warning 前缀，截取第一个 '{' 起的 JSON 再解析
function Convert-ToolJson ([string]$text) {
    $idx = $text.IndexOf('{')
    if ($idx -lt 0) { return $null }
    try { return ($text.Substring($idx) | ConvertFrom-Json) } catch { return $null }
}

# 读机器级 Store 注册表：id -> local_path
function Get-StoreRegistry {
    $map = @{}
    $reg = Join-Path $env:LOCALAPPDATA 'openspec\stores\registry.yaml'
    if (-not (Test-Path $reg)) { return $map }
    $cur = $null
    foreach ($line in Get-Content $reg) {
        if ($line -match '^  ([^:\s]+):\s*$') { $cur = $Matches[1] }
        elseif ($cur -and $line -match 'local_path:\s*(.+?)\s*$') { $map[$cur] = $Matches[1].Trim() }
    }
    return $map
}

# -Code 条目：'路径[=storeId[=项目名]]'
function Resolve-CodeEntry ([string]$entry) {
    $parts = @($entry.Trim() -split '=', 3)
    $p = $parts[0].Trim()
    $sid = $AssetId
    $proj = ''
    if ($parts.Count -ge 2 -and $parts[1].Trim()) { $sid = $parts[1].Trim() }
    if ($parts.Count -ge 3 -and $parts[2].Trim()) { $proj = $parts[2].Trim() }
    if (-not $proj) { $proj = Split-Path -Leaf (Norm-Path $p) }
    [pscustomobject]@{ Path = $p; StoreId = $sid; Project = $proj }
}

# 确保目录联接存在（幂等；已有普通目录/文件不覆盖）
function Ensure-Junction ([string]$link, [string]$target, [string]$label) {
    if (-not (Test-Path $target)) { Write-WarnX "$label：挂载目标不存在，跳过 -> $target"; return }
    if (Test-Path $link) {
        $item = Get-Item $link -Force
        $isLink = ($item.LinkType -eq 'Junction' -or $item.LinkType -eq 'SymbolicLink')
        $curTarget = ''
        if ($item.PSObject.Properties['Target']) { $curTarget = [string]($item.Target | Select-Object -First 1) }
        if ($isLink -and (Norm-Path $curTarget) -ieq (Norm-Path $target)) {
            Write-Ok "$label 已挂载（跳过）"
        } elseif ($isLink) {
            Write-WarnX "$label 已存在但指向 $curTarget（期望 $target），不自动改，请人工核对"
        } else {
            Write-WarnX "$label 路径已被普通目录/文件占用（$link），不覆盖，请人工处理"
        }
        return
    }
    if ($DryRun) { Write-Dry "$label：New-Item -ItemType Junction $link -> $target"; return }
    New-Item -ItemType Directory -Force (Split-Path $link -Parent) | Out-Null
    New-Item -ItemType Junction -Path $link -Target $target | Out-Null
    Write-Ok "$label 已挂载"
}

# docs 副本 -> 资产仓：只补缺，不同内容跳过（资产仓为准），源文件不动
function Copy-DocsTree ([string]$src, [string]$dst, [string]$project) {
    $srcRoot = (Resolve-Path $src).Path
    if (-not $srcRoot.EndsWith('\')) { $srcRoot += '\' }
    $copied = 0; $identical = 0; $conflict = 0
    foreach ($f in @(Get-ChildItem $src -Recurse -File)) {
        $rel = $f.FullName.Substring($srcRoot.Length)
        $target = Join-Path $dst $rel
        if (Test-Path $target) {
            $h1 = (Get-FileHash $f.FullName -Algorithm MD5).Hash
            $h2 = (Get-FileHash $target -Algorithm MD5).Hash
            if ($h1 -eq $h2) { $identical++ }
            else {
                $conflict++
                Write-WarnX "docs/$rel：资产仓已有不同版本，跳过（资产仓为准，代码仓副本不动）"
            }
        } else {
            if ($DryRun) {
                Write-Dry "拷贝 docs/$rel -> docs/$project/$rel"
            } else {
                New-Item -ItemType Directory -Force (Split-Path $target -Parent) | Out-Null
                Copy-Item $f.FullName $target
            }
            $copied++
        }
    }
    Write-Ok "docs 同步完成：拷贝 $copied、内容相同 $identical、冲突跳过 $conflict"
}

# ---------------- 0. 前置检查 ----------------
Write-Step '前置检查：node / npm / openspec CLI'

$nodeOk = (Invoke-Tool -Exe 'node' -ArgList @('-v')).Code -eq 0
if ($nodeOk) { Write-Ok "node $(node -v)" } else { Write-FailX 'node 未安装或不在 PATH（openspec 依赖它）' }

$npmOk = (Invoke-Tool -Exe 'npm' -ArgList @('-v')).Code -eq 0
if ($npmOk) { Write-Ok "npm  $(npm -v)" } else { Write-WarnX 'npm 不可用，无法自动安装 openspec CLI' }

$osVer = (Invoke-Tool -Exe 'openspec' -ArgList @('--version')).Output.Trim()
$osMajor = 0
if ($osVer -match '(\d+)\.') { $osMajor = [int]$Matches[1] }
if ($osMajor -ge 2) {
    Write-Ok "openspec $osVer"
} elseif ($osMajor -eq 1) {
    Write-WarnX "openspec $osVer 是已废弃的 1.x，需要 >= 2.0"
} else {
    Write-WarnX 'openspec CLI 未安装'
}
if ($osMajor -lt 2 -and -not $SkipCliInstall) {
    if ($npmOk -and -not $DryRun) {
        Write-Note '自动安装/升级：npm install -g @fission-ai/openspec@latest ...'
        $r = Invoke-Tool -Exe 'npm' -ArgList @('install', '-g', '@fission-ai/openspec@latest')
        if ($r.Code -eq 0) {
            $osVer = (Invoke-Tool -Exe 'openspec' -ArgList @('--version')).Output.Trim()
            Write-Ok "openspec 已就绪：$osVer"
        } else {
            Write-FailX "npm 安装失败：$($r.Output)"
        }
    } elseif ($DryRun) {
        Write-Dry 'npm install -g @fission-ai/openspec@latest'
    } else {
        Write-FailX '请先安装 Node.js（含 npm），再运行本脚本，或加 -SkipCliInstall 跳过'
    }
}

# ---------------- 1. 机器级：注册 Store ----------------
Write-Step '机器级：注册资产仓 Store'

$storeList = @()
$storeList += [pscustomobject]@{ Id = $AssetId; Path = $Asset }
foreach ($e in $ExtraStore) {
    if ($e -match '^([^=]+)=(.+)$') {
        $storeList += [pscustomobject]@{ Id = $Matches[1].Trim(); Path = $Matches[2].Trim() }
    } else {
        Write-WarnX "ExtraStore 格式应为 'id=路径'，已忽略：$e"
    }
}

foreach ($s in $storeList) {
    if (-not (Test-Path $s.Path)) { Write-FailX "资产仓路径不存在：$($s.Path)（$($s.Id)）"; continue }
    $regMap = Get-StoreRegistry
    if ($regMap.ContainsKey($s.Id)) {
        if ((Norm-Path $regMap[$s.Id]) -ieq (Norm-Path $s.Path)) {
            Write-Ok "Store '$($s.Id)' 已注册 -> $($s.Path)"
        } else {
            Write-WarnX "Store '$($s.Id)' 已注册到 $($regMap[$s.Id])，与期望 $($s.Path) 不一致；不自动覆盖，请人工核对"
        }
        continue
    }
    if ($DryRun) {
        Write-Dry "openspec store register $($s.Path) --id $($s.Id)"
        continue
    }
    $r = Invoke-Tool -Exe 'openspec' -ArgList @('store', 'register', $s.Path, '--id', $s.Id)
    if ($r.Code -eq 0) { Write-Ok "注册 Store '$($s.Id)' -> $($s.Path)" }
    else { Write-FailX "注册 Store '$($s.Id)' 失败：$($r.Output)" }
}

# ---------------- 2. 机器级：清残留 defaultStore ----------------
Write-Step '机器级：确认没有 defaultStore（纯指针模式禁止机器默认）'

$ds = Invoke-Tool -Exe 'openspec' -ArgList @('config', 'get', 'defaultStore')
if ($ds.Output.Trim() -eq '') {
    Write-Ok 'defaultStore 为空（正确）'
} else {
    if ($DryRun) {
        Write-Dry 'openspec config unset defaultStore'
    } else {
        $r = Invoke-Tool -Exe 'openspec' -ArgList @('config', 'unset', 'defaultStore')
        if ($r.Code -eq 0) { Write-Ok "已清除残留 defaultStore（原值：$($ds.Output.Trim())）" }
        else { Write-FailX "unset defaultStore 失败：$($r.Output)" }
    }
}

# ---------------- 3. 代码仓级：指针 + .gitignore ----------------
$gitignoreRequired = @(
    'CLAUDE.md',
    'openspec/*',
    '!openspec/config.yaml',
    '*.sql',
    'docs/',
    '.dsh/',
    '.agents/',
    '.workbuddy/',
    '.codebuddy/',
    '.trae/',
    '.claude/',
    '.cursor/',
    '.continue/',
    '.aider*'
)
$gitignoreHeader = '# ===== 本地覆盖（过程产物不入库）====='

function Set-CodeRepo ([string]$codePath, [string]$storeId, [string]$project) {
    Write-Step "代码仓接线：$codePath  ->  store: $storeId"

    if (-not (Test-Path $codePath)) { Write-FailX "目录不存在：$codePath"; return }
    $codePath = (Resolve-Path $codePath).Path
    if (-not (Test-Path (Join-Path $codePath '.git'))) {
        Write-WarnX '该目录不是 git 仓库（未见 .git），仍会写指针，但 git 相关校验跳过'
    }

    # --- 3.1 openspec/ 残留检查（nearest 误解析、指针被忽略的头号原因）---
    $osDir = Join-Path $codePath 'openspec'
    $cfg = Join-Path $osDir 'config.yaml'
    if (Test-Path $osDir) {
        $stale = @(Get-ChildItem $osDir -Force | Where-Object { $_.Name -ne 'config.yaml' -and $_.Name -notlike 'config.yaml.bak*' -and $_.Name -notlike '.stale-*' })
        if ($stale.Count -gt 0) {
            if ($CleanStale) {
                $bin = Join-Path $osDir ('.stale-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
                if ($DryRun) {
                    Write-Dry "移动残留 -> $($bin)：" + (($stale | ForEach-Object { $_.Name }) -join ', ')
                } else {
                    New-Item -ItemType Directory -Force $bin | Out-Null
                    foreach ($x in $stale) { Move-Item $x.FullName $bin }
                    Write-WarnX "openspec/ 下 $($stale.Count) 项残留已移入 $(Split-Path $bin -Leaf)（只移动未删除，请确认后自行清理）"
                }
            } else {
                Write-WarnX "openspec/ 下残留 $($stale.Count) 项非指针内容（CLI 会按 nearest 解析并忽略指针）："
                foreach ($x in $stale) { Write-Note "    $($x.Name)" }
                Write-Note '    处理：加 -CleanStale 移入 openspec\.stale-*（不删除），或人工移走'
            }
        }
    }

    # --- 3.2 指针文件 ---
    $pointer = "# Store 指针：specs/changes 落在独立资产仓`r`nstore: $storeId`r`n"
    $needWrite = $true
    if (Test-Path $cfg) {
        $cur = Read-TextFile $cfg
        if ($cur -match "(?m)^\s*store:\s*$([regex]::Escape($storeId))\s*$") {
            Write-Ok '指针已存在且正确（openspec/config.yaml）'
            $needWrite = $false
        } else {
            $bak = "$cfg.bak-$(Get-Date -Format 'yyyyMMdd-HHmmss')"
            if ($DryRun) {
                Write-Dry "备份旧指针 -> $(Split-Path $bak -Leaf)，重写 store: $storeId"
            } else {
                Copy-Item $cfg $bak
                [System.IO.File]::WriteAllText($cfg, $pointer)
                Write-WarnX "旧指针内容不匹配，已备份到 $(Split-Path $bak -Leaf) 并重写为 store: $storeId"
            }
        }
    }
    if ($needWrite -and -not (Test-Path $cfg)) {
        if ($DryRun) {
            Write-Dry "写入 openspec/config.yaml（store: $storeId）"
        } else {
            New-Item -ItemType Directory -Force $osDir | Out-Null
            [System.IO.File]::WriteAllText($cfg, $pointer)
            Write-Ok "已写入指针 openspec/config.yaml（store: $storeId）"
        }
    }

    # --- 3.3 .gitignore ---
    $gi = Join-Path $codePath '.gitignore'
    $lines = @()
    if (Test-Path $gi) {
        $lines = @((Read-TextFile $gi) -split "`r?`n")
    }
    $changed = $false

    # 开头写成 openspec/ 的整目录排除会让 !例外失效 -> 原地改成 openspec/*
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $t = $lines[$i].Trim()
        if ($t -eq 'openspec/' -or $t -eq 'openspec\') {
            $lines[$i] = 'openspec/*'
            $changed = $true
            Write-WarnX '.gitignore 里的 openspec/ 已改为 openspec/*（整目录排除会让 !openspec/config.yaml 失效）'
        }
    }

    $existing = @($lines | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' -and -not $_.StartsWith('#') })
    $missing = @($gitignoreRequired | Where-Object { $existing -notcontains $_ })
    if ($missing.Count -gt 0) {
        if ($lines -notcontains $gitignoreHeader) { $lines += ''; $lines += $gitignoreHeader }
        $lines += $missing
        $changed = $true
        Write-Ok (".gitignore 补齐 {0} 条忽略规则" -f $missing.Count)
    } else {
        Write-Ok '.gitignore 忽略规则已齐全'
    }

    if ($changed) {
        if ($DryRun) {
            Write-Dry '写回 .gitignore（UTF-8 无 BOM）'
        } else {
            [System.IO.File]::WriteAllText($gi, (($lines -join "`r`n") + "`r`n"))
        }
    }

    # --- 3.4 文档 / SQL 落位（权威在资产仓）---
    $projDocs = Join-Path $Asset "docs\$project"
    $projSql = Join-Path $Asset "script\$project\sql"
    $codeDocs = Join-Path $codePath 'docs'
    Write-Note "文档/SQL 权威位置：$projDocs ；$projSql"

    if (Test-Path (Join-Path $codePath '.git')) {
        $lf = Invoke-Tool -Exe 'git' -ArgList @('ls-files', 'docs/') -WorkDir $codePath
        if ($lf.Output.Trim() -ne '') {
            Write-WarnX '代码仓仍有已跟踪的 docs 冻结副本（过渡期不删）；编辑一律以资产仓为准，同步用 -MigrateDocs'
        }
    }

    if ($InitDocs) {
        foreach ($d in @($projDocs, $projSql)) {
            if ($DryRun) {
                Write-Dry "创建目录 $d"
            } else {
                New-Item -ItemType Directory -Force $d | Out-Null
                Write-Ok "已创建 $d"
            }
        }
    }

    if ($MigrateDocs) {
        if (-not (Test-Path $codeDocs)) {
            Write-Note '代码仓没有 docs/ 目录，无需同步'
        } elseif ((Get-Item $codeDocs -Force).LinkType) {
            Write-WarnX '代码仓 docs 是联接/链接，跳过同步（内容本就落在目标处）'
        } else {
            if (-not (Test-Path $projDocs)) {
                if ($DryRun) { Write-Dry "创建 $projDocs" }
                else { New-Item -ItemType Directory -Force $projDocs | Out-Null }
            }
            Copy-DocsTree -src $codeDocs -dst $projDocs -project $project
        }
    } elseif (Test-Path $codeDocs) {
        Write-Note '代码仓存在 docs/ 副本；要同步到资产仓加 -MigrateDocs（资产仓已有不同版本会跳过）'
    }

    if ($DocsLink) {
        Ensure-Junction $codeDocs $projDocs "docs -> $projDocs"
    }
}

foreach ($entry in $Code) {
    $e = Resolve-CodeEntry $entry
    Set-CodeRepo -codePath $e.Path -storeId $e.StoreId -project $e.Project
}

# ---------------- 4. 可选：技能 junction 挂载 ----------------
if ($MountSkills) {
    Write-Step '技能挂载：DSH / WorkBuddy junction'

    $skillTargets = [ordered]@{
        'refactor-flow'           = Join-Path $Asset 'skills\refactor-flow'
        'openspec'                = Join-Path $Asset '.agents\skills\openspec'
        'openspec-explore'        = Join-Path $Asset '.agents\skills\openspec-explore'
        'openspec-propose'        = Join-Path $Asset '.agents\skills\openspec-propose'
        'openspec-apply-change'   = Join-Path $Asset '.agents\skills\openspec-apply-change'
        'openspec-sync-specs'     = Join-Path $Asset '.agents\skills\openspec-sync-specs'
        'openspec-archive-change' = Join-Path $Asset '.agents\skills\openspec-archive-change'
    }

    $dshSkills = Join-Path $env:USERPROFILE '.dsh\skills'
    $agentsSkills = Join-Path $env:USERPROFILE '.agents\skills'
    $wbSkills = Join-Path $env:USERPROFILE '.workbuddy\skills'

    Ensure-Junction (Join-Path $dshSkills 'refactor-flow') $skillTargets['refactor-flow'] 'DSH refactor-flow'
    foreach ($n in $skillTargets.Keys) {
        if ($n -eq 'refactor-flow') { continue }
        Ensure-Junction (Join-Path $agentsSkills $n) $skillTargets[$n] "DSH $n"
    }
    foreach ($n in $skillTargets.Keys) {
        Ensure-Junction (Join-Path $wbSkills $n) $skillTargets[$n] "WorkBuddy $n"
    }
    Write-Note '改完技能需重启 DSH / WorkBuddy 会话才生效'
}

# ---------------- 5. 验证 ----------------
Write-Step '验证'

$ds2 = Invoke-Tool -Exe 'openspec' -ArgList @('config', 'get', 'defaultStore')
if ($ds2.Output.Trim() -eq '') { Write-Ok 'defaultStore 为空' } else { Write-FailX "defaultStore 仍有值：$($ds2.Output.Trim())" }

if ($DryRun) {
    Write-Note '演练模式：跳过代码仓侧验证（实际改完再跑一次即可看到 PASS/FAIL）'
} else {
    $regMap = Get-StoreRegistry
    foreach ($entry in $Code) {
        $e = Resolve-CodeEntry $entry
        $p = $e.Path; $sid = $e.StoreId
        if (-not (Test-Path $p)) { continue }
        $p = (Resolve-Path $p).Path
        Write-Note "校验 $p"

        # --- openspec list --json：source 在 root 里（2.3.x），root.path 应为资产仓 ---
        $j = Invoke-Tool -Exe 'openspec' -ArgList @('list', '--json') -WorkDir $p
        $parsed = Convert-ToolJson $j.Output
        if ($null -eq $parsed) {
            Write-FailX "openspec list --json 解析失败：$($j.Output)"
        } else {
            $src = ''
            $rootPath = ''
            if ($parsed.root) {
                $src = [string]$parsed.root.source
                $rootPath = [string]$parsed.root.path
            }
            if (-not $src -and $parsed.PSObject.Properties['source']) { $src = [string]$parsed.source }
            if ($src -eq 'declared') {
                Write-Ok 'source = declared（指针生效）'
            } elseif ($src -eq 'nearest') {
                Write-FailX 'source = nearest（openspec/ 下有残留 specs/changes，指针被忽略）→ 加 -CleanStale 重跑'
            } else {
                Write-FailX "source = '$src'（期望 declared；root: null 说明缺指针）"
            }
            $expect = ''
            if ($regMap.ContainsKey($sid)) { $expect = $regMap[$sid] }
            if ($expect -and (Norm-Path $rootPath) -ieq (Norm-Path $expect)) {
                Write-Ok "root.path = $rootPath"
            } elseif ($rootPath) {
                Write-WarnX "root.path = $rootPath（期望 $expect）"
            } else {
                Write-FailX 'root.path 为空（root: null）——指针缺失或 store id 写错'
            }
        }

        # --- openspec doctor --json：healthy 在 root 里（2.3.x）---
        $d = Invoke-Tool -Exe 'openspec' -ArgList @('doctor', '--json') -WorkDir $p
        $doc = Convert-ToolJson $d.Output
        if ($null -eq $doc) {
            Write-WarnX "openspec doctor --json 解析失败：$($d.Output)"
        } else {
            $healthy = $null
            if ($doc.root -and $doc.root.PSObject.Properties['healthy']) { $healthy = $doc.root.healthy }
            elseif ($doc.PSObject.Properties['healthy']) { $healthy = $doc.healthy }
            if ($healthy -eq $true) { Write-Ok 'doctor: healthy = true' }
            elseif ($null -ne $healthy) { Write-FailX 'doctor: healthy != true' }
            else { Write-WarnX 'doctor: 未见 healthy 字段（CLI 版本差异），请人工看一眼 doctor 输出' }

            $metaValid = $null
            if ($doc.metadata -and $doc.metadata.PSObject.Properties['valid']) { $metaValid = $doc.metadata.valid }
            elseif ($doc.root -and $doc.root.metadata -and $doc.root.metadata.PSObject.Properties['valid']) { $metaValid = $doc.root.metadata.valid }
            if ($metaValid -eq $true) { Write-Ok 'doctor: metadata.valid = true' }
            elseif ($null -ne $metaValid) { Write-FailX 'doctor: metadata.valid != true' }

            if ($doc.store) {
                $sidShown = ''
                if ($doc.store.PSObject.Properties['id']) { $sidShown = [string]$doc.store.id }
                Write-Ok "doctor: store 已解析$(if ($sidShown) { " -> $sidShown" })"
            } else {
                Write-WarnX 'doctor: store 为 null（若 source=declared 可忽略，否则查指针）'
            }

            if ($doc.status -and @($doc.status).Count -gt 0) {
                foreach ($s in @($doc.status)) {
                    Write-WarnX "doctor: [$($s.severity)] $($s.code) - $($s.message)"
                }
            }
        }

        if (Test-Path (Join-Path $p '.git')) {
            $ci = Invoke-Tool -Exe 'git' -ArgList @('check-ignore', 'openspec/config.yaml') -WorkDir $p
            if ($ci.Code -eq 0) { Write-FailX 'openspec/config.yaml 仍被 .gitignore 排除（!例外不生效）' }
            else { Write-Ok 'openspec/config.yaml 可入库（未被忽略）' }
            $st = Invoke-Tool -Exe 'git' -ArgList @('status', '--short') -WorkDir $p
            if ($st.Output.Trim() -eq '') {
                Write-Ok 'git status 干净'
            } else {
                Write-Note 'git status --short：'
                foreach ($l in $st.Lines) { Write-Note "    $l" }
            }
        }
    }
}

# ---------------- 汇总 ----------------
Write-Host ''
if ($DryRun) {
    Write-Host '（演练模式：以上 [DRY] 动作均未落地）' -ForegroundColor Magenta
}
Write-Host "完成：通过 $script:PassCount 项，失败 $script:FailCount 项" -ForegroundColor $(if ($script:FailCount -gt 0) { 'Red' } else { 'Green' })
if ($Code.Count -eq 0) {
    Write-Host '提示：本次只做了机器级配置。给代码仓补指针请加 -Code <代码仓路径>[=storeId[=项目名]]' -ForegroundColor Yellow
}
if ($script:FailCount -gt 0) { exit 1 } else { exit 0 }
