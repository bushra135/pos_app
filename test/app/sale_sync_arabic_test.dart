import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sembast/sembast_memory.dart';
import 'package:pos_app/app/app_language.dart';
import 'package:pos_app/models/sale_record.dart';
import 'package:pos_app/services/local_pos_store.dart';
import 'package:pos_app/services/sale_gateway.dart';
import 'package:pos_app/services/sale_sync_service.dart';
import 'package:pos_app/widgets/sale_sync_panel.dart';

class _UnusedGateway implements SaleGateway {
  @override
  Future<void> commit(SaleRecord sale) async => throw StateError('No sale expected');
}

void main() {
  testWidgets('Arabic sync panel translates connected, disconnected and syncing states', (
    tester,
  ) async {
    final database = await databaseFactoryMemory.openDatabase('arabic-sync');
    final sync = SaleSyncService(
      store: LocalPosStore(database),
      gateway: _UnusedGateway(),
      currentUserId: () => null,
    );
    AppLanguage.locale.value = AppLanguage.arabic;
    addTearDown(() async {
      AppLanguage.locale.value = AppLanguage.english;
      sync.dispose();
      await database.close();
    });
    Future<void> show() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SaleSyncPanel(service: sync, inProfile: true)),
      ),
    );
    sync.online = true;
    await show();
    expect(find.text('متصل · تمت مزامنة المبيعات'), findsOneWidget);
    sync.online = false;
    await show();
    expect(find.text('غير متصل · المبيعات النقدية محفوظة على هذا الجهاز'), findsOneWidget);
    sync.syncing = true;
    await show();
    expect(find.text('جارٍ مزامنة المبيعات المحفوظة...'), findsOneWidget);
    expect(find.textContaining('Online'), findsNothing);
  });
}
