# 开源项目与署名

HiDPI 采用 [MIT 许可证](LICENSE)。本说明和许可证随应用一起分发，位于 `HiDPI.app/Contents/Resources/`。以下链接指向核对过的版本，便于查阅具体来源。

## 代码沿革

HiDPI v2 延续 [HiDPI v1.0.0](https://github.com/wloveqbest/HiDPI/tree/9545330b02ab821aba45e8a9fdb3e30fc15dc014) 和本项目的 HiDPI Air 系列。显示器信息、颜色描述文件、常亮、登录启动和应用图标等实现由本项目历代版本沿用或调整。

**[BetterDummy OpenSource Edition](https://github.com/waydabber/BetterDisplay/tree/0aa8394a3c04762d41268fa9c35053ef24d1ef1e)** · [MIT](https://github.com/waydabber/BetterDisplay/blob/0aa8394a3c04762d41268fa9c35053ef24d1ef1e/LICENSE)

[早期 HiDPI 的署名](https://github.com/wloveqbest/HiDPI/blob/9545330b02ab821aba45e8a9fdb3e30fc15dc014/LICENSE)注明私有 API 声明和虚拟显示器调用方式来自 BetterDummy 的开源版。v2 已移除虚拟显示器实现及旧 CGS 模式结构，模式枚举和切换使用 Core Graphics 公开接口。实验性软件重连延续本项目早期的实现思路，运行时查询系统私有接口 `CGSConfigureDisplayEnabled`。应用未集成 BetterDisplay 商业版的代码或资源。

保留早期 MIT 署名，许可全文见随附的 [LICENSE](LICENSE)。

```
Copyright (c) 2026 hidpi contributors
Copyright (c) 2021 Istvan T. — BetterDummy OpenSource Edition
```

## 设计参考

HiDPI Air 1.5 开始记录以下设计参考。它们帮助核对交互流程和边界条件。项目没有引入这三个项目的源代码、图标或运行时库。

| 开源项目 | 参考内容 | 对应版本的许可说明 |
| --- | --- | --- |
| [MonitorControl](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/MonitorControl/Support/AppDelegate.swift#L132-L164) | 合并显示变化通知，在[打开菜单时](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/MonitorControl/Support/MenuHandler.swift#L22-L25)刷新状态 | [MIT](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/License.txt) |
| [Fuji](https://github.com/uffelman/Fuji/blob/deb1d06249ae99fcab1f08dcd1b95df86203e8f2/Fuji/DisplayManager.swift#L304-L344) | 模式选择与[切换前重新枚举](https://github.com/uffelman/Fuji/blob/deb1d06249ae99fcab1f08dcd1b95df86203e8f2/Fuji/DisplayManager.swift#L383-L408)，核对尺寸、像素、模式编号和刷新率 | [上游 README 标注 AGPL v3.0](https://github.com/uffelman/Fuji/blob/deb1d06249ae99fcab1f08dcd1b95df86203e8f2/README.md#license) |
| [displayplacer](https://github.com/jakehilborn/displayplacer/blob/c23026eb3d73000eb1a14b45d82fd6dd08c921f5/src/DisplayPlacer.c#L350-L372) | 显示器身份、主副屏和镜像方向的处理 | [MIT](https://github.com/jakehilborn/displayplacer/blob/c23026eb3d73000eb1a14b45d82fd6dd08c921f5/LICENSE) |

## 依赖与构建工具

- **应用运行时**　Swift Package Manager 仅声明本仓库的目标，没有第三方包依赖。界面使用 macOS 提供的 AppKit、系统字体和 SF Symbols，图标由本项目的 `scripts/make-icon.swift` 绘制。显示和电源控制使用系统提供的 Core Graphics、ColorSync、IOKit 等框架。
- **开发、测试与发布**　使用 [Swift](https://github.com/swiftlang/swift)、[Swift Package Manager](https://github.com/swiftlang/swift-package-manager) 和 [Swift Testing](https://github.com/swiftlang/swift-testing)。GitHub Actions 使用 [checkout](https://github.com/actions/checkout)、[upload-artifact](https://github.com/actions/upload-artifact)、[download-artifact](https://github.com/actions/download-artifact) 和 [GitHub CLI](https://github.com/cli/cli)。这些构建与发布工具不会作为应用组件安装。
- **独立探针**　`scripts/ddc-probe.c` 仅供开发时检查 DDC 接口，不参与应用构建。
