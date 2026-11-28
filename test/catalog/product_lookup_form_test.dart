import 'package:pos_app/app/app_colors.dart';
import '../support/product_form.dart';
import 'dart:convert';
import 'dart:async';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pos_app/app/theme.dart';
import 'package:pos_app/screens/products/products_screen.dart';
import 'package:pos_app/services/barcode_catalog_service.dart';

void main() {
  testWidgets('view-only cashier cannot save or remove a product image', (tester) async {
    final db = FakeFirebaseFirestore();
    await db.collection('users').doc('viewer').set({
      'storeCode': 'A',
      'role': 'cashier',
      'isActive': true,
      'canEditProducts': false,
      'canAdjustStock': false,
    });
    final image =
        'data:image/png;base64,${base64Encode((await rootBundle.load('assets/logo.png')).buffer.asUint8List())}';
    final original = {
      'storeCode': 'A',
      'name': 'Pen',
      'barcode': '12345670',
      'price': 2,
      'stock': 3,
      'image': image,
    };
    await db.collection('products').doc('pen').set(original);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ProductsScreen(firestore: db, currentUserId: () => 'viewer'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('View product'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'Save')).onPressed,
      isNull,
    );
    expect(
      tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Remove')).onPressed,
      isNull,
    );
    expect((await db.collection('products').doc('pen').get()).data(), original);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cashier edits product when another store uses the same barcode', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 1400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await (FontLoader('Cairo')..addFont(rootBundle.load('assets/fonts/Cairo.ttf'))).load();
    final db = FakeFirebaseFirestore();
    await db.collection('users').doc('cashier').set({
      'storeCode': 'A',
      'role': 'cashier',
      'canEditProducts': true,
      'canAdjustStock': true,
      'isActive': true,
    });
    final data = {
      'storeCode': 'A',
      'name': 'Notebook',
      'category': 'School',
      'price': 2.0,
      'stock': 3,
      'minStock': 1,
      'barcode': '789',
      'image': '',
    };
    await db.collection('products').doc('ours').set(data);
    await db.collection('products').doc('foreign').set({
      ...data,
      'storeCode': 'B',
      'name': 'Foreign notebook',
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ProductsScreen(firestore: db, currentUserId: () => 'cashier'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Edit product'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'Price'), '20');
    await tester.enterText(find.widgetWithText(TextField, 'Stock'), '8');
    await tester.ensureVisible(find.text('Save'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Edit product'), findsNothing);
    final saved = (await db.collection('products').doc('ours').get()).data()!;
    expect(saved['price'], 20);
    expect(saved['stock'], 8);
    expect(saved['storeCode'], 'A');
    expect((await db.collection('products').doc('foreign').get()).data()!['price'], 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cashier confirms deletion and saved receipts remain intact', (tester) async {
    final db = FakeFirebaseFirestore();
    await db.collection('users').doc('cashier').set({
      'storeCode': 'A',
      'role': 'cashier',
      'canEditProducts': true,
      'canAdjustStock': true,
      'isActive': true,
    });
    await db.collection('products').doc('ours').set({
      'storeCode': 'A',
      'name': 'Notebook',
      'category': 'School',
      'price': 2,
      'stock': 3,
      'minStock': 1,
      'barcode': '789',
      'image': '',
    });
    await db.collection('sales').doc('receipt').set({
      'storeCode': 'A',
      'cashierUid': 'cashier',
      'items': [
        {'name': 'Notebook', 'price': 2, 'quantity': 1},
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: ProductsScreen(firestore: db, currentUserId: () => 'cashier'),
      ),
    );
    await tester.pumpAndSettle();
    // Delete is offered inside the product editor, not on every list row.
    await tester.tap(find.byTooltip('Edit product'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete product'));
    await tester.pumpAndSettle();
    expect((await db.collection('products').doc('ours').get()).exists, isTrue);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await db.collection('products').doc('ours').get()).exists, isTrue);
    await tester.tap(find.byTooltip('Edit product'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Delete product'));
    await tester.pumpAndSettle();
    final messenger = ScaffoldMessenger.of(tester.element(find.byType(ProductsScreen)));
    messenger.showSnackBar(const SnackBar(content: Text('Earlier stock notice')));
    messenger.showSnackBar(const SnackBar(content: Text('Queued stock notice')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Earlier stock notice'), findsNothing);
    expect(find.text('Queued stock notice'), findsNothing);
    expect(tester.widget<SnackBar>(find.byType(SnackBar)).backgroundColor, AppColors.success);
    expect((await db.collection('products').doc('ours').get()).exists, isFalse);
    expect((await db.collection('sales').doc('receipt').get()).exists, isTrue);
    expect(find.text('Delete product'), findsNothing);
    expect(find.text('Product deleted successfully'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final outcome in ['missing', 'timeout', 'cancel', 'found']) {
    for (final replaceParent in [false, true]) {
      testWidgets('Lookup $outcome with parent replaced: $replaceParent', (tester) async {
        final font = FontLoader('Cairo')..addFont(rootBundle.load('assets/fonts/Cairo.ttf'));
        await font.load();
        final showProducts = ValueNotifier(true);
        addTearDown(showProducts.dispose);
        final db = FakeFirebaseFirestore();
        await db.collection('users').doc('owner').set({'storeCode': 'A', 'role': 'owner'});
        final response = Completer<http.Response>();
        final catalog = BarcodeCatalogService(client: MockClient((_) => response.future));
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.light,
            home: ValueListenableBuilder<bool>(
              valueListenable: showProducts,
              builder: (context, visible, child) => visible
                  ? ProductsScreen(firestore: db, currentUserId: () => 'owner', catalog: catalog)
                  : const SizedBox(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byType(FloatingActionButton));
        await tester.pumpAndSettle();
        await tester.enterText(find.widgetWithText(TextField, 'Barcode'), '70850307258913');
        await tester.tap(find.text('Find product info · free'));
        await tester.pump();
        expect(find.text('Finding product…'), findsOneWidget);
        if (replaceParent) {
          showProducts.value = false;
          await tester.pump();
        }
        if (outcome == 'timeout') {
          await tester.pump(const Duration(seconds: 6));
        } else if (outcome == 'cancel') {
          await tester.tap(find.text('Stop lookup'));
          await tester.pump();
          response.complete(
            outcome == 'found'
                ? http.Response(
                    jsonEncode({
                      'status': 'success',
                      'product': {
                        'code': '70850307258913',
                        'product_name': 'Test product',
                        'brands': 'Original Brand',
                        'quantity': 'A5',
                        'generic_name': 'Ruled notebook',
                        'categories': 'Stationery',
                      },
                    }),
                    200,
                  )
                : http.Response('{}', 404),
          );
        } else {
          response.complete(
            outcome == 'found'
                ? http.Response(
                    jsonEncode({
                      'status': 'success',
                      'product': {
                        'code': '70850307258913',
                        'product_name': 'Test product',
                        'brands': 'Original Brand',
                        'quantity': 'A5',
                        'generic_name': 'Ruled notebook',
                        'categories': 'Stationery',
                      },
                    }),
                    200,
                  )
                : http.Response('{}', 404),
          );
        }
        await tester.pumpAndSettle();
        expect(find.text('Finding product…'), findsNothing);
        expect(
          find.textContaining(
            outcome == 'missing'
                ? 'Not found in ShopPad or the free product catalogues'
                : outcome == 'timeout'
                ? 'Product lookup timed out'
                : outcome == 'found'
                ? 'Product found.'
                : 'Lookup stopped',
          ),
          findsOneWidget,
        );
        if (outcome == 'found') {
          await openProductDetails(tester);
          for (final entry in {
            'Brand': 'Original Brand',
            'Size': 'A5',
            'Description': 'Ruled notebook',
          }.entries) {
            final field = find.widgetWithText(TextField, entry.key);
            expect(tester.widget<TextField>(field).controller!.text, entry.value);
          }
          final brand = find.widgetWithText(TextField, 'Brand');
          await tester.ensureVisible(brand);
          await tester.enterText(brand, 'Owner edited brand');
          expect(tester.widget<TextField>(brand).controller!.text, 'Owner edited brand');
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}
