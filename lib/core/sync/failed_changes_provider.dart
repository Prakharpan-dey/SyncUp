import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../auth/current_user.dart';
import '../di/core_providers.dart';
import 'failed_change.dart';

/// The signed-in account's changes that the server turned down.
final failedChangesProvider = StreamProvider<List<FailedChange>>((ref) => ref
    .watch(syncManagerProvider)
    .watchFailed(ref.watch(currentUserIdProvider)));
