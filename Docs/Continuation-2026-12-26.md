# 2026-12-26本机接续

## 本机首发与验收边界

用户12月26日授权恢复本机物理工作，并要求北京时间12月27日04:00前安全停工。首发以提交`9d77f35cfaf473d98996f7d1b1f043bc2ce8a02f`构建，版本`0.1.0`、arm64、最低macOS 26，本机ad hoc签名。R=`/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox`。新版[BalloonBox.app](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/BalloonBox.app>)、[发行ZIP](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/BalloonBox-0.1.0-macOS-arm64-20261226-162015.Nz7s2Q.zip>)和[构建回执](</Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-26/release/20261226-162015.Nz7s2Q/build-receipt.txt>)均已持久留档。App树与候选逐项相同，ZIP SHA-256与回执一致；BalloonBox、Quick Look严格验签和ZIP严格回读通过。构建回执记录应用未启动、未请求网络。

从4a98e77到首发有7个产品源码差异文件，未改气球材质或摄影模块。上一轮水晶材质与高光已验。人工和设备验收仍使用新版App，Manual-Acceptance补充同次按住的接触换向和分别按住Delete操作两种灯控行。12月19日的旧发行链接保留在12月19日历史接续。

## 当前物理结果

- round03在0.15805L停止，未到D。
- m4fix中Donut和Treble在压板下达到MAX，各持压4秒；撤板后均未恢复。Treble末端残差0.19119N，虽`done=true`仍未通过。
- 下一步为round04/m6；真实上屏成像与物理验收仍待完成。停工前保全输入、快照、日志与退出回执。

## 离屏交互与先前验证

- drag03的Round v11同一按住接触换向回放覆盖全部66次输入。输入几何偏差中位数从0.298mm降到0.030mm；该数据来自CPU侧离屏网格，不代表屏幕呈现。回执和方法见`R/2026-12-26/build/candidates/drag03/drag-summary.md`。
- native02六种保存副本场景均保持A并重开B；GPU晚到为模拟样本。`native02/clear`自然清空通过。`native02/fault`三次注入中一次接受、两次拒绝；两次拒绝都在腔内，分别为未披覆`inside`和D态披覆`wrapped`，不是外侧故障。inside拒绝保留旧墙和承托，并发起中点重试。V17 write、missing、read三进程用Donut P r866同字节等效场景通过。PhotoLightListControls仅编译，真实按键未验。

## 发布与留档

构建回执、SHA与源等价记录在`R/2026-12-26/release/20261226-162015.Nz7s2Q/`，ZIP SHA-256为`36f0d4a8a5bff49130b156a5c014f5659d07dac5a4929f084889461f368e186a`。源码相关提交为`18be90c`、`fff0aca`、`b7790c9`、`ba464f4`与首发基线`9d77f35`。12月19日旧发行链接仍保留在历史接续文档。

BalloonSpace v2.0.0 build176提交`6162bdfceced0da8692d777fa72ff194d0325f4e`的项目只读固定导出位于`/tmp/bbx26/bsref`。仅参考位移子步、投影和推离速度分离的结构思路，保留3D物理量，不沿用2D参数。
