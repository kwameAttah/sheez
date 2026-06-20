import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/providers.dart';

/// What `GET /api/app/customer-display` reports: the installable Android POS
/// build that drives the customer-facing second display, plus whether a
/// download has been published yet.
class CustomerDisplayDownload {
  const CustomerDisplayDownload({
    required this.available,
    required this.downloadUrl,
    required this.version,
    required this.releaseNotes,
  });

  final bool available;
  final String downloadUrl;
  final String version;
  final String releaseNotes;

  static const none = CustomerDisplayDownload(
    available: false,
    downloadUrl: '',
    version: '',
    releaseNotes: '',
  );

  factory CustomerDisplayDownload.fromJson(Map<String, dynamic> json) =>
      CustomerDisplayDownload(
        available: json['available'] == true,
        downloadUrl: (json['downloadUrl'] as String?) ?? '',
        version: (json['version'] as String?) ?? '',
        releaseNotes: (json['releaseNotes'] as String?) ?? '',
      );
}

/// Fetches the customer-display app download info. Cached by Riverpod; the
/// Settings card invalidates/reads it when the dual-screen toggle is on.
final customerDisplayDownloadProvider =
    FutureProvider<CustomerDisplayDownload>((ref) async {
  return ref.watch(apiClientProvider).get<CustomerDisplayDownload>(
        '/app/customer-display',
        parse: (d) => CustomerDisplayDownload.fromJson(
            (d as Map<String, dynamic>?) ?? const {}),
      );
});
