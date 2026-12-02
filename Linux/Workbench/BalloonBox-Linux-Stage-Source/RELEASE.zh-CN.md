# BalloonBox 独立 Linux 工作台 · 8326ef8

这是从提交 `8326ef8e6a9d40957bd056c6a5a23a1a9f288d2a` 打包的完整独立静态工作台，源码树 `8ac46e4d315886a71b701864e2140dd9aece54d3`。不是 macOS 应用、两仓交接包或安装器。不含模型、照片、用户项目、预编译二进制或采集数据。请优先读本页；随源码保留的旧 START-HERE 列的是初期功能。

## 启动

准备 Swift 6.2 或更新版本、OpenSSL 与 zlib 开发头文件（Debian/Ubuntu：`libssl-dev`、`zlib1g-dev`）、带 PyQt5 和 NumPy 的 Qt Python，以及含 NumPy 和 EGL 的 VTK Python。已在 Debian 13、Swift 6.4.3、PyQt5、VTK 9.6.2 EGL 运行。准备打开静态 USDZ 时，同一个渲染 Python 还需 OpenUSD（此前实际使用 25.11）；不装不影响 GLB 和 VRM。没有远程 Swift 包依赖，不需要 Blender。

    export BB_VTK_PYTHON=/path/to/vtk-python
    ./launch-stage.sh
    # 也可打开已有独立静态场景
    ./launch-stage.sh "/path/to/场景.bbstage"

首次启动编译 Swift 工具，默认写用户缓存，可用 BB_BUILD_DIR 改位置；Qt 默认用 /usr/bin/python3，可用 BB_QT_PYTHON 指定。保留 Sources、Tools 的相对目录及包内链接。源码路径可包含空格和中文；若 Swift 6.4.3 因非 ASCII 临时路径失败，将 TMPDIR 指到可写 ASCII 路径即可。

## 这版新增

- 同一原件的多个失链实例可以一次明确重联；按保存的原文件指纹匹配，拒绝同名错件。各自的摆位、静态锚点和当前选择保留；工作正常的同源副本不动。
- 单演员可保存真实作者姿势与网格表情；带原件指纹、实例 UUID。同原件的多实例按各自 UUID 恢复；受支持的纯表情导入后继续可编辑。
- 轨道观察、平移、连续滚轮手势、适合场景都能在原多步历史中撤回和重做，与物体摆位分开。拖动接收真实渲染的局部改动，没有用缩减画幅来冒充性能。
- 摄影近远相对参考可直接在链接照片的深度上点取并随 .bbstage 保存。原片或修正记录移址后可重联；只在确切原件、修正及方向一致时保留原参考。

工作台继续支持静态网格、可记忆面板及编辑画质、摄影画幅、灯光、透明单图/合并/批量 PNG 和已支持范围内的分层 PSD。模型须自行提供，贴图外链按原相对位置保留。完整细节看 [Linux 工具说明](Tools/LinuxProjectInspector/README.md)。可选摄影和人物姿势伴侣见 [PHOTOGRAPHY.zh-CN.md](PHOTOGRAPHY.zh-CN.md)。

随包支持只读看 .bbproj/.bbprojgz 的已存预览；不会写生产 .bbproj/.bbpose，不含物理、充放气、完整 MToon 或原生 Mac 界面。照片与 iPhone 锁屏的实际识别仍须分开验收。
