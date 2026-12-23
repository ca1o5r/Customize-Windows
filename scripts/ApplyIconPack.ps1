#Requires -Version 5.1
<#
.SYNOPSIS
    把 Cashew-Icon-Pack 里的 PNG 图标转成多尺寸 ICO，并应用到任务栏 / 开始菜单的快捷方式。

.DESCRIPTION
    图标对应关系取自 Cashew-Icon-Pack 的 appfilter.xml（Android 包名 -> drawable 名）。
    生成的 ico 固定放在本脚本同级 icons\ 目录下（.lnk 里存的是绝对路径，不能移动）。

.PARAMETER Scope
    User     只改当前用户（任务栏 + 用户开始菜单），不需要提权。默认。
    Machine  只改 C:\ProgramData 下的全局开始菜单，需要管理员。
    All      两者都改，需要管理员。

.PARAMETER Rebuild
    重新从图标包生成 icons\*.ico（不指定则沿用已有 ico）。

.PARAMETER Refresh
    刷新图标缓存并重启 explorer，让任务栏 / 开始菜单立刻生效。

.EXAMPLE
    .\ApplyIconPack.ps1 -Rebuild
    生成 ico 并应用到当前用户。

.EXAMPLE
    .\ApplyIconPack.ps1 -Scope All -Refresh
    以管理员身份改全部（脚本会自动请求 UAC 提权）。
#>
[CmdletBinding()]
param(
    [ValidateSet('User', 'Machine', 'All')]
    [string]$Scope = 'User',

    [switch]$Rebuild,

    [switch]$Refresh,

    [string]$IconPack = 'C:\Workspaces\Android\Cashew-Icon-Pack\app\src\main\res\drawable-nodpi'
)

$ErrorActionPreference = 'Stop'

$Root      = $PSScriptRoot
# 脚本放在 scripts\ 下时，项目根目录是上一级（icons\ 在根目录）
if ((Split-Path -Leaf $Root) -eq 'scripts') { $Root = Split-Path -Parent $Root }
$IconsDir  = Join-Path $Root 'icons'
$TaskBar   = Join-Path $env:APPDATA 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
$SMUser    = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$SMMachine = Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'
$IcoSizes  = @(16, 24, 32, 48, 64, 128, 256)

# ---------------------------------------------------------------------------
# 程序 -> 图标源文件。Pkg 列是 appfilter.xml 里的 Android 包名，仅供对照。
# Exe 为空表示按快捷方式文件名匹配（File Explorer 的 .lnk 没有 TargetPath）。
# ---------------------------------------------------------------------------
$Map = @(
    @{ Ico = 'firefox.ico';      Src = 'firefox_1.png';                Exe = 'firefox.exe';            Pkg = 'org.mozilla.firefox' }
    @{ Ico = 'telegram.ico';     Src = 'telegram.png';                 Exe = 'Telegram.exe';           Pkg = 'org.telegram.messenger' }
    @{ Ico = 'wechat.ico';       Src = 'tencent_wechat.png';           Exe = 'Weixin.exe';             Pkg = 'com.tencent.mm' }
    @{ Ico = 'excel.ico';        Src = 'excel.png';                    Exe = 'EXCEL.EXE';              Pkg = 'com.microsoft.office.excel' }
    @{ Ico = 'word.ico';         Src = 'word.png';                     Exe = 'WINWORD.EXE';            Pkg = 'com.microsoft.office.word' }
    @{ Ico = 'powerpoint.ico';   Src = 'powerpoint.png';               Exe = 'POWERPNT.EXE';           Pkg = 'com.microsoft.office.powerpoint' }
    @{ Ico = 'onenote.ico';      Src = 'onenote.png';                  Exe = 'ONENOTE.EXE';            Pkg = 'com.microsoft.office.onenote' }
    @{ Ico = 'edge.ico';         Src = 'microsoft_edge.png';           Exe = 'msedge.exe';             Pkg = 'com.microsoft.emmx' }
    @{ Ico = 'google_drive.ico'; Src = 'google_drive.png';             Exe = 'GoogleDriveFS.exe';      Pkg = 'com.google.android.apps.docs' }
    @{ Ico = 'onedrive.ico';     Src = 'onedrive.png';                 Exe = 'OneDrive.exe';           Pkg = 'com.microsoft.skydrive' }
    @{ Ico = 'voov.ico';         Src = 'voov.png';                     Exe = 'voovmeetingapp.exe';     Pkg = 'com.tencent.voov' }
    @{ Ico = 'awesun.ico';       Src = 'sunlogin_remote_control.png';  Exe = 'AweSun.exe';             Pkg = 'com.oray.sunlogin' }
    @{ Ico = 'yunzhijia.ico';    Src = 'yun__zhi__jia.png';            Exe = 'CloudHub.exe';           Pkg = 'com.kdweibo.client' }
    @{ Ico = 'deepseek.ico';     Src = 'deepseek.png';                 Exe = 'DeepSeek Harness.exe';   Pkg = 'com.deepseek.chat' }
    @{ Ico = 'lingee.ico';       Src = 'cortana.png';                  Exe = 'Kingdee Lingee.exe';     Pkg = 'com.kingdee.lingee' }
    @{ Ico = 'txvpn.ico';        Src = 'txvpn.png';                    Exe = 'PanGPA.exe';             Pkg = '(无映射，手动指定)' }
    @{ Ico = 'damon_ps2.ico';    Src = 'damon_ps2.png';                Exe = 'iNode Client.exe';       Pkg = 'com.damonplay.damonps2.pro.ppsspp' }
    @{ Ico = 'cardboard.ico';    Src = 'cardboard.png';                Exe = 'Code.exe';               Pkg = 'com.google.samples.apps.cardboarddemo' }
    @{ Ico = 'nova_launcher.ico'; Src = 'nova_launcher.png';            Exe = 'VirtualBoxVM.exe';       Pkg = 'com.teslacoilsw.launcher' }
    @{ Ico = 'explorer.ico';     Src = 'oneplus_filemanager.png';      Exe = '';                       Pkg = 'me.zhanghai.android.files' }
)

# 便笺也指向 ONENOTE.EXE，但它是"便笺"，不该套 OneNote 图标
$SkipNames = @('Sticky Notes (new).lnk')

# ---------------------------------------------------------------------------
# 多尺寸 ICO 写入（32bpp BMP 条目 + 256 用 PNG 压缩）
# ---------------------------------------------------------------------------
$IcoWriterSource = @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;

public static class IcoWriter
{
    public static void Write(string pngPath, string icoPath, int[] sizes)
    {
        var frames = new List<byte[]>();
        using (var src = Image.FromFile(pngPath))
        {
            foreach (var s in sizes)
            {
                using (var bmp = new Bitmap(s, s, PixelFormat.Format32bppArgb))
                {
                    using (var g = Graphics.FromImage(bmp))
                    {
                        g.Clear(Color.Transparent);
                        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
                        g.SmoothingMode = SmoothingMode.HighQuality;
                        g.CompositingQuality = CompositingQuality.HighQuality;
                        g.DrawImage(src, new Rectangle(0, 0, s, s));
                    }
                    frames.Add(s >= 256 ? ToPng(bmp) : ToDib(bmp));
                }
            }
        }

        using (var fs = new FileStream(icoPath, FileMode.Create, FileAccess.Write))
        using (var bw = new BinaryWriter(fs))
        {
            bw.Write((ushort)0);
            bw.Write((ushort)1);
            bw.Write((ushort)sizes.Length);
            int offset = 6 + 16 * sizes.Length;
            for (int i = 0; i < sizes.Length; i++)
            {
                int s = sizes[i];
                bw.Write((byte)(s >= 256 ? 0 : s));
                bw.Write((byte)(s >= 256 ? 0 : s));
                bw.Write((byte)0);
                bw.Write((byte)0);
                bw.Write((ushort)1);
                bw.Write((ushort)32);
                bw.Write(frames[i].Length);
                bw.Write(offset);
                offset += frames[i].Length;
            }
            foreach (var f in frames) bw.Write(f);
        }
    }

    static byte[] ToPng(Bitmap bmp)
    {
        using (var ms = new MemoryStream())
        {
            bmp.Save(ms, ImageFormat.Png);
            return ms.ToArray();
        }
    }

    static byte[] ToDib(Bitmap bmp)
    {
        int w = bmp.Width;
        int h = bmp.Height;
        var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        byte[] px = new byte[data.Stride * h];
        Marshal.Copy(data.Scan0, px, 0, px.Length);
        bmp.UnlockBits(data);

        int maskRow = ((w + 31) / 32) * 4;
        using (var ms = new MemoryStream())
        using (var bw = new BinaryWriter(ms))
        {
            bw.Write(40);
            bw.Write(w);
            bw.Write(h * 2);
            bw.Write((ushort)1);
            bw.Write((ushort)32);
            bw.Write(0);
            bw.Write(w * h * 4 + maskRow * h);
            bw.Write(0);
            bw.Write(0);
            bw.Write(0);
            bw.Write(0);
            for (int y = h - 1; y >= 0; y--) bw.Write(px, y * data.Stride, w * 4);
            bw.Write(new byte[maskRow * h]);
            bw.Flush();
            return ms.ToArray();
        }
    }
}
'@

$IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)

$NeedAdmin = $Scope -in @('Machine', 'All')

if ($NeedAdmin -and -not $IsAdmin) {
    Write-Host '需要管理员权限才能修改 C:\ProgramData 下的开始菜单快捷方式，正在请求提权…' -ForegroundColor Yellow
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Scope', $Scope)
    if ($Refresh) { $argList += '-Refresh' }
    $proc = Start-Process powershell -Verb RunAs -ArgumentList $argList -Wait -PassThru
    Write-Host ("提权进程已结束，退出码 {0}" -f $proc.ExitCode)
    return
}

if (-not (Test-Path -LiteralPath $IconsDir)) {
    New-Item -ItemType Directory -Path $IconsDir -Force | Out-Null
}

# ---------------------------------------------------------------------------
# 1) 生成 ico
# ---------------------------------------------------------------------------
if ($Rebuild) {
    $missing = $Map | Where-Object { -not (Test-Path -LiteralPath (Join-Path $IconPack $_.Src)) }
    if ($missing) {
        throw ('图标包里找不到这些源文件: ' + (($missing | ForEach-Object { $_.Src }) -join ', '))
    }

    Add-Type -AssemblyName System.Drawing
    if (-not ('IcoWriter' -as [type])) {
        Add-Type -TypeDefinition $IcoWriterSource -ReferencedAssemblies @([System.Drawing.Bitmap].Assembly.Location)
    }

    Write-Host ("生成 ICO -> {0}" -f $IconsDir) -ForegroundColor Cyan
    foreach ($m in $Map) {
        $png = Join-Path $IconPack $m.Src
        $ico = Join-Path $IconsDir $m.Ico
        [IcoWriter]::Write($png, $ico, $IcoSizes)
        $kb = [math]::Round((Get-Item -LiteralPath $ico).Length / 1KB, 1)
        Write-Host ("  {0,-18} <- {1,-28} {2,7} KB" -f $m.Ico, $m.Src, $kb)
    }
}

# ---------------------------------------------------------------------------
# 2) 应用到快捷方式
# ---------------------------------------------------------------------------
$targets = @()
if ($Scope -in @('User', 'All')) { $targets += $TaskBar, $SMUser }
if ($Scope -in @('Machine', 'All')) { $targets += $SMMachine }

$sh = New-Object -ComObject WScript.Shell
$changed = New-Object System.Collections.Generic.List[object]
$skipped = New-Object System.Collections.Generic.List[object]
$noIco   = New-Object System.Collections.Generic.List[object]
$broken  = New-Object System.Collections.Generic.List[object]

foreach ($dir in $targets) {
    if (-not (Test-Path -LiteralPath $dir)) { Write-Warning "目录不存在: $dir"; continue }

    foreach ($f in Get-ChildItem -LiteralPath $dir -Filter *.lnk -Recurse -Force -ErrorAction SilentlyContinue) {
        $lnk = $sh.CreateShortcut($f.FullName)
        $exe = if ($lnk.TargetPath) { [System.IO.Path]::GetFileName($lnk.TargetPath) } else { '' }

        $m = $null
        if ($exe) {
            $m = $Map | Where-Object { $_.Exe -eq $exe } | Select-Object -First 1
        }
        if (-not $m -and $f.Name -eq 'File Explorer.lnk') {
            $m = $Map | Where-Object { $_.Ico -eq 'explorer.ico' } | Select-Object -First 1
        }
        if (-not $m) { continue }

        if ($SkipNames -contains $f.Name) {
            $skipped.Add([pscustomobject]@{ File = $f.FullName; Reason = '按名单跳过' })
            continue
        }

        $ico = Join-Path $IconsDir $m.Ico
        if (-not (Test-Path -LiteralPath $ico)) {
            $noIco.Add([pscustomobject]@{ File = $f.FullName; Ico = $m.Ico })
            continue
        }

        $want = "$ico,0"
        if ($lnk.IconLocation -eq $want) {
            $skipped.Add([pscustomobject]@{ File = $f.FullName; Reason = '已是目标图标' })
            continue
        }

        # 保存前记下目标，保存后校验（MSI 广告式快捷方式会被 WScript 写坏目标）
        $origTarget = $lnk.TargetPath
        $origArgs   = $lnk.Arguments
        $origWd     = $lnk.WorkingDirectory

        $lnk.IconLocation = $want
        $lnk.Save()

        $chk = $sh.CreateShortcut($f.FullName)
        if ($origTarget -and $chk.TargetPath -ne $origTarget) {
            # 尝试补回目标；补不回就记成损坏
            $chk.TargetPath = $origTarget
            $chk.Arguments = $origArgs
            $chk.WorkingDirectory = $origWd
            $chk.IconLocation = $want
            $chk.Save()
            $again = $sh.CreateShortcut($f.FullName)
            if ($again.TargetPath -ne $origTarget) {
                $broken.Add([pscustomobject]@{ File = $f.FullName; Target = $origTarget; Now = $again.TargetPath })
                continue
            }
        }
        $changed.Add([pscustomobject]@{ File = $f.FullName; Ico = $m.Ico })
    }
}

Write-Host ''
Write-Host ("已修改 {0} 个快捷方式：" -f $changed.Count) -ForegroundColor Green
$changed | ForEach-Object { Write-Host ("  {0}" -f $_.File) }

if ($skipped.Count) {
    Write-Host ("跳过 {0} 个：" -f $skipped.Count) -ForegroundColor DarkGray
    $skipped | ForEach-Object { Write-Host ("  {0}  ({1})" -f $_.File, $_.Reason) -ForegroundColor DarkGray }
}

if ($noIco.Count) {
    Write-Warning ("以下快捷方式找不到对应 ico，未修改（先跑 -Rebuild）：")
    $noIco | ForEach-Object { Write-Warning ("  {0}  -> {1}" -f $_.File, $_.Ico) }
}

if ($broken.Count) {
    Write-Warning ("以下快捷方式的目标被 WScript 写坏且补不回来，需要删除重建：")
    $broken | ForEach-Object { Write-Warning ("  {0}`n      原目标: {1}`n      现目标: {2}" -f $_.File, $_.Target, $_.Now) }
}

# ---------------------------------------------------------------------------
# 3) 刷新图标缓存
# ---------------------------------------------------------------------------
if ($Refresh) {
    Write-Host ''
    Write-Host '刷新图标缓存并重启 explorer…' -ForegroundColor Cyan
    try { & "$env:SystemRoot\System32\ie4uinit.exe" -show } catch { }
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2
    if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
    Start-Sleep -Seconds 3
    Write-Host '完成。' -ForegroundColor Green
}
