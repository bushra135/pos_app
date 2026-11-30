import 'dart:async';
import 'package:pos_app/widgets/app_snack_bar.dart';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../app/app_colors.dart';
import '../../app/app_spacing.dart';
import '../../app/app_typography.dart';
import '../../widgets/motion.dart';
import '../../utils/cart_manager.dart';
import '../auth/store_access_screen.dart';
import '../../app/app_language.dart';
import '../../widgets/adaptive_layout.dart';
import '../../services/profile_edits.dart';
import '../../utils/profile_photo_data.dart';
import 'settings_screen.dart';

/// The signed-in person: photo, name, role and account details, with links to
/// Settings (store, sync, language) and sign-out.
class ProfileScreen extends StatefulWidget {
  const ProfileScreen({
    super.key,
    this.onSwitchMode,
    this.cashierMode = false,
    this.active = true,
    this.firestore,
    this.currentUserId,
  });

  final VoidCallback? onSwitchMode;
  final bool cashierMode;
  final bool active;
  final FirebaseFirestore? firestore;
  final String? Function()? currentUserId;

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  FirebaseFirestore get _firestore => widget.firestore ?? FirebaseFirestore.instance;
  String? get _userId {
    try {
      return widget.currentUserId != null
          ? widget.currentUserId!()
          : FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  String? _loadedUid;
  int _loadGeneration = 0;
  bool _checkingEmail = false;
  String name = '';
  String phone = '';
  String email = '';
  String role = '';
  String storeName = '';
  String storeCode = '';
  String photo = '';
  bool _photoSaving = false;
  Map<String, dynamic> storeData = const {};

  bool isLoading = true;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();
    _loadUserData();
  }

  @override
  void didUpdateWidget(covariant ProfileScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.firestore != widget.firestore) _loadedUid = null;
    if (_userId != _loadedUid ||
        oldWidget.firestore != widget.firestore ||
        (!oldWidget.active && widget.active)) {
      _loadUserData();
    }
  }

  bool get isOwner => role.toLowerCase() == 'owner';

  /// Paint account/store data without waiting for Auth reload. Re-entering this
  /// retained tab refreshes it in place; a different account never reuses the data.
  Future<void> _loadUserData() async {
    final uid = _userId;
    final generation = ++_loadGeneration;
    bool current() => mounted && generation == _loadGeneration && uid == _userId;
    if (_loadedUid != uid) {
      isLoading = true;
      name = phone = email = role = storeName = storeCode = photo = '';
      storeData = const {};
    }
    _loadedUid = uid;
    try {
      if (uid == null) {
        if (current()) setState(() => isLoading = false);
        return;
      }
      final userDoc = await _firestore.collection('users').doc(uid).get();
      if (!current()) return;
      if (!userDoc.exists) {
        setState(() => isLoading = false);
        return;
      }
      final userData = userDoc.data()!;
      final code = (userData['storeCode'] ?? '').toString();
      final store = code.isEmpty
          ? <String, dynamic>{}
          : (await _firestore.collection('stores').doc(code).get()).data() ?? <String, dynamic>{};
      if (!current()) return;
      setState(() {
        name = (userData['fullName'] ?? '').toString();
        email = (userData['email'] ?? '').toString();
        phone = (userData['phone'] ?? '').toString();
        photo = (userData['photo'] ?? '').toString();
        role = (userData['role'] ?? '').toString();
        storeName = (store['storeName'] ?? userData['storeName'] ?? '').toString();
        storeCode = code;
        storeData = store;
        isLoading = false;
      });
      if (widget.currentUserId == null) unawaited(_syncConfirmedEmail(uid, email));
    } catch (e) {
      if (current()) setState(() => isLoading = false);
    }
  }

  /// Email-link confirmation remains supported, but it is not on the render path.
  Future<void> _syncConfirmedEmail(String uid, String profileEmail) async {
    if (_checkingEmail) return;
    _checkingEmail = true;
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user?.uid != uid) return;
      await user!.reload();
      final fresh = FirebaseAuth.instance.currentUser;
      if (fresh?.uid != uid || _userId != uid) return;
      if ((fresh?.email ?? '').toLowerCase() == profileEmail.toLowerCase()) return;
      await fresh!.getIdToken(true);
      if (_userId != uid) return;
      final changed = await ProfileEdits.syncEmail(
        _firestore,
        uid: uid,
        profileEmail: profileEmail,
        authEmail: fresh.email,
      );
      if (changed && mounted && _userId == uid) setState(() => email = fresh.email!.toLowerCase());
    } catch (e) {
      debugPrint('Email sync skipped: $e');
    } finally {
      _checkingEmail = false;
    }
  }

  /// Lets the user add, replace or remove their own profile photo.
  Future<void> _changePhoto() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null || _photoSaving) return;
    final hasPhoto = ProfilePhotoData.decode(photo) != null;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(
                'Profile photo'.tr,
                style: const TextStyle(
                  fontSize: AppTypography.section,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined, color: AppColors.primaryDark),
              title: Text('Choose from gallery'.tr),
              onTap: () => Navigator.pop(sheetContext, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined, color: AppColors.primaryDark),
              title: Text('Take a photo'.tr),
              onTap: () => Navigator.pop(sheetContext, 'camera'),
            ),
            if (hasPhoto)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                title: Text('Remove photo'.tr, style: const TextStyle(color: AppColors.danger)),
                onTap: () => Navigator.pop(sheetContext, 'remove'),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (action == null || !mounted) return;

    String? next;
    if (action != 'remove') {
      final XFile? picked;
      try {
        picked = await ImagePicker().pickImage(
          source: action == 'camera' ? ImageSource.camera : ImageSource.gallery,
          preferredCameraDevice: CameraDevice.front,
        );
      } catch (e) {
        debugPrint('Photo pick failed: $e');
        _photoMessage('Could not open the camera or gallery.');
        return;
      }
      if (picked == null || !mounted) return;
      setState(() => _photoSaving = true);
      try {
        next = await ProfilePhotoData.prepare(await picked.readAsBytes());
      } catch (e) {
        debugPrint('Photo resize failed: $e');
        if (mounted) setState(() => _photoSaving = false);
        _photoMessage('Could not use this image. Choose another one.');
        return;
      }
    }

    if (mounted) setState(() => _photoSaving = true);
    try {
      await ProfileEdits.savePhoto(_firestore, uid: user.uid, photo: next);
      if (!mounted) return;
      setState(() {
        photo = next ?? '';
        _photoSaving = false;
      });
      _photoMessage(
        next == null ? 'Profile photo removed' : 'Profile photo updated',
        success: true,
      );
    } catch (e) {
      debugPrint('Photo save failed: $e');
      if (mounted) setState(() => _photoSaving = false);
      _photoMessage('Could not update the photo. Try again.');
    }
  }

  void _photoMessage(String message, {bool success = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      appSnackBar(
        backgroundColor: success ? AppColors.success : AppColors.danger,
        content: Text(message.tr),
      ),
    );
  }

  /// Saves the cart on the device, then signs out.
  Future<void> _logout() async {
    if (_loggingOut) return;
    setState(() => _loggingOut = true);
    try {
      await CartManager.flush();
      await FirebaseAuth.instance.signOut();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          appSnackBar(
            backgroundColor: AppColors.danger,
            content: Text(
              'Your cart could not be saved. Check device storage and try signing out again.'.tr,
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _loggingOut = false);
    }
  }

  /// Edit your name (everyone), the store name (owner), or get a password reset link.
  Future<void> _openEditor() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final nameController = TextEditingController(text: name);
    final storeController = TextEditingController(text: storeName);
    final emailController = TextEditingController(text: email);
    final phoneController = TextEditingController(text: phone);
    final passwordController = TextEditingController();
    String? emailSentTo;
    final formKey = GlobalKey<FormState>();
    var saving = false;
    String? error;

    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: AppColors.surface,
      builder: (sheetContext) => StatefulBuilder(
        builder: (sheetContext, setSheet) {
          Future<void> save() async {
            if (!formKey.currentState!.validate()) return;
            setSheet(() {
              saving = true;
              error = null;
            });
            final newEmail = emailController.text.trim().toLowerCase();
            final emailChanged = newEmail != email.trim().toLowerCase();
            try {
              if (emailChanged) {
                // Firebase asks for the password again, then emails a confirmation link
                // to the new address; the email changes only once that link is opened.
                await user.reauthenticateWithCredential(
                  EmailAuthProvider.credential(
                    email: user.email ?? email,
                    password: passwordController.text,
                  ),
                );
                await user.verifyBeforeUpdateEmail(
                  newEmail,
                  ActionCodeSettings(
                    url: 'https://shoppad-f3d43.firebaseapp.com',
                    handleCodeInApp: false,
                  ),
                );
                emailSentTo = newEmail;
              }
              await ProfileEdits.save(
                _firestore,
                uid: user.uid,
                storeCode: storeCode,
                isOwner: isOwner,
                oldName: name,
                newName: nameController.text,
                oldStoreName: storeName,
                newStoreName: storeController.text,
                oldPhone: phone,
                newPhone: phoneController.text,
              ).timeout(const Duration(seconds: 15));
              if (sheetContext.mounted) Navigator.pop(sheetContext, true);
            } on FirebaseAuthException catch (e) {
              debugPrint('Email change failed: ${e.code}');
              setSheet(() {
                saving = false;
                error = switch (e.code) {
                  'wrong-password' || 'invalid-credential' => 'Your current password is incorrect.',
                  'email-already-in-use' => 'This email is already in use',
                  'invalid-email' => 'Enter a valid email address.',
                  'too-many-requests' => 'Too many attempts. Please try again later.',
                  _ => 'Could not change your email. Try again later.',
                };
              });
            } catch (e) {
              debugPrint('Profile save failed: $e');
              setSheet(() {
                saving = false;
                error = 'Could not save your changes. Check your connection and try again.';
              });
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.page,
              0,
              AppSpacing.page,
              MediaQuery.viewInsetsOf(sheetContext).bottom + 24,
            ),
            child: Form(
              key: formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Edit profile'.tr,
                    style: const TextStyle(
                      fontSize: AppTypography.section,
                      fontWeight: FontWeight.w800,
                      color: AppColors.text,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: nameController,
                    enabled: !saving,
                    textInputAction: isOwner ? TextInputAction.next : TextInputAction.done,
                    maxLength: ProfileEdits.maxLength,
                    decoration: InputDecoration(
                      labelText: 'Full name'.tr,
                      prefixIcon: const Icon(Icons.person_outline_rounded),
                    ),
                    validator: (value) => ProfileEdits.checkName(value ?? '')?.tr,
                    onFieldSubmitted: isOwner ? null : (_) => save(),
                  ),
                  if (isOwner) ...[
                    const SizedBox(height: 8),
                    TextFormField(
                      controller: storeController,
                      enabled: !saving,
                      textInputAction: TextInputAction.done,
                      maxLength: ProfileEdits.maxLength,
                      decoration: InputDecoration(
                        labelText: 'Store name'.tr,
                        helperText: 'Shown to your cashiers and on new receipts'.tr,
                        prefixIcon: const Icon(Icons.storefront_outlined),
                      ),
                      validator: (value) => ProfileEdits.checkStoreName(value ?? '')?.tr,
                      onFieldSubmitted: (_) => save(),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: phoneController,
                    enabled: !saving,
                    keyboardType: TextInputType.phone,
                    maxLength: 20,
                    decoration: InputDecoration(
                      labelText: 'Phone number (optional)'.tr,
                      prefixIcon: const Icon(Icons.phone_outlined),
                    ),
                    validator: (value) => ProfileEdits.checkPhone(value ?? '')?.tr,
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    controller: emailController,
                    enabled: !saving,
                    keyboardType: TextInputType.emailAddress,
                    autocorrect: false,
                    decoration: InputDecoration(
                      labelText: 'Email'.tr,
                      helperText: 'A new email changes after you open the link we send to it'.tr,
                      helperMaxLines: 2,
                      prefixIcon: const Icon(Icons.email_outlined),
                    ),
                    validator: (value) => ProfileEdits.checkEmail(value ?? '')?.tr,
                    onChanged: (_) => setSheet(() {}),
                  ),
                  if (emailController.text.trim().toLowerCase() != email.trim().toLowerCase()) ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: passwordController,
                      enabled: !saving,
                      obscureText: true,
                      decoration: InputDecoration(
                        labelText: 'Current password'.tr,
                        helperText: 'Needed to change your email'.tr,
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                      ),
                      validator: (value) =>
                          (value ?? '').isEmpty ? 'Enter your current password'.tr : null,
                    ),
                  ],
                  const SizedBox(height: 8),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.lock_reset_rounded, color: AppColors.primaryDark),
                    title: Text('Change password'.tr),
                    subtitle: Text('We will email you a link to set a new one'.tr),
                    onTap: saving ? null : () => _sendPasswordReset(sheetContext),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(error!.tr, style: const TextStyle(color: AppColors.danger)),
                  ],
                  const SizedBox(height: 16),
                  FilledButton(
                    onPressed: saving ? null : save,
                    child: Text(saving ? 'Saving...'.tr : 'Save'.tr),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    nameController.dispose();
    storeController.dispose();
    emailController.dispose();
    phoneController.dispose();
    passwordController.dispose();
    if (saved == true) {
      await _loadUserData();
      if (mounted) {
        final sentTo = emailSentTo;
        ScaffoldMessenger.of(context).showSnackBar(
          appSnackBar(
            backgroundColor: AppColors.success,
            duration: Duration(seconds: sentTo == null ? 4 : 8),
            content: Text(
              sentTo == null
                  ? 'Profile updated'.tr
                  : 'Profile updated. Open the link we sent to {email} to finish changing your email, then sign in with it.'
                        .trArgs({'email': sentTo}),
            ),
          ),
        );
      }
    }
  }

  /// Emails a password reset link to the signed-in address.
  Future<void> _sendPasswordReset(BuildContext sheetContext) async {
    final address = FirebaseAuth.instance.currentUser?.email ?? email;
    if (address.isEmpty) return;
    var message = 'Password reset link sent to {email}';
    var sent = true;
    try {
      await FirebaseAuth.instance.sendPasswordResetEmail(
        email: address,
        actionCodeSettings: ActionCodeSettings(
          url: 'https://shoppad-f3d43.firebaseapp.com',
          handleCodeInApp: false,
        ),
      );
    } catch (e) {
      // Only the error code: the full error may carry the address.
      debugPrint('Reset email failed: ${e is FirebaseAuthException ? e.code : e.runtimeType}');
      sent = false;
      message = 'Could not send the link. Try again later.';
    }
    if (!sheetContext.mounted) return;
    ScaffoldMessenger.of(sheetContext).showSnackBar(
      appSnackBar(
        backgroundColor: sent ? AppColors.success : AppColors.danger,
        content: Text(message.trArgs({'email': address})),
      ),
    );
  }

  /// Store, sync and language settings on their own page; the profile refreshes on return.
  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(
          isOwner: isOwner,
          storeCode: storeCode,
          store: storeData,
          firestore: widget.firestore,
        ),
      ),
    );
    if (mounted) await _loadUserData();
  }

  @override
  Widget build(BuildContext context) {
    if (isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.background,
        body: SafeArea(child: HomeSkeleton(tiles: 2)),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: ContentWidth(
          maxWidth: 720,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(AppSpacing.page, 0, AppSpacing.page, 24),
            child: FadeSlideIn(
              child: Column(
                children: [
                  Padding(
                    padding: EdgeInsets.fromLTRB(0, 24, 0, 16),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        'Profile'.tr,
                        style: TextStyle(
                          fontSize: AppTypography.display,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: AppColors.heroGradient,
                      borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
                    ),
                    child: Row(
                      children: [
                        ProfileAvatar(
                          name: name,
                          photo: photo,
                          saving: _photoSaving,
                          onTap: _changePhoto,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                name.isEmpty ? 'User'.tr : name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontSize: AppTypography.section,
                                  fontWeight: FontWeight.w800,
                                  color: AppColors.onHero,
                                ),
                              ),
                              Text(
                                isOwner
                                    ? 'Owner'.tr
                                    : role.toLowerCase() == 'cashier'
                                    ? 'Cashier'.tr
                                    : 'User'.tr,
                                style: const TextStyle(
                                  fontSize: AppTypography.body,
                                  color: AppColors.onHeroMuted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: _openEditor,
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: Text('Edit'.tr),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Transform.translate(
                    offset: Offset.zero,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(18),
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
                        border: Border.all(color: AppColors.border),
                      ),
                      child: Column(
                        children: [
                          _InfoRow(
                            icon: Icons.storefront_outlined,
                            iconBg: AppColors.soft,
                            iconColor: AppColors.primaryDark,
                            title: 'Store name'.tr,
                            value: storeName.isEmpty ? 'No store'.tr : storeName,
                          ),
                          const SizedBox(height: 16),
                          _InfoRow(
                            icon: Icons.tag_outlined,
                            iconBg: AppColors.warningSoft,
                            iconColor: AppColors.warning,
                            title: 'Store code'.tr,
                            value: storeCode.isEmpty ? '-' : storeCode,
                          ),
                          const SizedBox(height: 16),
                          _InfoRow(
                            icon: Icons.email_outlined,
                            iconBg: AppColors.accentSoft,
                            iconColor: AppColors.primaryDark,
                            title: 'Email'.tr,
                            value: email.isEmpty ? '-' : email,
                          ),
                          if (phone.isNotEmpty) ...[
                            const SizedBox(height: 16),
                            _InfoRow(
                              icon: Icons.phone_outlined,
                              iconBg: AppColors.successSoft,
                              iconColor: AppColors.success,
                              title: 'Phone'.tr,
                              value: phone,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (isOwner && widget.onSwitchMode != null) ...[
                    Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        leading: Icon(
                          widget.cashierMode ? Icons.manage_accounts_outlined : Icons.point_of_sale,
                          color: AppColors.primaryDark,
                        ),
                        title: Text(
                          (widget.cashierMode ? 'Switch to owner' : 'Switch to cashier').tr,
                        ),
                        subtitle: Text(
                          (widget.cashierMode
                                  ? 'Return to store management'
                                  : 'Scan products and complete sales')
                              .tr,
                        ),
                        trailing: const Icon(Icons.swap_horiz),
                        onTap: widget.onSwitchMode,
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  if (!isOwner && _userId != null) ...[
                    Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        leading: const Icon(Icons.storefront_outlined),
                        title: Text('Your stores'.tr),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (routeContext) => StoreAccessScreen(
                              uid: _userId!,
                              email: email,
                              fullName: name,
                              hasCurrentStore: true,
                              firestore: _firestore,
                              onStoreEntered: () => Navigator.of(routeContext).pop(),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  Card(
                    margin: EdgeInsets.zero,
                    child: ListTile(
                      leading: const Icon(Icons.settings_outlined, color: AppColors.primaryDark),
                      title: Text('Settings'.tr),
                      subtitle: Text(
                        (isOwner && storeCode.isNotEmpty
                                ? 'Payments, VAT, sync, backup and language'
                                : 'Sync and language')
                            .tr,
                      ),
                      trailing: const Icon(Icons.chevron_right),
                      onTap: _openSettings,
                    ),
                  ),
                  const SizedBox(height: 24),
                  GestureDetector(
                    onTap: _loggingOut ? null : _logout,
                    child: Container(
                      width: double.infinity,
                      height: 58,
                      decoration: BoxDecoration(
                        color: AppColors.surface,
                        borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
                        border: Border.all(color: AppColors.danger, width: 1.6),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Icon(Icons.logout, color: AppColors.danger),
                          const SizedBox(width: 10),
                          Text(
                            _loggingOut ? 'Signing out...'.tr : 'Logout'.tr,
                            style: const TextStyle(
                              color: AppColors.danger,
                              fontWeight: FontWeight.w700,
                              fontSize: AppTypography.button,
                            ),
                          ),
                        ],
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

/// Icon, label and value row in the account details card.
class _InfoRow extends StatelessWidget {
  final IconData icon;
  final Color iconBg;
  final Color iconColor;
  final String title;
  final String value;

  const _InfoRow({
    required this.icon,
    required this.iconBg,
    required this.iconColor,
    required this.title,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 52,
          height: 52,
          decoration: BoxDecoration(
            color: iconBg,
            borderRadius: BorderRadius.circular(AppSpacing.controlRadius),
          ),
          child: Icon(icon, color: iconColor, size: 26),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: const TextStyle(fontSize: AppTypography.caption, color: AppColors.muted),
              ),
              const SizedBox(height: 4),
              Text(
                value,
                style: const TextStyle(
                  fontSize: AppTypography.body,
                  color: AppColors.text,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The profile picture: the user's photo, or the first letter of their name.
/// A small camera badge shows that it can be changed; tapping opens the choices.
class ProfileAvatar extends StatefulWidget {
  const ProfileAvatar({
    super.key,
    required this.name,
    required this.photo,
    required this.onTap,
    this.saving = false,
    this.radius = 30,
  });

  final String name;
  final String photo;
  final VoidCallback onTap;
  final bool saving;
  final double radius;

  @override
  State<ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<ProfileAvatar> {
  Uint8List? _bytes;
  String get name => widget.name;
  String get photo => widget.photo;
  double get radius => widget.radius;
  bool get saving => widget.saving;
  VoidCallback get onTap => widget.onTap;

  @override
  void initState() {
    super.initState();
    _bytes = ProfilePhotoData.decode(photo);
  }

  @override
  void didUpdateWidget(covariant ProfileAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photo != photo) _bytes = ProfilePhotoData.decode(photo);
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    final initial = name.trim().isEmpty ? 'U' : name.trim()[0].toUpperCase();
    final reduced = Motion.reduced(context);
    final face = bytes == null
        ? Container(
            key: const ValueKey('initial'),
            color: AppColors.primaryDark,
            alignment: Alignment.center,
            child: Text(
              initial,
              style: const TextStyle(
                color: AppColors.onBrand,
                fontSize: AppTypography.metric,
                fontWeight: FontWeight.w800,
              ),
            ),
          )
        : Image.memory(
            bytes,
            key: ValueKey(photo.length ^ photo.hashCode),
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => Container(color: AppColors.primaryDark),
          );
    return Semantics(
      button: true,
      label: (bytes == null ? 'Add a profile photo' : 'Change profile photo').tr,
      child: PressableScale(
        enabled: !saving,
        child: GestureDetector(
          onTap: saving ? null : onTap,
          child: SizedBox.square(
            dimension: radius * 2 + 6,
            child: Stack(
              children: [
                Positioned.fill(
                  left: 3,
                  top: 3,
                  right: 3,
                  bottom: 3,
                  child: Container(
                    padding: const EdgeInsets.all(2),
                    decoration: const BoxDecoration(
                      color: AppColors.surface,
                      shape: BoxShape.circle,
                    ),
                    child: ClipOval(
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          AnimatedSwitcher(
                            duration: reduced ? Duration.zero : Motion.fast,
                            child: face,
                          ),
                          if (saving)
                            const ColoredBox(
                              color: Color(0x66142C4E),
                              child: Center(
                                child: SizedBox.square(
                                  dimension: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                    color: AppColors.onBrand,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
                PositionedDirectional(
                  end: 0,
                  bottom: 0,
                  child: ExcludeSemantics(
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: AppColors.primary,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.surface, width: 2),
                      ),
                      child: Icon(
                        bytes == null ? Icons.add_a_photo_outlined : Icons.photo_camera_outlined,
                        size: 13,
                        color: AppColors.onBrand,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
