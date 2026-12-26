import 'dart:async';
import 'dart:io' show Platform;

import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/video/play/url.dart' as http_model show Volume;
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/audio_output_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/services/linked_playback/diagnostics.dart';
import 'package:PiliPlus/services/linked_playback/linked_playback.dart';
import 'package:PiliPlus/services/linked_playback/player_access.dart';
import 'package:PiliPlus/services/playback_focus.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/services/shutdown_timer_service.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/video_utils.dart' show playerHeaders;
import 'package:flutter/widgets.dart'
    show AnimationController, BuildContext, ModalRoute, TickerProvider;
import 'package:get/get.dart';
import 'package:media_kit/media_kit.dart';

mixin BaseAudioController<T>
    on
        GetxController,
        TickerProvider,
        BlockConfigMixin,
        BlockMixin,
        AudioNormalizationMixin {
  Future<void>? _initFuture;
  @override
  Player? player;
  List<StreamSubscription>? subscriptions;

  int? index;
  List<T>? playlist;
  final audioItem = Rxn<T>();

  Duration? start;
  VideoDetailController? videoDetailController;

  late bool isDragging = false;
  final RxInt position = RxInt(0);
  final RxInt duration = RxInt(0);

  Timer? _statusTimer;
  double? _lastVolume;
  late double speed = 1.0;
  PlayerStatus playerStatus = .paused;
  late final RxDouble desktopVolume = RxDouble(Pref.desktopVolume);
  late final Rx<PlayRepeat> playMode = Pref.audioPlayMode.obs;
  late final AnimationController animController;

  void didChangeDependencies(BuildContext context) {}

  @override
  void onInit() {
    super.onInit();
    final args = Get.arguments;
    start = args['start'];
    if (args['heroTag'] case String heroTag) {
      try {
        videoDetailController = Get.find<VideoDetailController>(tag: heroTag);
      } catch (_) {}
    }

    claimMediaControls();
    playbackFocus.addListener(_onVideoPlayback);

    animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );

    shutdownTimerService.addTarget(_shutdownTarget);
  }

  late final ShutdownTarget _shutdownTarget = (
    pause: onPause,
    isPlaying: isPlaying,
  );

  void setSpeed(double value) {
    if (player case final player?) {
      speed = value;
      player.setRate(value);
      updatePlaybackState();
    }
  }

  /// 用户静音、取消静音
  void toggleVolume() {
    if (_lastVolume == null) {
      _lastVolume = desktopVolume.value;
      setVolume(0, clearLastVolme: false);
    } else {
      setVolume(_lastVolume!);
    }
    linkedPlayback.onUserVolume(desktopVolume.value);
  }

  void setVolume(double volume, {bool clearLastVolme = true}) {
    if (clearLastVolme) {
      _lastVolume = null;
    }
    desktopVolume.value = volume;
    setVolumeCapped(player, volume);
  }

  void syncVolume([_]) {
    final volume = desktopVolume.value;
    if (PlPlayerController.instance case final controller?) {
      controller
        ..volume.value = volume
        ..setVolumeCapped(controller.videoPlayerController, volume);
    }
    GStorage.setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
    // 用户调节音量条结束
    linkedPlayback.onUserVolume(volume);
  }

  void startStatusTimer() {
    _statusTimer?.cancel();
    _statusTimer = Timer(
      const Duration(milliseconds: 500),
      updatePlaybackState,
    );
  }

  void stopStatusTimer() {
    _statusTimer?.cancel();
    _statusTimer = null;
  }

  bool isPlaying() {
    return player?.state.playing ?? false;
  }

  bool hasEpisodes() => playlist != null && playlist!.length > 1;

  /// 本页面位于最上层时由其响应系统媒体控制
  void claimMediaControls() {
    videoPlayerServiceHandler
      ?..onPlay = onPlay
      ..onPause = onPause
      ..onSeek = onSeek
      ..onSkipToNext = playNext
      ..onSkipToPrevious = playPrev
      ..isPlaying = isPlaying
      ..hasEpisodes = hasEpisodes;
  }

  /// 已让出给视频播放：返回本页前不自动播放，也不更新系统媒体信息
  bool _yielded = false;

  /// 让出或关闭后，迟到的请求结果不再发布到系统媒体
  bool get publishesMedia => !_yielded && !isClosed;

  /// 视频开始播放时暂停本页并交出系统媒体控制，返回本页时取回
  void _onVideoPlayback() {
    _yielded = true;
    // 主控的联动内容不再是本页
    linkedPlayback.releaseTarget(_linkedTarget);
    stopStatusTimer();
    // 音频焦点已由视频取得，不释放
    if (isPlaying()) {
      onPause(isInterrupt: true);
    }
    yieldMediaControls();
  }

  void yieldMediaControls() {
    final handler = videoPlayerServiceHandler;
    if (handler != null && handler.onPlay == onPlay) {
      handler
        ..onPlay = null
        ..onPause = null
        ..onSeek = null
        ..onSkipToNext = null
        ..onSkipToPrevious = null
        ..isPlaying = null
        ..hasEpisodes = null;
    }
  }

  /// 返回本页面时取回系统媒体控制与媒体信息，覆盖页面未播放视频时不变
  void reclaimMediaControls() {
    _yielded = false;
    claimMediaControls();
    if (audioItem.value case final item?) {
      updateCurrItem(item);
    }
    if (player != null) {
      updatePlaybackState();
    }
  }

  Future<void>? onPlay() {
    if (_takeLinkedPlay()) return Future.value();
    final player = this.player;
    if (player == null) return null;
    return _play(player);
  }

  /// 播放并取得音频焦点
  Future<void> _play(Player player) async {
    await player.play();
    await audioSessionHandler?.setActive(true);
  }

  /// 本页开始播放前调用：重新取得播放归属的（如返回本页后继续）先重新成为联动的
  /// 内容，再由联动决定是否接管；主控需要与跟随端共同起播时到约定时刻才出声。
  /// 返回是否已接管
  bool _takeLinkedPlay() {
    final player = this.player;
    if (player == null || player.state.playing) return false;
    _resumeLinked();
    return linkedPlayback.takePlay(_linkedTarget);
  }

  /// 暂停播放：主动暂停时让出音频焦点，[isInterrupt] 为被打断（焦点暂时失去、
  /// 让出给视频、联动暂停）时保留
  Future<void>? onPause({bool isInterrupt = false}) {
    final player = this.player;
    if (player == null) return null;
    return _pause(player, isInterrupt);
  }

  Future<void> _pause(Player player, bool isInterrupt) async {
    await player.pause();
    if (!isInterrupt) await audioSessionHandler?.setActive(false);
  }

  Future<void>? playOrPause() {
    if (player?.state.playing ?? false) return onPause();
    return onPlay();
  }

  @override
  Future<void>? onSeek(Duration duration) {
    linkedPlayback.noteSeek(_linkedTarget);
    updatePlaybackState(position: duration);
    return player?.seek(duration);
  }

  void updateCurrItem(T item) {
    audioItem.value = item;
  }

  bool? _grpcHeader;

  void _setMediaHeaderIfNeeded(bool grpc) {
    if (isFileSource || _grpcHeader == grpc) return;
    _grpcHeader = grpc;
    final (String userAgent, String? referer) = playerHeaders(grpc);
    player!.setMediaHeader(
      userAgent: userAgent,
      // mpv cannot clear referer option
      headers: {'Referer': ?referer},
    );
  }

  /// 初始进度只用于进入页面时的那次请求
  Duration? takeStart() {
    final start = this.start;
    this.start = null;
    return start;
  }

  /// 最近一次打开播放源的请求
  ShutdownLoad? openingLoad;

  /// 本页所在的路由，用于判断本页实例是否在最上层
  ModalRoute<Object?>? route;

  /// 本页持有播放归属：最近登记播放内容的是本页，或本页正显示在最上层（用户在本页操作）
  bool get _ownsPlayback =>
      linkedPlayback.isCurrentOwner(_linkedTarget) ||
      (route?.isCurrent ?? false);

  /// 发出请求时固定分P 与联动内容，以最近一次请求为准，迟到的旧结果不再打开
  AudioRequest beginRequest() {
    // 最上层（或正在打开的）本页发起的请求取得播放归属，后台页面的续播不能再作废它
    if (route?.isCurrent ?? true) {
      linkedPlayback.claim(_linkedTarget);
    }
    // 重新加载：此前的失败不再有效，进行中的等待打开结束
    _failedCid = null;
    _openWait?.cancel();
    final load = openingLoad = shutdownTimerService.beginLoad();
    return AudioRequest(
      load: load,
      cid: currCid,
      content: linkedContent,
      epoch: linkedPlayback.epoch,
    );
  }

  Future<void> onOpenMedia(
    String url, {
    bool grpc = true,
    http_model.Volume? volume,
    Duration? start,
    required AudioRequest request,
  }) async {
    final load = request.load;
    await _initPlayerIfNeeded();
    final player = this.player;
    if (player == null || !identical(openingLoad, load)) {
      return;
    }
    AudioOutput.apply(player);
    final extras = audioFilterExtras(volume);
    _setMediaHeaderIfNeeded(grpc);
    _loadedCid = null;
    // 已让出给视频，或请求期间其他页面（如视频）已登记播放内容，或本页已不持有
    // 播放归属（如视频已登记、正等待起播时本页自动续播）：不登记为联动内容，也不自动播放
    final superseded = linkedPlayback.epoch != request.epoch || !_ownsPlayback;
    final linkedLoad = _yielded || superseded
        ? null
        : linkedPlayback.gateLoad(
            request.content,
            _linkedTarget,
            // 本次加载的停止、暂缓状态随加载转交给联动
            autoplay: () => !_yielded,
            load: load,
          );
    // 打开命令返回时文件尚未打开，以实际打开的结果为准；打开前订阅，不漏掉打开
    // 期间的失败事件
    final wait = _openWait = _OpenWait(player);
    final String? failure;
    try {
      await player.open(
        Media(url, start: linkedLoad?.position ?? start, extras: extras),
        play: false,
      );
      failure = await wait.result;
    } finally {
      wait.cancel();
      if (identical(_openWait, wait)) _openWait = null;
    }
    // 已被新请求取代或页面已关闭时不播放
    if (isClosed ||
        !identical(openingLoad, load) ||
        !identical(this.player, player)) {
      return;
    }
    if (failure == null) {
      _loadedCid = request.cid;
    } else {
      // 联动的加载完成回调按未加载处理；之后同一内容可重新取地址并打开
      linkedFailed(request.cid, '音频打开失败');
    }
    if (linkedLoad != null) {
      if (_yielded) {
        // 加载期间让出给视频
        linkedPlayback.releaseTarget(_linkedTarget);
      } else {
        linkedLoad.loaded();
      }
      return;
    }
    // 定时关闭在加载期间到期或已让出给视频时不再播放
    if (failure == null &&
        !_yielded &&
        !superseded &&
        shutdownTimerService.canAutoplay(load)) {
      _play(player);
    }
  }

  /// 进行中的等待打开，新请求或页面关闭时提前结束
  _OpenWait? _openWait;

  // 联动播放

  late final _linkedTarget = _AudioLinkedTarget(this);

  /// 已实际打开的分P，打开新的播放源期间及打开失败时为空
  int? _loadedCid;

  /// 最近一次加载失败的分P，重新加载时清除
  int? _failedCid;
  String? _failure;

  /// 正在播放（请求）的分P
  int get currCid;

  /// 可联动播放的内容，不支持联动时为空
  LinkedContent? get linkedContent;

  void linkedFailed(int cid, String reason) {
    if (linkedContent == null) return;
    _failedCid = cid;
    _failure = reason;
    linkedPlayback.loadFailed(LinkedKind.audio, cid, reason);
  }

  /// 开始或继续播放已加载的内容（如返回本页后继续）时重新成为联动的内容
  void _resumeLinked() {
    final cid = _loadedCid;
    if (_yielded || cid == null) return;
    // 只有最上层本页的主动恢复或仍持有归属时才重新登记；后台页的自动重播、迟到的
    // 播放事件不覆盖前台页面已登记的内容
    if (!(route?.isCurrent ?? false) &&
        !linkedPlayback.isCurrentOwner(_linkedTarget)) {
      return;
    }
    final content = linkedContent;
    if (content != null && content.cid != cid) return;
    linkedPlayback.resume(content, _linkedTarget);
  }

  /// 联动播放切换到同页面的另一内容，不能切换时返回 false
  bool openLinked(LinkedContent content);

  void updatePlaybackState({Duration? position, String? debugLabel}) {
    if (!publishesMedia) {
      return;
    }
    videoPlayerServiceHandler?.onUpdateState(
      playerStatus,
      false,
      false,
      position: position ?? player?.state.position ?? .zero,
      speed: speed,
      debugLabel: debugLabel,
    );
  }

  /// 并发请求共用同一次播放器创建
  Future<void> _initPlayerIfNeeded() => _initFuture ??= _initPlayer();

  Future<void> _initPlayer() async {
    assert(player == null, subscriptions = null);
    player = await Player.create(
      configuration: PlayerConfiguration(
        logLevel: linkedDiagnostics.logLevel(.error),
        options: {
          if (Platform.isAndroid) 'ao': Pref.audioOutput,
          ...Pref.initBuffer(),
        },
      ),
    );
    linkedDiagnostics.attach(player!, .error);
    if (isClosed) {
      player!.dispose();
      player = null;
      return;
    }
    // >100% 的音量走 af 增益+限幅，避免直接放大 mpv volume 导致削波；创建期间
    // 音量有变化（如联动设置跟随端音量）时按最新的音量
    final volumeSet = setVolumeCapped(
      player,
      PlatformUtils.isDesktop ? desktopVolume.value : Pref.playerVolume / 100,
    );
    final stream = player!.stream;
    subscriptions = [
      stream.position.listen((position) {
        if (isDragging) return;
        final seconds = position.inSeconds;
        if (seconds != this.position.value) {
          if (seconds == 0 && playerStatus.isPlaying) {
            updatePlaybackState(position: position);
          }
          this.position.value = seconds;
          videoDetailController?.playedTime = position;
        }
      }),
      stream.duration.listen((duration) {
        this.duration.value = duration.inSeconds;
      }),
      stream.playing.listen((playing) {
        if (playing) {
          _resumeLinked();
          animController.forward();
          playerStatus = .playing;
          stopStatusTimer();
          updatePlaybackState();
        } else {
          animController.reverse();
          playerStatus = .paused;
          startStatusTimer();
        }
      }),
      stream.buffering.listen((bool buffering) {
        if (!playerStatus.isCompleted) {
          stopStatusTimer();
          updatePlaybackState();
        }
      }),
      stream.completed.listen((completed) {
        if (completed) {
          videoDetailController?.playedTime = player!.state.duration;
          playerStatus = .completed;
          startStatusTimer();
          if (shutdownTimerService.isWaiting) {
            shutdownTimerService.handleWaiting();
          } else if (!linkedPlayback.isFollowing) {
            // 联动跟随时由主控决定下一项
            switch (playMode.value) {
              case .pause:
                break;
              case .listOrder:
                playNext();
                break;
              case .singleCycle:
                onPlay();
                break;
              case .listCycle:
                if (!playNext()) {
                  if (index != null && index != 0 && playlist != null) {
                    playIndex(0);
                  } else {
                    onPlay();
                  }
                }
                break;
              case .autoPlayRelated:
            }
          }
        }
      }),
    ];
    if (PlatformUtils.isDesktop) {
      // 补写完成后才交给联动采样
      await volumeSet;
      if (!isClosed) linkedPlayback.onPlayerCreated(_linkedTarget);
    }
  }

  bool playPrev();

  bool playNext();

  void playIndex(int index);

  @override
  BlockConfigMixin get blockConfig => this;

  @override
  int get currPosInMilliseconds => player?.state.position.inMilliseconds ?? 0;

  @override
  int? get timeLength => player?.state.duration.inMilliseconds ?? 0;

  @override
  bool get autoPlay => true;

  @override
  bool get preInitPlayer => true;

  @override
  void onClose() {
    _openWait?.cancel();
    linkedPlayback.releaseTarget(_linkedTarget);
    stopStatusTimer();
    shutdownTimerService.removeTarget(_shutdownTarget);
    playbackFocus.removeListener(_onVideoPlayback);
    yieldMediaControls();
    videoPlayerServiceHandler
      ?..onVideoDetailDispose(hashCode.toString())
      ..clearIfNeeded();
    subscriptions?.forEach((e) => e.cancel());
    subscriptions?.clear();
    subscriptions = null;
    player?.dispose();
    player = null;
    animController.dispose();
    videoDetailController = null;
    super.onClose();
  }
}

/// 一次播放地址请求：发出时的加载许可、分P、联动内容与登记代次
class AudioRequest {
  const AudioRequest({
    required this.load,
    required this.cid,
    required this.content,
    required this.epoch,
  });

  final ShutdownLoad load;
  final int cid;
  final LinkedContent? content;
  final int epoch;
}

/// 等待一次播放源实际打开：时长可用即打开成功，返回 null；打开失败、超时返回原因；
/// 被新请求取代、页面关闭、播放器释放时提前结束并返回 null，由调用方按已被取代处理。
/// 在打开前订阅以捕获新源早期的失败；打开时先停止旧源并发出零时长，此前的事件
/// 属于旧源，不计入
final class _OpenWait {
  _OpenWait(Player player) {
    _subscriptions = [
      player.stream.duration.listen((duration) {
        if (duration == Duration.zero) {
          _started = true;
        } else if (_started) {
          _finish(null);
        }
      }, onDone: cancel),
      player.stream.error.listen((error) {
        if (_started &&
            (error.startsWith('Failed to open') ||
                error.startsWith('Failed to recognize file format'))) {
          _finish(error);
        }
      }, onDone: cancel),
    ];
    _timer = Timer(_timeout, () => _finish('打开超时'));
  }

  /// 打开的上限，超时按失败处理，之后可重新取地址并打开
  static const _timeout = Duration(seconds: 20);

  /// 旧源已停止，此后的事件属于本次打开
  bool _started = false;

  final _completer = Completer<String?>();
  late final List<StreamSubscription<Object>> _subscriptions;
  late final Timer _timer;

  Future<String?> get result => _completer.future;

  void cancel() => _finish(null);

  void _finish(String? failure) {
    if (_completer.isCompleted) return;
    _timer.cancel();
    for (final subscription in _subscriptions) {
      subscription.cancel();
    }
    _completer.complete(failure);
  }
}

final class _AudioLinkedTarget implements LinkedTarget {
  _AudioLinkedTarget(this._controller);

  final BaseAudioController _controller;

  @override
  LinkedKind get kind => LinkedKind.audio;

  @override
  bool get isActive => !_controller.isClosed;

  @override
  bool get isLoading =>
      _controller._loadedCid == null && _controller._failedCid == null;

  @override
  Player? playerFor(int cid) {
    final player = _controller.player;
    if (_controller.isClosed ||
        player == null ||
        player.disposed ||
        _controller._loadedCid != cid) {
      return null;
    }
    return player;
  }

  @override
  String? failureFor(int cid) =>
      _controller._failedCid == cid ? _controller._failure : null;

  @override
  double get rate => _controller.speed;

  @override
  Future<void> setRate(double rate) async {
    _controller.setSpeed(rate);
  }

  @override
  Future<void> play() async {
    await _controller.onPlay();
  }

  @override
  void resume() => _controller.onPlay();

  @override
  Future<void> pause() async {
    await _controller.onPause(isInterrupt: true);
  }

  @override
  Future<void> seek(Duration position) async {
    await _controller.player?.seek(position);
  }

  @override
  double? get playerVolume {
    if (_controller.player case final player?) {
      if (LinkedPlayer.volume(player) case final volume?) return volume;
    }
    return _controller.desktopVolume.value;
  }

  /// 同时结束静音
  @override
  void setPlayerVolume(double volume) => _controller.setVolume(volume);

  @override
  bool open(LinkedContent content) {
    if (_controller.isClosed) return false;
    return _controller.openLinked(content);
  }
}
