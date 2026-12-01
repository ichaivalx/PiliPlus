import 'dart:async' show Timer;
import 'dart:convert' show utf8;
import 'dart:developer' show Timeline;
import 'dart:io';
import 'dart:ui' show FramePhase, FrameTiming, PlatformDispatcher;

import 'package:PiliPlus/services/mini_player/mini_player_session.dart';
import 'package:PiliPlus/services/process_text_cache.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final miniPlayerDiagnostics = MiniPlayerDiagnostics._();

/// 小窗过渡的卡顿记录（Android）：过渡开始到结束后 [_tailUs] 内出现超过
/// [_slowUs] 的帧时写一条记录，位于应用的外部存储目录（可直接 adb pull），
/// 超过 [_maxBytes] 时改为备份文件（只保留一个）
class MiniPlayerDiagnostics with WidgetsBindingObserver {
  MiniPlayerDiagnostics._();

  static const _tailUs = 1500000;

  /// release 下帧耗时约每秒上报一批，收集窗口结束后再等一批
  static const _grace = Duration(milliseconds: 1500);

  /// 开始时所在的帧（如手势触发的帧）一并计入
  static const _leadUs = 20000;
  static const _slowUs = 16000;
  static const _maxBytes = 1024 * 1024;
  static const _flushDelay = Duration(seconds: 2);

  _Transition? _current;
  final List<_Transition> _pending = [];
  bool _listening = false;

  final _buffer = StringBuffer();
  Timer? _flushTimer;
  Future<void> _writing = Future.value();
  int? _size;
  late final Future<String?> _directory = _resolveDirectory();

  static Future<String?> _resolveDirectory() async {
    final dir = await getExternalStorageDirectory();
    return dir == null ? null : p.join(dir.path, 'mini_player_logs');
  }

  Iterable<_Transition> get _active => [?_current, ..._pending];

  /// 过渡开始，进行中的上一次随之结束
  void begin(String kind) {
    if (!Platform.isAndroid) return;
    end();
    _current = _Transition(kind, Timeline.now - _leadUs);
    if (!_listening) {
      _listening = true;
      SchedulerBinding.instance.addTimingsCallback(_onTimings);
      WidgetsBinding.instance.addObserver(this);
    }
  }

  /// 过渡中的阶段
  void mark(String name) => _current?.marks.add((name, Timeline.now));

  /// 过渡结束（含撤销），之后再收集 [_tailUs] 内的帧
  void end() {
    final transition = _current;
    if (transition == null) return;
    _current = null;
    transition.endUs = Timeline.now;
    _pending.add(transition);
    Timer(
      const Duration(microseconds: _tailUs) + _grace,
      () => _finish(transition),
    );
  }

  @override
  void didChangeMetrics() {
    final now = Timeline.now;
    for (final transition in _active) {
      if (transition.covers(now)) {
        transition.metrics.add(now);
      }
    }
  }

  void _onTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      final vsync = timing.timestampInMicroseconds(FramePhase.vsyncStart);
      for (final transition in _active) {
        if (transition.covers(vsync)) {
          transition.frames++;
          if (timing.totalSpan.inMicroseconds > _slowUs) {
            transition.slow.add(timing);
          }
        }
      }
    }
  }

  void _finish(_Transition transition) {
    _pending.remove(transition);
    if (transition.slow.isNotEmpty) {
      _buffer.write(transition.format());
      _flushTimer ??= Timer(_flushDelay, _flush);
    }
    if (_current == null && _pending.isEmpty && _listening) {
      _listening = false;
      SchedulerBinding.instance.removeTimingsCallback(_onTimings);
      WidgetsBinding.instance.removeObserver(this);
    }
  }

  void _flush() {
    _flushTimer = null;
    final text = _buffer.toString();
    _buffer.clear();
    _writing = _writing.then((_) => _write(text)).catchError((_) {});
  }

  Future<void> _write(String text) async {
    final directory = await _directory;
    if (directory == null) return;
    final file = File(p.join(directory, 'transition.log'));
    final bytes = utf8.encode(text);
    var size = _size;
    if (size == null) {
      await Directory(directory).create(recursive: true);
      size = await file.exists() ? await file.length() : 0;
    }
    if (size > 0 && size + bytes.length > _maxBytes) {
      await file.rename(p.join(directory, 'transition.1.log'));
      size = 0;
    }
    await file.writeAsBytes(bytes, mode: FileMode.append, flush: true);
    _size = size + bytes.length;
  }
}

class _Transition {
  _Transition(this.kind, this.startUs)
    : time = DateTime.now(),
      semantics = SemanticsBinding.instance.semanticsEnabled,
      accessibleNavigation =
          PlatformDispatcher.instance.accessibilityFeatures.accessibleNavigation,
      routes = miniPlayerSession.routeCount,
      hosts = miniPlayerSession.hosts.length,
      queries = ProcessTextCache.queries,
      misses = ProcessTextCache.misses;

  final String kind;
  final int startUs;
  final DateTime time;
  final bool semantics;
  final bool accessibleNavigation;
  final int routes;
  final int hosts;
  final int queries;
  final int misses;

  int? endUs;
  final List<(String, int)> marks = [];
  final List<int> metrics = [];
  int frames = 0;
  final List<FrameTiming> slow = [];

  bool covers(int us) =>
      us >= startUs &&
      (endUs == null || us <= endUs! + MiniPlayerDiagnostics._tailUs);

  String _at(int us) => '+${((us - startUs) / 1000).toStringAsFixed(1)}';

  static String _ms(Duration duration) =>
      (duration.inMicroseconds / 1000).toStringAsFixed(1);

  String format() {
    final buffer = StringBuffer()
      ..writeln(
        '${time.toIso8601String()} $kind uptime=${_uptime()} '
        'semantics=$semantics accessibleNavigation=$accessibleNavigation '
        'routes=$routes hosts=$hosts '
        'processText=${ProcessTextCache.queries - queries}'
        '/${ProcessTextCache.misses - misses} '
        'frames=$frames slow=${slow.length}',
      )
      ..writeln(
        '  marks: ${[for (final (name, us) in marks) '$name${_at(us)}', 'end${_at(endUs!)}'].join(' ')}',
      );
    if (metrics.isNotEmpty) {
      buffer.writeln('  metrics: ${metrics.map(_at).join(' ')}');
    }
    for (final timing in slow) {
      buffer.writeln(
        '  frame ${_at(timing.timestampInMicroseconds(FramePhase.vsyncStart))} '
        'build=${_ms(timing.buildDuration)} '
        'raster=${_ms(timing.rasterDuration)} '
        'vsync=${_ms(timing.vsyncOverhead)} '
        'total=${_ms(timing.totalSpan)}',
      );
    }
    return buffer.toString();
  }

  /// 进程运行时长，按 /proc 中进程的启动时刻（时钟节拍，100 Hz）计算
  static String _uptime() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      final fields = stat.substring(stat.lastIndexOf(')') + 2).split(' ');
      final start = int.parse(fields[19]) / 100;
      final now = double.parse(
        File('/proc/uptime').readAsStringSync().split(' ').first,
      );
      final seconds = (now - start).round();
      return '${seconds ~/ 3600}h${seconds % 3600 ~/ 60}m${seconds % 60}s';
    } catch (_) {
      return '?';
    }
  }
}
