import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';

import '../../../core/network/api_exception.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/widgets/async_value_view.dart';
import '../../roles/data/roles_repository.dart';
import '../data/meal_checkin.dart';
import '../data/meal_programmes_models.dart';
import '../data/meal_programmes_repository.dart';
import 'meal_card_design.dart';
import 'meal_programmes_page.dart';

/// Everyone's QR code as a card: on screen, as a sheet of cut-out cards to
/// print, and as a picture sent to each child's main parent on WhatsApp.
///
/// Opening the page gives everyone a code (the server mints them on first ask).
/// Sending is paced and stops at the day's limit, because sending a whole
/// school its codes is bulk sending, which is what gets a number banned.

final qrCodesProvider = FutureProvider.autoDispose.family<List<QrCodeEntry>, String>(
  (ref, programmeId) => ref.watch(mealCheckInRepositoryProvider).qrCodes(programmeId),
);

/// Everyone's prepaid meal card (numbers made on first ask).
final mealCardsProvider = FutureProvider.autoDispose.family<List<QrCodeEntry>, String>(
  (ref, programmeId) => ref.watch(mealCheckInRepositoryProvider).cards(programmeId),
);

/// The two cards a person can be given: a QR code, or a prepaid meal card with
/// a barcode. One page shows, prints and sends either.
enum MealCardKind {
  qr('QR cards', 'code'),
  card('Meal cards', 'card');

  const MealCardKind(this.title, this.thing);
  final String title;

  /// What a lost one is called in "give a new …".
  final String thing;
}

final qrWhatsappStatusProvider = FutureProvider.autoDispose<QrWhatsappStatus>(
  (ref) => ref.watch(mealCheckInRepositoryProvider).whatsappStatus(),
);

/// "FBMABCDE23456" → "FBM ABCDE 23456": easier to read out over the phone.
String formatMealCode(String code) {
  if (code.length <= 5) return code;
  final b = StringBuffer(code.substring(0, 3));
  for (var i = 3; i < code.length; i += 5) {
    b.write(' ');
    b.write(code.substring(i, min(i + 5, code.length)));
  }
  return b.toString();
}

/// What one card shows.
class QrBadgeData {
  const QrBadgeData({
    required this.name,
    required this.group,
    required this.code,
    required this.programmeName,
    required this.institutionName,
    this.externalId,
  });
  final String name;
  final String group;
  final String code;
  final String programmeName;
  final String institutionName;
  final String? externalId;

  factory QrBadgeData.of(QrCodeEntry e, MpProgramme p) => QrBadgeData(
        name: e.name,
        group: e.group,
        code: e.code,
        programmeName: p.name,
        institutionName: p.institutionName,
        externalId: e.externalId,
      );
}

/// The card, drawn at a fixed design size in the proportions of an ID card
/// (85.6 × 54 mm). Scale it with [FittedBox]; the picture sent on WhatsApp is
/// this same widget rendered off screen.
class MealQrBadge extends StatelessWidget {
  const MealQrBadge({super.key, required this.data});
  final QrBadgeData data;

  static const Size designSize = Size(428, 270);
  static const double aspectRatio = 428 / 270;

  @override
  Widget build(BuildContext context) {
    final serif = Theme.of(context).textTheme.headlineMedium;
    return SizedBox.fromSize(
      size: designSize,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.charcoal100, width: 1.5),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(15),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The canteen's colour down the edge: the one bold thing on the card.
              Container(width: 12, color: AppColors.brand500),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              data.institutionName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: AppColors.charcoal600),
                            ),
                          ),
                          const Icon(Icons.restaurant_rounded, size: 18, color: AppColors.brand400),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(6),
                              decoration: BoxDecoration(
                                border: Border.all(color: AppColors.charcoal100),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: QrImageView(
                                data: data.code,
                                size: 150,
                                padding: EdgeInsets.zero,
                                backgroundColor: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 18),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    data.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: (serif ?? const TextStyle()).copyWith(fontSize: 25, height: 1.1, color: AppColors.charcoal900),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    data.group,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: AppColors.sage600),
                                  ),
                                  if ((data.externalId ?? '').isNotEmpty)
                                    Text('No. ${data.externalId}', style: const TextStyle(fontSize: 13, color: AppColors.charcoal500)),
                                  const Spacer(),
                                  Text(
                                    data.programmeName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13, color: AppColors.charcoal600),
                                  ),
                                  Text(
                                    formatMealCode(data.code),
                                    style: const TextStyle(fontSize: 12, letterSpacing: 1.4, color: AppColors.charcoal400),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// [MealQrBadge] as a PNG, drawn off screen with the page's own theme, so the
/// picture a parent receives is the card staff see.
Future<Uint8List> renderQrBadgePng(BuildContext context, QrBadgeData data, {double pixelRatio = 2.5}) =>
    renderWidgetPng(context, MealQrBadge(data: data), MealQrBadge.designSize, pixelRatio: pixelRatio);

/// [child] at [size], drawn off screen with the page's theme, as a PNG.
Future<Uint8List> renderWidgetPng(BuildContext context, Widget child, Size size, {double pixelRatio = 2.5}) async {
  final theme = Theme.of(context);
  final boundary = RenderRepaintBoundary();
  final renderView = RenderView(
    view: View.of(context),
    child: RenderPositionedBox(alignment: Alignment.center, child: boundary),
    configuration: ViewConfiguration(
      logicalConstraints: BoxConstraints.tight(size),
      physicalConstraints: BoxConstraints.tight(size),
    ),
  );
  final pipeline = PipelineOwner()..rootNode = renderView;
  renderView.prepareInitialFrame();
  final focus = FocusManager();
  final owner = BuildOwner(focusManager: focus);
  final root = RenderObjectToWidgetAdapter<RenderBox>(
    container: boundary,
    child: MediaQuery(
      data: MediaQueryData(size: size),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Theme(
          data: theme,
          child: Material(color: Colors.transparent, child: child),
        ),
      ),
    ),
  ).attachToRenderTree(owner);
  owner.buildScope(root);
  owner.finalizeTree();
  pipeline.flushLayout();
  pipeline.flushCompositingBits();
  pipeline.flushPaint();
  final image = await boundary.toImage(pixelRatio: pixelRatio);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  focus.dispose();
  return bytes!.buffer.asUint8List();
}

/// A sheet of cut-out cards, ten to an A4 page (two across, five down, each the
/// size of an ID card), with the school, name, class and code on each.
Future<Uint8List> buildQrCardsPdf({
  required String programmeName,
  required String institutionName,
  required List<QrCodeEntry> codes,
}) async {
  final doc = pw.Document(title: '$institutionName · $programmeName meal cards');
  const mm = PdfPageFormat.mm;
  const w = 85.6 * mm;
  const h = 54 * mm;
  const perPage = 10;
  final brand = PdfColor.fromInt(AppColors.brand500.toARGB32());
  final sage = PdfColor.fromInt(AppColors.sage600.toARGB32());
  final grey = PdfColor.fromInt(AppColors.charcoal500.toARGB32());
  for (var start = 0; start < codes.length; start += perPage) {
    final page = codes.sublist(start, min(start + perPage, codes.length));
    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.symmetric(horizontal: 19 * mm, vertical: 13 * mm),
        build: (_) => pw.Wrap(
          children: [
            for (final c in page)
              pw.Container(
                width: w,
                height: h,
                // Dashed edges are where to cut.
                decoration: pw.BoxDecoration(
                  border: pw.Border.all(color: PdfColors.grey500, width: 0.4, style: pw.BorderStyle.dashed),
                ),
                child: pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.stretch,
                  children: [
                    pw.Container(width: 2.6 * mm, color: brand),
                    pw.Expanded(
                      child: pw.Padding(
                        padding: const pw.EdgeInsets.fromLTRB(4 * mm, 3.4 * mm, 4 * mm, 3.4 * mm),
                        child: pw.Column(
                          crossAxisAlignment: pw.CrossAxisAlignment.start,
                          children: [
                            pw.Text(institutionName, maxLines: 1, style: pw.TextStyle(fontSize: 8.5, fontWeight: pw.FontWeight.bold, color: grey)),
                            pw.SizedBox(height: 2.4 * mm),
                            pw.Expanded(
                              child: pw.Row(
                                crossAxisAlignment: pw.CrossAxisAlignment.start,
                                children: [
                                  pw.BarcodeWidget(barcode: pw.Barcode.qrCode(), data: c.code, width: 30 * mm, height: 30 * mm),
                                  pw.SizedBox(width: 3.6 * mm),
                                  pw.Expanded(
                                    child: pw.Column(
                                      crossAxisAlignment: pw.CrossAxisAlignment.start,
                                      children: [
                                        pw.Text(c.name, maxLines: 2, style: pw.TextStyle(font: pw.Font.timesBold(), fontSize: 15)),
                                        pw.SizedBox(height: 1.2 * mm),
                                        pw.Text(c.group, maxLines: 1, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold, color: sage)),
                                        if ((c.externalId ?? '').isNotEmpty)
                                          pw.Text('No. ${c.externalId}', style: pw.TextStyle(fontSize: 8, color: grey)),
                                        pw.Spacer(),
                                        pw.Text(programmeName, maxLines: 1, style: pw.TextStyle(fontSize: 8, color: grey)),
                                        pw.Text(formatMealCode(c.code), style: pw.TextStyle(fontSize: 7.5, letterSpacing: 0.8, color: grey)),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
  return doc.save();
}

enum _Show { all, notSent, sent, noPhone }

class _Run {
  _Run(this.total);
  final int total;
  int done = 0;
  int sent = 0;
  String current = '';
  bool stopped = false;
  bool finished = false;
  String? stopReason;
  final failures = <String>[];
}

/// Refusals that mean "no more today", not "this one failed".
const _stopCodes = {'WHATSAPP_DAILY_LIMIT', 'WHATSAPP_QUIET_HOURS', 'WHATSAPP_NOT_CONNECTED'};

class MealCardsPage extends ConsumerStatefulWidget {
  const MealCardsPage({super.key, required this.programmeId, this.kind = MealCardKind.qr, this.pause, this.renderPng});
  final String programmeId;
  final MealCardKind kind;

  /// The wait between two sends. Defaults to a random 3 to 8 seconds, so the
  /// sends do not look automated (lib/whatsapp-guard.ts on the server).
  final Duration Function()? pause;

  /// Draws a card as a PNG. Defaults to rendering the card widget off screen.
  final Future<Uint8List> Function(BuildContext context, Widget card)? renderPng;

  @override
  ConsumerState<MealCardsPage> createState() => _MealCardsPageState();
}

/// The card [e] is given, drawn for screen, picture and print alike.
Widget mealCardFor(MealCardKind kind, QrCodeEntry e, MpProgramme p) => kind == MealCardKind.qr
    ? MealQrBadge(data: QrBadgeData.of(e, p))
    : MealPrepaidCard(data: mealCardDataOf(e, programmeName: p.name, institutionName: p.institutionName));

class _MealCardsPageState extends ConsumerState<MealCardsPage> {
  bool get _isQr => widget.kind == MealCardKind.qr;
  AutoDisposeFutureProvider<List<QrCodeEntry>> get _list =>
      _isQr ? qrCodesProvider(widget.programmeId) : mealCardsProvider(widget.programmeId);

  final _rand = Random();
  final _sent = <String, ({DateTime at, String to})>{};
  String _search = '';
  String? _group;
  _Show _show = _Show.all;
  _Run? _run;
  bool _busy = false;

  Duration _pause() => widget.pause?.call() ?? Duration(milliseconds: 3000 + _rand.nextInt(5000));

  QrCodeEntry _withSent(QrCodeEntry e) {
    final s = _sent[e.memberId];
    return s == null ? e : e.copyWith(sentAt: s.at, sentTo: s.to);
  }

  Future<Uint8List> _png(QrCodeEntry e, MpProgramme p) {
    final card = mealCardFor(widget.kind, e, p);
    return widget.renderPng != null
        ? widget.renderPng!(context, card)
        : renderWidgetPng(context, card, _isQr ? MealQrBadge.designSize : MealPrepaidCard.designSize);
  }

  Future<bool> _sendOne(QrCodeEntry e, MpProgramme p) async {
    final repo = ref.read(mealCheckInRepositoryProvider);
    final png = await _png(e, p);
    final r = _isQr ? await repo.sendQr(e.memberId, png) : await repo.sendCard(e.memberId, png);
    if (mounted) setState(() => _sent[e.memberId] = (at: r.sentAt, to: r.sentTo));
    return true;
  }

  Future<void> _sendSingle(QrCodeEntry e, MpProgramme p) async {
    setState(() => _busy = true);
    try {
      await _sendOne(e, p);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Sent ${e.name}'s card to ${e.parentName ?? e.parentPhone ?? 'the parent'}")),
        );
      }
    } catch (err) {
      if (mounted) mpShowError(context, err);
    } finally {
      if (mounted) setState(() => _busy = false);
      ref.invalidate(qrWhatsappStatusProvider);
    }
  }

  Future<void> _sendAll(List<QrCodeEntry> waiting, MpProgramme p, QrWhatsappStatus st) async {
    final batch = waiting.take(st.remainingToday).toList();
    final go = await showDialog<bool>(
      context: context,
      builder: (_) => _ConfirmSend(total: waiting.length, batch: batch.length, status: st),
    );
    if (go != true || !mounted) return;
    final run = _Run(batch.length);
    setState(() => _run = run);
    var inARow = 0;
    for (var i = 0; i < batch.length; i++) {
      if (!mounted || run.stopped) break;
      final e = batch[i];
      setState(() => run.current = e.name);
      try {
        await _sendOne(e, p);
        run.sent++;
        inARow = 0;
      } on ApiException catch (err) {
        if (_stopCodes.contains(err.code)) {
          run.stopReason = err.message;
          break;
        }
        run.failures.add('${e.name}: ${err.message}');
        inARow++;
      } catch (err) {
        run.failures.add('${e.name}: ${mpErrorText(err)}');
        inARow++;
      }
      if (inARow >= 3) {
        run.stopReason = 'Three in a row were not sent, so sending stopped.';
        break;
      }
      if (!mounted) return;
      setState(() => run.done = i + 1);
      if (i < batch.length - 1) {
        final until = DateTime.now().add(_pause());
        while (mounted && !run.stopped && DateTime.now().isBefore(until)) {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    }
    if (!mounted) return;
    setState(() {
      run.finished = true;
      run.current = '';
    });
    ref.invalidate(qrWhatsappStatusProvider);
  }

  Future<void> _print(List<QrCodeEntry> codes, MpProgramme p) async {
    setState(() => _busy = true);
    try {
      final bytes = _isQr
          ? await buildQrCardsPdf(programmeName: p.name, institutionName: p.institutionName, codes: codes)
          : await buildMealCardsPdf(programmeName: p.name, institutionName: p.institutionName, cards: codes);
      final name = _isQr ? 'meal-qr-cards.pdf' : 'meal-cards.pdf';
      await Share.shareXFiles([XFile.fromData(bytes, name: name, mimeType: 'application/pdf')], fileNameOverrides: [name]);
    } catch (e) {
      if (mounted) mpShowError(context, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _savePicture(QrCodeEntry e, MpProgramme p) async {
    try {
      final png = await _png(e, p);
      final name = '${e.name.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-')}-${_isQr ? 'meal-code' : 'meal-card'}.png';
      await Share.shareXFiles([XFile.fromData(png, name: name, mimeType: 'image/png')], fileNameOverrides: [name]);
    } catch (err) {
      if (mounted) mpShowError(context, err);
    }
  }

  Future<void> _replace(QrCodeEntry e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Give ${e.name} a new ${widget.kind.thing}?'),
        content: Text(
          _isQr
              ? 'Use this when a card is lost. The old card stops working at once, '
                  'so print or send the new one.'
              : 'Use this when the card is lost. It gets a new number and the old card '
                  'stops working at once, so print or send the new one.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(key: const Key('qr-replace-confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text('Give a new ${widget.kind.thing}')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final repo = ref.read(mealCheckInRepositoryProvider);
      _isQr ? await repo.replaceQr(e.memberId) : await repo.replaceCard(e.memberId);
      _sent.remove(e.memberId);
      ref.invalidate(_list);
    } catch (err) {
      if (mounted) mpShowError(context, err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canManage = ref.watch(permissionsProvider).can('meal_programmes.manage');
    final programme = ref.watch(mpProgrammeProvider(widget.programmeId));
    final codes = ref.watch(_list);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back to the programme',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => context.go('/meal-programmes/${widget.programmeId}'),
        ),
        title: Text(widget.kind.title),
      ),
      body: SafeArea(
        child: !canManage
            ? const EmptyState(
                icon: Icons.lock_outline_rounded,
                title: 'Only someone who manages meal programmes can see the cards',
              )
            : AsyncValueView<MpProgramme>(
                value: programme,
                onRetry: () => ref.invalidate(mpProgrammeProvider(widget.programmeId)),
                data: (p) => AsyncValueView<List<QrCodeEntry>>(
                  value: codes,
                  onRetry: () => ref.invalidate(_list),
                  data: (list) => _body(p, list.map(_withSent).toList()),
                ),
              ),
      ),
    );
  }

  Widget _body(MpProgramme p, List<QrCodeEntry> all) {
    final st = ref.watch(qrWhatsappStatusProvider).valueOrNull;
    final groups = all.map((e) => e.group).toSet().toList()..sort((a, b) => a.compareTo(b));
    final inGroup = all.where((e) => _group == null || e.group == _group).toList();
    final sent = inGroup.where((e) => e.sent).length;
    final noPhone = inGroup.where((e) => e.parentPhone == null).length;
    final waiting = inGroup.where((e) => !e.sent && e.parentPhone != null).toList();
    final q = _search.toLowerCase();
    final shown = inGroup
        .where((e) => q.isEmpty || e.name.toLowerCase().contains(q))
        .where((e) => switch (_show) {
              _Show.all => true,
              _Show.notSent => !e.sent && e.parentPhone != null,
              _Show.sent => e.sent,
              _Show.noPhone => e.parentPhone == null,
            })
        .toList();
    final sending = _run != null && !_run!.finished;
    final person = p.isSchool ? 'child' : 'person';

    return Column(
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: _Centered(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.institutionName, style: const TextStyle(fontSize: 14, color: AppColors.charcoal500)),
                      Text(p.name, style: Theme.of(context).textTheme.headlineMedium),
                      const SizedBox(height: 6),
                      Text(
                        all.isEmpty
                            ? 'Nobody is on this programme yet.'
                            : '${inGroup.length} ${inGroup.length == 1 ? 'card' : 'cards'}. '
                                '$sent sent to parents on WhatsApp, ${waiting.length} not yet'
                                '${noPhone > 0 ? ', $noPhone with no parent phone' : ''}.',
                        key: const Key('qr-summary'),
                        style: const TextStyle(fontSize: 15, color: AppColors.charcoal700),
                      ),
                      const SizedBox(height: 12),
                      _WhatsappLine(status: st),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          FilledButton.icon(
                            key: const Key('qr-send-all'),
                            onPressed: sending || _busy || waiting.isEmpty || st == null || !st.connected || !st.withinHours || st.remainingToday == 0
                                ? null
                                : () => _sendAll(waiting, p, st),
                            icon: const Icon(Icons.send_rounded, size: 18),
                            label: Text(waiting.isEmpty ? 'Everyone has been sent theirs' : 'Send to parents (${waiting.length})'),
                          ),
                          OutlinedButton.icon(
                            key: const Key('qr-print'),
                            onPressed: _busy || shown.isEmpty ? null : () => _print(shown, p),
                            icon: const Icon(Icons.print_outlined, size: 18),
                            label: Text(shown.length == inGroup.length ? 'Print cards' : 'Print these ${shown.length}'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      TextField(
                        key: const Key('qr-search'),
                        decoration: const InputDecoration(hintText: 'Find a name', prefixIcon: Icon(Icons.search_rounded), isDense: true),
                        onChanged: (v) => setState(() => _search = v.trim()),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final (s, label, n) in [
                            (_Show.all, 'All', inGroup.length),
                            (_Show.notSent, 'Not sent', waiting.length),
                            (_Show.sent, 'Sent', sent),
                            if (noPhone > 0) (_Show.noPhone, 'No parent phone', noPhone),
                          ])
                            ChoiceChip(
                              key: Key('qr-show-${s.name}'),
                              label: Text('$label ($n)'),
                              selected: _show == s,
                              onSelected: (_) => setState(() => _show = s),
                            ),
                        ],
                      ),
                      if (groups.length > 1) ...[
                        const SizedBox(height: 6),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final g in [null, ...groups])
                                Padding(
                                  padding: const EdgeInsets.only(right: 6),
                                  child: ChoiceChip(
                                    showCheckmark: false,
                                    label: Text(g ?? (p.isSchool ? 'All classes' : 'All departments')),
                                    selected: _group == g,
                                    onSelected: (_) => setState(() => _group = g),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                    ],
                  ),
                ),
              ),
              if (shown.isEmpty)
                SliverToBoxAdapter(
                  child: _Centered(
                    child: Text(
                      all.isEmpty ? 'Add people to the programme and their cards appear here.' : 'Nobody matches.',
                      style: const TextStyle(color: AppColors.charcoal500),
                    ),
                  ),
                )
              else
                SliverLayoutBuilder(
                  builder: (context, box) {
                    final width = min(box.crossAxisExtent, 1100.0) - 32;
                    const gap = 16.0;
                    final cols = max(1, ((width + gap) / (330 + gap)).floor());
                    final tile = (width - gap * (cols - 1)) / cols;
                    final side = (box.crossAxisExtent - width) / 2;
                    return SliverPadding(
                      padding: EdgeInsets.fromLTRB(side, 0, side, 24),
                      sliver: SliverGrid(
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          crossAxisSpacing: gap,
                          mainAxisSpacing: gap,
                          mainAxisExtent: tile / MealQrBadge.aspectRatio + 48,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          childCount: shown.length,
                          (_, i) => _CardTile(
                            key: Key('qr-card-${shown[i].memberId}'),
                            kind: widget.kind,
                            entry: shown[i],
                            programme: p,
                            person: person,
                            canSend: !sending && !_busy && st != null && st.connected,
                            onSend: () => _sendSingle(shown[i], p),
                            onSave: () => _savePicture(shown[i], p),
                            onReplace: () => _replace(shown[i]),
                          ),
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        ),
        if (_run != null) _RunPanel(run: _run!, onStop: () => setState(() => _run!.stopped = true), onClose: () => setState(() => _run = null)),
      ],
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Padding(padding: const EdgeInsets.fromLTRB(16, 16, 16, 0), child: child),
        ),
      );
}

/// Where the messages come from, and how many more can go today.
class _WhatsappLine extends StatelessWidget {
  const _WhatsappLine({required this.status});
  final QrWhatsappStatus? status;

  @override
  Widget build(BuildContext context) {
    final st = status;
    if (st == null) return const SizedBox(height: 20);
    final (icon, text, warn) = !st.connected
        ? (
            Icons.link_off_rounded,
            "The shop's WhatsApp number is not connected, so cards can be printed but not sent. Connect it in Messaging settings.",
            true,
          )
        : !st.withinHours
            ? (Icons.schedule_rounded, 'WhatsApp messages go out between ${st.hours}. Come back then to send.', true)
            : st.remainingToday == 0
                ? (Icons.hourglass_bottom_rounded, "Today's ${st.dailyLimit} WhatsApp messages are used up. Send the rest tomorrow.", true)
                : (
                    Icons.chat_outlined,
                    'Sent from ${st.number ?? "the shop's number"} to each main parent. '
                        '${st.remainingToday} of ${st.dailyLimit} left today'
                        '${st.priceCents > 0 ? ', ${mpMoney(st.priceCents)} each' : ''}.',
                    false,
                  );
    return Container(
      key: const Key('qr-whatsapp'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: warn ? const Color(0xFFFBF1DD) : AppColors.sage50,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: warn ? const Color(0xFF9A6B14) : AppColors.sage600),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 13.5))),
        ],
      ),
    );
  }
}

class _CardTile extends StatelessWidget {
  const _CardTile({
    super.key,
    required this.kind,
    required this.entry,
    required this.programme,
    required this.person,
    required this.canSend,
    required this.onSend,
    required this.onSave,
    required this.onReplace,
  });
  final MealCardKind kind;
  final QrCodeEntry entry;
  final MpProgramme programme;
  final String person;
  final bool canSend;
  final VoidCallback onSend;
  final VoidCallback onSave;
  final VoidCallback onReplace;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final status = e.sent
        ? Row(
            children: [
              const Icon(Icons.check_circle_rounded, size: 18, color: AppColors.sage500),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  'Sent ${_short(e.sentAt!)}${e.parentName != null ? ' to ${e.parentName}' : ''}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13, color: AppColors.sage700),
                ),
              ),
            ],
          )
        : e.parentPhone == null
            ? const Row(
                children: [
                  Icon(Icons.phone_disabled_outlined, size: 18, color: Color(0xFF9A6B14)),
                  SizedBox(width: 6),
                  Flexible(child: Text('No parent phone', style: TextStyle(fontSize: 13, color: Color(0xFF9A6B14)))),
                ],
              )
            : Text(
                'Not sent${e.parentName != null ? ' · ${e.parentName}' : ''}',
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: AppColors.charcoal500),
              );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AspectRatio(
          aspectRatio: MealQrBadge.aspectRatio,
          child: Tooltip(
            // A plastic tap card's own number, typed in by staff, is printed as it is.
            message: e.enteredByStaff ? 'Card number entered by staff' : '',
            child: FittedBox(child: mealCardFor(kind, e, programme)),
          ),
        ),
        SizedBox(
          height: 44,
          child: Row(
            children: [
              Expanded(child: status),
              if (e.parentPhone != null)
                TextButton.icon(
                  key: Key('qr-send-${e.memberId}'),
                  onPressed: canSend ? onSend : null,
                  icon: const Icon(Icons.send_rounded, size: 16),
                  label: Text(e.sent ? 'Again' : 'Send'),
                ),
              PopupMenuButton<String>(
                key: Key('qr-more-${e.memberId}'),
                tooltip: 'More',
                onSelected: (v) => v == 'save' ? onSave() : onReplace(),
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'save', child: Text('Save the picture')),
                  PopupMenuItem(value: 'replace', child: Text('Card lost: give this $person a new ${kind.thing}')),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _short(DateTime d) {
  const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return '${d.day} ${m[d.month - 1]}';
}

class _ConfirmSend extends StatelessWidget {
  const _ConfirmSend({required this.total, required this.batch, required this.status});
  final int total;
  final int batch;
  final QrWhatsappStatus status;

  @override
  Widget build(BuildContext context) {
    final st = status;
    return AlertDialog(
      title: Text('Send $batch ${batch == 1 ? 'card' : 'cards'} on WhatsApp?'),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "Each card goes to the main parent as a picture, from ${st.number ?? "the shop's number"}, "
              'and shows in Chat with that parent.',
            ),
            const SizedBox(height: 10),
            if (batch < total)
              Text(
                "Today's limit lets $batch of the $total go now. Send the other ${total - batch} tomorrow: "
                'a new number that sends too many in a day can be banned by WhatsApp.',
                style: const TextStyle(color: Color(0xFF9A6B14)),
              ),
            if (st.priceCents > 0) Text('Cost: ${mpMoney(st.priceCents * batch)} from the messaging wallet.'),
            const SizedBox(height: 6),
            const Text(
              'They go a few seconds apart. You can stop at any time.',
              style: TextStyle(color: AppColors.charcoal500),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(
          key: const Key('qr-send-confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: Text('Send $batch'),
        ),
      ],
    );
  }
}

/// The send in progress, pinned under the cards so staff can watch it go.
class _RunPanel extends StatelessWidget {
  const _RunPanel({required this.run, required this.onStop, required this.onClose});
  final _Run run;
  final VoidCallback onStop;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final r = run;
    final done = r.finished;
    final headline = !done
        ? (r.stopped ? 'Stopping…' : 'Sending ${min(r.done + 1, r.total)} of ${r.total}${r.current.isEmpty ? '' : ': ${r.current}'}')
        : r.stopped
            ? 'Stopped. ${r.sent} sent.'
            : 'Done. ${r.sent} of ${r.total} sent.';
    return Material(
      key: const Key('qr-run'),
      elevation: 8,
      color: AppColors.cream50,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(headline, style: const TextStyle(fontWeight: FontWeight.w700))),
                  if (!done)
                    TextButton(key: const Key('qr-run-stop'), onPressed: r.stopped ? null : onStop, child: const Text('Stop'))
                  else
                    TextButton(key: const Key('qr-run-close'), onPressed: onClose, child: const Text('Close')),
                ],
              ),
              if (!done) ...[
                const SizedBox(height: 6),
                LinearProgressIndicator(value: r.total == 0 ? null : r.done / r.total),
              ],
              if (r.stopReason != null) ...[
                const SizedBox(height: 6),
                Text(r.stopReason!, style: const TextStyle(color: Color(0xFF9A6B14))),
              ],
              if (r.failures.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('Not sent: ${r.failures.join('; ')}', style: const TextStyle(color: AppColors.danger, fontSize: 13)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
