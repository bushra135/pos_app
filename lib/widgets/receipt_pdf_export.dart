import 'package:flutter/painting.dart';
import 'package:printing/printing.dart';

import '../models/sale_record.dart';
import '../services/receipt_service.dart';

/// Builds the receipt PDF, then prints it or opens the share sheet. A separate library,
/// loaded only when someone prints or shares, so the PDF packages are not part of the
/// app's first load.
Future<void> exportReceiptPdf(
  SaleRecord sale, {
  required String status,
  required bool print,
  required Rect shareBounds,
}) async {
  final bytes = await ReceiptService.generatePdf(sale, status: status);
  if (print) {
    await Printing.layoutPdf(name: sale.receiptNumber, onLayout: (_) async => bytes);
  } else {
    await Printing.sharePdf(
      bytes: bytes,
      filename: '${sale.receiptNumber}.pdf',
      bounds: shareBounds,
    );
  }
}
