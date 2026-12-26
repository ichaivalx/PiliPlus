import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/models/common/image_type.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:cached_network_image_ce/cached_network_image.dart';
import 'package:flutter/widgets.dart';
import 'package:piliplus_share/resize_image/resize_image_provider.dart';

/// 预先下载并解码图片，之后显示时直接命中图片缓存；[url] 与 [width] 需与
/// 显示时的 `CachedNetworkImage` 一致（默认按显示宽度解码）
void precacheNetworkImage(
  BuildContext context,
  String url, {
  required double width,
}) {
  precacheImage(
    ResizeImageExt(
      CachedNetworkImageProvider(url, cacheKey: url),
      width: width,
    ),
    context,
    onError: (_, _) {},
  );
}

/// 按 `NetworkImgLayer` 的图片地址与解码尺寸预先缓存
void precacheNetworkImg(
  BuildContext context,
  String? src, {
  required double width,
  ImageType type = .def,
  bool originalSize = false,
}) {
  if (src == null || src.isEmpty) {
    return;
  }
  precacheNetworkImage(
    context,
    originalSize
        ? ImageUtils.thumbnailUrl(src, quality: 10)
        : NetworkImgLayer.urlOf(context, src, width: width, type: type),
    width: width,
  );
}
