import 'dart:ui';

/// Local contrast beneath the glyphs; no rectangle or full-screen dimming.
const immersiveLyricShadows = <Shadow>[
  Shadow(color: Color(0xE6000000), blurRadius: 6, offset: Offset(0, 1)),
  Shadow(color: Color(0xCC000000), blurRadius: 1.5),
];
