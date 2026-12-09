import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Paint only complete visual text rows at a scrolling viewport's edges.
/// No shader, opacity layer, ticker or scroll-driven widget rebuild is needed.
class WholeLyricLines extends SingleChildRenderObjectWidget {
  const WholeLyricLines({required super.child, super.key});

  @override
  RenderProxyBox createRenderObject(BuildContext context) => _WholeLyricLines();
}

class _WholeLyricLines extends RenderProxyBox {
  Rect _visible = Rect.zero;

  RenderParagraph? _paragraph(RenderObject node) {
    if (node is RenderParagraph) return node;
    RenderParagraph? result;
    node.visitChildren((child) {
      result ??= _paragraph(child);
    });
    return result;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final paragraph = child == null ? null : _paragraph(child!);
    final viewport = RenderAbstractViewport.maybeOf(this);
    if (paragraph == null || viewport == null) {
      _visible = Offset.zero & size;
      super.paint(context, offset);
      return;
    }
    final toViewport = paragraph.getTransformTo(viewport);
    final toLocal = paragraph.getTransformTo(this);
    final bounds = viewport.paintBounds;
    const margin = 4.0; // keep the glyphs and their local contrast inside
    Rect? visible;
    final boxes = paragraph.getBoxesForSelection(
      TextSelection(
        baseOffset: 0,
        extentOffset: paragraph.text.toPlainText().length,
      ),
      boxHeightStyle: ui.BoxHeightStyle.includeLineSpacingMiddle,
    );
    for (final box in boxes) {
      final row = box.toRect();
      final projected = MatrixUtils.transformRect(toViewport, row);
      if (projected.top < bounds.top + margin ||
          projected.bottom > bounds.bottom - margin)
        continue;
      final local = MatrixUtils.transformRect(toLocal, row);
      visible = visible == null ? local : visible.expandToInclude(local);
    }
    _visible = visible == null
        ? Rect.zero
        : Rect.fromLTRB(0, visible.top, size.width, visible.bottom);
    if (_visible.isEmpty) return;
    context.pushClipRect(needsCompositing, offset, _visible, super.paint);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _visible.contains(position) &&
      super.hitTestChildren(result, position: position);
}
