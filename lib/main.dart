import 'package:flutter/material.dart';

import 'schedules/legacy_draft_cleanup.dart';
import 'ui/ble_connection_screen.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await cleanLegacyBellDrafts();
  } catch (error) {
    debugPrint('Legacy bell draft cleanup will retry on next launch. $error');
  }
  runApp(const SmartBellApp());
}

class SmartBellApp extends StatelessWidget {
  const SmartBellApp({super.key, this.autoStartScan = true});

  final bool autoStartScan;

  @override
  Widget build(BuildContext context) {
    const seedColor = Color(0xFF56E0D2);
    final colorScheme = ColorScheme.fromSeed(
      seedColor: seedColor,
      brightness: Brightness.dark,
      surface: const Color(0xFF111820),
    );

    return MaterialApp(
      title: 'Smart Bell Controller',
      debugShowCheckedModeBanner: false,
      themeMode: ThemeMode.dark,
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: colorScheme,
        scaffoldBackgroundColor: const Color(0xFF080D12),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF080D12),
          elevation: 0,
          centerTitle: false,
        ),
        cardTheme: CardTheme(
          color: const Color(0xFF111820),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Color(0xFF202B35)),
          ),
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: colorScheme.errorContainer,
          contentTextStyle: TextStyle(color: colorScheme.onErrorContainer),
        ),
      ),
      home: BleConnectionScreen(autoStartScan: autoStartScan),
    );
  }
}
