import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:syncup/core/di/core_providers.dart';
import 'package:syncup/core/sync/connectivity_service.dart';
import 'package:syncup/core/widgets/offline_banner.dart';

import '../../helpers/pump.dart';

class _Connection implements ConnectivityService {
  final _changes = StreamController<bool>.broadcast();

  @override
  bool isOnline = true;

  void set(bool online) {
    isOnline = online;
    _changes.add(online);
  }

  @override
  Stream<bool> get onConnectivityChanged => _changes.stream;

  @override
  Future<bool> checkConnectivity() async => isOnline;

  @override
  void dispose() {}
}

void main() {
  testWidgets('follows the connection with nothing else redrawing it',
      (tester) async {
    final connection = _Connection();
    final container = ProviderContainer(overrides: [
      connectivityServiceProvider.overrideWithValue(connection),
    ]);
    addTearDown(container.dispose);
    await pumpApp(tester, const OfflineBanner(), container: container);
    final banner = find.text('You are offline');
    expect(banner, findsNothing);

    for (final online in [false, true, false]) {
      connection.set(online);
      await tester.pumpAndSettle();
      expect(banner, online ? findsNothing : findsOneWidget);
    }
  });
}
