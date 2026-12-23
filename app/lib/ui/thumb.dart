import 'dart:io';

import 'package:flutter/material.dart';
import 'package:transfer_core/transfer_core.dart';

import 'motion.dart';
import 'look.dart';
import 'shell.dart';

/// A small picture of a photo, or the icon of anything else.
class ItemPicture extends StatelessWidget {
  const ItemPicture(this.kind, {super.key, this.path, this.size = 0, this.incoming = false});
  final ItemKind kind;
  final String? path;
  final int size;
  final bool incoming;

  @override
  Widget build(BuildContext context) {
    final p = path, l = Look.of(context);
    final icon = Icon(kindIcon(kind), color: incoming ? l.intoText : l.out);
    // Read at the size it is shown, and never a file that would take long.
    final photo = kind == ItemKind.image && p != null && !p.startsWith('content:') && size < 60 << 20;
    return SizedBox.square(
      dimension: 44,
      child: !photo
          ? icon
          : ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.file(
                File(p),
                fit: BoxFit.cover,
                cacheWidth: (44 * MediaQuery.devicePixelRatioOf(context) * 1.5).round(),
                excludeFromSemantics: true,
                errorBuilder: (_, _, _) => icon,
                frameBuilder: (_, w, frame, now) => now
                    ? w
                    : AnimatedSwitcher(duration: calm(context) ? Duration.zero : normal, child: frame == null ? icon : SizedBox.expand(child: w)),
              ),
            ),
    );
  }
}
