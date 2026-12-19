# 细膜三角面分离检查

`FineWallIndex`为单一路径、单一坐标系的固定盒批次建立候选索引，对每盒重新检查受影响面的面积和候选三角面配对。结果的`fullyProven`同时要求面积与配对均已证明；`deferred`列出须交精确检查的全局面ID，`noAxis`是其中没有可用提议轴的子集。无效输入、超出本见证的数值域、未绑定的查询序号、浮点环境不支持分别抛出错误。提议轴可复用，判定每次重新计算。实例需串行使用。

输入拓扑的数组下标即全局面ID。每个批次应只含同一路径、同一坐标系中已经构造且验证的盒，顶点中心为Float32，半径为非负Float64。所有具有非零半径或在批内中心变化的顶点，其关联面必须标记为受影响面；构造时会检查覆盖。调用方负责验证盒对实际运动的包围、路径和分支绑定，并处理精确后备。此模块不生成运动盒，不属于发行App。

`StrictFloatWitness.swift`为用户提供的[上游单轴模块原件](https://drive.google.com/file/d/11TKOuPu3DT-Q7ZFAh8iLzG5lA9zmG-VY/view)的原字节；索引与轴提议参考[共享索引原件](https://drive.google.com/file/d/1x9VHILchtKYIwBqT6am6b92YAlg9arMg/view)。本机真实输入、28盒结果、键集合逐项比对、旧反例和指纹见[外部验证记录](/Users/kion_ct/.codex/visualizations/2026/12/12/01a26808-f2b4-7041-9ac3-867462b83b29/BalloonBox/2026-12-19/followup/donut-next/axes/native/README.md)。本见证使用的`|centre| < 0.9m`、`radius < 0.01m`是实验数值域，超出时返回`outsideWitnessDomain`供调用方选择其他证明方法。

在项目根目录执行自包含小例：

```sh
swiftc -O -whole-module-optimization -j 1 -num-threads 1 Experiments/FiniteTriangleContact/StrictWitness/FineWallIndex.swift Experiments/FiniteTriangleContact/StrictWitness/StrictFloatWitness.swift Experiments/FiniteTriangleContact/StrictWitness/SmallTests.swift -o /tmp/balloonbox-strict-witness-tests
/tmp/balloonbox-strict-witness-tests
```

以默认严格浮点编译，不启用fast-math或跨舍入屏障的融合；构造和查询检查舍入模式及双精度非正规数运算。不满足运行环境时停止证明。以上小例无需原始大资产。
