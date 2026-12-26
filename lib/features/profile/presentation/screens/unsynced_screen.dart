import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/auth/current_user.dart';
import '../../../../core/di/core_providers.dart';
import '../../../../core/sync/failed_change.dart';
import '../../../../core/sync/failed_changes_provider.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/neo_brutalism.dart';
import '../../../../core/widgets/app_snack_bar.dart';
import '../../../attendance/presentation/viewmodels/attendance_viewmodel.dart';
import '../../../tasks/presentation/viewmodels/task_viewmodel.dart';

/// Changes the server turned down, with a way to try again or give up on each.
///
/// Only refusals are here. Anything merely waiting for a connection goes by
/// itself, and listing it would ask people to worry about nothing.
class UnsyncedScreen extends ConsumerStatefulWidget {
  const UnsyncedScreen({super.key});

  @override
  ConsumerState<UnsyncedScreen> createState() => _UnsyncedScreenState();
}

class _UnsyncedScreenState extends ConsumerState<UnsyncedScreen> {
  bool _busy = false;

  Future<void> _retry(List<FailedChange> changes) async {
    final messenger = ScaffoldMessenger.of(context);
    final sync = ref.read(syncManagerProvider);
    final owner = ref.read(currentUserIdProvider);

    setState(() => _busy = true);
    final results = [
      for (final change in changes) await sync.retryFailed(owner, change),
    ];
    if (mounted) setState(() => _busy = false);

    if (results.contains(RetryResult.refused)) {
      showAppSnackBarOn(
        messenger,
        changes.length == 1
            ? 'Still not accepted. ${changes.single.reason}'
            : 'Some changes were still not accepted.',
        isError: true,
      );
    } else if (results.contains(RetryResult.waiting)) {
      showAppSnackBarOn(
          messenger, 'It will sync when you are connected again.');
    } else {
      showAppSnackBarOn(messenger, 'Synced');
    }
  }

  Future<void> _discard(FailedChange change) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('DISCARD CHANGE'),
        content: Text(discardConsequence(change)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('DISCARD'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final owner = ref.read(currentUserIdProvider);
    ref.read(syncManagerProvider).discardFailed(owner, change);

    // Fetches the account's version of whatever was let go.
    switch (change.entityType) {
      case 'task' || 'task_series':
        await ref
            .read(taskViewModelProvider.notifier)
            .loadTasks(owner, refresh: true);
      default:
        await ref
            .read(attendanceViewModelProvider.notifier)
            .loadSubjects(owner, refresh: true);
    }
  }

  /// Where the item can be read in full, and edited if the app allows it.
  String? _routeTo(FailedChange change) => change.isDelete
      ? null
      : switch (change.entityType) {
          'task' => '/tasks/${change.id}',
          'task_series' => '/tasks/series/${change.id}/edit',
          'subject' => '/attendance/${change.id}',
          _ => null,
        };

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final muted =
        isDark ? AppColors.textSecondaryDark : AppColors.textSecondary;
    final changes = ref.watch(failedChangesProvider).value ?? const [];

    return Scaffold(
      appBar: AppBar(title: const Text("COULDN'T SYNC")),
      body: SafeArea(
        child: changes.isEmpty
            ? ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  const SizedBox(height: 80),
                  Icon(Icons.cloud_done_rounded, size: 48, color: muted),
                  const SizedBox(height: 16),
                  Text('NOTHING TO FIX',
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 8),
                  Text(
                    'Changes your account does not accept show up here.',
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: muted),
                  ),
                ],
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                children: [
                  Text(
                    'These are saved on this phone, but your account did not '
                    'accept them.',
                    style: Theme.of(context)
                        .textTheme
                        .bodyMedium
                        ?.copyWith(color: muted),
                  ),
                  const SizedBox(height: 16),
                  for (final change in changes) ...[
                    _ChangeCard(
                      change: change,
                      isDark: isDark,
                      onOpen: switch (_routeTo(change)) {
                        final route? => () => context.push(route),
                        null => null,
                      },
                      onRetry: _busy ? null : () => _retry([change]),
                      onDiscard: _busy ? null : () => _discard(change),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (changes.length > 1)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _retry(changes),
                      child: const Text('RETRY ALL'),
                    ),
                ],
              ),
      ),
    );
  }
}

/// What giving up on [change] does. It differs too much to say "are you sure".
String discardConsequence(FailedChange change) {
  if (change.isDelete) {
    return 'It was not deleted from your account, so it will come back.';
  }
  final title = change.title.length > 60
      ? '${change.title.substring(0, 60)}…'
      : change.title;
  if (!change.onlyHere) {
    return 'Your change to "$title" will be undone, and the version on your '
        'account comes back.';
  }
  final classes = switch (change.classes) {
    0 => '',
    1 => ' and its class',
    final n => ' and its $n classes',
  };
  return 'This phone has the only copy of "$title"$classes. '
      'Discarding deletes it for good.';
}

class _ChangeCard extends StatelessWidget {
  final FailedChange change;
  final bool isDark;
  final VoidCallback? onOpen, onRetry, onDiscard;

  const _ChangeCard({
    required this.change,
    required this.isDark,
    required this.onOpen,
    required this.onRetry,
    required this.onDiscard,
  });

  @override
  Widget build(BuildContext context) {
    final muted =
        isDark ? AppColors.textSecondaryDark : AppColors.textSecondary;
    final small = Theme.of(context).textTheme.bodySmall;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: NeoBrutalism.flatCardDecoration(isDark: isDark),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: onOpen,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: NeoBrutalism.iconBoxDecoration(
                    color: AppColors.warning,
                    isDark: isDark,
                  ),
                  child: Icon(
                    switch (change.entityType) {
                      'task' => Icons.check_box_outlined,
                      'task_series' => Icons.repeat_rounded,
                      _ => Icons.school_rounded,
                    },
                    size: 20,
                    color: AppColors.on(AppColors.warning),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        change.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context)
                            .textTheme
                            .bodyLarge
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      const SizedBox(height: 4),
                      Text(change.reason, style: small),
                      if (change.classes > 0) ...[
                        const SizedBox(height: 4),
                        Text(
                          change.classes == 1
                              ? 'Its class is waiting for it.'
                              : 'Its ${change.classes} classes are waiting '
                                  'for it.',
                          style: small?.copyWith(color: muted),
                        ),
                      ],
                    ],
                  ),
                ),
                if (onOpen != null) Icon(Icons.chevron_right, color: muted),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: onDiscard,
                  child: const Text('DISCARD'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  onPressed: onRetry,
                  child: const Text('RETRY'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
