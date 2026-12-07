# 世界时钟 · Desk Clock Widget

> 一个 300×148 的置顶小窗，输入国家或城市名，立刻看到那里的当地时间。
> 纯 PowerShell + WPF，单文件 73KB，不装 Python、不装 Node、不装 Electron。

![screenshot](screenshot.png)

---

## 它是什么

一个贴在桌面角落的世界时钟挂件。没有安装包，双击 `.bat` 就跑，删掉文件夹就干净卸载。

- **悬浮置顶**：无边框、无标题栏、不占任务栏，始终浮在其他窗口之上
- **输入即切换**：`科索沃`、`纽约`、`japan`、`jp`、`迪拜`、`uk` 都能认，中英文和常见别名都行
- **180 个国家 / 234 个时区条目**，夏令时按系统时区库自动换算
- **边缘吸附 + 自动隐藏**：拖到屏幕边缘自动贴边，鼠标移开就滑进去只留 5px，碰一下滑回来
- **亚克力毛玻璃**：Win10 上是真模糊（不是画一张假图）
- **秒数弱化**：时:分 40px 大字，秒数缩到 19px 并压到 50% 白，只留走字的节奏感
- **单实例 + 状态记忆**：重复双击不会开两个窗口，下次启动回到上次的位置和国家

## 为什么用 PowerShell + WPF

| | PowerShell + WPF | Electron | Python + PySide6 |
| --- | --- | --- | --- |
| 需要预装运行时 | 否（Windows 自带 .NET） | 否，但包体 80MB+ | 是 |
| 体积 | 73 KB | 80 MB+ | 30 MB+ 绑定 |
| 启动速度 | 约 0.6 秒 | 1–3 秒 | 1–2 秒 |
| 无边框/透明/动画 | 原生支持 | 支持 | 支持 |

选它的理由很实际：**给别人用的时候，对方不需要装任何东西**。

## 快速开始

1. 点右上角 `Code` → `Download ZIP`，或到 [Releases](../../releases) 下载打包好的 zip
2. 解压到任意目录（`DeskClock.ps1` 和两个 `.bat` 必须在同一个文件夹里，bat 用 `%~dp0` 定位主程序）
3. **右键 `DeskClock.ps1` → 属性 → 勾选「解除锁定」**（从网上下载的脚本会被 Windows 打上"来自其他计算机"标记，不解除会被策略拦）
4. 双击 `启动世界时钟.bat`

> 如果杀毒软件报警：`.ps1` 脚本被误报很常见，可以加白名单，或者用命令行手动运行：
> `powershell -NoProfile -ExecutionPolicy Bypass -File .\DeskClock.ps1`

## 操作

| 操作 | 效果 |
| --- | --- |
| 输入框敲国家或城市名 + 回车 | 切换显示该地时间 |
| 输入 `美国`/`俄罗斯`/`澳大利亚`/`加拿大`/`巴西`/`印尼` | 弹出城市浮层，点一下选定（Esc 取消） |
| 按住卡片空白处拖动 | 移动位置；松手时离屏幕边缘 26px 内自动吸附 |
| 贴边后把鼠标移开 | 约 0.8 秒后滑进屏幕边缘，只留 5px |
| 鼠标移到那 5px | 卡片滑出；鼠标停在卡片上就不收 |
| 右上角 ✕ | 退出 |
| 右键卡片 | 毛玻璃 / 自动隐藏 / 置顶 / 重置位置 / 退出 |

**能认的写法**：中文名、英文名、常见缩写、首都名、城市名。
比如 `日本` `japan` `jp` `东京`；`英国` `UK` `london`；`阿联酋` `uae` `迪拜`；`科索沃` `kosovo` `普里什蒂纳`。

搜索优先级是 **精确 → 前缀 → 包含**，每一档里**先匹配城市再匹配国家**，所以 `纽约` 和 `美国` 都不会互相干扰。

## 配置文件

`%APPDATA%\DeskClockWidget\config.json`，记录上次的国家、窗口坐标、是否置顶、是否开毛玻璃、是否自动隐藏。
删掉这个文件就恢复默认。

## 命令行参数

```powershell
# 校验全部时区 ID + 跑一批查询用例
powershell -NoProfile -ExecutionPolicy Bypass -File .\DeskClock.ps1 -SelfTest

# 把界面渲染成 PNG，不弹窗（改样式时用）
powershell -NoProfile -ExecutionPolicy Bypass -File .\DeskClock.ps1 -Preview .\preview.png
powershell -NoProfile -ExecutionPolicy Bypass -File .\DeskClock.ps1 -Preview .\preview.png -PreviewZone 科索沃

# 优雅退出（发 WM_CLOSE，先存位置再退）
powershell -NoProfile -ExecutionPolicy Bypass -File .\DeskClock.ps1 -Close
```

## 踩过的坑（改代码前建议先看）

这部分是真正花时间的地方，写下来省得别人再撞一遍。

**1. 亚克力毛玻璃的三种状态，只有一种能用**
`SetWindowCompositionAttribute` 的 `AccentState` 有三档常用值：`BLURBEHIND(3)`、`ACRYLICBLURBEHIND(4)`、`ACCENT_ENABLE_GRADIENT(1)`。在 Windows 10 22H2 上实测：

| AccentState | AllowsTransparency=True | AllowsTransparency=False |
| --- | --- | --- |
| 3 BLURBEHIND | ✅ 真模糊 | ❌ 纯黑 |
| 4 ACRYLIC | ❌ 实心不透明 | ❌ 纯黑 |

所以 Win10 上只能用 `BLURBEHIND` + 分层窗口。程序里按系统版本分支：Win10 走 3，Win11 尝试 4。

**2. 圆角和模糊互斥**
`SetWindowRgn` 裁出来的圆角区域，会把模糊层一起裁掉；两种调用顺序都试过，结果都是模糊失效或者黑边。所以**开毛玻璃时是方角，关掉毛玻璃才恢复 16px 圆角**。这是取舍，不是 bug。

**3. 高 DPI 下窗口会跑出屏幕**
PowerShell 进程默认不声明 DPI 感知，在 125%/150% 缩放下，WPF 按 DIP 算坐标、系统再拉伸一次，窗口就跑到屏幕外了。解决：进程启动最早期调 `SetProcessDPIAware()`。

**4. C# 源码里不能直接写中文**
`Add-Type -TypeDefinition` 的代码块会被按 ANSI 编码处理，中文字面量会变成乱码。中文一律由 PowerShell 侧赋值给 C# 的 `static string` 字段。

**5. 单实例锁在强杀后会静默失效**
进程被任务管理器强杀后，Mutex 变成 abandoned，`WaitOne(0)` 抛 `AbandonedMutexException`。如果这个异常被通用 `catch` 吞掉，程序会认为"已被别的实例占用"然后无声退出——表现是**双击没反应、没窗口、也没报错**。必须单独捕获它并视为拿到锁。

**6. `-Preview` 模式会把屏幕外坐标写进配置**
预览时窗口被挪到 `-3000` 渲染，退出时如果照常保存位置，下次启动挂件就"消失"了。预览模式下要禁用保存。

## 已知限制

- 多时区国家的浮层只列**每个时区一个代表城市**（美国 7 个、澳大利亚 7 个），同时区的其他城市直接输入城市名即可
- 冷门地区仍可能提示"没有找到"。要加就在 `$script:CountryTable` 里追加一条，`Id` 填 Windows 时区 ID，跑一次 `-SelfTest` 就知道写没写错
- 只有中文和英文两种写法，没有做拼音首字母
- 不支持多屏之间的位置记忆（只记住主屏坐标）

## 后续可以加

- 多城市并排（中国客户 + 美国客户 + 德国供应商，一行三个）
- 汇率挂件（同一套外壳，换成网络取数）
- 托盘图标 + 开机自启
- 深浅色跟随系统

## English

A tiny always-on-top world clock for Windows. Type a country or city name and it shows the local time. Built with PowerShell + WPF, shipped as a single 73 KB script — no Python, no Node, no Electron, nothing to install.

Features: frameless acrylic card, edge snapping with auto-hide, 180 countries / 234 time zones, DST handled by the system tz database, single instance, remembers position and last query.

Run `启动世界时钟.bat` (start) and `关闭世界时钟.bat` (stop). Right-click the card for the menu.

## License

MIT