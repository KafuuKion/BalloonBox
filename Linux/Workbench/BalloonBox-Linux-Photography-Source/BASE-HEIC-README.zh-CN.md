# BalloonBox Linux HEIC 导出源码
这是已验证的 HEIC 工具的一次性源码下载；无需再按顺序打补丁、拼源，亦不带原片、模型、成片、缓存或编译件。编解码器开发依赖见 DEPENDENCIES.md，独立前序证据均在 Evidence/。本次只整理发布并确认冷构建，不重复放入或编码用户照片。

    export LIBHEIF_SOURCE_ROOT="/path/to/libheif-v1.23.2"
    export X265_INCLUDE="/path/to/x265-4.1/usr/include"
    export SWIFTC="/path/to/swiftc" # 已在 PATH 可省略
    bash generate.sh --help
    bash generate.sh ORIGINAL.HEIC EDIT.depth-edit.json FINAL.heic \
      --projection ORIGINAL-EXACT-PROJECTION.png --exif on

始终编码全幅，默认 p3-444，首次默认 RGB10 保码。也可显式用 --profile main10；其主图精确写入真实 Main 10、BT.2020/PQ 4:2:0，需 FFmpeg 带 zscale。差异来自真实色空间转换、色度抽样和所选数字画质，不是重贴标签。数字画质由既有 BalloonBox 设置记住；写入模式不会更改 4:4:4 的无损开关。两档均保原生深度码；开/关 EXIF 与画质、深度独立，省略时记住原开关，源 XMP 不复制。若记录不引用投影，省略 --projection；若引用，必须给记录指纹对应的原始透明素材。当前输入只覆盖前序验证的 D84 原片/录制剪辑路径，无任意 HEIC 承诺。源恢复原文件不修改。

首次按同一命令编译。实际输出在临时目录生成；冷读核对后才出现最终文件，不覆盖同名文件。ISO 21496-1 增益图目前未写出：本机 libheif 1.23.6 的标准 tmap 路径无可用正式 API，上游 [#1503](https://github.com/strukturag/libheif/pull/1503) 尚未合入。直接 PQ HDR 仍可保持，这不等于成片自带 gain map。原照片增益图用于恢复 HDR 来源，不能复制到已编辑成片冒充输出 gain map。不声称 Apple 照片、iPhone 或景深锁屏兼容；主图 Main 10 不证明辅助图与 Apple 的合用性。
