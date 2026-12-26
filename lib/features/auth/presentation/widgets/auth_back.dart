import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/auth/guest_session.dart';
import '../viewmodels/auth_viewmodel.dart';

/// Gives the system Back button somewhere to go on the signed-out screens.
///
/// They replace each other rather than stack, so that signing in always starts
/// from a fresh Home. That left Back with nothing behind it, and it closed the
/// app: from "Create account", and for a guest who only looked at signing in.
class AuthBack extends ConsumerWidget {
  /// Where Back leads for someone who is not a guest. Null leaves the app, as
  /// is right on the first screen.
  final String? to;
  final Widget child;

  const AuthBack({super.key, this.to, required this.child});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isGuest = ref.watch(guestSessionProvider) != null;

    return PopScope(
      canPop: to == null && !isGuest,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final destination = to;
        if (destination != null) {
          context.go(destination);
          return;
        }
        // Again, because a failed sign-in counts as signed out.
        await ref.read(authViewModelProvider.notifier).enterGuestMode();
        if (context.mounted) context.go('/profile');
      },
      child: child,
    );
  }
}
