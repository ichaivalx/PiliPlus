import 'dart:ffi';
import 'dart:io' show Directory, File, Platform;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// 过渡期间在光栅化线程所在的核心上空转，把频率顶到高位
///
/// 频率按近期负载调节，三百多毫秒的过渡结束时仍在低位。同簇核心共用频率，
/// 空转不占用光栅化线程自己的核心。Performance Hint 与 uclamp 在 OPD2415 上
/// 均不改变频率
abstract final class FrameBoost {
  /// 过渡被挂起（如切到后台）时的上限
  static const _limitMicros = 600000;

  static final Pointer<Bool> _active = calloc<Bool>();
  static SendPort? _worker;

  /// 首帧后调用，此时光栅化线程已创建
  static Future<void> init() async {
    if (!Platform.isAndroid) return;
    final rasterThread = _rasterThread();
    if (rasterThread == null) return;
    final port = ReceivePort();
    await Isolate.spawn(_work, (
      port.sendPort,
      _active.address,
      rasterThread,
    ), debugName: 'FrameBoost');
    _worker = await port.first as SendPort;
  }

  static int? _rasterThread() {
    for (final task in Directory('/proc/self/task').listSync()) {
      if (File('${task.path}/comm').readAsStringSync().trim() == '1.raster') {
        return int.parse(task.path.split('/').last);
      }
    }
    return null;
  }

  static void start() {
    if (_worker case final worker?) {
      _active.value = true;
      worker.send(null);
    }
  }

  static void stop() => _active.value = false;

  static void _work((SendPort, int, int) args) {
    final (reply, address, rasterThread) = args;
    final active = Pointer<Bool>.fromAddress(address);
    final libc = DynamicLibrary.process();
    final getAffinity = libc.lookupFunction<_AffinityNative, _Affinity>(
      'sched_getaffinity',
    );
    final setAffinity = libc.lookupFunction<_AffinityNative, _Affinity>(
      'sched_setaffinity',
    );
    const size = 8;
    final own = calloc<Uint64>();
    final raster = calloc<Uint64>();
    getAffinity(rasterThread, size, raster);
    final port = ReceivePort();
    reply.send(port.sendPort);
    port.listen((_) {
      // 线程取自线程池，用完恢复
      getAffinity(0, size, own);
      setAffinity(0, size, raster);
      final watch = Stopwatch()..start();
      while (active.value && watch.elapsedMicroseconds < _limitMicros) {
        // 每次读表都会分配对象，过于频繁会引发新生代 GC
        for (var i = 0; i < 100000; i++) {}
      }
      setAffinity(0, size, own);
    });
  }
}

typedef _AffinityNative = Int Function(Int, Size, Pointer<Uint64>);
typedef _Affinity = int Function(int, int, Pointer<Uint64>);
