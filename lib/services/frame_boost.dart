import 'dart:ffi';
import 'dart:io' show Directory, File, Platform, pid;

import 'package:PiliPlus/utils/device_utils.dart';
import 'package:ffi/ffi.dart';

/// 短促的过渡开始时告知系统界面与光栅化线程的负载即将上升（Android 16 起的
/// Performance Hint）
///
/// 频率按近期负载调节，过渡开始时仍处于低位，等其自行升高时过渡已过去大半
abstract final class FrameBoost {
  static const _apiLevel = 36;

  /// 120 Hz 的一帧，单位纳秒
  static const _target = 8333333;

  static Pointer<Void> _session = nullptr;
  static late final Pointer<Utf8> _name;
  static late final int Function(Pointer<Void>, bool, bool, Pointer<Utf8>)
  _increase;
  static late final int Function(Pointer<Void>, bool, bool, Pointer<Utf8>)
  _reset;

  /// 首帧后调用，此时光栅化线程已创建
  static void init() {
    if (!Platform.isAndroid || DeviceUtils.sdkInt < _apiLevel) return;
    final lib = DynamicLibrary.open('libandroid.so');
    final manager = lib
        .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
          'APerformanceHint_getManager',
        )();
    if (manager == nullptr) return;
    final threads = [pid, ..._rasterThreads()];
    _session = using((arena) {
      final tids = arena<Int32>(threads.length);
      tids.asTypedList(threads.length).setAll(0, threads);
      return lib
          .lookupFunction<
            Pointer<Void> Function(Pointer<Void>, Pointer<Int32>, Size, Int64),
            Pointer<Void> Function(Pointer<Void>, Pointer<Int32>, int, int)
          >('APerformanceHint_createSession')(
        manager,
        tids,
        threads.length,
        _target,
      );
    });
    if (_session == nullptr) return;
    _name = 'transition'.toNativeUtf8();
    _increase = lib.lookupFunction<
      Int Function(Pointer<Void>, Bool, Bool, Pointer<Utf8>),
      int Function(Pointer<Void>, bool, bool, Pointer<Utf8>)
    >('APerformanceHint_notifyWorkloadIncrease', isLeaf: true);
    _reset = lib.lookupFunction<
      Int Function(Pointer<Void>, Bool, Bool, Pointer<Utf8>),
      int Function(Pointer<Void>, bool, bool, Pointer<Utf8>)
    >('APerformanceHint_notifyWorkloadReset', isLeaf: true);
  }

  static Iterable<int> _rasterThreads() sync* {
    for (final task in Directory('/proc/self/task').listSync()) {
      try {
        if (File('${task.path}/comm').readAsStringSync().trim() == '1.raster') {
          yield int.parse(task.path.split('/').last);
        }
      } catch (_) {}
    }
  }

  static void start() {
    if (_session != nullptr) _increase(_session, true, true, _name);
  }

  static void stop() {
    if (_session != nullptr) _reset(_session, true, true, _name);
  }
}
