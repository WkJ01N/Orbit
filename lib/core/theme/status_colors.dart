import 'package:flutter/material.dart';

typedef StatusColors = ({Color fill, Color ink, Color accent});

/// Amber keeps the same meaning across themes, independent of the seed color.
StatusColors amberStatusColors(ColorScheme scheme) =>
    scheme.brightness == Brightness.dark
    ? const (
        fill: Color(0xFF423308),
        ink: Color(0xFFF5CF6B),
        accent: Color(0xFFF5C34F),
      )
    : const (
        fill: Color(0xFFFFF3CC),
        ink: Color(0xFF7A5300),
        accent: Color(0xFFB77900),
      );
