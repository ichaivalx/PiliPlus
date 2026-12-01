import 'dart:io' show Platform;
import 'dart:ui' as ui show PlatformMessageResponseCallback;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 文本处理操作（Android 的 PROCESS_TEXT）的查询结果缓存
///
/// `SelectableRegion` 与 `EditableText` 每次挂载都向引擎查询可处理文本的应用，
/// 引擎每次都重新读取各应用的名称，在 Android 主线程上可达数十毫秒，挂载
/// 落在动画中时直接阻塞帧。引擎对应用列表本身只查询一次，这里同样缓存首个
/// 成功的回复，语言变化时清空
abstract final class ProcessTextCache {
  static const _method = 'ProcessText.queryTextActions';
  static const _codec = StandardMethodCodec();

  static Future<ByteData?>? _reply;

  /// 累计的查询次数及其中实际发往引擎的次数
  static int queries = 0;
  static int misses = 0;

  static void clear() => _reply = null;

  /// 首帧后查询一次，之后的挂载直接命中
  static void prewarm() {
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => DefaultProcessTextService().queryTextActions(),
      );
    }
  }

  static bool _isQuery(String channel, ByteData? message) =>
      channel == SystemChannels.processText.name &&
      message != null &&
      _codec.decodeMethodCall(message).method == _method;

  static Future<ByteData?>? _query(
    BinaryMessenger messenger,
    String channel,
    ByteData message,
  ) {
    queries++;
    if (_reply case final reply?) {
      return reply;
    }
    misses++;
    final reply = messenger.send(channel, message);
    if (reply == null) {
      return null;
    }
    late final Future<ByteData?> cached;
    cached = reply.then((data) {
      if (data == null || !_succeeded(data)) {
        _dropIfCurrent(cached);
      }
      return data;
    }, onError: (Object e, StackTrace s) {
      _dropIfCurrent(cached);
      Error.throwWithStackTrace(e, s);
    });
    return _reply = cached;
  }

  static void _dropIfCurrent(Future<ByteData?> reply) {
    if (identical(_reply, reply)) {
      _reply = null;
    }
  }

  static bool _succeeded(ByteData data) {
    try {
      _codec.decodeEnvelope(data);
      return true;
    } catch (_) {
      return false;
    }
  }
}

/// 应用的 binding 混入，让默认的 [BinaryMessenger] 经过 [ProcessTextCache]
mixin ProcessTextCacheBinding on WidgetsBinding {
  @override
  BinaryMessenger createBinaryMessenger() =>
      _ProcessTextCacheMessenger(super.createBinaryMessenger());

  @override
  void handleLocaleChanged() {
    ProcessTextCache.clear();
    super.handleLocaleChanged();
  }
}

class _ProcessTextCacheMessenger extends BinaryMessenger {
  const _ProcessTextCacheMessenger(this._inner);

  final BinaryMessenger _inner;

  @override
  Future<ByteData?>? send(String channel, ByteData? message) =>
      ProcessTextCache._isQuery(channel, message)
      ? ProcessTextCache._query(_inner, channel, message!)
      : _inner.send(channel, message);

  @override
  void setMessageHandler(String channel, MessageHandler? handler) =>
      _inner.setMessageHandler(channel, handler);

  @override
  Future<void> handlePlatformMessage(
    String channel,
    ByteData? data,
    ui.PlatformMessageResponseCallback? callback,
  ) =>
      // ignore: deprecated_member_use
      _inner.handlePlatformMessage(channel, data, callback);
}
