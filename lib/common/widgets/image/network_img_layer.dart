import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/models/common/image_type.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';

class NetworkImgLayer extends StatelessWidget {
  const NetworkImgLayer({
    super.key,
    required this.src,
    required double this.width,
    required double this.height,
    this.type = .def,
    this.fadeInDuration = Duration.zero,
    this.quality = 10,
    this.borderRadius = Style.mdRadius,
    this.placeHolder,
    this.fit = .cover,
    this.alignment = .center,
    this.isCacheWidth = true,
    this.originalSize = false,
  });

  const NetworkImgLayer.adaptive({
    super.key,
    required this.src,
    this.type = .def,
    this.fadeInDuration = Duration.zero,
    this.quality = 10,
    this.borderRadius = Style.mdRadius,
    this.placeHolder,
    this.fit = .cover,
    this.alignment = .center,
    this.isCacheWidth = true,
    this.originalSize = false,
  }) : width = null,
       height = null;

  final String? src;
  final double? width;
  final double? height;
  final ImageType type;
  final Duration fadeInDuration;
  final int quality;
  final BorderRadius borderRadius;
  final ValueGetter<Widget?>? placeHolder;
  final BoxFit fit;
  final Alignment alignment;
  final bool isCacheWidth;

  /// 点击后看大图的图片：地址与看大图时先显示的低质量图一致，直接命中缓存
  final bool originalSize;

  /// 图片地址；封面等与头像按显示宽度请求，表情与挂件（[ImageType.emote]）仍取
  /// 原尺寸
  static String urlOf(
    BuildContext context,
    String src, {
    required double width,
    ImageType type = .def,
    int quality = 10,
  }) => type == .emote
      ? ImageUtils.thumbnailUrl(src, quality: quality)
      : ImageUtils.sizedThumbnailUrl(
          src,
          quality: quality,
          width: width * MediaQuery.devicePixelRatioOf(context),
          isAvatar: type == .avatar,
        );

  static Color? reduceLuxColor = Pref.reduceLuxColor;
  static bool reduce = false;

  @override
  Widget build(BuildContext context) {
    final isEmote = type == .emote;
    final isAvatar = type == .avatar;
    if (src?.isNotEmpty == true) {
      Widget child = width == null && _isSized
          ? LayoutBuilder(
              builder: (context, constraints) => _buildImage(
                context,
                isEmote: isEmote,
                isAvatar: isAvatar,
                width: constraints.maxWidth,
              ),
            )
          : _buildImage(
              context,
              isEmote: isEmote,
              isAvatar: isAvatar,
              width: width,
            );
      if (isEmote) {
        return child;
      } else if (isAvatar) {
        return ClipOval(child: child);
      } else {
        return ClipRRect(borderRadius: borderRadius, child: child);
      }
    } else {
      return placeHolder?.call() ??
          _placeholder(context, isEmote: isEmote, isAvatar: isAvatar);
    }
  }

  bool get _isSized => type != .emote && isCacheWidth && !originalSize;

  Widget _buildImage(
    BuildContext context, {
    required bool isEmote,
    required bool isAvatar,
    required double? width,
  }) {
    final imageUrl = _isSized
        ? urlOf(
            context,
            src!,
            width: width!,
            type: type,
            quality: quality,
          )
        : ImageUtils.thumbnailUrl(src, quality: quality);
    return CachedNetworkImage(
      gaplessPlayback: true,
      isCacheWidth: isCacheWidth,
      imageUrl: imageUrl,
      cacheKey: imageUrl,
      width: width,
      height: height,
      fit: fit,
      alignment: alignment,
      fadeInDuration: fadeInDuration,
      filterQuality: .low,
      placeholder: (_, _) => placeHolder != null
          ? placeHolder!()
          : _placeholder(context, isEmote: isEmote, isAvatar: isAvatar),
      errorBuilder: (_, _, _) =>
          _placeholder(context, isEmote: isEmote, isAvatar: isAvatar),
      colorBlendMode: reduce ? .modulate : null,
      color: reduce ? reduceLuxColor : null,
    );
  }

  Widget _placeholder(
    BuildContext context, {
    required bool isEmote,
    required bool isAvatar,
  }) {
    return Container(
      width: width,
      height: height,
      clipBehavior: isEmote ? .none : .antiAlias,
      decoration: BoxDecoration(
        shape: isAvatar ? .circle : .rectangle,
        color: ColorScheme.of(context).onInverseSurface.withValues(alpha: 0.4),
        borderRadius: isEmote || isAvatar ? null : borderRadius,
      ),
      child: Image.asset(
        gaplessPlayback: true,
        isAvatar ? Assets.avatarPlaceHolder : Assets.loading,
        width: width,
        height: height,
        cacheWidth: width?.cacheSize(context),
        colorBlendMode: reduce ? .modulate : null,
        color: reduce ? reduceLuxColor : null,
      ),
    );
  }
}
