/// Where each section of the "List" storefront layout sits on its one long
/// page. Pure arithmetic, so the tabs can jump to a section — and follow the
/// scroll — without asking Flutter where a heading that has not been built
/// yet would be (off-screen slivers are never laid out).
///
/// It works because every row has the same height: a section is a heading,
/// `ceil(items / columns)` rows, and a gap.
class ListMenuGeometry {
  ListMenuGeometry({required List<int> itemCounts, required this.columns})
    : assert(columns >= 1) {
    var y = 0.0;
    for (final n in itemCounts) {
      offsets.add(y);
      y += headingExtent + (n / columns).ceil() * rowExtent + sectionGap;
    }
    totalExtent = y;
  }

  /// One item row, its divider included.
  static const rowExtent = 132.0;

  /// A section's heading ("Noodles").
  static const headingExtent = 54.0;

  /// Space under a section's last row, before the next heading.
  static const sectionGap = 10.0;

  /// The pinned tab strip.
  static const tabsExtent = 50.0;

  /// Two columns of rows from this width up; one below it.
  static const twoColumnWidth = 760.0;

  static int columnsFor(double width) => width >= twoColumnWidth ? 2 : 1;

  final int columns;

  /// Top of each section's heading, measured from the top of the first one.
  final List<double> offsets = [];

  late final double totalExtent;

  int get length => offsets.length;

  /// The section whose heading is at, or last passed above, [y] (measured like
  /// [offsets]). Before the first heading it is still the first section.
  int sectionAt(double y) {
    var hit = 0;
    for (var i = 0; i < offsets.length; i++) {
      if (offsets[i] <= y) {
        hit = i;
      } else {
        break;
      }
    }
    return hit;
  }
}
