import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/app_colors.dart';
import '../../app/app_language.dart';
import '../../app/app_spacing.dart';
import '../../app/app_typography.dart';
import '../../widgets/adaptive_layout.dart';
import '../../widgets/app_snack_bar.dart';
import '../../widgets/motion.dart';
import '../../widgets/qr_image_box.dart';
import '../../widgets/sale_sync_panel.dart';
import '../backup/backup_screen.dart';
import 'unknown_items_card.dart';
import 'vat_settings_card.dart';

/// Store and app settings, moved out of the profile so the profile stays about the person.
/// Owners see payment, VAT, unknown-item and backup settings; everyone sees sync and language.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.isOwner,
    required this.storeCode,
    required this.store,
    this.firestore,
  });

  final bool isOwner;
  final String storeCode;
  final Map<String, dynamic> store;
  final FirebaseFirestore? firestore;

  /// Two columns from this width, one column below it.
  static const double twoColumnBreakpoint = 900;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  FirebaseFirestore get _firestore => widget.firestore ?? FirebaseFirestore.instance;
  late Map<String, dynamic> _store = widget.store;

  bool get _ownerStore => widget.isOwner && widget.storeCode.isNotEmpty;

  /// Reloads the store after a card saves, so every card shows the stored values.
  Future<void> _reloadStore() async {
    if (widget.storeCode.isEmpty) return;
    try {
      final doc = await _firestore.collection('stores').doc(widget.storeCode).get();
      if (mounted) setState(() => _store = doc.data() ?? const {});
    } catch (e) {
      debugPrint('Store reload failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final storeSection = <Widget>[
      _SectionTitle('Store'.tr),
      PaymentSettingsCard(
        key: ValueKey('pay-${_store.hashCode}'),
        storeCode: widget.storeCode,
        store: _store,
        firestore: _firestore,
      ),
      const SizedBox(height: 12),
      VatSettingsCard(
        key: ValueKey('vat-${_store.hashCode}'),
        storeCode: widget.storeCode,
        store: _store,
        firestore: widget.firestore,
        onSaved: _reloadStore,
      ),
      const SizedBox(height: 12),
      UnknownItemsCard(
        key: ValueKey('unknown-${_store.hashCode}'),
        storeCode: widget.storeCode,
        store: _store,
        firestore: widget.firestore,
        onSaved: _reloadStore,
      ),
    ];
    final generalSection = <Widget>[
      _SectionTitle('Data & sync'.tr),
      const SaleSyncPanel(inProfile: true),
      if (_ownerStore) ...[
        const SizedBox(height: 12),
        Card(
          margin: EdgeInsets.zero,
          child: ListTile(
            leading: const Icon(Icons.backup_outlined, color: AppColors.primaryDark),
            title: Text('Backup & recovery'.tr),
            subtitle: Text('Create a cloud copy or recover missing records'.tr),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => BackupScreen(storeCode: widget.storeCode)),
            ),
          ),
        ),
      ],
      _SectionTitle('General'.tr),
      Card(
        margin: EdgeInsets.zero,
        child: ListTile(
          leading: const Icon(Icons.translate_rounded, color: AppColors.primaryDark),
          title: Text('Language'.tr),
          subtitle: Text(AppLanguage.isArabic ? 'العربية' : 'English'),
          trailing: Text(
            AppLanguage.isArabic ? 'English' : 'العربية',
            style: const TextStyle(color: AppColors.primaryDark, fontWeight: FontWeight.w700),
          ),
          onTap: () {
            AppLanguage.toggle();
            setState(() {});
          },
        ),
      ),
      const SizedBox(height: 24),
      Center(
        child: Text(
          '${'AI Assisted Pocket Register'.tr} · ${'Version 1.0.0'.tr}',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: AppTypography.caption, color: AppColors.muted),
        ),
      ),
    ];

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text('Settings'.tr),
        backgroundColor: AppColors.background,
        surfaceTintColor: Colors.transparent,
      ),
      body: SafeArea(
        top: false,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final twoColumns =
                _ownerStore && constraints.maxWidth >= SettingsScreen.twoColumnBreakpoint;
            final content = twoColumns
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: Column(children: storeSection)),
                      const SizedBox(width: 24),
                      Expanded(child: Column(children: generalSection)),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [if (_ownerStore) ...storeSection, ...generalSection],
                  );
            return SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, 32),
              child: ContentWidth(
                maxWidth: twoColumns ? 1200 : 720,
                child: FadeSlideIn(child: content),
              ),
            );
          },
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(4, 20, 4, 10),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Semantics(
          header: true,
          child: Text(
            text,
            style: const TextStyle(
              fontSize: AppTypography.section,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

/// BenefitPay number and QR image used on receipts. Owner only.
class PaymentSettingsCard extends StatefulWidget {
  const PaymentSettingsCard({
    super.key,
    required this.storeCode,
    required this.store,
    required this.firestore,
  });

  final String storeCode;
  final Map<String, dynamic> store;
  final FirebaseFirestore firestore;

  @override
  State<PaymentSettingsCard> createState() => _PaymentSettingsCardState();
}

class _PaymentSettingsCardState extends State<PaymentSettingsCard> {
  late final TextEditingController _number = TextEditingController(
    text: (widget.store['benefitNumber'] ?? '').toString(),
  );
  late String _qr = (widget.store['benefitQrBase64'] ?? '').toString();
  bool _expanded = false;
  bool _saving = false;

  @override
  void dispose() {
    _number.dispose();
    super.dispose();
  }

  void _message(String text, {bool success = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      appSnackBar(
        backgroundColor: success ? AppColors.success : AppColors.danger,
        content: Text(text.tr),
      ),
    );
  }

  /// The receipt screen reads this Base64 payment image from the store record.
  Future<void> _pickQr() async {
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 40);
      if (picked == null) return;
      setState(() => _saving = true);
      final Uint8List bytes = await picked.readAsBytes();
      final encoded = base64Encode(bytes);
      await widget.firestore.collection('stores').doc(widget.storeCode).update({
        'benefitQrBase64': encoded,
      });
      if (!mounted) return;
      setState(() {
        _qr = encoded;
        _saving = false;
      });
      _message('QR uploaded successfully', success: true);
    } catch (e) {
      debugPrint('QR upload failed: $e');
      if (mounted) setState(() => _saving = false);
      _message('Could not upload the QR image. Try again.');
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await widget.firestore.collection('stores').doc(widget.storeCode).update({
        'benefitNumber': _number.text.trim(),
      });
      if (mounted) setState(() => _saving = false);
      _message('Payment settings saved', success: true);
    } catch (e) {
      debugPrint('Payment settings save failed: $e');
      if (mounted) setState(() => _saving = false);
      _message('Could not save payment settings. Try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(AppSpacing.controlRadius),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: AppColors.soft,
                      borderRadius: BorderRadius.circular(AppSpacing.controlRadius),
                    ),
                    child: const Icon(Icons.payments_outlined, color: AppColors.primaryDark),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Payment settings'.tr,
                          style: const TextStyle(
                            fontSize: AppTypography.body,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Manage Benefit payment information'.tr,
                          style: const TextStyle(
                            fontSize: AppTypography.caption,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _expanded ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    color: AppColors.muted,
                  ),
                ],
              ),
            ),
            if (_expanded) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _number,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: 'Benefit number'.tr,
                  hintText: 'Enter your Benefit number'.tr,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Benefit QR'.tr,
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
              ),
              const SizedBox(height: 12),
              Center(
                child: QrImageBox(
                  base64: _qr,
                  size: 160,
                  placeholderColor: AppColors.background,
                  placeholderIcon: Icons.qr_code_2,
                ),
              ),
              const SizedBox(height: 12),
              Center(
                child: OutlinedButton.icon(
                  onPressed: _saving ? null : _pickQr,
                  icon: const Icon(Icons.upload_outlined),
                  label: Text('Upload QR'.tr),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _saving ? null : _save,
                child: _saving
                    ? const SizedBox.square(
                        dimension: 22,
                        child: CircularProgressIndicator(
                          color: AppColors.onBrand,
                          strokeWidth: 2.5,
                        ),
                      )
                    : Text('Save payment settings'.tr),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
