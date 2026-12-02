# 当前源码、成果及证据边界

## 仓库与首轮审计

- GitHub 私有 main 已到 c023d254，其父为已存在的 f4bc90d，包含原生 75012d4 的生产路径、审计修订及两项 Linux 成果。保留现有 umask、归档完整性、替换/覆盖、格式与用户原档保护。仓库没追加原始照片/素材或私有临时历史。
- 已删历史 Round P、50-step V5 两组一次性原生探针和三个旧助手脚本。常规原生打包继续签名、清单及打包资源检查；场景回归按需。Linux 无可选摄影伴侣时普通工作台可启动。仅做改动 Swift、Python、脚本语法和 Git 差异核对；**当前整合没有做完整 Mac 构建、签名或系统验收。**
- 主要入口：Docs/BalloonBox-Requirements.md、Docs/BalloonBox-Requirements-History.md、Docs/Progress.md、Docs/Scene-Document.md、Docs/Action-History.md、Docs/Surface-Anchor-Contract.md；Sources/BalloonBox/ 原生，Extensions/ Quick Look，Linux/ 工作台，Scripts/build_app.sh 原生打包。仓库 README 若有旧版本/授权描述，不覆盖本轮边界。

## 原生 + 摄影

- [原画幅 D84 Apple 摄影交付 751c182](https://drive.google.com/file/d/1LNO-HKEiRHSK-bgFGE8W4OARtOYnu4F1/view)：已签 arm64 Release 真正由产品“保存照片”写出 3024×4032 Adaptive HDR HEIC，有三通道 ISO 增益与登记视差。EXIF 开/关，SDR 底图、增益和 12,192,768 个视差样点逐字节一致，仅背景 EXIF 改变；六见证点深度偏差最多 0.91 mm，并非全图统计。**iPhone Photos 导入及深度锁屏时钟遮挡仍未验收**；设备可用后复用确切原幅文件，不另做编码小样。
- [原生源码 75012d4](https://drive.google.com/file/d/1YSuO5SwkRq3jV6E8lTyDnBtPX1uFnT0B/view) 在上述摄影版本上接入 V20 锚点目标。仅锚点导入保留目标当前发束暂停状态；普通姿势回放默认暂停目标。摄影生产源码不变。确切树可恢复；该组合没有 Apple SDK 全量构建。
- 项目 .bbproj / .bbprojgz 与姿势 .bbpose 是用户指定类型。已有整步快照、物理运行状态、发束/接触状态及缺依赖暂停的真实原生离屏证据。缺已参与求解的确切 USDZ 时保留暂停、可编辑；缺照片不应暂停物理。V8 封闭、V9 开放双压与 V17 等恢复不能外推任意 V20 组合。单独处理冷恢复、重新接确切原件后首步、撤回与两个压具次序。
- Kiro Fix1：暂停时 0.05–4 mm 跨膜压垫在实时、重做、跳历史、同/跨进程重开均保持高亮并禁止继续；撤销或移开解除。本例 0、8、15 mm 不禁不代表普遍阈值。误暂停修复保持；BB-D22 分号明确。解除固定、保存再固定后仍阻，及运行中数字输入深推会暂停，均为已记录边界，详见[项目详情](https://drive.google.com/file/d/1_NOGZlExjMJgYZB2LjWqJw59CKgV-Q3Y/view)。A05 平移截停旧补丁已经回滚，未采纳；别把再合祖先当成实现。
- 原生 Quick Look 独立签件曾由提供者读普通和 gzip 档案并产实际 PNG/HTML；Finder、系统拖入/鼠标与 VoiceOver、真实 HDR 屏未由此验收。旧新文档替换/撤重候选须按文档身份区别；同名异路径的布局已经分开。
- 原生 PSD 有离屏镜像方向、可编辑层蒙版和选区证据；Apple 回读与 Adobe 真显示不同，Photoshop 实宿主未签。勿外推支持全部压缩/透明交错/折射。原生局部接触有真 Donut P r866 与 4 mm 圆头杆、保持支撑及小步证据，不是完整实际显示 30 FPS 或全族自主充放气。

## Linux 工作台

- [c100 合并恢复包](https://drive.google.com/file/d/19rX7ldVIgbLO2LkHzcc56nsdUY7CzH0k/view)：旧 c100 tree bf7e62e325e8bd00352ddda5860c9610ea678f99 → 6590c631b9e411cef4fcdc6fb37f2223faa750f8；可整份解包或应用单补丁。两个成功改动已进 GitHub 整合，不要分别重放或新造源码包：
  - 固定摄影监看用四条真实相机射线修复斜细杆割裂；合成仅处理确定有前景的区域，原/修正/分屏语义保留。真同帧合成+返回中位 **175.3→43.4 ms**，不计 EGL 或应用帧率；最终原画幅透明成片不变。[回执](https://drive.google.com/file/d/17Ae8Phxi3pz_3odEPpKUvCBbEBIOW3ti/view)
  - Motion/Quick 在场景安装、导入/重联或选中已知指纹时提前请求同一个保拓扑代理；真实 Qt 首帧不等待后台，后台让渲染；Full 不变。不是必然首拖就绪或 60 FPS。[回执](https://drive.google.com/file/d/1o_uaHXKaW42zvK3BNEv5HMiiBNnZSYrc/view)
- **拒绝两路线**：快速着色版持续拖动 192→137 ms，但第一帧 197→262 ms；跨层并点代理虽更快却破坏水晶双膜，显示黑三角斑。不合主、不复测或调阈值。后续做生产上的输入到实际呈现，保圆孔、薄杆、透明层、像素画幅和释放回归；不把局部 CPU 时间或合成时间当 FPS。
- Linux 普通文件、相机、静态导入、命名布局、PSD、深度编辑有真实 D84/Donut/4 mm rod 与部分 VRM 的 offscreen Qt/EGL 证据。保存、回退与重联按文件身份/文稿隔离，不靠 basename。有些 Linux 姿势为 .vrm-pose.json，不是 Apple 原生 .bbpose 验收。
- 可复用：[可携场景副本](https://drive.google.com/file/d/1UNUjeLxw65mWy7VxnEZZqI545RukqlD7/view)、[移动整个项目后准确重联](https://drive.google.com/file/d/1M7UYt-Y_9y0Imsf_G4BaqMt_dXIuN-sV/view)、[演员实例级仅锚点](https://drive.google.com/file/d/1nyZ88JVEOTMn2ohsE9uEI6q9ezUy8r9b/view)、[D84 公开样例出处](https://drive.google.com/file/d/1HzXx1mRS7ej9GpWmfpVlX1LxPW1e1Ana/view)。原作者授权与项目权限分开。

## 原资产与完整上下文

[七族静态资产索引](https://drive.google.com/file/d/1uxTFXG9yM5Y7D275tgJ3qV1DEXG7fywe/view)：各至少一代表真 Mac 离屏静态导入，不等于 28 态/材质/新物理通过。USDZ 保米制、+Y、可追溯指纹、真实 MouthAnchor、法线/原拓扑，编辑中心不是嘴轴或物理质心。[Donut P r866 原生静态复跑](https://drive.google.com/file/d/1aOGTZxVZqSbbef6Or6Ws3KDb6FYYtgkh/view) 与 [真 4 mm 杆孔/接触回放](https://drive.google.com/file/d/1YpuaMf7jKKGXmm73T_NFST_rJYiNfV95/view)。外部贯通孔不是气室，整件包围盒/凸包的虚碰不作最终判碰；按原配方临时重建大网，不常驻。

[现行项目详情](https://drive.google.com/file/d/1_NOGZlExjMJgYZB2LjWqJw59CKgV-Q3Y/view) 收纳其余原始决策、回执与历史；旧调度、待推送或旧回退描述不覆盖本包已核实的当前基线。
