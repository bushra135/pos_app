import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:pos_app/app/app_language.dart';
import 'package:pos_app/main.dart' show ShopPadApp;
import 'package:pos_app/firebase_options.dart';
import 'package:pos_app/services/local_pos_store.dart';
import 'package:pos_app/services/sale_gateway.dart';
import 'package:pos_app/services/sale_sync_service.dart';

/// Test-only bootstrap. Production lib/main.dart is never routed to emulators.
SemanticsHandle? acceptanceSemantics;
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const host = String.fromEnvironment('SHOPPAD_EMULATOR_HOST', defaultValue: '127.0.0.1');
  if (!['127.0.0.1', 'localhost', '10.0.2.2'].contains(host)) {
    throw StateError('Acceptance build requires a loopback emulator host.');
  }
  final original = DefaultFirebaseOptions.currentPlatform;
  await Firebase.initializeApp(
    options: FirebaseOptions(
      apiKey: 'fake-api-key',
      appId: original.appId,
      messagingSenderId: original.messagingSenderId,
      projectId: 'demo-shoppad-security',
      authDomain: 'localhost',
    ),
  );
  await FirebaseAuth.instance.useAuthEmulator(host, 9197);
  FirebaseFirestore.instance.useFirestoreEmulator(host, 9184);
  FirebaseFirestore.instance.settings = const Settings(persistenceEnabled: true);
  if (kIsWeb) await FirebaseAuth.instance.setPersistence(Persistence.LOCAL);
  final sync = SaleSyncService(
    store: await LocalPosStore.open(),
    gateway: FirestoreSaleGateway(),
    currentUserId: () => FirebaseAuth.instance.currentUser?.uid,
  );
  SaleSyncService.maybeInstance = sync;
  sync.start();
  FirebaseAuth.instance.authStateChanges().listen((user) {
    if (user == null) sync.clearSession();
  });
  await AppLanguage.load();
  acceptanceSemantics = SemanticsBinding.instance.ensureSemantics();
  runApp(const ShopPadApp());
}
