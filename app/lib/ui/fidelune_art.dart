import 'package:flutter/widgets.dart';

import 'fidelune_assets.dart';

/// 花枝装饰（`sprig.svg` 栅格化），默认按原型 58 × 16 盒子 contain。
class FideluneSprig extends StatelessWidget {
  const FideluneSprig({super.key, this.width = 58, this.height = 16});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox(
        width: width,
        height: height,
        child: Image.asset(
          FideluneAssets.sprig,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}

/// 月与蝶标记（`luna.svg` 栅格化），用于扉页与关于页。
class FideluneMark extends StatelessWidget {
  const FideluneMark({super.key, this.size = 46});

  final double size;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: SizedBox(
        width: size,
        height: size,
        child: Image.asset(
          FideluneAssets.luna,
          fit: BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      ),
    );
  }
}
