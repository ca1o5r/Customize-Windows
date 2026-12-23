#Requires -Version 5.1
<#
.SYNOPSIS
    比较系统字体与 fonts 目录中的定制字体，只替换不一致的那些，并清理旧字体。

.DESCRIPTION
    默认模式是两阶段流程：
      - 如果比较结果文件 C:\Scripts\CmpSysFonts.log 不存在：
        逐个比较 fonts 目录与系统字体目录中的同名文件，大小不同直接判定为
        不一致，大小相同再用 SHA-256 比较内容；同时按原 del 列表整理需要
        清理的旧字体。结果写入 CmpSysFonts.log，每行是一条待执行动作
        （DELETE|<字体名> 或 REPLACE|<字体名>）。
        本次只做比较，不替换、不删除、不导入注册表，写完后直接结束。
        比较发现动作时会写 RplSysFonts.log，否则不写日志。
      - 如果比较结果文件存在：不再重新比较，直接按文件里的剩余动作执行。
      - 每成功删除或替换一个字体，就从 CmpSysFonts.log 中删除对应的一行。
      - 如果 CmpSysFonts.log 存在且没有剩余动作，并且没有待完成的注册表导入，
        脚本直接退出，不写日志。
      - 需要重新比较时，删除 CmpSysFonts.log 即可（例如 Windows 更新或
        定制字体文件发生变化后）。
      - 对需要覆盖或删除的字体，先 takeown 修改所有者，再用 icacls
        授予 Everyone 完全控制；成功后才执行替换/删除。
      - 任意一步出现异常都会立即中止，不登记下次启动动作；错误写入日志。
        失败时 CmpSysFonts.log 保留剩余动作，下次运行从那里继续。
      - 只要实际替换了至少一个系统字体，就在全部动作完成后导入同目录的
        RplSysFonts.reg（需要管理员权限）。导入标记保存在
        C:\Scripts\CmpSysFonts.regpending，导入成功后删除。
      - 需要替换、清理或发生错误时，覆盖重建 RplSysFonts.log，只保留最近一次。
      - 全部一致且没有需要清理的旧字体时：不修改字体，不写日志
        （旧日志保持不变），退出码为 0。

    --sync-only：
      只检查并复制系统目录中不存在的字体，不比较/覆盖已有字体，
      不读取或修改 CmpSysFonts.log，也不执行旧字体清理。

    退出码：
      0 = 无需处理，比较完成，或字体处理成功
      1 = 执行过程中出现异常，脚本已中止并写入日志
      2 = 路径或参数错误

.PARAMETER SourceDir
    定制字体目录，默认为项目根目录下的 fonts。

.PARAMETER TargetDir
    系统字体目录，默认为 %WINDIR%\Fonts。

.PARAMETER LogFile
    替换日志，默认为 C:\Scripts\RplSysFonts.log。

.PARAMETER RegFile
    字体注册表文件，默认为脚本同目录下的 RplSysFonts.reg。

.PARAMETER CompareFile
    比较结果文件，默认为 C:\Scripts\CmpSysFonts.log。
#>

$ErrorActionPreference = 'Stop'

$SyncOnly = $false
$ShowHelp = $false
$SourceDir = $null
$TargetDir = $null
$LogFile = $null
$RegFile = $null
$CompareFile = $null

$argIndex = 0
while ($argIndex -lt $args.Count) {
    $argument = [string]$args[$argIndex]
    if ($argument -eq '--sync-only' -or $argument -ieq '-SyncOnly') {
        $SyncOnly = $true
        $argIndex++
    } elseif ($argument -eq '--help' -or $argument -ieq '-Help') {
        $ShowHelp = $true
        $argIndex++
    } elseif ($argument -ieq '-SourceDir') {
        if ($argIndex + 1 -ge $args.Count) {
            Write-Host '缺少 -SourceDir 的参数值。' -ForegroundColor Red
            exit 2
        }
        $SourceDir = [string]$args[$argIndex + 1]
        $argIndex += 2
    } elseif ($argument -ieq '-TargetDir') {
        if ($argIndex + 1 -ge $args.Count) {
            Write-Host '缺少 -TargetDir 的参数值。' -ForegroundColor Red
            exit 2
        }
        $TargetDir = [string]$args[$argIndex + 1]
        $argIndex += 2
    } elseif ($argument -ieq '-LogFile') {
        if ($argIndex + 1 -ge $args.Count) {
            Write-Host '缺少 -LogFile 的参数值。' -ForegroundColor Red
            exit 2
        }
        $LogFile = [string]$args[$argIndex + 1]
        $argIndex += 2
    } elseif ($argument -ieq '-RegFile') {
        if ($argIndex + 1 -ge $args.Count) {
            Write-Host '缺少 -RegFile 的参数值。' -ForegroundColor Red
            exit 2
        }
        $RegFile = [string]$args[$argIndex + 1]
        $argIndex += 2
    } elseif ($argument -ieq '-CompareFile') {
        if ($argIndex + 1 -ge $args.Count) {
            Write-Host '缺少 -CompareFile 的参数值。' -ForegroundColor Red
            exit 2
        }
        $CompareFile = [string]$args[$argIndex + 1]
        $argIndex += 2
    } else {
        Write-Host "未知参数: $argument" -ForegroundColor Red
        Write-Host '使用 --help 查看用法。' -ForegroundColor Red
        exit 2
    }
}

$Root = Split-Path -Parent $PSScriptRoot
if (-not $SourceDir) { $SourceDir = Join-Path $Root 'fonts' }
if (-not $TargetDir) { $TargetDir = Join-Path $env:WINDIR 'Fonts' }
if (-not $LogFile)   { $LogFile   = 'C:\Scripts\RplSysFonts.log' }
if (-not $RegFile)   { $RegFile   = Join-Path $PSScriptRoot 'RplSysFonts.reg' }
if (-not $CompareFile) { $CompareFile = 'C:\Scripts\CmpSysFonts.log' }
$RegExe = Join-Path $env:SystemRoot 'System32\reg.exe'
$XcopyExe = Join-Path $env:SystemRoot 'System32\xcopy.exe'
$RegistryPendingFlag = [System.IO.Path]::ChangeExtension($CompareFile, '.regpending')

$FontExtensions = @('.ttf', '.ttc', '.otf', '.otc')

# 原脚本中的 del 列表。
# 清理时会跳过在 fonts 目录有同名定制版本、且内容一致的字体。
$LegacyDeleteNames = @(
    'arial.ttf', 'ariblk.ttf', 'ariali.ttf', 'arialn.TTF', 'arialnb.TTF',
    'arialnbi.TTF', 'arialni.TTF', 'bahnschrift.ttf', 'BIZ-UDGothicR.ttc',
    'BIZ-UDGothicB.ttc', 'BIZ-UDMinchoM.ttc', 'calibri.ttf', 'calibrib.ttf',
    'calibriz.ttf', 'calibrii.ttf', 'calibril.ttf', 'calibrili.ttf',
    'cambria.ttc', 'cambriab.ttf', 'cambriaz.ttf', 'cambriai.ttf',
    'candara.ttf', 'candarab.ttf', 'candaraz.ttf', 'candarai.ttf',
    'candaral.ttf', 'candarali.ttf', 'comic.ttf', 'comicbd.ttf', 'comicz.ttf',
    'comici.ttf', 'consola.ttf', 'consolai.ttf', 'constan.ttf', 'constanb.ttf',
    'constanz.ttf', 'constani.ttf', 'corbel.ttf', 'corbelb.ttf', 'corbelz.ttf',
    'corbeli.ttf', 'corbell.ttf', 'corbelli.ttf', 'cour.ttf', 'couri.ttf',
    'Deng.ttf', 'Dengb.ttf', 'Dengl.ttf', 'DejaVuSans.ttf',
    'DejaVuSansMono-BoldOblique.ttf', 'ebrima.ttf', 'ebrimabd.ttf',
    'simfang.ttf', 'framd.ttf', 'framdit.ttf', 'gadugi.ttf', 'gadugib.ttf',
    'Gabriola.ttf', 'georgia.ttf', 'georgiai.ttf', 'impact.ttf', 'Inkfree.ttf',
    'javatext.ttf', 'simkai.ttf', 'leelawui.ttf', 'leelauib.ttf',
    'leeluisl.ttf', 'LatoWeb*', 'LiberationSansNarrow-Regular.ttf',
    'LiberationSerif-Italic.ttf', 'lucon.TTF', 'l_10646.ttf', 'malgun.ttf',
    'malgunsl.ttf', 'meiryo.ttc', 'himalaya.ttf', 'MiriamMonoCLM-Bold.ttf',
    'msjh.ttc', 'msjhl.ttc', 'ntailu.ttf', 'ntailub.ttf', 'phagspa.ttf',
    'phagspab.ttf', 'micross.ttf', 'taile.ttf', 'taileb.ttf', 'msyh.ttc',
    'msyhl.ttc', 'msyi.ttf', 'mingliub.ttc', 'monbaiti.ttf', 'msgothic.ttc',
    'msmincho.ttc', 'mvboli.ttf', 'mmrtext.ttf', 'mmrtextb.ttf', 'Nirmala.ttf',
    'NirmalaB.ttf', 'NirmalaS.ttf', 'NotoSansJP-VF.ttf', 'NotoSerifJP-VF.ttf',
    'NotoSerifHebrew-Bold.ttf', 'NotoSansSC-VF.ttf', 'NotoSerifSC-VF.ttf',
    'NotoSerifLao-Bold.ttf', 'OUTLOOK.TTF', 'pala.ttf', 'palab.ttf',
    'palabi.ttf', 'palai.ttf', 'refsan.ttf', 'REFSPCL.TTF',
    'SansSerifCollection.ttf', 'segoepr.ttf', 'segoeprb.ttf', 'segoesc.ttf',
    'segoescb.ttf', 'seguihis.ttf', 'SegUIVar.ttf', 'simhei.ttf',
    'simsunb.ttf', 'SimsunExtG.ttf', 'SitkaVF.ttf', 'SitkaVF-Italic.ttf',
    'sylfaen.ttf', 'tahoma.ttf', 'times.ttf', 'timesi.ttf', 'trebuc.ttf',
    'trebucbd.ttf', 'trebucbi.ttf', 'trebucit.ttf', 'UDDigiKyokashoN-B.ttc',
    'UDDigiKyokashoN-R.ttc', 'YuGothB.ttc', 'YuGothL.ttc', 'YuGothM.ttc',
    'YuGothR.ttc', 'yumin.ttf', 'yumindb.ttf', 'yuminl.ttf', 'verdana.ttf',
    'verdanab.ttf', 'verdanaz.ttf', 'verdanai.ttf', 'Nirmala.ttc'
)

function Show-Usage {
    Write-Host ''
    Write-Host '============================================================'
    Write-Host ' RplSysFonts 使用说明'
    Write-Host '============================================================'
    Write-Host ''
    Write-Host '用途：'
    Write-Host '  比较定制字体和系统字体，只替换内容不一致或系统缺失的字体。'
    Write-Host '  同时按原 del 列表清理旧系统字体；如果某个字体在 fonts 目录'
    Write-Host '  有同名定制版本且内容一致，则保留不删。'
    Write-Host '  需要替换或清理的字体，会先修改所有者并授权，成功后再操作。'
    Write-Host '  比较结果保存在 CmpSysFonts.log：不存在时只做全量比较并写入'
    Write-Host '  结果，本次不替换；存在时直接按文件中的待办动作执行，每成功'
    Write-Host '  一个动作就删掉对应行。文件存在、没有待办动作且没有待完成'
    Write-Host '  注册表导入时直接跳过。删除该文件可强制重新比较（Windows'
    Write-Host '  更新或 fonts 更新后也需要）。'
    Write-Host '  任意一步异常都会立即中止并写入日志，剩余动作保留到下次运行。'
    Write-Host '  需要替换、清理或出错时，覆盖重建日志，只保留最近一次执行。'
    Write-Host '  全部一致且没有需要清理的旧字体时，不做任何修改，也不写日志。'
    Write-Host ''
    Write-Host '当前配置：'
    Write-Host "  定制字体目录: $SourceDir"
    Write-Host "  系统字体目录: $TargetDir"
    Write-Host "  日志文件:     $LogFile"
    Write-Host "  注册表文件:   $RegFile"
    Write-Host "  比较结果文件: $CompareFile"
    Write-Host ''
    Write-Host '用法：'
    Write-Host '  RplSysFonts.bat [参数]'
    Write-Host ''
    Write-Host '参数：'
    Write-Host '  --sync-only    仅复制系统目录中不存在的字体，不覆盖已有字体，'
    Write-Host '                 也不执行旧字体清理，不读取或修改比较结果文件。'
    Write-Host '  --help         显示本帮助信息并退出。'
    Write-Host ''
    Write-Host '可选参数：'
    Write-Host '  -SourceDir <目录>   覆盖默认的定制字体目录。'
    Write-Host '  -TargetDir <目录>   覆盖默认的系统字体目录。'
    Write-Host '  -LogFile <文件>     覆盖默认的日志文件路径。'
    Write-Host '  -RegFile <文件>     覆盖默认的字体注册表文件。'
    Write-Host '  -CompareFile <文件> 覆盖默认的比较结果文件。'
    Write-Host ''
    Write-Host '说明：'
    Write-Host '  修改所有者使用 takeown /f，授权使用 icacls 授予 Everyone'
    Write-Host '  完全控制；因此运行时需要管理员权限。'
    Write-Host "  比较结果文件: $CompareFile"
    Write-Host "  注册表导入标记: $RegistryPendingFlag"
    Write-Host ''
    Write-Host '退出码：0=比较完成/成功/无需处理，1=执行异常已中止，2=参数错误。'
    Write-Host '============================================================'
    Write-Host ''
}

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

function Get-FileSha256 {
    param([string]$Path)
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop).Hash
}

function Get-CopyErrorHint {
    param([string]$Message)
    if ($Message -match 'Access is denied|Access denied|is denied|拒绝访问|访问被拒绝|UnauthorizedAccess') {
        return "$Message（请确认以管理员身份运行）"
    }
    return $Message
}

function Invoke-NativeCommand {
    param(
        [string]$FilePath,
        [string[]]$ArgumentList
    )
    $previousErrorActionPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $outputLines = & $FilePath @ArgumentList 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) {
                $_.Exception.Message
            } else {
                $_.ToString()
            }
        }
        $exitCode = $LASTEXITCODE
        $output = (@($outputLines) -join "`n").Trim()
    } finally {
        $ErrorActionPreference = $previousErrorActionPreference
    }
    return [pscustomobject]@{ ExitCode = $exitCode; Output = $output }
}

function Set-FontOwnership {
    param([string]$Path)
    $takeownExe = Join-Path $env:SystemRoot 'System32\takeown.exe'
    $icaclsExe  = Join-Path $env:SystemRoot 'System32\icacls.exe'

    $takeownResult = Invoke-NativeCommand -FilePath $takeownExe -ArgumentList @('/f', $Path)
    if ($takeownResult.ExitCode -ne 0) {
        $takeownOutput = ($takeownResult.Output -replace '\r?\n', ' ').Trim()
        if (-not $takeownOutput) { $takeownOutput = '无错误输出' }
        throw ('takeown 修改所有者失败（退出码 {0}）: {1}' -f $takeownResult.ExitCode, $takeownOutput)
    }

    $icaclsResult = Invoke-NativeCommand -FilePath $icaclsExe -ArgumentList @($Path, '/grant', 'Everyone:F', '/Q')
    if ($icaclsResult.ExitCode -ne 0) {
        $icaclsOutput = ($icaclsResult.Output -replace '\r?\n', ' ').Trim()
        if (-not $icaclsOutput) { $icaclsOutput = '无错误输出' }
        throw ('icacls 授予 Everyone 完全控制失败（退出码 {0}）: {1}' -f $icaclsResult.ExitCode, $icaclsOutput)
    }
}

function Start-FontLog {
    param([datetime]$StartedAt)
    $logDirectory = Split-Path -Parent $LogFile
    if ($logDirectory -and -not (Test-Path -LiteralPath $logDirectory -PathType Container)) {
        $null = New-Item -Path $logDirectory -ItemType Directory -Force -ErrorAction Stop
    }
    $modeText = if ($SyncOnly) { '仅同步缺失字体' } else { '按需替换 + 清理旧字体' }
    $header = @(
        '================================================='
        (' 任务启动于: ' + $StartedAt.ToString('yyyy-MM-dd HH:mm:ss'))
        (' 源目录: ' + $SourceDir)
        (' 目标目录: ' + $TargetDir)
        (' 模式: ' + $modeText)
        '================================================='
        ''
    )
    Set-Content -LiteralPath $LogFile -Value $header -Encoding UTF8 -ErrorAction Stop
}

function Add-FontLog {
    param([string]$Text = '')
    if ([string]::IsNullOrEmpty($Text)) {
        $line = ''
    } else {
        $line = ('{0} {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text)
    }
    Add-Content -LiteralPath $LogFile -Value $line -Encoding UTF8 -ErrorAction Stop
}

function Set-TargetReady {
    param([string]$Name, [string]$Path)
    Set-FontOwnership -Path $Path
    Add-FontLog ('[权限] {0}: 已修改所有者并授予 Everyone 完全控制。' -f $Name)
}

function Copy-FontFile {
    param([pscustomobject]$Difference)
    if (-not (Test-Path -LiteralPath $XcopyExe -PathType Leaf)) {
        throw "xcopy.exe 不存在: $XcopyExe"
    }

    # 使用 xcopy 覆盖字体文件；目标参数必须是字体目录，不能是目标文件路径，
    # 否则目标文件不存在时 xcopy 会等待用户确认“文件还是目录”。
    $xcopyResult = Invoke-NativeCommand -FilePath $XcopyExe -ArgumentList @(
        $Difference.SourcePath,
        $TargetDir,
        '/Y',
        '/R',
        '/H',
        '/C',
        '/E'
    )
    if ($xcopyResult.ExitCode -ne 0) {
        $xcopyOutput = ($xcopyResult.Output -replace '\r?\n', ' ').Trim()
        if (-not $xcopyOutput) { $xcopyOutput = '无错误输出' }
        throw ('xcopy 复制字体失败（退出码 {0}）: {1} | {2}' -f
            $xcopyResult.ExitCode, $Difference.Name, $xcopyOutput)
    }

    $sourceHash = Get-FileSha256 $Difference.SourcePath
    $targetHash = Get-FileSha256 $Difference.TargetPath
    if ($sourceHash -ne $targetHash) {
        throw ('复制后 SHA-256 校验不一致: {0}' -f $Difference.Name)
    }
}

function Read-FontActions {
    param([string]$Path)
    $script:Actions = New-Object System.Collections.Generic.List[object]
    $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop)
    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) { continue }
        $trim = $line.Trim()
        if ($trim -match '^(DELETE|REPLACE)\|(.+)$') {
            $script:Actions.Add([pscustomobject]@{
                Action = $Matches[1]
                Name   = $Matches[2]
            })
        } else {
            throw "比较结果文件格式无效: $trim"
        }
    }
}

function Write-FontActions {
    param([System.Collections.Generic.List[object]]$ActionList)
    $directory = Split-Path -Parent $CompareFile
    if ($directory -and -not (Test-Path -LiteralPath $directory -PathType Container)) {
        $null = New-Item -Path $directory -ItemType Directory -Force -ErrorAction Stop
    }
    $lines = New-Object System.Collections.Generic.List[string]
    foreach ($Item in $ActionList) {
        $lines.Add(('{0}|{1}' -f $Item.Action, $Item.Name))
    }
    if ($lines.Count -eq 0) {
        Set-Content -LiteralPath $CompareFile -Value '' -Encoding UTF8 -ErrorAction Stop
    } else {
        Set-Content -LiteralPath $CompareFile -Value $lines -Encoding UTF8 -ErrorAction Stop
    }
}

function Set-RegistryImportPending {
    if (-not (Test-Path -LiteralPath $RegistryPendingFlag -PathType Leaf)) {
        Set-Content -LiteralPath $RegistryPendingFlag -Value 'pending' -Encoding ASCII -ErrorAction Stop
    }
}

function Invoke-FontAction {
    param([pscustomobject]$Action)
    $sourcePath = Join-Path $SourceDir $Action.Name
    $targetPath = Join-Path $TargetDir $Action.Name

    if ($Action.Action -eq 'DELETE') {
        $script:CurrentOperation = "删除旧字体 $($Action.Name)"
        if (Test-Path -LiteralPath $targetPath -PathType Leaf) {
            Set-TargetReady -Name $Action.Name -Path $targetPath
            Remove-Item -LiteralPath $targetPath -Force -ErrorAction Stop
        }
        return
    }

    if ($Action.Action -eq 'REPLACE') {
        if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
            throw "定制字体不存在: $sourcePath"
        }
        Set-RegistryImportPending
        if (Test-Path -LiteralPath $targetPath -PathType Leaf) {
            $script:CurrentOperation = "修改所有者 $($Action.Name)"
            Set-TargetReady -Name $Action.Name -Path $targetPath
        }
        $script:CurrentOperation = "替换字体 $($Action.Name)"
        Copy-FontFile -Difference ([pscustomobject]@{
            Name       = $Action.Name
            SourcePath = $sourcePath
            TargetPath = $targetPath
            Reason     = ''
        })
        return
    }

    throw "未知字体动作: $($Action.Action)"
}

function Import-FontRegistry {
    $script:CurrentOperation = '导入字体注册表'
    Add-FontLog ('导入注册表: ' + $RegFile)
    $regResult = Invoke-NativeCommand -FilePath $RegExe -ArgumentList @('import', $RegFile, '/reg:64')
    if ($regResult.ExitCode -ne 0) {
        $regOutput = ($regResult.Output -replace '\r?\n', ' ').Trim()
        if (-not $regOutput) { $regOutput = '无错误输出' }
        throw ('reg import 失败（退出码 {0}）: {1}' -f $regResult.ExitCode, $regOutput)
    }
    Add-FontLog '[导入成功] 字体注册表已导入。'
    if (Test-Path -LiteralPath $RegistryPendingFlag -PathType Leaf) {
        Remove-Item -LiteralPath $RegistryPendingFlag -Force -ErrorAction Stop
        Add-FontLog '注册表导入标记已清除。'
    }
}

if ($ShowHelp) {
    Show-Usage
    exit 0
}

if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
    Write-Host "源目录不存在: $SourceDir" -ForegroundColor Red
    exit 2
}
if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
    Write-Host "目标目录不存在: $TargetDir" -ForegroundColor Red
    exit 2
}

$StartTime = Get-Date
$LogStarted = $false
$CurrentOperation = '初始化'

try {
$Actions = New-Object System.Collections.Generic.List[object]
$DidFullCompare = $false
$CompareOnly = $false
$CustomFonts = @()
$Differences = New-Object System.Collections.Generic.List[object]
$DeleteCandidates = New-Object System.Collections.Generic.List[object]
$MatchedCustomNames = @{}
$CustomByName = @{}
$ProtectedDeleteCount = 0
$Index = 0

if ($SyncOnly) {
    $CurrentOperation = '读取定制字体目录'
    $CustomFonts = @(Get-ChildItem -LiteralPath $SourceDir -File -Force -ErrorAction Stop |
        Where-Object { $_.Extension -in $FontExtensions })
    if ($CustomFonts.Count -eq 0) {
        throw "源目录中没有找到 .ttf/.ttc/.otf/.otc 字体文件: $SourceDir"
    }

    foreach ($Custom in $CustomFonts) {
        $Index++
        $CurrentOperation = "检查字体 $($Custom.Name)"
        Write-Progress -Activity '检查系统字体' -Status $Custom.Name `
            -PercentComplete ([int](100 * $Index / $CustomFonts.Count))

        $TargetPath = Join-Path $TargetDir $Custom.Name
        if (-not (Test-Path -LiteralPath $TargetPath -PathType Leaf)) {
            $Actions.Add([pscustomobject]@{ Action = 'REPLACE'; Name = $Custom.Name })
        }
    }
    Write-Progress -Activity '检查系统字体' -Completed

    if ($Actions.Count -eq 0) {
        Write-Host "所有 $($CustomFonts.Count) 个定制字体都已在系统目录中，无需处理，不写入日志。" -ForegroundColor Green
        exit 0
    }
} else {
    if (Test-Path -LiteralPath $CompareFile -PathType Leaf) {
        $CurrentOperation = '读取比较结果文件'
        Read-FontActions -Path $CompareFile
        if ($Actions.Count -eq 0 -and -not (Test-Path -LiteralPath $RegistryPendingFlag -PathType Leaf)) {
            Write-Host '比较结果文件存在且没有待处理动作，直接跳过，不写入日志。' -ForegroundColor Green
            exit 0
        }
    } else {
        $DidFullCompare = $true
        $CurrentOperation = '读取定制字体目录'
        $CustomFonts = @(Get-ChildItem -LiteralPath $SourceDir -File -Force -ErrorAction Stop |
            Where-Object { $_.Extension -in $FontExtensions })
        if ($CustomFonts.Count -eq 0) {
            throw "源目录中没有找到 .ttf/.ttc/.otf/.otc 字体文件: $SourceDir"
        }

        $CustomByName = @{}
        foreach ($Custom in $CustomFonts) { $CustomByName[$Custom.Name] = $Custom }

        foreach ($Custom in $CustomFonts) {
            $Index++
            $CurrentOperation = "比较字体 $($Custom.Name)"
            Write-Progress -Activity '比较系统字体' -Status $Custom.Name `
                -PercentComplete ([int](100 * $Index / $CustomFonts.Count))

            $TargetPath = Join-Path $TargetDir $Custom.Name
            if (-not (Test-Path -LiteralPath $TargetPath -PathType Leaf)) {
                $Differences.Add([pscustomobject]@{
                    Name         = $Custom.Name
                    Reason       = '系统缺失'
                    SourcePath   = $Custom.FullName
                    TargetPath   = $TargetPath
                    SourceLength = $Custom.Length
                    TargetLength = $null
                })
                continue
            }

            $TargetInfo = Get-Item -LiteralPath $TargetPath -Force -ErrorAction Stop
            if ($Custom.Length -ne $TargetInfo.Length) {
                $Differences.Add([pscustomobject]@{
                    Name         = $Custom.Name
                    Reason       = '大小不同'
                    SourcePath   = $Custom.FullName
                    TargetPath   = $TargetPath
                    SourceLength = $Custom.Length
                    TargetLength = $TargetInfo.Length
                })
                continue
            }

            if ((Get-FileSha256 $Custom.FullName) -ne (Get-FileSha256 $TargetPath)) {
                $Differences.Add([pscustomobject]@{
                    Name         = $Custom.Name
                    Reason       = '内容不同'
                    SourcePath   = $Custom.FullName
                    TargetPath   = $TargetPath
                    SourceLength = $Custom.Length
                    TargetLength = $TargetInfo.Length
                })
            } else {
                $MatchedCustomNames[$Custom.Name] = $true
            }
        }
        Write-Progress -Activity '比较系统字体' -Completed

        # 根据原 del 列表找出需要清理的旧系统字体，但要保护内容一致的定制版本。
        $LegacyDeleteExact = @{}
        $LegacyDeleteWildcards = @()
        foreach ($Name in $LegacyDeleteNames) {
            if ($Name -match '[*?]') {
                $LegacyDeleteWildcards += $Name
            } else {
                $LegacyDeleteExact[$Name] = $true
            }
        }

        $CurrentOperation = '扫描系统字体目录'
        $SystemFonts = @(Get-ChildItem -LiteralPath $TargetDir -File -Force -ErrorAction Stop |
            Where-Object { $_.Extension -in $FontExtensions })

        foreach ($SystemFont in $SystemFonts) {
            $CurrentOperation = "检查旧字体 $($SystemFont.Name)"
            $isDeleteTarget = $LegacyDeleteExact.ContainsKey($SystemFont.Name)
            if (-not $isDeleteTarget) {
                foreach ($Pattern in $LegacyDeleteWildcards) {
                    if ($SystemFont.Name -like $Pattern) {
                        $isDeleteTarget = $true
                        break
                    }
                }
            }
            if (-not $isDeleteTarget) { continue }

            if ($CustomByName.ContainsKey($SystemFont.Name)) {
                if ($MatchedCustomNames.ContainsKey($SystemFont.Name)) {
                    $ProtectedDeleteCount++
                    continue
                }
            }

            $DeleteCandidates.Add([pscustomobject]@{
                Name       = $SystemFont.Name
                TargetPath = $SystemFont.FullName
            })
        }

        foreach ($Item in ($DeleteCandidates | Sort-Object Name)) {
            $Actions.Add([pscustomobject]@{ Action = 'DELETE'; Name = $Item.Name })
        }
        foreach ($Item in ($Differences | Sort-Object Name)) {
            $Actions.Add([pscustomobject]@{ Action = 'REPLACE'; Name = $Item.Name })
        }

        $CurrentOperation = '写入比较结果文件'
        Write-FontActions -ActionList $Actions

        if ($Actions.Count -eq 0) {
            Write-Host "所有 $($CustomFonts.Count) 个定制字体都与系统一致，且没有需要清理的旧字体；已生成空的比较结果文件，不写入日志。" -ForegroundColor Green
            exit 0
        }
        $CompareOnly = $true
    }
}

$RegistryPending = Test-Path -LiteralPath $RegistryPendingFlag -PathType Leaf
$HasReplaceAction = $false
foreach ($Action in $Actions) {
    if ($Action.Action -eq 'REPLACE') { $HasReplaceAction = $true; break }
}

if (-not $CompareOnly -and ($HasReplaceAction -or $RegistryPending)) {
    $CurrentOperation = '检查字体注册表文件'
    if (-not (Test-Path -LiteralPath $RegFile -PathType Leaf)) {
        throw "字体注册表文件不存在: $RegFile"
    }
    if (-not (Test-Path -LiteralPath $RegExe -PathType Leaf)) {
        throw "reg.exe 不存在: $RegExe"
    }
}

$CurrentOperation = '写入日志'
Start-FontLog -StartedAt $StartTime
$LogStarted = $true

$CurrentOperation = '记录检查结果'
if ($SyncOnly) {
    Add-FontLog ('检查完成: 共 {0} 个定制字体，发现 {1} 个系统缺失。' -f $CustomFonts.Count, $Actions.Count)
} elseif ($DidFullCompare) {
    Add-FontLog ('检查完成: 共 {0} 个定制字体，发现 {1} 个不一致或缺失。' -f $CustomFonts.Count, $Differences.Count)
    Add-FontLog ('旧字体清理: 需要删除 {0} 个；del 列表中与定制版一致而保留 {1} 个。' -f
        $DeleteCandidates.Count, $ProtectedDeleteCount)

    if ($DeleteCandidates.Count -gt 0) {
        Add-FontLog ''
        Add-FontLog ('[待清理旧字体] {0} 个:' -f $DeleteCandidates.Count)
        foreach ($Item in ($DeleteCandidates | Sort-Object Name)) {
            Add-FontLog ('[待删除] {0}' -f $Item.Name)
        }
    }

    if ($Differences.Count -gt 0) {
        Add-FontLog ''
        foreach ($Item in ($Differences | Sort-Object Name)) {
            $targetSizeText = '-'
            if ($null -ne $Item.TargetLength) { $targetSizeText = Format-ByteSize $Item.TargetLength }
            Add-FontLog ('[{0}] {1} | 定制版 {2} | 系统版 {3}' -f
                $Item.Reason, $Item.Name, (Format-ByteSize $Item.SourceLength), $targetSizeText)
        }
    }
} else {
    Add-FontLog ('使用比较结果文件: {0}，剩余 {1} 个动作。' -f $CompareFile, $Actions.Count)
}
if ($RegistryPending) {
    Add-FontLog '检测到待完成的注册表导入标记。'
}

if ($Actions.Count -gt 0) {
    Add-FontLog ''
    Add-FontLog ('[待处理字体动作] {0} 个:' -f $Actions.Count)
    foreach ($Action in $Actions) {
        Add-FontLog ('[{0}] {1}' -f $Action.Action, $Action.Name)
    }
}

if ($CompareOnly) {
    Add-FontLog ''
    Add-FontLog '================================================='
    Add-FontLog (' 比较结果已写入: ' + $CompareFile)
    Add-FontLog ' 本次只完成比较，未替换、未删除字体，也未导入注册表。'
    Add-FontLog (' 请重启后由计划任务按比较结果执行；剩余动作 {0} 个。' -f $Actions.Count)
    Add-FontLog '================================================='
    Write-Host "比较完成，已写入 $CompareFile（$($Actions.Count) 个动作）；本次不执行替换/删除，请重启。" -ForegroundColor Yellow
    exit 0
}

$Cleaned = 0
$Replaced = 0
if ($Actions.Count -gt 0) {
    Add-FontLog ''
    Add-FontLog '开始执行字体动作...'
    while ($Actions.Count -gt 0) {
        $Action = $Actions[0]
        $CurrentOperation = "执行 $($Action.Action) $($Action.Name)"
        Invoke-FontAction -Action $Action
        if ($Action.Action -eq 'DELETE') {
            $Cleaned++
            Add-FontLog ('[删除成功] {0}' -f $Action.Name)
        } else {
            $Replaced++
            Add-FontLog ('[替换成功] {0}' -f $Action.Name)
        }
        $Actions.RemoveAt(0)
        if (-not $SyncOnly) {
            $CurrentOperation = '更新比较结果文件'
            Write-FontActions -ActionList $Actions
        }
    }
}

$registryText = '未执行（没有替换字体）'
if (Test-Path -LiteralPath $RegistryPendingFlag -PathType Leaf) {
    Import-FontRegistry
    $registryText = '成功'
}

Add-FontLog ''
Add-FontLog '================================================='
Add-FontLog (' 任务执行完毕于: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
Add-FontLog (' 处理结果: 替换 {0} 个；删除 {1} 个；注册表导入: {2}；比较结果文件剩余动作: {3} 个。' -f
    $Replaced, $Cleaned, $registryText, $Actions.Count)
Add-FontLog '================================================='

Write-Host "字体处理完成: 替换 $Replaced 个，删除 $Cleaned 个字体，注册表导入: $registryText。日志: $LogFile" -ForegroundColor Green
exit 0
} catch {
    $failureRecord = $_
    $errorMessage = $failureRecord.Exception.Message
    $scriptLine = $failureRecord.InvocationInfo.ScriptLineNumber
    $lineText = ''
    if ($failureRecord.InvocationInfo.Line) {
        $lineText = $failureRecord.InvocationInfo.Line.Trim()
    }

    $logWritten = $false
    try {
        if (-not $LogStarted) {
            Start-FontLog -StartedAt $StartTime
            $LogStarted = $true
        }
        Add-FontLog ''
        Add-FontLog '================================================='
        Add-FontLog (' [中止] 操作: ' + $CurrentOperation)
        Add-FontLog (' 错误: ' + (Get-CopyErrorHint $errorMessage))
        if ($scriptLine) { Add-FontLog (' 脚本行号: ' + $scriptLine) }
        if ($lineText) { Add-FontLog (' 出错命令: ' + $lineText) }
        Add-FontLog (' 任务中止于: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))
        Add-FontLog '================================================='
        $logWritten = $true
    } catch {
        Write-Host "无法写入失败日志: $($_.Exception.Message)" -ForegroundColor Red
    }

    Write-Host "脚本执行失败，已中止: $errorMessage" -ForegroundColor Red
    if ($logWritten) { Write-Host "详情见日志: $LogFile" -ForegroundColor Red }
    exit 1
}
