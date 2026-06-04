import 'package:flutter/material.dart';

/// Icon names the public storefront (React `FeedbackFlow`) knows how to render.
/// Keep this list in sync with the web's `ICON_OPTIONS`.
const feedbackIconNames = <String>[
  'heart', 'smile', 'meh', 'frown', 'chef-hat', 'thumbs-up', 'thumbs-down',
  'minus', 'zap', 'clock', 'hourglass', 'star', 'check', 'x',
];

const _iconMap = <String, IconData>{
  'heart': Icons.favorite_rounded,
  'smile': Icons.sentiment_satisfied_rounded,
  'meh': Icons.sentiment_neutral_rounded,
  'frown': Icons.sentiment_dissatisfied_rounded,
  'chef-hat': Icons.restaurant_rounded,
  'thumbs-up': Icons.thumb_up_rounded,
  'thumbs-down': Icons.thumb_down_rounded,
  'minus': Icons.remove_rounded,
  'zap': Icons.bolt_rounded,
  'clock': Icons.schedule_rounded,
  'hourglass': Icons.hourglass_bottom_rounded,
  'star': Icons.star_rounded,
  'check': Icons.check_rounded,
  'x': Icons.close_rounded,
};

/// Maps a stored icon name to a Material icon for in-app previews (the public
/// storefront does its own mapping).
IconData feedbackIconData(String? name) =>
    _iconMap[name] ?? Icons.label_outline_rounded;
