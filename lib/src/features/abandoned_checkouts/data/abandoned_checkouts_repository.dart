import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/api_client.dart';
import '../../../core/providers.dart';
import '../../../models/abandoned_checkout.dart';

/// Abandoned checkouts — online orders the customer chose to pay for online and
/// never paid. Backed by `/abandoned-checkouts`, which is double-gated on the
/// server by the `abandoned_checkouts` platform feature AND the
/// `abandoned_checkouts.view` / `.manage` permissions (OWNER + MANAGER).
class AbandonedCheckoutsRepository {
  AbandonedCheckoutsRepository(this._api);
  final ApiClient _api;

  Future<AbandonedCheckoutBoard> board() => _api.get<AbandonedCheckoutBoard>(
        '/abandoned-checkouts',
        parse: (d) =>
            AbandonedCheckoutBoard.fromJson(d as Map<String, dynamic>),
      );

  /// Move a card along the pipeline and/or leave a note. Pass [note] as `''` to
  /// clear it; omit it to leave the existing note alone.
  Future<AbandonedCheckout> update(
    String id, {
    RecoveryStage? stage,
    String? note,
  }) =>
      _api.patch<AbandonedCheckout>(
        '/abandoned-checkouts/$id',
        body: {
          if (stage != null) 'stage': stage.wire,
          if (note != null) 'note': note.trim().isEmpty ? null : note.trim(),
        },
        parse: (d) => AbandonedCheckout.fromJson(d as Map<String, dynamic>),
      );

  /// Accept the unpaid order: lifts the payment veil so staff can act on it.
  ///
  /// The order stays UNPAID — the register collects the full amount when it is
  /// settled. Returns the now-visible order; the card leaves the board.
  Future<void> release(String id) => _api.post<void>(
        '/abandoned-checkouts/$id/release',
        parse: (_) {},
      );
}

final abandonedCheckoutsRepositoryProvider =
    Provider<AbandonedCheckoutsRepository>(
  (ref) => AbandonedCheckoutsRepository(ref.watch(apiClientProvider)),
);

final abandonedCheckoutsProvider =
    FutureProvider.autoDispose<AbandonedCheckoutBoard>(
  (ref) => ref.watch(abandonedCheckoutsRepositoryProvider).board(),
);

/// Table or kanban. Sticks for the session so the choice survives navigating
/// away and back, without needing to be persisted anywhere.
enum BoardView { kanban, table }

final abandonedBoardViewProvider =
    StateProvider<BoardView>((_) => BoardView.kanban);

/// Whether to drop written-off checkouts out of sight.
///
/// A cancelled card is history, not work: nobody is going to chase it, but it
/// keeps taking up a column (and, in the table, rows) on the one page a shop
/// opens to see what still needs a phone call. Hiding is a VIEW preference —
/// nothing is deleted and the cards come straight back — so it lives here
/// beside [abandonedBoardViewProvider] and sticks for the session the same way.
final abandonedHideCancelledProvider = StateProvider<bool>((_) => false);
