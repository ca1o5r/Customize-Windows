# Windows 11 全局使用定制字体

`fonts\` 目录存放修改后的字体。系统启动时，计划任务 `RplSysFonts` 通过
`C:\Scripts\RplSysFonts.bat` 调用 `scripts\RplSysFonts.ps1`，自动比较并处理
`C:\Windows\Fonts` 中不一致的系统字体。

> 之前尝试过“本地组策略计算机启动脚本”，但这台 Windows 11 Home 的
> `gpscript.dll/exe` 和 Scripts CSE 注册都不存在，启动脚本不会执行，因此已放弃；
> 相关本地组策略改动和安装/撤回脚本均已删除。现在只使用计划任务 `RplSysFonts`。

## 两阶段流程

脚本默认使用 `C:\Scripts\CmpSysFonts.log` 作为比较结果文件：

1. **比较阶段**：如果 `CmpSysFonts.log` 不存在，脚本做全量比较（大小不同直接判
   不同，大小相同再比 SHA-256），把待办动作写入该文件，每行是
   `DELETE|<字体名>` 或 `REPLACE|<字体名>`。本次只比较，**不替换、不删除、
   不导入注册表**，写完后直接结束。比较发现动作时写 `RplSysFonts.log`，否则不写日志。
2. **执行阶段**：如果 `CmpSysFonts.log` 存在，脚本不再比较，直接按文件中的剩余
   动作替换/删除；每成功一个动作就删除对应行。动作全部完成后导入一次
   `scripts\RplSysFonts.reg`；如果文件为空且没有待完成的注册表导入，直接跳过。

每个动作仍然先 `takeown /f` 修改所有者，再用 `icacls ... /grant Everyone:F`
授权；字体复制改用 `xcopy /Y /R /H /C /E`（源文件复制到系统字体目录），复制后
仍做 SHA-256 校验。字体被占用时立即中止并写日志，不登记
`PendingFileRenameOperations`。处理失败时剩余动作会留在 `CmpSysFonts.log`，
下次启动继续。

> 只有实际替换过系统字体才导入注册表；待导入标记保存在
> `C:\Scripts\CmpSysFonts.regpending`，导入成功后删除。

## 手动更新流程

Windows 更新或 `fonts\` 更新后，按下面步骤执行：

1. 删除比较结果文件：
   ```powershell
   Remove-Item C:\Scripts\CmpSysFonts.log -Force -ErrorAction SilentlyContinue
   ```
2. 重启。
3. 等待 `C:\Scripts\CmpSysFonts.log` 重新生成；第一次是全量比较，可能等几分钟。
4. 再重启，让计划任务按比较结果执行替换/删除。
5. 如果 `CmpSysFonts.log` 里还有动作（例如某些字体被占用），继续重启，直到
   文件为空。
6. 文件为空后，后续启动会直接跳过，不再耗时。

> 如果 `CmpSysFonts.log` 为空，脚本不会再比较，所以不要在没有删除文件的情况下
> 期望它发现 Windows 更新还原的字体。

## 计划任务

- 任务名：`RplSysFonts`
- 触发器：系统启动时
- 操作：`C:\Scripts\RplSysFonts.bat`
- 运行账号：`c0fle`（最高权限，保存密码）
- 状态：已启用

计划任务会在每次启动时读取脚本；比较阶段不修改字体，执行阶段只处理
`CmpSysFonts.log` 里的动作。

## 替换逻辑

- 只替换内容不一致或在系统目录中缺失的字体；系统里有、但 `fonts\` 里没有、
  且不在旧字体清理列表中的字体不会动。
- 仍按原删除列表清理旧系统字体；如果列表中某个字体在 `fonts\` 有同名定制版本
  且内容一致，则保留不删。
- 需要替换、清理或发生错误时，覆盖重建 `C:\Scripts\RplSysFonts.log`，只保留最近一次。
- 全部一致且没有需要清理的旧字体时，不修改字体，不写日志（旧日志保持不变）。
- 退出码：0=比较完成/成功/无需处理，1=执行异常已中止，2=路径或参数错误。

> 原 `PrepareReplaceSystemFonts.bat` 的所有者/权限处理已经合并进 `RplSysFonts.ps1`；
> 原 `PrepareReplaceSystemFonts.reg` 现在是 `scripts\RplSysFonts.reg`；
> 字体相关只需要在 `C:\Scripts` 下保留 `RplSysFonts.bat` 这个入口。

## 常用命令

```powershell
# 只读比较当前系统字体与定制版本的差异
.\scripts\CompareSystemFonts.ps1

# 手动运行一次比较/执行
C:\Scripts\RplSysFonts.bat

# 删除比较结果，强制下次做全量比较
Remove-Item C:\Scripts\CmpSysFonts.log -Force -ErrorAction SilentlyContinue

# 只补齐系统目录缺失的字体，不覆盖已有字体、不清理旧字体；不使用比较结果文件
C:\Scripts\RplSysFonts.bat --sync-only

# 可选：手动备份当前系统字体、停止/禁用 FontCache、导出字体注册表
.\scripts\BakSysFonts.bat
```

`BakSysFonts.bat` 是原 `PrepareReplaceSystemFonts.bat`，现在作为手动备份/准备工具保留；
正常自动替换不再需要先手动运行 Prepare。

排查时可以检查：

```powershell
Get-ScheduledTask -TaskName RplSysFonts
Get-Content C:\Scripts\CmpSysFonts.log
Get-Content C:\Scripts\RplSysFonts.log
.\scripts\CompareSystemFonts.ps1
```

`--sync-only` 不读取/修改 `CmpSysFonts.log`，也不执行旧字体清理。

效果截图：

![](screenshots/01.png)
![](screenshots/02.png)
![](screenshots/03.png)
![](screenshots/04.png)
![](screenshots/05.png)

# 任务栏 / 开始菜单图标替换

图标取自 Android 图标包 `C:\Workspaces\Android\Cashew-Icon-Pack`，对应关系查的是它的
`app/src/main/res/xml/appfilter.xml`（Android 包名 → drawable 名），而不是按文件名猜。
转换好的多尺寸 ico（16/24/32/48/64/128/256）放在 `icons\` 目录，脚本是 `scripts\ApplyIconPack.ps1`。

```powershell
# 1) 从图标包重新生成 ico，并应用到当前用户（任务栏 + 用户开始菜单，无需提权）
.\scripts\ApplyIconPack.ps1 -Rebuild

# 2) 应用到全局开始菜单（C:\ProgramData）+ 刷新图标缓存，会自动弹 UAC
.\scripts\ApplyIconPack.ps1 -Scope All -Refresh
```

`-Scope User` 只改当前用户，`-Scope Machine` 只改全局开始菜单，`-Scope All` 两者都改。
ico 已存在时省略 `-Rebuild` 即可重复套用。

> 脚本会记录每个快捷方式改图标前的 `TargetPath`，保存后回读校验；若目标被 WScript 写坏
> （MSI 广告式快捷方式会这样）会尝试补回，补不回则列为"需要删除重建"。

| 程序 | appfilter 包名 | drawable | 生成 |
|---|---|---|---|
| Firefox | org.mozilla.firefox | firefox_1 | firefox.ico |
| Telegram | org.telegram.messenger | telegram | telegram.ico |
| WeChat | com.tencent.mm | tencent_wechat | wechat.ico |
| Excel | com.microsoft.office.excel | excel | excel.ico |
| Word | com.microsoft.office.word | word | word.ico |
| PowerPoint | com.microsoft.office.powerpoint | powerpoint | powerpoint.ico |
| OneNote | com.microsoft.office.onenote | onenote | onenote.ico |
| Microsoft Edge | com.microsoft.emmx | microsoft_edge | edge.ico |
| Google Drive | com.google.android.apps.docs | google_drive | google_drive.ico |
| OneDrive | com.microsoft.skydrive | onedrive | onedrive.ico |
| VooV Meeting | com.tencent.voov | voov | voov.ico |
| AweSun | com.oray.sunlogin | sunlogin_remote_control | awesun.ico |
| 云之家 | com.kdweibo.client | yun__zhi__jia | yunzhijia.ico |
| DeepSeek Harness | com.deepseek.chat | deepseek | deepseek.ico |
| 金蝶灵基 | com.kingdee.lingee | cortana | lingee.ico |
| GlobalProtect | （无对应包，手动挑选） | txvpn | txvpn.ico |
| iNode | com.damonplay.damonps2.pro.ppsspp | damon_ps2 | damon_ps2.ico |
| VS Code | com.google.samples.apps.cardboarddemo | cardboard | cardboard.ico |
| File Explorer | me.zhanghai.android.files | oneplus_filemanager | explorer.ico |
| VirtualBox 虚拟机（Windows_Thin_PC） | com.teslacoilsw.launcher | nova_launcher | nova_launcher.ico |

已知限制：

- 程序**运行时**，任务栏优先用 exe 内嵌的图标（窗口 ICON 或窗口类图标），
  即使清空全部 `iconcache_*.db` 并重启 explorer 也不会变；
  只有程序退出后才回落到 `.lnk` 的图标。DeepSeek Harness、金蝶灵基、explorer.exe 属于这一类。
  DeepSeek Harness 的 exe 带 DeepSeek 的有效数字签名，改其图标资源会破坏签名，不建议。
- **File Explorer 的任务栏按钮不受 `.lnk` 控制**：`.lnk` 的图标改成什么，开始菜单里就是什么，
  但任务栏那颗按钮始终用 explorer.exe 自己的文件夹图标（清图标缓存后会从旧图标回退成文件夹）。
- 改完 `.lnk` 后任务栏按钮**不会自动刷新**，必须重启 explorer（`-Refresh` 已包含）。
  `SHChangeNotify(SHCNE_ASSOCCHANGED)` 和 `ie4uinit -show` 都刷不动这个按钮。
- VS Code、Krita、GlobalProtect、iNode、EasyConnect、Inkscape、PeaZip、MKVToolNix、Java
  在图标包里没有对应素材，未处理；Windows 自带工具也不会改。
- Office 修复/更新、应用升级重写自己的 `.lnk`、重新固定到任务栏，都会还原成默认图标，
  重跑一次脚本即可。
- `.lnk` 里存的是 ico 的**绝对路径**，`icons\` 目录不能移动或删除。

## UWP / AppX 系统应用的图标（实测结论）

- **Settings**：**可以改**。`C:\Windows\ImmersiveControlPanel\images` 下 46 个
  `logo.*` / `TileSmall*` / `TinyTile*` PNG 是 WRP 保护的（owner=TrustedInstaller，
  Administrators 只有 ReadAndExecute 的显式 ACE），必须
  `takeown /f <file> /a` + `icacls <file> /grant` 夺权后才能覆盖，改完再把 ACL 还原。
  代价：`sfc /scannow` 与 Windows 功能更新会把图标还原成原样。
  备份与回滚：`.appx-backup\ImmersiveControlPanel\`（原始 189 个文件 + 46 个 ACL），
  还原用 `.appx-backup\patch-settings3.ps1 -Mode Restore`。

- **Snipping Tool / Terminal**：**改不了**。它们在 `C:\Program Files\WindowsApps` 下，
  即使夺取文件与目录所有权、给 Administrators 完全控制，**甚至以 SYSTEM 身份执行**，
  写入仍然 Access Denied —— WindowsApps 上有一层 DACL 之外的强制保护，
  只有 TrustedInstaller / 服务栈能写。此外包内 `AppxBlockMap.xml` 记录了逐文件哈希，
  任何改动都会被判定与包不一致。

- **未固定的第三方程序任务栏显示"白纸"图标**：在 28120（装 KB5135674 后）上观察到，
  Krita、Inkscape 这类没有固定在任务栏的第三方程序运行时，任务栏按钮会显示通用文档图标；
  系统自带程序（如字符映射表）不受影响。程序自身图标是好的，**重新固定到任务栏即可恢复**
  （固定项图标取自 `.lnk`）。同时发现 Krita / GlobalProtect / VS Code 的固定项在该更新后丢失。

