import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/services.dart' show EventChannel;

/// Android 的触摸浏览（读屏）是否开启
///
/// 引擎的 `accessibleNavigation` 在任意无障碍服务读取界面节点时即为 true，
/// 不能据此判断读屏是否开启
abstract final class TouchExploration {
  static const _channel = EventChannel(
    'com.example.piliplus/touch_exploration',
  );

  static final ValueNotifier<bool> _enabled = ValueNotifier(false);
  static ValueListenable<bool> get enabled => _enabled;

  static void init() {
    if (Platform.isAndroid) {
      _channel.receiveBroadcastStream().listen(
        (enabled) => _enabled.value = enabled as bool,
      );
    }
  }
}
