import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'app/app_language.dart';
import 'app/theme.dart';
import 'firebase_options.dart';
import 'screens/auth/auth_wrapper.dart';
import 'services/local_pos_store.dart';
import 'services/trusted_sale_gateway.dart';
import 'services/sale_sync_service.dart';

/// Initialize Firebase before building screens that depend on its services.
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Independent startup work runs together so the first screen appears sooner.
  final localStore = LocalPosStore.open();
  final language = AppLanguage.load();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: true);

  if (kIsWeb) {
    // Mobile platforms persist sessions automatically; this setting is web-only.
    await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
  }

  final sync = SaleSyncService(
    store: await localStore,
    gateway: TrustedSaleGateway(
      endpoint: const String.fromEnvironment(
        'SHOPPAD_CHECKOUT_URL',
        defaultValue: 'https://shoppad-secure-checkout.genuinebread.chatgpt.site/checkout',
      ),
    ),
    currentUserId: () => FirebaseAuth.instance.currentUser?.uid,
  );
  SaleSyncService.maybeInstance = sync;
  sync.start();
  FirebaseAuth.instance.authStateChanges().listen((user) {
    if (user == null) sync.clearSession();
  });

  await language;
  runApp(const ShopPadApp());
}

/// Connect the shared theme to authentication and role-based navigation.
class ShopPadApp extends StatelessWidget {
  const ShopPadApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: AppLanguage.locale,
      // A new key rebuilds every screen so all texts switch language at once.
      builder: (context, locale, _) => MaterialApp(
        key: ValueKey(locale.languageCode),
        debugShowCheckedModeBanner: false,
        theme: AppTheme.light,
        locale: locale,
        supportedLocales: AppLanguage.supported,
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        // The owner asked for identical layouts on Android and iPhone: text keeps its
        // designed size whatever the phone's font-size setting.
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(textScaler: TextScaler.noScaling),
            child: child!,
          );
        },
        home: const AuthWrapper(),
      ),
    );
  }
}
