import '../core/utils/json_utils.dart';
import 'delivery.dart';

/// Where an abandoned checkout sits in the shop's follow-up pipeline.
///
/// Deliberately NOT the order's own status: the server's 30-minute sweep
/// cancels the ORDER (freeing its held coupon) while the CARD stays wherever a
/// person left it. If the sweep moved cards, everything would sit in
/// [cancelled] within half an hour and the board would say nothing.
enum RecoveryStage {
  newLead('NEW', 'New'),
  contacted('CONTACTED', 'Contacted'),
  cancelled('CANCELLED', 'Cancelled');

  const RecoveryStage(this.wire, this.label);

  final String wire;
  final String label;

  static RecoveryStage fromWire(String? v) => RecoveryStage.values
      .firstWhere((e) => e.wire == v, orElse: () => RecoveryStage.newLead);
}

/// One card on the Abandoned checkouts board: an online order the customer
/// chose to pay for online and never paid, plus the shop's follow-up state.
///
/// Wraps the ordinary [DeliveryOrder] rather than widening it — everywhere else
/// in the app a delivery order is a real order, and these are precisely the
/// ones that aren't yet.
class AbandonedCheckout {
  const AbandonedCheckout({
    required this.order,
    required this.stage,
    required this.canSendToPos,
    required this.autoCancelled,
    this.note,
    this.updatedAt,
  });

  final DeliveryOrder order;
  final RecoveryStage stage;

  /// Whether accepting this order can put it in front of the cashier. False for
  /// pre-orders, which never appear at the register — releasing one makes it
  /// visible on the Private Orders page instead.
  final bool canSendToPos;

  /// The sweep has already written the order off (order number and held coupon
  /// released). Still recoverable — accepting it revives the order.
  final bool autoCancelled;

  /// Free-text follow-up note, e.g. "rang, will collect at 6".
  final String? note;
  final DateTime? updatedAt;

  String get id => order.id;

  factory AbandonedCheckout.fromJson(Map<String, dynamic> json) =>
      AbandonedCheckout(
        // The server returns the full shaped order at the top level, with the
        // recovery fields alongside it.
        order: DeliveryOrder.fromJson(json),
        stage: RecoveryStage.fromWire(asStringOrNull(json['recoveryStage'])),
        canSendToPos: asBool(json['canSendToPos'], true),
        autoCancelled: asBool(json['autoCancelled']),
        note: asStringOrNull(json['recoveryNote']),
        updatedAt: asDateOrNull(json['recoveryUpdatedAt']),
      );
}

/// The whole board: the cards, the per-stage counts (which cover every card,
/// not just a filtered page), and the money still worth chasing.
class AbandonedCheckoutBoard {
  const AbandonedCheckoutBoard({
    required this.orders,
    required this.counts,
    required this.openValue,
  });

  final List<AbandonedCheckout> orders;
  final Map<RecoveryStage, int> counts;

  /// Total of everything not yet written off — the number that should make
  /// someone pick up the phone.
  final double openValue;

  int get total => counts.values.fold(0, (a, b) => a + b);

  List<AbandonedCheckout> inStage(RecoveryStage stage) =>
      orders.where((o) => o.stage == stage).toList();

  factory AbandonedCheckoutBoard.fromJson(Map<String, dynamic> json) {
    final rawCounts = (json['counts'] as Map<String, dynamic>?) ?? const {};
    return AbandonedCheckoutBoard(
      orders:
          asMapList(json['orders']).map(AbandonedCheckout.fromJson).toList(),
      counts: {
        for (final s in RecoveryStage.values) s: asInt(rawCounts[s.wire]),
      },
      openValue: asDouble(json['openValue']),
    );
  }

  static const empty = AbandonedCheckoutBoard(
    orders: [],
    counts: {
      RecoveryStage.newLead: 0,
      RecoveryStage.contacted: 0,
      RecoveryStage.cancelled: 0,
    },
    openValue: 0,
  );
}
