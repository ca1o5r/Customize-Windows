#Requires -Version 5.1
<#
.SYNOPSIS
    比较 C:\Windows\Fonts 中的系统字体与项目 fonts 目录中的定制字体。

.DESCRIPTION
    只比较两边同名的字体文件，并按 SHA-256 判断内容是否一致：
      - 不一致：系统里存在同名文件，但不是 fonts 目录里的定制版本
                （通常是 Windows 更新把它还原了）。
      - 系统缺失：fonts 目录里有，但系统字体目录里没有同名文件。
      - 系统独有：系统里有，但 fonts 目录里没有同名文件；按要求跳过，不比较。
    系统目录里的 .fon 等非 TTF/TTC/OTF/OTC 文件不参与比较。

    退出码：0 = 所有定制字体都在系统里且一致；1 = 存在不一致或系统缺失；2 = 路径错误。

.PARAMETER SystemFontsDir
    系统字体目录，默认为 C:\Windows\Fonts。

.PARAMETER CustomFontsDir
    定制字体目录，默认为项目根目录下的 fonts。

.PARAMETER ShowMatching
    额外列出与定制版本一致的系统字体。默认只列出有差异的字体。

.EXAMPLE
    .\scripts\CompareSystemFonts.ps1

    比较全部定制字体，只显示不一致和系统缺失的字体。

.EXAMPLE
    .\scripts\CompareSystemFonts.ps1 -ShowMatching

    同时列出内容一致的系统字体。
#>
[CmdletBinding()]
param(
    [string]$SystemFontsDir = (Join-Path $env:WINDIR 'Fonts'),

    [string]$CustomFontsDir,

    [switch]$ShowMatching
)

$ErrorActionPreference = 'Stop'

$Root = $PSScriptRoot
# 脚本放在 scripts\ 下时，项目根目录是上一级（fonts\ 在根目录）
if ((Split-Path -Leaf $Root) -eq 'scripts') { $Root = Split-Path -Parent $Root }
if (-not $CustomFontsDir) { $CustomFontsDir = Join-Path $Root 'fonts' }

$FontExtensions = @('.ttf', '.ttc', '.otf', '.otc')

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

if (-not (Test-Path -LiteralPath $SystemFontsDir -PathType Container)) {
    Write-Host "系统字体目录不存在: $SystemFontsDir" -ForegroundColor Red
    exit 2
}
if (-not (Test-Path -LiteralPath $CustomFontsDir -PathType Container)) {
    Write-Host "定制字体目录不存在: $CustomFontsDir" -ForegroundColor Red
    exit 2
}

$CustomFonts = @(Get-ChildItem -LiteralPath $CustomFontsDir -File -Force |
    Where-Object { $_.Extension -in $FontExtensions })
$SystemFonts = @(Get-ChildItem -LiteralPath $SystemFontsDir -File -Force |
    Where-Object { $_.Extension -in $FontExtensions })

if ($CustomFonts.Count -eq 0) {
    Write-Host "定制字体目录中没有找到 .ttf/.ttc/.otf/.otc 文件: $CustomFontsDir" -ForegroundColor Red
    exit 2
}

$SystemByName = @{}
foreach ($Font in $SystemFonts) { $SystemByName[$Font.Name] = $Font }
$CustomByName = @{}
foreach ($Font in $CustomFonts) { $CustomByName[$Font.Name] = $Font }

$Mismatches = New-Object System.Collections.Generic.List[object]
$Missing    = New-Object System.Collections.Generic.List[object]
$Matches    = New-Object System.Collections.Generic.List[object]
$Skipped    = 0
$Index      = 0

Write-Host ''
Write-Host "系统字体目录: $SystemFontsDir"
Write-Host "定制字体目录: $CustomFontsDir"
Write-Host "待检查定制字体: $($CustomFonts.Count) 个"
Write-Host ''

foreach ($Custom in $CustomFonts) {
    $Index++
    Write-Progress -Activity '比较系统字体' -Status $Custom.Name `
        -PercentComplete ([int](100 * $Index / $CustomFonts.Count))

    $System = $SystemByName[$Custom.Name]
    if (-not $System) {
        # 定制字体在系统里没有同名文件：记为“系统缺失”，不做哈希。
        $Missing.Add([pscustomobject]@{
            Name         = $Custom.Name
            CustomBytes  = $Custom.Length
            CustomTime   = $Custom.LastWriteTime
        })
        continue
    }

    $Reason = $null
    if ($Custom.Length -ne $System.Length) {
        # 大小不同时无需读取内容即可判定不一致。
        $Reason = '大小不同'
    } else {
        $CustomHash = (Get-FileHash -LiteralPath $Custom.FullName -Algorithm SHA256).Hash
        $SystemHash = (Get-FileHash -LiteralPath $System.FullName -Algorithm SHA256).Hash
        if ($CustomHash -ne $SystemHash) { $Reason = '内容不同' }
    }

    if ($Reason) {
        $Mismatches.Add([pscustomobject]@{
            Name           = $System.Name
            CustomBytes    = $Custom.Length
            SystemBytes    = $System.Length
            SystemModified = $System.LastWriteTime
            Reason         = $Reason
        })
    } else {
        $Matches.Add([pscustomobject]@{
            Name           = $System.Name
            Bytes          = $System.Length
            SystemModified = $System.LastWriteTime
        })
    }
}
Write-Progress -Activity '比较系统字体' -Completed

# 系统里有、但 fonts 目录里没有同名文件的字体：按要求跳过。
$Skipped = @($SystemFonts | Where-Object { -not $CustomByName.ContainsKey($_.Name) }).Count

Write-Host ''
if ($Mismatches.Count -gt 0) {
    Write-Host "[不一致] 系统字体不是定制版本: $($Mismatches.Count) 个" -ForegroundColor Yellow
    foreach ($Item in ($Mismatches | Sort-Object Name)) {
        Write-Host ('  {0,-24} {1,-8} 定制版: {2,-10} 系统版: {3,-10} 系统修改时间: {4}' -f
            $Item.Name, $Item.Reason, (Format-ByteSize $Item.CustomBytes),
            (Format-ByteSize $Item.SystemBytes), $Item.SystemModified.ToString('yyyy-MM-dd HH:mm:ss'))
    }
} else {
    Write-Host '[不一致] 无（所有同名系统字体都与定制版本一致）' -ForegroundColor Green
}

if ($Missing.Count -gt 0) {
    Write-Host "[系统缺失] 定制字体在系统目录中不存在: $($Missing.Count) 个" -ForegroundColor Yellow
    foreach ($Item in ($Missing | Sort-Object Name)) {
        Write-Host ('  {0,-24} 定制版: {1}' -f $Item.Name, (Format-ByteSize $Item.CustomBytes))
    }
} else {
    Write-Host '[系统缺失] 无' -ForegroundColor Green
}

if ($ShowMatching) {
    Write-Host "[一致] 系统字体与定制版本相同: $($Matches.Count) 个" -ForegroundColor Green
    foreach ($Item in ($Matches | Sort-Object Name)) {
        Write-Host ('  {0,-24} 大小: {1,-10} 系统修改时间: {2}' -f
            $Item.Name, (Format-ByteSize $Item.Bytes), $Item.SystemModified.ToString('yyyy-MM-dd HH:mm:ss'))
    }
}

Write-Host ("检查完成: 共 {0} 个定制字体，一致 {1} 个，不一致 {2} 个，系统缺失 {3} 个。系统独有、无定制版本而跳过的字体 {4} 个。" -f
    $CustomFonts.Count, $Matches.Count, $Mismatches.Count, $Missing.Count, $Skipped)

if ($Mismatches.Count -gt 0 -or $Missing.Count -gt 0) { exit 1 }
exit 0
