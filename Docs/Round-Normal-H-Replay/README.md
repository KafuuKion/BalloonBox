# Round Normal H 可选卷边基色最小重放

使用 Drive 来源 `1YSDYEW_eBSe1uEF7idCzneW3PRTvbuZB` 的正式开口 GLB（SHA-256 `f1136bac05f8bffc562c236f238e28acd723de248d08a587a8a5bb9ee1f2a755`）对应的原中性 USDZ，SHA-256 `c66bedd4704309b4945ca3fb562dbf721a7301fb00c8a68aa6e8b7a441f77836`。其回放来源 ID 为 `1_JYu_o6hAXpUd9Asu01A32zp6J48iPpG`。同目录侧车取自作者交接 `1zxVGM5fd0_py3fsZv9ObzUul12-sCWEa` 的已核本机交接版，文件 SHA-256 `183ac30b9d3f7be3f043ecd7d994d8ea305108f5e286a7c8813181d6d4ebcc8d`。父文档记录原资产范围。

在已有 NumPy 和 Apple USD 工具的 Mac 上运行。将 `base` 指向上述确切中性 USDZ，`src` 指向本说明所在的绝对目录。

```sh
set -e
run=$(mktemp -d /tmp/round-h-roll.XXXXXXXX)
mkdir "$run/proof" "$run/layers"
test "$(shasum -a 256 "$base" | cut -d' ' -f1)" = c66bedd4704309b4945ca3fb562dbf721a7301fb00c8a68aa6e8b7a441f77836
cp "$src"/{compose.py,verify_apple.py,round-normal-h.json,Native.swift} "$run/proof/"
cd "$run"
unzip -p "$base" Round_Normal_Open_Static.usda > layers/Round_Normal_Open_Static.usda
python3 proof/compose.py
usdcat --flatten layers/Round-Normal-H-Optional-CANDIDATE.usda -o proof/default-flat.usda
usdcat --flatten layers/Round-Normal-H-Roll-On-CANDIDATE.usda -o proof/Round-Roll-CANDIDATE.usdc
(cd proof && usdzip ../Round-Roll-CANDIDATE.usdz Round-Roll-CANDIDATE.usdc)
usdchecker --strict --arkit Round-Roll-CANDIDATE.usdz
usdcat --flatten Round-Roll-CANDIDATE.usdz -o proof/packed-roll-flat.usda
python3 proof/verify_apple.py
swiftc -parse-as-library -O -module-cache-path "$run/module-cache" proof/Native.swift -o proof/native
proof/native "$base" Round-Roll-CANDIDATE.usdz proof/native-receipt.json
```

默认分支沿用原中性材质。显式卷色只在原 48,640 个卷边面复用侧车线性 RGB，其余 743,936 个面沿用中性材质。粗糙度、金属度、alpha、原顶点、法线、有向索引和口锚保持。该回执覆盖 Apple USD、RealityKit 分面与签名 BalloonBox 静态导入；H 分层直透、折射和跨平台外观维持既有审阅范围。仓库只保留源、侧车和回执。
