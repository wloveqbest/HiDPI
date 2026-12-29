# 来源与署名

HiDPI v2.0.0 延续 [wloveqbest/HiDPI v1.0.0](https://github.com/wloveqbest/HiDPI/tree/45fac2125df1ac152ac1bf313f07e7506b02fb2e) 和后续 HiDPI Air 版本，沿用 MIT 许可证。原工程的显示器信息、颜色描述文件、常亮、登录启动和图标等部分沿用或调整。

原工程备注的历史参考为 [BetterDummy OpenSource Edition](https://github.com/waydabber/BetterDisplay/tree/opensource)，MIT，Copyright (c) 2021 Istvan T.。Air 版的显示模式枚举和切换改用 Core Graphics 公开接口，移除了旧 CGS 模式结构体。1.3 参考原项目 hd_modes.m 的思路，使用运行时查询的 CGSConfigureDisplayEnabled 私有接口尝试激活，限定在短时应用级配置中。没有集成 BetterDisplay 的闭源代码或商业资源。

## 1.5 设计参考

以下项目用于对照流程和边界条件。此版未引入这些项目的源代码、图标或运行时依赖。

- [MonitorControl 的显示变更处理](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/MonitorControl/Support/AppDelegate.swift#L132-L164)与[打开菜单时刷新](https://github.com/MonitorControl/MonitorControl/blob/21f88557399d53ef389e5169558684f7beee6981/MonitorControl/Support/MenuHandler.swift#L22-L25)。Air 合并连续通知，按需读取各项数据。
- [Fuji 的模式选择](https://github.com/uffelman/Fuji/blob/deb1d06249ae99fcab1f08dcd1b95df86203e8f2/Fuji/DisplayManager.swift#L304-L344)。Air 同时匹配桌面尺寸、渲染像素、模式 ID 和刷新率，并在切换前重新核对。
- [displayplacer 的显示器和模式处理](https://github.com/jakehilborn/displayplacer/blob/master/src/DisplayPlacer.c)。Air 在读取和切换时核对外接显示器身份及镜像方向。
