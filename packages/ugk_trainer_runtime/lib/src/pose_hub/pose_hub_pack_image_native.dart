import 'dart:io';

import 'package:flutter/widgets.dart';

ImageProvider<Object> packImageProvider(Uri uri) => uri.scheme == 'file'
    ? FileImage(File.fromUri(uri))
    : NetworkImage(uri.toString());

Widget packImage(
  Uri uri, {
  required BoxFit fit,
  required String? semanticLabel,
  required ImageErrorWidgetBuilder errorBuilder,
  ImageFrameBuilder? frameBuilder,
  Key? key,
}) => uri.scheme == 'file'
    ? Image.file(
        File.fromUri(uri),
        key: key,
        fit: fit,
        semanticLabel: semanticLabel,
        errorBuilder: errorBuilder,
        frameBuilder: frameBuilder,
        gaplessPlayback: false,
      )
    : Image.network(
        uri.toString(),
        key: key,
        fit: fit,
        semanticLabel: semanticLabel,
        errorBuilder: errorBuilder,
        frameBuilder: frameBuilder,
        gaplessPlayback: false,
      );
