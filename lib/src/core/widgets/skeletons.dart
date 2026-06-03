import 'package:flutter/material.dart';
import 'package:skeletonizer/skeletonizer.dart';

import '../theme/app_colors.dart';
import '../theme/app_theme.dart';

/// Shared skeleton-loading placeholders — the warm-artisan replacement for
/// spinners on every data screen. Each widget builds a dummy layout that
/// [Skeletonizer] paints as shimmering "bones".
///
/// The shimmer is brand-tinted (cream bones, soft terracotta highlight) so it
/// reads as part of goFoodBase rather than a generic grey loader.
/// The brand-tinted shimmer used by every skeleton in the app. Exposed so
/// screens with bespoke loading layouts (e.g. the dashboard stat grid) match.
const kSkeletonShimmer = ShimmerEffect(
  baseColor: AppColors.cream200,
  highlightColor: AppColors.cream50,
  duration: Duration(milliseconds: 1100),
);

BoxDecoration _boneCard() => BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(AppTheme.radiusMd),
      border: Border.all(color: AppColors.cream100),
    );

/// A single input-sized placeholder — for form fields (e.g. a dropdown) whose
/// options are still loading.
class SkeletonField extends StatelessWidget {
  const SkeletonField({super.key, this.height = 52});

  final double height;

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: Container(height: height, decoration: _boneCard()),
    );
  }
}

/// A vertical list of placeholder rows — the default loader for list/table
/// screens and the [AsyncValueView] fallback.
class SkeletonList extends StatelessWidget {
  const SkeletonList({super.key, this.items = 6, this.padding});

  final int items;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: ListView.separated(
        // shrinkWrap + non-scrolling so this loader can be safely nested inside
        // another scrollable (e.g. the dashboard's ListView) without throwing
        // "Vertical viewport was given unbounded height". Matches SkeletonStatGrid.
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: padding ?? const EdgeInsets.all(16),
        itemCount: items,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (_, __) => Container(
          padding: const EdgeInsets.all(14),
          decoration: _boneCard(),
          child: const Row(
            children: [
              CircleAvatar(radius: 22),
              SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('A placeholder primary line of text'),
                    SizedBox(height: 8),
                    Text('Shorter secondary line'),
                  ],
                ),
              ),
              SizedBox(width: 12),
              Text('\$00.00'),
            ],
          ),
        ),
      ),
    );
  }
}

/// A responsive grid of placeholder cards (product catalogs, media galleries).
class SkeletonCardGrid extends StatelessWidget {
  const SkeletonCardGrid({super.key, this.items = 8, this.maxCrossAxisExtent = 220});

  final int items;
  final double maxCrossAxisExtent;

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: GridView.builder(
        padding: const EdgeInsets.all(16),
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: maxCrossAxisExtent,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 0.82,
        ),
        itemCount: items,
        itemBuilder: (_, __) => Container(
          decoration: _boneCard(),
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(AppTheme.radiusSm),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text('Item name'),
              const SizedBox(height: 6),
              const Text('\$00.00'),
            ],
          ),
        ),
      ),
    );
  }
}

/// A grid of placeholder stat cards for the dashboard.
class SkeletonStatGrid extends StatelessWidget {
  const SkeletonStatGrid({super.key, this.items = 4});

  final int items;

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 260,
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.7,
        ),
        itemCount: items,
        itemBuilder: (_, __) => Container(
          decoration: _boneCard(),
          padding: const EdgeInsets.all(16),
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Metric label'),
              Text('1,234', style: TextStyle(fontSize: 26)),
              Text('+12% vs last week'),
            ],
          ),
        ),
      ),
    );
  }
}

/// A few placeholder text lines — for compact sections / sheets.
class SkeletonLines extends StatelessWidget {
  const SkeletonLines({super.key, this.lines = 3, this.padding});

  final int lines;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    return Skeletonizer(
      enabled: true,
      effect: kSkeletonShimmer,
      child: Padding(
        padding: padding ?? const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < lines; i++) ...[
              const Text('A placeholder line of loading content here'),
              if (i != lines - 1) const SizedBox(height: 12),
            ],
          ],
        ),
      ),
    );
  }
}
