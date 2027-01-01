# HiDPI

在 macOS 菜单栏调整外接主屏的分辨率、HiDPI、刷新率和颜色。切换显示模式时有 **15 秒预览**。拆掉内屏的 MacBook 搭配 H27T22C 时，还能在登录前自动镜像，让密码框出现在外屏。

**[下载 HiDPI v2.2.2（DMG）](https://github.com/wloveqbest/HiDPI/releases/download/v2.2.2/HiDPI-2.2.2.dmg)**　·　[发行说明与 SHA-256](https://github.com/wloveqbest/HiDPI/releases/tag/v2.2.2)　·　[使用与恢复指南](docs/usage.md)

适用于 **Apple 芯片 Mac，macOS 12 或更高版本**。应用使用本机临时签名，未经 Apple 公证。

## v2.2.2 界面

从左到右依次为主面板、更多选项和默认设置。截图取自同一台 Mac，展示 1920×1080 HiDPI、75 Hz 和 Display P3。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
    <img src="docs/light.png" width="254" alt="HiDPI 主面板，显示外屏当前分辨率、刷新率和颜色描述文件">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/more-dark.png">
    <img src="docs/more-light.png" width="254" alt="更多选项，包含无头模式和登录壁纸状态">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/defaults-dark.png">
    <img src="docs/defaults-light.png" width="254" alt="在同一面板编辑登录后自动应用的默认设置">
  </picture>
</p>

点右上角的「…」进入「更多选项」。每次只显示一页，按 Esc 逐级返回。在支持的外屏上，按 `⌘,` 可直接编辑默认设置。预览图中灰色开关的滑块在右侧表示已开启。

[查看浅色和深色截图](docs/review-2.2.2.md#界面截图)　·　[查看完整更新日志](CHANGELOG.md)

## 我的显示器能用哪些功能？

| 使用环境 | 可用功能 |
| --- | --- |
| 外接显示器设为主屏 | 切换 macOS 已提供的分辨率、HiDPI 和刷新率，选择颜色描述文件 |
| 横向 H27T22C（`4d67:2753`）设为主屏 | 还可保存登录后的默认设置、补建缺少的 HiDPI 档位、尝试软件重连 |
| 拆掉内屏的 MacBook，系统仍识别内屏，且只接一台横向 H27T22C | 可开启[无头模式](#无头模式)，让登录密码框出现在外屏 |

HiDPI 只控制外接主屏。内屏为主屏时，仍可使用「保持屏幕常亮」和「开机自启」。日常只保留一个菜单栏进程，面板关闭后释放界面，展开列表时才读取完整的显示模式。[查看 M1 MacBook Air 在 macOS 15.8.5 上的实测记录](docs/review-2.2.2.md)

## 安装与首次使用

1. 下载后可在终端运行 `shasum -a 256 ~/Downloads/HiDPI-2.2.2.dmg`，与[发行页](https://github.com/wloveqbest/HiDPI/releases/tag/v2.2.2)的 SHA-256 对照。
2. 打开 DMG，将 `HiDPI.app` 拖入「应用程序」或 `~/Applications/`。启动后点菜单栏的显示器图标。
3. 点「分辨率」选择桌面尺寸。切换分辨率、刷新率或已有的 HiDPI 模式时会预览 **15 秒**。画面正常就点「保留至注销」。按回车、Esc 或 `⌘.` 可恢复原画面，倒计时结束也会自动恢复。
4. 要在下次登录时沿用当前设置，请在横向 H27T22C 上打开「… → [默认设置](docs/usage.md#默认设置)」（`⌘,`），点「使用当前设置」再保存，并保持「开机自启」开启。临时切换不会覆盖已保存的设置。

<details>
<summary>从旧版升级</summary>

- **HiDPI 2.x**　先退出旧版，在原位置替换应用并重新打开。已有默认设置和自启选择会保留。如果「更多选项」显示「更新无头模式…」，点该项并授权一次。无需先关闭无头模式。
- **HiDPI Air 1.x**　先退出 Air。首次打开 HiDPI 时会沿用原偏好设置，并将已启用的登录项更新到新路径。
- **HiDPI v1.0.0**　请先关闭旧版的自启并退出。旧版使用独立登录项。如果要保留两份同名应用，请将它们放在不同目录。

</details>

## 如何选择 HiDPI 档位？

「分辨率」列出 1280×720、1600×900、1920×1080、2048×1152 和 2560×1440。右侧标记说明该尺寸支持哪种 HiDPI。以 H27T22C 为例，面板的物理分辨率为 2560×1440。

- **原生 HiDPI**　选择 1280×720，系统按 2560×1440 渲染，正好匹配面板像素。
- **缩放 HiDPI**　选择 1920×1080，系统按 3840×2160 渲染，再缩放到面板的 2560×1440。这是 H27T22C 的初始设置，刷新率沿用当前值，颜色保持不变。
- **无 HiDPI**　该尺寸只有普通 1× 模式。其他尺寸可从「分辨率 → 自定义 HiDPI…」查询，已有的 2× 模式可直接预览。

刷新率随所选模式变化，支持 59.94 Hz 等小数频率。颜色列表优先显示系统默认及可用的 sRGB、Display P3，也可[选取其他 RGB 显示器 ICC 或 ICM 文件](docs/usage.md#颜色描述文件)。

> [!WARNING]
> [补建缺少的 HiDPI 档位](docs/usage.md#补建缺少的-hidpi)可能需要管理员授权。**只有一块可见外屏时，建议先保存工作，选择「仅添加，稍后重连」。**「立即激活（实验）」会尝试短暂断开外屏，可能导致黑屏或休眠，仍可能需要手动重连或重启。

## 无头模式

部分 MacBook 拆掉内屏后，外屏开机只显示壁纸和鼠标，要按 **⌘F1** 才能看到密码框。符合上表条件时，可打开「… → 无头模式」启用登录前镜像。此功能默认关闭，需要管理员授权。

- **登录前**，镜像助手在 macOS 登录窗口让内屏跟随外屏，完成后退出。它无法控制文件保险箱（FileVault）的开机解锁画面。
- **更换壁纸后**，助手会在 macOS 14 及以上自动检查登录壁纸缓存，按需给系统登录服务补上读取权限。每台 Mac 同时只关联一个本地账户。「更多选项」里的开关表示镜像注册状态，下方单独显示壁纸检查结果。[查看修复范围和撤销方法](docs/usage.md#登录壁纸自动修复)
- **登录后**，菜单栏应用按已保存的默认设置调整显示。「开机自启」默认开启，可在主面板关闭。

从 v2.1.4 升级且已启用无头模式时，请在「更多选项」中查看是否有「更新无头模式…」。如果有，点该项并授权一次。直接点已开启的开关会关闭无头模式。

首次验证时请保持外屏亮起，看到壁纸后等约 15 秒。仍未出现密码框时，可按一次 **⌘F1**。**卸载或降级前请先关闭无头模式**，移除镜像助手和壁纸任务。[安装、修复和移除步骤](docs/usage.md#无头模式) · [重启验证记录](docs/review-2.1.1.md)

## 构建与测试

在 Apple 芯片 Mac 上使用 Swift 6 工具链。双击 `Build.command` 可编译并启动应用。要同时生成 `dist/HiDPI.app` 和 DMG，请在项目目录运行 `bash scripts/build-app.sh`。

<details>
<summary>运行测试与只读诊断</summary>

以下检查无需连接外屏。安装测试使用临时目录，不注册系统服务。

```bash
swift test --disable-xctest
bash scripts/headless/test.sh
bash scripts/check-panel.sh --offline
bash scripts/build-app.sh
bash scripts/headless/check-install.sh
dist/HiDPI.app/Contents/MacOS/hidpi --version
dist/HiDPI.app/Contents/MacOS/hidpi-cli version
dist/HiDPI.app/Contents/MacOS/hidpi --inspect-helper
```

将 H27T22C 设为主屏后，可运行 `bash scripts/check-panel.sh` 读取实际模式、检查面板并模拟配置合并。在 Linux 上可用 `swift test` 运行核心与模拟显示器测试。

要导出界面截图，在 Mac 上运行 `dist/HiDPI.app/Contents/MacOS/hidpi --render-more light more-light.png`。主面板和默认设置分别使用 `--render-panel` 和 `--render-defaults`。深色外观使用 `dark`。导出默认设置需要连接支持该功能的主屏并已保存设置。输出路径应为新文件。

`hidpi-cli` 提供只读查询命令 `list`、`modes`、`version`、`report`、`check` 和 `plan`。`check` 优先选择六个预设中的缺项作为接口预检样本，`plan` 仅列出预设中需要写入的项目。可用 `check 2304x1296` 和 `plan 2304x1296` 核对同一尺寸。切换、预览和补建均在菜单栏确认。

</details>

## 开源与许可

HiDPI 采用 [MIT 许可证](LICENSE)，无需第三方 Swift 包。早期版本沿用了 BetterDummy OpenSource Edition 的部分实现。v2 参考了 MonitorControl、Fuji 和 displayplacer 的设计，未集成商业版 BetterDisplay 的代码或资源。

[更新记录](CHANGELOG.md) · [源码沿革与第三方署名](NOTICE.md) · [v2.2.2 测试记录](docs/review-2.2.2.md)
