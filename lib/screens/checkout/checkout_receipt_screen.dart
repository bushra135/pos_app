import 'package:pos_app/widgets/app_snack_bar.dart';
import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../app/app_colors.dart';
import '../../app/app_spacing.dart';
import '../../app/app_typography.dart';
import '../../models/sale_record.dart';
import '../../services/sale_sync_service.dart';
import '../../utils/active_offers.dart';
import '../../utils/cart_manager.dart';
import '../../utils/vat_invoice.dart';
import '../../widgets/motion.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/receipt_card.dart';
import '../../widgets/sale_receipt_view.dart';
import '../../app/app_language.dart';
import '../../app/money.dart';
import '../../widgets/qr_image_box.dart';

/// Reviews the receipt, confirms payment, saves the sale, and updates stock.
class CheckoutReceiptScreen extends StatefulWidget {
  const CheckoutReceiptScreen({super.key, this.firestore, this.currentUserId});
  final FirebaseFirestore? firestore;
  final String? Function()? currentUserId;

  @override
  State<CheckoutReceiptScreen> createState() => _CheckoutReceiptScreenState();
}

/// Payment step (method, discount, offers, VAT, cash change) followed by the receipt.
class _CheckoutReceiptScreenState extends State<CheckoutReceiptScreen> {
  String? get _uid => widget.currentUserId != null
      ? widget.currentUserId!()
      : FirebaseAuth.instance.currentUser?.uid;
  String selectedPaymentMethod = 'Cash';

  /// Manual discounts were removed from checkout; only automatic bundle offers apply.
  /// Kept at zero so the existing totals and VAT calculation stay unchanged.
  final double _discountValue = 0;
  final bool _discountIsPercent = true;

  double get _subtotal => Money.round(CartManager.total);

  /// The cashier's own discount (percent of the subtotal or a fixed amount).
  double get _manualDiscountAmount {
    final raw = _discountIsPercent ? _subtotal * _discountValue / 100 : _discountValue;
    return Money.round(raw.clamp(0, _subtotal).toDouble());
  }

  /// Bundle offers the owner switched on; applied automatically to complete pairs.
  List<ActiveOffer> _offers = const [];
  List<AppliedOffer> get _appliedOffers => OfferMath.apply([
    for (final item in CartManager.items)
      (productId: item.productId, price: item.price, quantity: item.quantity),
  ], _offers);
  double get _offerAmount => OfferMath.total(_appliedOffers);

  /// Everything taken off the subtotal: bundle offers plus the cashier's discount.
  double get _discountAmount =>
      Money.round((_offerAmount + _manualDiscountAmount).clamp(0, _subtotal).toDouble());

  double get _total => Money.round(_subtotal - _discountAmount);

  /// Cash the customer handed over (optional); used only to show the change.
  final _cashController = TextEditingController();
  double? get _cashReceived {
    final value = double.tryParse(_cashController.text.trim());
    return value == null ? null : Money.round(value);
  }

  bool get _cashShort =>
      selectedPaymentMethod == 'Cash' && _cashReceived != null && _cashReceived! < _total;

  /// Note values a customer is likely to hand over for this total, smallest first.
  List<double> get _quickCash {
    final total = _total;
    final options = <double>{};
    for (final step in const [1.0, 5.0, 10.0, 20.0]) {
      final rounded = (total / step).ceil() * step;
      if (rounded > total) options.add(rounded);
    }
    return options.take(3).toList()..sort();
  }

  void _setCash(double amount) {
    setState(() => _cashController.text = amount.toStringAsFixed(3));
  }

  /// The store's VAT status; a store that is not registered collects no VAT.
  StoreVat _storeVat = StoreVat.fromStore(null);

  /// VAT contained in the VAT-inclusive total (0 when the store is not registered).
  double get _vat {
    final rate = _storeVat.rate;
    return rate <= 0 ? 0 : Money.round(_total * rate / (100 + rate));
  }

  /// Customer details for a full tax invoice (registered stores, when asked for).
  ({String name, String address, String vatNumber})? _buyer;

  /// Taken once per checkout, so a retry never skips a number.
  String? _invoiceNumber;

  String storeName = '';
  String cashierName = '';

  String benefitNumber = '';
  String benefitQrBase64 = '';
  String storeCode = '';

  bool isLoading = true;
  bool isSavingSale = false;
  SaleRecord? completedSale;
  SaleSyncService? _receiptSync;
  String completedStatus = '';

  final AudioPlayer _successPlayer = AudioPlayer();
  late final String _saleId;
  late final DateTime _saleTime;

  @override
  void initState() {
    super.initState();
    _saleId = (widget.firestore ?? FirebaseFirestore.instance).collection('sales').doc().id;
    _saleTime = DateTime.now();
    _receiptSync = SaleSyncService.maybeInstance;
    _receiptSync?.addListener(_refreshReceiptSync);
    _successPlayer.setReleaseMode(ReleaseMode.stop);
    _loadStorePaymentData();
  }

  @override
  void dispose() {
    _receiptSync?.removeListener(_refreshReceiptSync);
    _successPlayer.dispose();
    _cashController.dispose();
    super.dispose();
  }

  /// Updates the receipt's sync label when the completed sale reaches the server
  /// or is flagged for review.
  void _refreshReceiptSync() {
    final sale = completedSale;
    final sync = _receiptSync;
    if (!mounted || sale == null || sync == null || _uid != sale.cashierUid) {
      return;
    }
    final rows = sync.pendingSales.where((row) => row.sale.id == sale.id);
    final next = rows.isEmpty && sync.online
        ? 'Synchronized'.tr
        : rows.isNotEmpty && rows.first.isConflict
        ? 'Saved on device — stock needs review'.tr
        : null;
    if (next != null && next != completedStatus) {
      setState(() => completedStatus = next);
    }
  }

  Future<void> _playPaymentSuccessSound() async {
    try {
      await HapticFeedback.lightImpact();
      await _successPlayer.stop();
      await _successPlayer.play(AssetSource('sounds/payment_success.mp3'), volume: 1);
    } catch (e) {
      // Audio failure must not undo a successfully saved sale.
      debugPrint('Error playing payment success sound: $e');
    }
  }

  // Load store payment settings and cashier context.
  Future<void> _loadStorePaymentData() async {
    try {
      final uid = _uid;

      if (uid == null) {
        if (!mounted) return;
        setState(() => isLoading = false);
        return;
      }

      final sync = SaleSyncService.maybeInstance;
      if (sync == null) throw StateError('The sales service is not ready.');
      final contextData = await sync.loadContext(uid);
      final userData = Map<String, dynamic>.from(contextData['profile'] as Map);
      final String fullName = (userData['fullName'] ?? '').toString();
      final String firstName = fullName.split(' ').first;
      final String fetchedStoreCode = (userData['storeCode'] ?? '').toString().trim();

      final storeData = Map<String, dynamic>.from(contextData['store'] as Map);
      final fetchedStoreName = (storeData['storeName'] ?? userData['storeName'] ?? '').toString();
      final fetchedBenefitNumber = (storeData['benefitNumber'] ?? '').toString();
      final fetchedBenefitQrBase64 = (storeData['benefitQrBase64'] ?? '').toString();
      final storeVat = StoreVat.fromStore(storeData);
      // Offers come from the offline catalogue; without them the sale simply has none.
      var offers = const <ActiveOffer>[];
      try {
        offers = await sync.activeOffers();
      } catch (e) {
        debugPrint('Offers not loaded: $e');
      }

      if (!mounted) return;

      setState(() {
        cashierName = firstName;
        storeName = fetchedStoreName;
        storeCode = fetchedStoreCode;
        benefitNumber = fetchedBenefitNumber;
        benefitQrBase64 = fetchedBenefitQrBase64;
        _storeVat = storeVat;
        _offers = offers;
        isLoading = false;
      });
    } catch (e) {
      debugPrint('Error loading payment data: $e');

      if (!mounted) return;

      setState(() => isLoading = false);
    }
  }

  String get receiptNumber => 'RCPT-$_saleId';

  /// Short form for the screen; the last six characters are enough to find it.
  String get _shortReceiptNumber {
    final id = _saleId.toUpperCase();
    return '#${id.length > 6 ? id.substring(id.length - 6) : id}';
  }

  // Create one stable receipt and submit it once.
  Future<void> _confirmPayment() async {
    if (isSavingSale || completedSale != null) return;
    if (CartManager.items.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        appSnackBar(backgroundColor: AppColors.danger, content: Text('Cart is empty'.tr)),
      );
      return;
    }

    if (storeCode.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        appSnackBar(backgroundColor: AppColors.danger, content: Text('Store code not found'.tr)),
      );
      return;
    }

    setState(() {
      isSavingSale = true;
    });

    try {
      final uid = _uid;
      final sync = SaleSyncService.maybeInstance;
      if (uid == null || sync == null) {
        throw StateError('Sign in before checkout.');
      }
      final items = <SaleLine>[];
      for (final item in CartManager.items) {
        if (item.productId.isEmpty || item.storeCode != storeCode) {
          throw StateError('Remove this cart item and scan it again for your store.');
        }
        items.add(
          SaleLine(
            productId: item.productId,
            barcode: item.barcode,
            name: item.name,
            price: item.price,
            quantity: item.quantity,
            cost: item.cost,
          ),
        );
      }
      // The counter lives on this device; if its storage is unavailable the sale still
      // goes through, numbered from its own id instead of the sequence.
      _invoiceNumber ??= await SharedPreferences.getInstance()
          .then((prefs) => InvoiceNumbers(prefs).next(storeCode))
          .timeout(const Duration(seconds: 3))
          .catchError((Object e) {
            debugPrint('Invoice counter unavailable: $e');
            return 'INV-${_shortReceiptNumber.substring(1)}';
          });
      final buyer = _storeVat.issuesTaxInvoices ? _buyer : null;
      final sale = SaleRecord(
        id: _saleId,
        storeCode: storeCode,
        storeName: storeName,
        cashierUid: uid,
        cashierName: cashierName,
        paymentMethod: selectedPaymentMethod,
        createdAt: _saleTime,
        items: items,
        correctStockShortages: true,
        discount: _discountAmount,
        vatRate: _storeVat.rate,
        invoiceNumber: _invoiceNumber!,
        invoiceKind: InvoiceKind.forSale(vat: _storeVat, buyerDetails: buyer != null),
        storeVatNumber: _storeVat.issuesTaxInvoices ? _storeVat.number : '',
        storeAddress: _storeVat.address,
        buyerName: buyer?.name ?? '',
        buyerAddress: buyer?.address ?? '',
        buyerVatNumber: buyer?.vatNumber ?? '',
        offerDiscount: _offerAmount.clamp(0, _discountAmount).toDouble(),
        offerNames: [
          for (final applied in _appliedOffers)
            '${applied.offer.anchorName} + ${applied.offer.slowName} ${applied.offer.percent}%',
        ],
      );
      final result = await sync.submit(sale);

      // Queued and conflicted receipts are already durably saved on this device.
      CartManager.clearCart();

      if (!mounted) return;
      // The durable receipt is ready; neither audio nor an informational dialog
      // should leave the payment button spinning or allow a second submission.
      setState(() {
        isSavingSale = false;
        completedSale = sale;
        completedStatus = result.status == SaleSubmissionStatus.synced
            ? 'Synchronized'.tr
            : result.status == SaleSubmissionStatus.conflict
            ? 'Saved on device — stock needs review'.tr
            : 'Saved on device — synchronization pending'.tr;
      });
      _refreshReceiptSync();
      unawaited(_playPaymentSuccessSound());

      if (result.status == SaleSubmissionStatus.synced) {
        ScaffoldMessenger.of(context).showSnackBar(
          appSnackBar(
            backgroundColor: AppColors.success,
            content: Text('Sale confirmed and stock updated'.tr),
          ),
        );
      } else {
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (context) => AlertDialog(
            title: Text(
              result.status == SaleSubmissionStatus.conflict
                  ? 'Receipt needs review'.tr
                  : 'Receipt saved — sync pending'.tr,
            ),
            content: Text(
              '$receiptNumber\n\n${(result.message ?? 'Stock and reports will update when this receipt is confirmed online.').tr}\n\n'
              '${'No need to submit this sale again. It will retry automatically. Keep this browser data until synchronization completes; check Sales status for progress.'.tr}',
            ),
            actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text('OK'.tr))],
          ),
        );
      }
    } catch (e) {
      // Details go to the debug log only; the cashier sees a friendly message.
      debugPrint('Sale save failed: $e');
      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        appSnackBar(backgroundColor: AppColors.danger, content: Text(_saleErrorMessage(e))),
      );

      setState(() {
        isSavingSale = false;
      });
    }
  }

  /// Checkout's own instructions (sign in, rescan, out of stock) are shown as written;
  /// any other error gets a generic message so internal details never reach the screen.
  static const _checkoutInstructions = {
    'Sign in before checkout.',
    'Remove this cart item and scan it again for your store.',
  };

  static String _saleErrorMessage(Object error) {
    if (error is OutOfStockException) {
      return 'No available stock for {name}.'.trArgs({'name': error.productName});
    }
    if (error is StateError && _checkoutInstructions.contains(error.message)) {
      return error.message.tr;
    }
    return 'Could not save the sale. Check your connection and try again.'.tr;
  }

  // Payment and receipt presentation.
  Widget _buildPaymentOption({
    required String title,
    required IconData icon,
    required bool isSelected,
    required VoidCallback onTap,
  }) {
    return Expanded(
      child: GestureDetector(
        onTap: isSavingSale ? null : onTap,
        child: Container(
          height: 74,
          decoration: BoxDecoration(
            color: isSelected ? AppColors.primary : AppColors.surface,
            borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
            border: Border.all(
              color: isSelected ? AppColors.primaryDark : AppColors.border,
              width: 1.5,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, color: isSelected ? AppColors.onBrand : AppColors.muted),
              const SizedBox(height: 6),
              Text(
                title,
                style: TextStyle(
                  fontSize: AppTypography.label,
                  fontWeight: FontWeight.w600,
                  color: isSelected ? AppColors.onBrand : AppColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// One receipt line: name, quantity and line total.
  Widget _buildReceiptItem({
    required String name,
    required int quantity,
    required double subtotal,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
          ),
          Text('x$quantity', style: const TextStyle(color: AppColors.muted)),
          const SizedBox(width: 12),
          Text(Money.format(subtotal), style: const TextStyle(fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  /// Cash received and change, so the cashier never works the change out by hand.
  Widget _buildCashPanel() {
    final received = _cashReceived;
    final change = received == null ? null : Money.round(received - _total);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.background,
        borderRadius: BorderRadius.circular(AppSpacing.controlRadius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A heading above the field, so the amount never sits on top of a label.
          Text(
            'Cash received (optional)'.tr,
            style: const TextStyle(fontWeight: FontWeight.w700, color: AppColors.text),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _cashController,
            enabled: !isSavingSale,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (!isSavingSale && !_cashShort) _confirmPayment();
            },
            decoration: InputDecoration(
              hintText: '0.000',
              suffixText: Money.symbol,
              filled: true,
              fillColor: AppColors.surface,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ActionChip(
                label: Text('Exact amount'.tr),
                onPressed: isSavingSale ? null : () => _setCash(_total),
              ),
              for (final amount in _quickCash)
                ActionChip(
                  label: Text(Money.format(amount)),
                  onPressed: isSavingSale ? null : () => _setCash(amount),
                ),
            ],
          ),
          if (change != null) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: Text(
                    change >= 0
                        ? 'Change'.tr
                        : 'Short by {amount}'.trArgs({'amount': Money.format(-change)}),
                    style: TextStyle(
                      fontWeight: FontWeight.w700,
                      color: change >= 0 ? AppColors.text : AppColors.danger,
                    ),
                  ),
                ),
                if (change >= 0)
                  Text(
                    Money.format(change),
                    style: const TextStyle(
                      fontSize: AppTypography.metric,
                      fontWeight: FontWeight.w800,
                      color: AppColors.success,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// Payment beside the receipt on wide screens; one column, at a readable width, on phones.
  /// The amount to take, large and first: what the cashier says to the customer.
  Widget _buildTotalHero() {
    final units = CartManager.items.fold<int>(0, (n, item) => n + item.quantity);
    final details = [
      (units == 1 ? '1 item' : '{n} items').trArgs({'n': units}),
      if (_storeVat.rate > 0)
        'VAT {rate}% included: {amount}'.trArgs({
          'rate': _storeVat.rate.toStringAsFixed(0),
          'amount': Money.format(_vat),
        }),
      if (_discountAmount > 0) 'Saved {amount}'.trArgs({'amount': Money.format(_discountAmount)}),
    ];
    return FadeSlideIn(
      child: ReceiptCard(
        gradient: AppColors.heroGradient,
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Total to pay'.tr,
              style: const TextStyle(
                color: AppColors.onHeroMuted,
                fontSize: AppTypography.body,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: AlignmentDirectional.centerStart,
              child: CountUpText(
                value: _total,
                format: Money.format,
                style: const TextStyle(
                  color: AppColors.onHero,
                  fontSize: AppTypography.hero + 6,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                ),
              ),
            ),
            const SizedBox(height: 10),
            const ReceiptRule(),
            const SizedBox(height: 8),
            Text(
              details.join('  ·  '),
              style: const TextStyle(color: AppColors.onHeroMuted, fontSize: AppTypography.caption),
            ),
          ],
        ),
      ),
    );
  }

  /// Two columns on wide screens (payment beside the receipt), one column on phones.
  Widget _checkoutBody({required Widget payment, required Widget receipt}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= AdaptiveNavScaffold.railBreakpoint) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [_buildTotalHero(), const SizedBox(height: 16), payment],
                ),
              ),
              Expanded(
                child: ListView(padding: const EdgeInsets.all(16), children: [receipt]),
              ),
            ],
          );
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ContentWidth(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildTotalHero(),
                  const SizedBox(height: 16),
                  payment,
                  const SizedBox(height: 16),
                  receipt,
                  const SizedBox(height: 18),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (completedSale != null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        body: SaleReceiptView(
          sale: completedSale!,
          status: completedStatus,
          onNewSale: () => Navigator.pop(context, true),
        ),
      );
    }
    final cartItems = CartManager.items;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter): () {
          if (!isSavingSale && !isLoading && !_cashShort) _confirmPayment();
        },
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (!isSavingSale) Navigator.maybePop(context);
        },
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: !isSavingSale,
          child: Scaffold(
            backgroundColor: AppColors.background,
            body: SafeArea(
              child: isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : Column(
                      children: [
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                          decoration: const BoxDecoration(color: AppColors.background),
                          child: Row(
                            children: [
                              CircleAvatar(
                                backgroundColor: AppColors.surface,
                                child: IconButton(
                                  onPressed: isSavingSale ? null : () => Navigator.pop(context),
                                  icon: const Icon(Icons.arrow_back, color: AppColors.text),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Payment and receipt'.tr,
                                      style: TextStyle(
                                        color: AppColors.text,
                                        fontSize: AppTypography.metric,
                                        fontWeight: FontWeight.w800,
                                      ),
                                    ),
                                    SizedBox(height: 4),
                                    Text(
                                      'Review payment and invoice details'.tr,
                                      style: TextStyle(
                                        color: AppColors.muted,
                                        fontSize: AppTypography.body,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: _checkoutBody(
                            payment: Container(
                              padding: const EdgeInsets.all(18),
                              decoration: BoxDecoration(
                                color: AppColors.surface,
                                borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Payment method'.tr,
                                    style: TextStyle(
                                      fontSize: AppTypography.section,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Row(
                                    children: [
                                      _buildPaymentOption(
                                        title: 'Cash'.tr,
                                        icon: Icons.payments_outlined,
                                        isSelected: selectedPaymentMethod == 'Cash',
                                        onTap: () {
                                          setState(() {
                                            selectedPaymentMethod = 'Cash';
                                          });
                                        },
                                      ),
                                      const SizedBox(width: 12),
                                      _buildPaymentOption(
                                        title: 'BenefitPay',
                                        icon: Icons.qr_code,
                                        isSelected: selectedPaymentMethod == 'BenefitPay',
                                        onTap: () {
                                          setState(() {
                                            selectedPaymentMethod = 'BenefitPay';
                                          });
                                        },
                                      ),
                                    ],
                                  ),
                                  if (selectedPaymentMethod == 'Cash') ...[
                                    const SizedBox(height: 14),
                                    _buildCashPanel(),
                                  ],
                                  if (selectedPaymentMethod == 'BenefitPay') ...[
                                    const SizedBox(height: 18),
                                    if (benefitNumber.isNotEmpty)
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(16),
                                        decoration: BoxDecoration(
                                          color: AppColors.background,
                                          borderRadius: BorderRadius.circular(
                                            AppSpacing.controlRadius,
                                          ),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'BenefitPay Number'.tr,
                                              style: TextStyle(
                                                color: AppColors.muted,
                                                fontSize: AppTypography.body,
                                              ),
                                            ),
                                            const SizedBox(height: 6),
                                            Text(
                                              benefitNumber,
                                              style: const TextStyle(
                                                fontSize: AppTypography.section,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    if (benefitQrBase64.isNotEmpty) ...[
                                      const SizedBox(height: 14),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(16),
                                        decoration: BoxDecoration(
                                          color: AppColors.background,
                                          borderRadius: BorderRadius.circular(
                                            AppSpacing.controlRadius,
                                          ),
                                        ),
                                        child: Column(
                                          children: [
                                            Text(
                                              'Scan to pay'.tr,
                                              style: TextStyle(fontWeight: FontWeight.w600),
                                            ),
                                            const SizedBox(height: 12),
                                            QrImageBox(
                                              base64: benefitQrBase64,
                                              size: 180,
                                              placeholderColor: AppColors.background,
                                              placeholderIcon: Icons.qr_code,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ],
                              ),
                            ),
                            receipt: ReceiptCard(
                              color: AppColors.surface,
                              padding: const EdgeInsets.fromLTRB(18, 18, 18, 14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Receipt'.tr,
                                    style: TextStyle(
                                      fontSize: AppTypography.section,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Store'.tr,
                                          style: TextStyle(color: AppColors.muted),
                                        ),
                                      ),
                                      Text(
                                        storeName.isEmpty ? 'My Store'.tr : storeName,
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Cashier'.tr,
                                          style: TextStyle(color: AppColors.muted),
                                        ),
                                      ),
                                      Text(
                                        cashierName.isEmpty ? 'Cashier'.tr : cashierName,
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Receipt No.'.tr,
                                          style: TextStyle(color: AppColors.muted),
                                        ),
                                      ),
                                      Text(
                                        // The full number stays on the saved receipt and PDF.
                                        _shortReceiptNumber,
                                        // A code reads left to right in both languages.
                                        textDirection: TextDirection.ltr,
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 16),
                                  const ReceiptRule(color: AppColors.border),
                                  const SizedBox(height: 14),
                                  ...cartItems.map(
                                    (item) => _buildReceiptItem(
                                      name: item.name,
                                      quantity: item.quantity,
                                      subtotal: item.totalPrice,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  const ReceiptRule(color: AppColors.border),
                                  const SizedBox(height: 14),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Subtotal'.tr,
                                          style: TextStyle(
                                            color: AppColors.muted,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        Money.format(_subtotal),
                                        style: const TextStyle(fontWeight: FontWeight.w600),
                                      ),
                                    ],
                                  ),
                                  for (final applied in _appliedOffers) ...[
                                    const SizedBox(height: 8),
                                    Row(
                                      children: [
                                        const Icon(
                                          Icons.local_offer_rounded,
                                          size: 16,
                                          color: AppColors.success,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            'Offer: {slow} {percent}% off with {anchor}'.trArgs({
                                              'slow': applied.offer.slowName,
                                              'percent': applied.offer.percent,
                                              'anchor': applied.offer.anchorName,
                                            }),
                                            style: const TextStyle(
                                              color: AppColors.success,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        Text(
                                          '− ${Money.format(applied.amount)}',
                                          style: const TextStyle(
                                            color: AppColors.success,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Discount'.tr,
                                          style: TextStyle(
                                            color: AppColors.muted,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        _manualDiscountAmount > 0
                                            ? '− ${Money.format(_manualDiscountAmount)}'
                                            : Money.format(0),
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: _manualDiscountAmount > 0
                                              ? AppColors.success
                                              : AppColors.text,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_storeVat.rate > 0) ...[
                                    const SizedBox(height: 8),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        // Long in Arabic: wraps instead of pushing the amount off screen.
                                        Expanded(
                                          child: Text(
                                            'VAT {rate}% (included)'.trArgs({
                                              'rate': _storeVat.rate.toStringAsFixed(0),
                                            }),
                                            style: const TextStyle(
                                              color: AppColors.muted,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Text(
                                          Money.format(_vat),
                                          style: const TextStyle(fontWeight: FontWeight.w600),
                                        ),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 14),
                                  const ReceiptRule(color: AppColors.border),
                                  const SizedBox(height: 12),
                                  Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    crossAxisAlignment: CrossAxisAlignment.baseline,
                                    textBaseline: TextBaseline.alphabetic,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          'Total'.tr,
                                          style: TextStyle(
                                            fontSize: AppTypography.section,
                                            fontWeight: FontWeight.w800,
                                          ),
                                        ),
                                      ),
                                      Text(
                                        Money.format(_total),
                                        style: const TextStyle(
                                          fontSize: AppTypography.display,
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.text,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        // Pinned so the cashier never scrolls to find it.
                        Container(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                          decoration: const BoxDecoration(
                            color: AppColors.surface,
                            border: Border(top: BorderSide(color: AppColors.border)),
                          ),
                          child: ContentWidth(
                            maxWidth: 720,
                            child: SizedBox(
                              width: double.infinity,
                              child: ElevatedButton(
                                onPressed: isSavingSale || _cashShort ? null : _confirmPayment,
                                style: ElevatedButton.styleFrom(
                                  padding: const EdgeInsets.symmetric(vertical: 18),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(AppSpacing.controlRadius),
                                  ),
                                ),
                                child: isSavingSale
                                    ? const SizedBox(
                                        width: 24,
                                        height: 24,
                                        child: CircularProgressIndicator(
                                          color: AppColors.onBrand,
                                          strokeWidth: 2.5,
                                        ),
                                      )
                                    : Text(
                                        selectedPaymentMethod == 'Cash'
                                            ? 'Confirm cash payment'.tr
                                            : 'Payment received'.tr,
                                        style: const TextStyle(
                                          color: AppColors.onBrand,
                                          fontWeight: FontWeight.w700,
                                          fontSize: AppTypography.button,
                                        ),
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
