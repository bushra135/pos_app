import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../app/app_colors.dart';
import '../../app/app_language.dart';
import '../../app/app_spacing.dart';
import '../../app/app_typography.dart';
import '../../services/store_memberships.dart';
import '../../widgets/app_snack_bar.dart';

/// Shown to a signed-in person who is not working in any store right now: a new
/// account without a store, someone removed from their store, or an account whose
/// profile is missing. It lists their invitations and stores, lets them join with a
/// store code, and always explains what to do; it never sends them back to sign-in
/// without a word.
class StoreAccessScreen extends StatefulWidget {
  const StoreAccessScreen({
    super.key,
    required this.uid,
    required this.email,
    required this.fullName,
    this.removed = false,
    this.missingProfile = false,
    this.pendingStore = '',
    this.firestore,
    this.onStoreEntered,
    this.hasCurrentStore = false,
  });

  final String uid;
  final String email;
  final String fullName;
  final bool removed;
  final bool missingProfile;

  /// Store code of a join request waiting for the owner's approval; empty when none.
  final String pendingStore;
  final FirebaseFirestore? firestore;
  final VoidCallback? onStoreEntered;
  final bool hasCurrentStore;

  @override
  State<StoreAccessScreen> createState() => _StoreAccessScreenState();
}

class _StoreAccessScreenState extends State<StoreAccessScreen> {
  late final StoreMemberships _service = StoreMemberships(
    widget.firestore ?? FirebaseFirestore.instance,
  );
  late Future<List<StoreMembership>> _stores;
  final _code = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _stores = _load();
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<List<StoreMembership>> _load() async {
    // An account whose profile is gone gets a store-less one, so it can join again.
    if (widget.missingProfile) {
      await _service.ensureProfile(uid: widget.uid, email: widget.email, fullName: widget.fullName);
    }
    return _service.myActiveMemberships(widget.uid);
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (e) {
      debugPrint('Store access action failed: $e');
      if (mounted) setState(() => _error = failure.tr);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _accept(StoreInvitation invitation) => _run(() async {
    await _service.accept(
      invitation: invitation,
      uid: widget.uid,
      email: widget.email,
      fullName: widget.fullName,
    );
    // Open the store right away with the permissions the owner chose.
    await _service.enter(
      widget.uid,
      StoreMembership(
        storeCode: invitation.storeCode,
        uid: widget.uid,
        storeName: invitation.storeName,
        canEditProducts: invitation.canEditProducts,
        canAdjustStock: invitation.canAdjustStock,
      ),
    );
    widget.onStoreEntered?.call();
  }, 'Could not accept the invitation. It may have expired; ask the owner to invite you again.');

  Future<void> _decline(StoreInvitation invitation) =>
      _run(() => _service.decline(invitation), 'Could not decline the invitation. Try again.');

  Future<void> _enter(StoreMembership store) => _run(() async {
    await _service.enter(widget.uid, store);
    widget.onStoreEntered?.call();
  }, 'Could not open this store. Try again.');

  Future<void> _join() async {
    final code = _code.text.trim().toUpperCase();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the store code from your store owner.'.tr);
      return;
    }
    await _run(() async {
      // Already a member there: open it instead of asking again (no duplicate request).
      final member = (await _service.myActiveMemberships(
        widget.uid,
      )).where((m) => m.storeCode == code).firstOrNull;
      if (member != null) {
        await _service.enter(widget.uid, member);
        widget.onStoreEntered?.call();
        return;
      }
      await _service.requestToJoin(widget.uid, code);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          appSnackBar(
            backgroundColor: AppColors.success,
            content: Text('Request sent. The store owner needs to approve it.'.tr),
          ),
        );
      }
    }, 'That store code was not found. Check it with your store owner.');
  }

  @override
  Widget build(BuildContext context) {
    const muted = TextStyle(color: AppColors.muted);
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: Text('Your stores'.tr),
        actions: [
          TextButton(onPressed: () => FirebaseAuth.instance.signOut(), child: Text('Sign out'.tr)),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.page),
              children: [
                Text(
                  (widget.removed
                          ? 'You are no longer in your previous store'
                          : widget.hasCurrentStore
                          ? 'Your stores'
                          : 'You are not in a store yet')
                      .tr,
                  style: const TextStyle(
                    fontSize: AppTypography.section,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Your account is ready. Join a store by accepting an owner\'s invitation, or enter a store code.'
                      .tr,
                  style: muted,
                ),
                if (widget.pendingStore.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.warningSoft,
                      borderRadius: BorderRadius.circular(AppSpacing.smallRadius),
                    ),
                    child: Text(
                      "Your request to join {code} is waiting for the store owner's approval."
                          .trArgs({'code': widget.pendingStore}),
                    ),
                  ),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: const TextStyle(color: AppColors.danger)),
                ],
                const SizedBox(height: 18),
                _title('Invitations'),
                StreamBuilder<List<StoreInvitation>>(
                  stream: _service.myInvitations(widget.email),
                  builder: (context, snapshot) {
                    if (snapshot.hasError) {
                      return Text('Could not load invitations. Check your connection.'.tr);
                    }
                    final now = DateTime.now();
                    final open = [
                      for (final i in snapshot.data ?? const <StoreInvitation>[])
                        if (i.displayStatus(now) == 'pending') i,
                    ];
                    if (!snapshot.hasData) return const LinearProgressIndicator();
                    if (open.isEmpty) return Text('No invitations right now.'.tr, style: muted);
                    return Column(
                      children: [
                        for (final i in open)
                          _card(
                            title: i.storeName.isEmpty ? i.storeCode : i.storeName,
                            subtitle: 'Cashier'.tr,
                            actions: [
                              TextButton(
                                onPressed: _busy ? null : () => _decline(i),
                                child: Text('Decline'.tr),
                              ),
                              FilledButton(
                                onPressed: _busy ? null : () => _accept(i),
                                child: Text('Accept'.tr),
                              ),
                            ],
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 18),
                FutureBuilder<List<StoreMembership>>(
                  future: _stores,
                  builder: (context, snapshot) {
                    final stores = snapshot.data ?? const <StoreMembership>[];
                    if (stores.isEmpty) return const SizedBox.shrink();
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _title('Stores you can work in'),
                        for (final s in stores)
                          _card(
                            title: s.storeName.isEmpty ? s.storeCode : s.storeName,
                            subtitle: 'Cashier'.tr,
                            actions: [
                              FilledButton(
                                onPressed: _busy ? null : () => _enter(s),
                                child: Text('Open'.tr),
                              ),
                            ],
                          ),
                        const SizedBox(height: 18),
                      ],
                    );
                  },
                ),
                _title('Join with a store code'),
                TextField(
                  controller: _code,
                  enabled: !_busy,
                  textCapitalization: TextCapitalization.characters,
                  decoration: InputDecoration(labelText: 'Store code'.tr),
                ),
                const SizedBox(height: 10),
                OutlinedButton(
                  onPressed: _busy ? null : _join,
                  child: Text('Send join request'.tr),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _title(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(text.tr, style: const TextStyle(fontWeight: FontWeight.w800)),
  );

  Widget _card({required String title, required String subtitle, required List<Widget> actions}) =>
      Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(AppSpacing.cardRadius),
          border: Border.all(color: AppColors.border),
        ),
        child: Row(
          children: [
            const Icon(Icons.storefront_outlined, color: AppColors.primaryDark),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                  Text(subtitle, style: const TextStyle(color: AppColors.muted)),
                ],
              ),
            ),
            ...actions.expand((w) => [const SizedBox(width: 8), w]),
          ],
        ),
      );
}

/// For a cashier with active memberships in more than one store: choose where to
/// work this session. With one store (or after choosing) the cashier home opens.
class StorePickerGate extends StatefulWidget {
  const StorePickerGate({
    super.key,
    required this.uid,
    required this.currentStore,
    required this.child,
    this.firestore,
  });

  final String uid;
  final String currentStore;
  final Widget child;
  final FirebaseFirestore? firestore;

  /// People who already chose a store since the app started.
  static final _chosen = <String>{};

  @override
  State<StorePickerGate> createState() => _StorePickerGateState();
}

class _StorePickerGateState extends State<StorePickerGate> {
  late final StoreMemberships _service = StoreMemberships(
    widget.firestore ?? FirebaseFirestore.instance,
  );
  late final Future<List<StoreMembership>> _stores = StorePickerGate._chosen.contains(widget.uid)
      ? Future.value(const [])
      : _service.myActiveMemberships(widget.uid).catchError((Object _) => <StoreMembership>[]);

  /// Set once a store is chosen, so the picker gives way to the cashier home.
  bool _done = false;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<StoreMembership>>(
      future: _stores,
      builder: (context, snapshot) {
        final stores = snapshot.data ?? const <StoreMembership>[];
        if (_done || snapshot.connectionState != ConnectionState.done || stores.length < 2) {
          return _done || snapshot.connectionState == ConnectionState.done
              ? widget.child
              : const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        return Scaffold(
          backgroundColor: AppColors.background,
          appBar: AppBar(title: Text('Choose a store'.tr)),
          body: ListView(
            padding: const EdgeInsets.all(AppSpacing.page),
            children: [
              for (final s in stores)
                Card(
                  child: ListTile(
                    leading: const Icon(Icons.storefront_outlined),
                    title: Text(s.storeName.isEmpty ? s.storeCode : s.storeName),
                    subtitle: Text(
                      s.storeCode == widget.currentStore ? 'Current store'.tr : 'Cashier'.tr,
                    ),
                    onTap: () async {
                      StorePickerGate._chosen.add(widget.uid);
                      try {
                        if (s.storeCode != widget.currentStore) {
                          await _service.enter(widget.uid, s);
                        }
                        if (mounted) setState(() => _done = true);
                      } catch (e) {
                        StorePickerGate._chosen.remove(widget.uid);
                        if (context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            appSnackBar(
                              backgroundColor: AppColors.danger,
                              content: Text('Could not open this store. Try again.'.tr),
                            ),
                          );
                        }
                      }
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
