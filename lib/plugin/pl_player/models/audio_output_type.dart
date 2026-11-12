import 'dart:io';

import 'package:PiliPlus/models/common/enum_with_label.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:media_kit/media_kit.dart';

enum AudioOutput implements EnumWithLabel {
  audiotrack('AudioTrack'),
  aaudio('AAudio'),
  opensles('OpenSL ES'),
  ;

  static final defaultValue = values.map((e) => e.name).join(',');

  /// 打开媒体前调用：沿用的播放器的音频输出与设置不同时改为设置值（mpv 随即
  /// 重建音频输出），设置改动后下一次打开即生效
  static void apply(Player player) {
    if (!Platform.isAndroid || player.disposed) return;
    final value = Pref.audioOutput;
    if (player.getProperty('ao') != value) {
      player.setProperty('ao', value);
    }
  }

  @override
  final String label;
  const AudioOutput(this.label);
}
