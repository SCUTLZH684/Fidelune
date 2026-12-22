import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/fidelune_app.dart';
import 'app/providers.dart';

/// Production entrypoint for Fidelune V1.0 (Sugina V3.2).
///
/// Bootstraps the SQLite database, platform gateways, journal reconciliation,
/// expired recovery purge, paused last-session restoration, and lifecycle hooks
/// before mounting [FideluneApp] inside a top-level [ProviderScope].
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final AppServices services = await AppServices.bootstrap();
  runApp(
    ProviderScope(
      overrides: [
        appServicesProvider.overrideWithValue(services),
      ],
      child: const FideluneApp(),
    ),
  );
}
