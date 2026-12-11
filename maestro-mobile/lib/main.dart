import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/config/supabase_environment.dart';
import 'screens/maestro_app.dart';
import 'screens/password_recovery_gate.dart';
import 'screens/portal_shell.dart';
import 'screens/public_availability_screen.dart';
import 'services/maestro_data_source.dart';
import 'services/messaging_service.dart';
import 'services/password_service.dart';
import 'services/supabase_maestro_data_source.dart';
import 'services/teacher_auth.dart';
import 'theme/maestro_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!SupabaseEnvironment.isConfigured) {
    runApp(const MaterialApp(
        home: Scaffold(
            body: Center(
      child: Text('Maestro needs SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY. '
          'From the repository root, run: '
          'python3 scripts/run_maestro.py local or '
          'python3 scripts/run_maestro.py cloud-staging.'),
    ))));
    return;
  }
  try {
    SupabaseEnvironment.validate();
  } on StateError catch (error) {
    runApp(MaterialApp(
        home: Scaffold(body: Center(child: Text(error.message.toString())))));
    return;
  }
  await Supabase.initialize(
    url: SupabaseEnvironment.url,
    publishableKey: SupabaseEnvironment.publishableKey,
  );
  await MessagingService.clearDownloadedFiles();
  final client = Supabase.instance.client;
  final segments =
      Uri.base.pathSegments.where((part) => part.isNotEmpty).toList();
  if (segments.length == 2 && segments.first == 'availability') {
    runApp(MaterialApp(
      title: 'Maestro availability',
      theme: MaestroTheme.light(),
      debugShowCheckedModeBanner: false,
      home: PublicAvailabilityScreen(client: client, token: segments.last),
    ));
    return;
  }
  runApp(
    MaestroMobileApp(
      api: SupabaseMaestroDataSource(client),
      auth: SupabaseTeacherAuth(client),
      client: client,
    ),
  );
}

class MaestroMobileApp extends StatelessWidget {
  const MaestroMobileApp(
      {super.key, required this.api, required this.auth, this.client});

  final MaestroDataSource api;
  final TeacherAuth auth;
  final SupabaseClient? client;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Maestro',
      debugShowCheckedModeBanner: false,
      theme: MaestroTheme.light(),
      home: client == null
          ? MaestroApp(api: api, auth: auth)
          : PasswordRecoveryGate(
              authStates: client!.auth.onAuthStateChange,
              currentSession: () => client!.auth.currentSession,
              passwords: SupabasePasswordAuth(client!),
              child: PortalShell(client: client!, api: api, auth: auth)),
    );
  }
}
