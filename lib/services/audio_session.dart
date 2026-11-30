import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/services/linked_playback/linked_playback.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/services/shutdown_timer_service.dart';
import 'package:audio_session/audio_session.dart';

class AudioSessionHandler {
  late AudioSession _session;

  /// 被打断后待恢复，定时关闭到期时取消
  ShutdownLoad? _interruptResume;

  /// 打断开始时正在播放，结束时需恢复播放；否则只恢复进行中加载的自动播放
  bool _interruptedPlayback = false;

  /// 打断开始时持有系统媒体控制的听视频页的播放入口，为空时为视频播放器
  Future<void>? Function()? _interruptedAudio;

  Future<bool> setActive(bool active) {
    return _session.setActive(active);
  }

  AudioSessionHandler() {
    initSession();
  }

  /// 当前持有系统媒体控制的听视频页的播放入口，没有时由视频播放器播放
  static Future<void>? Function()? get _audioPlay {
    final handler = videoPlayerServiceHandler;
    return handler?.isPlaying == null ? null : handler!.onPlay;
  }

  /// 暂停播放，并暂缓进行中的加载（如小窗切换视频）完成后的自动播放
  void _beginInterrupt(bool playing) {
    final audioPlay = _audioPlay;
    if (playing) {
      if (audioPlay != null) {
        videoPlayerServiceHandler!.onPause?.call(isInterrupt: true);
      } else {
        PlPlayerController.pauseIfExists(isInterrupt: true);
      }
    }
    // 永久失去焦点时没有结束事件，旧的待恢复以本次打断为准
    _takeInterruptResume();
    shutdownTimerService.holdPendingAutoplay();
    _interruptResume = shutdownTimerService.beginLoad();
    _interruptedPlayback = playing;
    _interruptedAudio = audioPlay;
  }

  ShutdownLoad? _takeInterruptResume() {
    final resume = _interruptResume;
    if (resume != null) {
      _interruptResume = null;
      shutdownTimerService.endLoad(resume);
    }
    return resume;
  }

  /// 恢复被打断的播放方；打断期间系统媒体控制已换给另一方（如听视频让出给视频、
  /// 打开了另一个听视频页）时不恢复
  void _resumeInterrupted() {
    final audioPlay = _audioPlay;
    if (audioPlay != _interruptedAudio) return;
    if (audioPlay != null) {
      audioPlay();
    } else {
      PlPlayerController.resumeIfExists();
    }
  }

  Future<void> initSession() async {
    _session = await AudioSession.instance;
    _session.configure(const AudioSessionConfiguration.music());

    _session.interruptionEventStream.listen(_onInterrupted);

    // 耳机拔出暂停
    _session.becomingNoisyEventStream.listen((_) {
      // 已暂停时同样取消回到前台、打断结束后的自动恢复
      shutdownTimerService.cancelPendingAutoplay();
      videoPlayerServiceHandler?.onPause?.call() ??
          PlPlayerController.pauseIfExists();
    });
  }

  void _onInterrupted(AudioInterruptionEvent event) {
    if (event.begin) {
      switch (event.type) {
        case .duck:
          final player = PlPlayerController.instance;
          if (player != null && player.playerStatus.isPlaying) {
            player.setVolume(player.volume.value * 0.5, showIndicator: false);
          }
        case .pause:
        case .unknown:
          final isAudioPlaying = videoPlayerServiceHandler?.isPlaying;
          final playing = isAudioPlaying != null
              ? isAudioPlaying()
              : PlPlayerController.getPlayerStatusIfExists() ==
                    PlayerStatus.playing;
          if (playing || shutdownTimerService.hasPendingAutoplay) {
            _beginInterrupt(playing);
          }
      }
    } else {
      final resume = _takeInterruptResume();
      switch (event.type) {
        case .duck:
          final player = PlPlayerController.instance;
          player?.setVolume(player.volume.value * 2, showIndicator: false);
        case .pause:
          if (resume != null && shutdownTimerService.canAutoplay(resume)) {
            shutdownTimerService.releasePendingAutoplay();
            // 联动跟随时恢复当前跟随内容的播放器：打断期间主控可能已切换到
            // 听视频，原视频播放器已释放
            if (_interruptedPlayback && !linkedPlayback.resumeInterrupted()) {
              _resumeInterrupted();
            }
          }
        case .unknown:
      }
    }
  }
}
