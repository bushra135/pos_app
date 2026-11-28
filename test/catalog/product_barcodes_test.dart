import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/services/product_barcodes.dart';

void main() {
  test('a new product and its barcode claim are written together in one batch', () async {
    final db = FakeFirebaseFirestore();
    final product = db.collection('products').doc('p1');
    await ProductBarcodes.createInOneWrite(db, product, {
      'storeCode': 'A',
      'barcode': '6281036002037',
      'name': "Lay's",
      'price': 0.1,
      'stock': 5,
    });
    expect((await product.get()).data()!['name'], "Lay's");
    final claim = (await ProductBarcodes.claim(db, 'A', '6281036002037').get()).data()!;
    expect(claim, {'storeCode': 'A', 'barcode': '6281036002037', 'productId': 'p1'});
  });

  test('an empty or path-like barcode is refused before anything is written', () async {
    final db = FakeFirebaseFirestore();
    final product = db.collection('products').doc('p1');
    for (final barcode in ['', 'a/b']) {
      await expectLater(
        ProductBarcodes.createInOneWrite(db, product, {'storeCode': 'A', 'barcode': barcode}),
        throwsStateError,
      );
    }
    expect((await product.get()).exists, isFalse);
  });
}
