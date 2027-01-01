# HiDPI

[![release](https://img.shields.io/github/v/release/wloveqbest/HiDPI)](https://github.com/wloveqbest/HiDPI/releases)
[![license](https://img.shields.io/github/license/wloveqbest/HiDPI)](LICENSE)

轻量的 macOS 菜单栏工具。在一块外接屏上切换分辨率、刷新率和颜色描述文件，并为下次登录保存一套默认设置。

**[下载 HiDPI v2.1.4 · Apple 芯片](https://github.com/wloveqbest/HiDPI/releases/download/v2.1.4/HiDPI-2.1.4.dmg)** · [发布说明与校验值](https://github.com/wloveqbest/HiDPI/releases/tag/v2.1.4) · [使用与恢复指南](docs/usage.md) · [更新记录](CHANGELOG.md) · [界面与测试记录](docs/review-2.1.4.md) · [开源项目与署名](NOTICE.md)

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/dark.png">
    <img src="docs/light.png" width="248" alt="HiDPI 主面板">
  </picture>
  &nbsp;
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/defaults-dark.png">
    <img src="docs/defaults-light.png" width="248" alt="原位编辑默认设置">
  </picture>
</p>

## 适用设备

适合只使用一台外接显示器的 Apple 芯片 Mac，尤其是拆除内屏的 M1 MacBook Air。应用部署目标为 macOS 12 及以上。请将外接显示器设为主屏，内建屏作为主屏时，菜单仅保留常亮、自启等通用功能。

**登录时恢复显示设置、补建档位和实验性软件重连仅适用于横向 H27T22C（4d67:2753）。** 其他外屏可按系统实际提供的模式使用基本控制。仅显示外接主屏的操作面板，不提供多屏管理。

如果拆掉内屏后，外屏开机只能看到壁纸和鼠标，请查看[无头模式](docs/usage.md#无头模式)。此功能默认关闭，需要单独授权，只处理 macOS 登录窗口，无法控制文件保险箱的开机解锁画面。[查看 M1 MacBook Air 实机记录](docs/review-2.1.1.md)。

## 安装与升级

**从 2.0.x 升级**　先在“…”中退出旧版，再在原位置替换应用并重新打开。已有默认设置和登录项继续沿用。

1. 打开 DMG，把 `HiDPI.app` 拖入“应用程序”。也可以放入个人目录 `~/Applications/`。
2. 首次打开时在菜单栏找到显示器图标。应用使用本机临时签名，未经 Apple 公证。请先确认下载来源和[对应发布页](https://github.com/wloveqbest/HiDPI/releases)上的 SHA-256。
3. 从 **HiDPI Air 1.x** 升级时，请先退出 Air，再打开 HiDPI。原来的偏好设置和自启选择会保留。若原先启用了自启，应用会把登录项更新到新路径。
4. 从 **HiDPI v1.0.0** 升级时，请先在旧版关闭自启并退出。需要保留旧程序时，将新旧两份同名应用放在不同目录。v2 不修改 v1.0.0 的独立登录项。

## 日常操作

- **版本号**在右上角“…”菜单的“关于 HiDPI”旁。点该项可查看构建号，悬停在菜单栏显示器图标上也可查看版本。
- **分辨率**列出五个常用尺寸，标明原生、缩放或无 HiDPI。系统没有该尺寸时会显示“补建 HiDPI…”或“不可用”。其他尺寸可从“自定义 HiDPI…”进入。
- **刷新率**随当前分辨率和缩放方式变化，保留 59.94 Hz 等小数频率。
- **颜色描述文件**提供系统默认、sRGB、Display P3，可另选 RGB 显示器 ICC 或 ICM 文件。
- **默认设置**从右上角“…”或面板内的 `⌘,` 打开。按 Esc 取消。初始目标为 1920×1080 HiDPI，沿用当前刷新率和颜色。
- **[无头模式](docs/usage.md#无头模式)** 在“…”里单独开启。为拆除内屏的 Mac 安装登录前镜像助手，只处理一块横向 H27T22C 和一块系统仍识别的内屏。需要管理员授权。卸载应用前请先关闭此项。
- **保持屏幕常亮**和**开机自启**分别控制闲置息屏和用户登录时启动。日常只保留一个菜单栏进程。

切换已有模式会先预览 15 秒。若画面不可见，请等待倒计时结束，预览进程另有超时保护。**补建缺失模式**可能需要管理员授权。实验性软件重连会短暂断开唯一外屏，存在黑屏或休眠风险，无法保证免重启生效。使用前请阅读[激活和还原步骤](docs/usage.md#补建缺少的-hidpi)。

## 构建与测试

使用 Apple 芯片 Mac 和 Swift 6 工具链，在项目目录执行下列命令。双击 `Build.command` 也可以在本机编译并启动应用。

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

构建产物为 `dist/HiDPI.app` 和 `dist/HiDPI-2.1.4.dmg`。上述检查无需外屏。安装测试使用普通用户的临时目录，不注册系统服务。连接 H27T22C 并设为主屏后，可运行 `bash scripts/check-panel.sh` 读取实际模式、检查面板并模拟合并配置。Linux 上使用 `swift test` 运行核心与模拟显示器测试。

v2 的公开命令行只提供只读查询，保留 `list`、`modes`、`version`，新增 `report`、`check`、`plan`。旧版的写入命令和添加档位脚本已移除，切换、预览和补建统一由菜单栏确认。

## 开源项目与署名

历史来源为 [BetterDummy OpenSource Edition](https://github.com/waydabber/BetterDisplay/tree/0aa8394a3c04762d41268fa9c35053ef24d1ef1e)。显示事件与菜单刷新参考 [MonitorControl](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/MonitorControl/Support/AppDelegate.swift#L132-L164)，模式选择参考 [Fuji](https://github.com/uffelman/Fuji/blob/deb1d06249ae99fcab1f08dcd1b95df86203e8f2/Fuji/DisplayManager.swift#L304-L344)，镜像关系处理参考 [displayplacer](https://github.com/jakehilborn/displayplacer/blob/c23026eb3d73000eb1a14b45d82fd6dd08c921f5/src/DisplayPlacer.c#L350-L372)。

v2 不依赖第三方 Swift 包，未集成上述项目的应用程序或商业版 BetterDisplay。各项目的具体用途、参考版本、许可证及构建工具见 [NOTICE.md](NOTICE.md)。安装包也附带该文件。

## 许可

[MIT](LICENSE) · [来源与第三方署名](NOTICE.md)
