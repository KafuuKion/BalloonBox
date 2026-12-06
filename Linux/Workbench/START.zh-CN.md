# BalloonBox Linux 工作台

> （2026-12-07 清理：BX-01 Linux 工作台整条线暂缓，只做过语法检查，见 `Docs/Progress.md`「BX-01：Linux 工作台整条线暂缓」及 `Docs/Pending-Decisions.md` 待决 7；用户 2026-12-03 定的优先级。本目录描述 Linux 树，不是 macOS 应用的入口，日常开发不必读；用户恢复这条线之前不在 `Linux/` 上开工。）

Linux 是独立应用，不是 macOS .app。支持编辑静态场景以及只读查看原生项目；不会在 Linux 重算 macOS 保存的物理状态，也不能代替 Apple HDR、Finder 或 iPhone 验收。

- [静态工作台安装](BalloonBox-Linux-Stage-Source/START-HERE.zh-CN.md)：配置 Qt、VTK EGL、Swift 后，从本目录运行 `./launch-workbench-files.sh [场景或模型…]`。普通摆位、PNG 和 PSD 不要求摄影伴侣。
- [可选摄影伴侣](BalloonBox-Linux-Photography-Source/START-HERE.zh-CN.md)：需要摄影深度/HDR/HEIC 时，按指南构建伴侣。随后同一个启动入口自动启用已构建的伴侣；未构建时继续启动普通工作台，并提示摄影功能的依赖。
- 只读查看原生项目：`./launch-project-preview.sh [项目…]`，不构建摄影伴侣。需要文件管理器入口时，使用 `./install-linux-desktop-entry.py` 自行登记，不会接管现有默认关联。
- 原件由用户提供；用户照片、VRM、USDZ、场景、输出和采集不随仓库发布。工作台包含三件内置程序化基础道具及其生成器。

云端源以 c100 合流树 `6590c631b9e411cef4fcdc6fb37f2223faa750f8` 为准：编辑提前准备保拓扑代理，已登记摄影监看的遮挡采用实际覆盖范围合成。配套说明和原历史结果在原私有交付，不需要把旧回放脚手架、补丁或结果再写入这里。
