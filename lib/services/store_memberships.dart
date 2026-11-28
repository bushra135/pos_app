import 'package:cloud_firestore/cloud_firestore.dart';

/// A person's membership in one store: role, permissions and status, set by that
/// store's owner. A personal account can hold memberships in several stores.
class StoreMembership {
  const StoreMembership({
    required this.storeCode,
    required this.uid,
    this.storeName = '',
    this.email = '',
    this.fullName = '',
    this.status = 'active',
    this.canEditProducts = false,
    this.canAdjustStock = false,
  });

  factory StoreMembership.fromMap(Map<String, dynamic> data) => StoreMembership(
    storeCode: (data['storeCode'] ?? '').toString(),
    uid: (data['uid'] ?? '').toString(),
    storeName: (data['storeName'] ?? '').toString(),
    email: (data['email'] ?? '').toString(),
    fullName: (data['fullName'] ?? '').toString(),
    status: (data['status'] ?? '').toString(),
    canEditProducts: data['canEditProducts'] == true,
    canAdjustStock: data['canAdjustStock'] == true,
  );

  final String storeCode;
  final String uid;
  final String storeName;
  final String email;
  final String fullName;
  final String status;
  final bool canEditProducts;
  final bool canAdjustStock;

  bool get active => status == 'active';
}

/// An owner's invitation for one email address to join one store as a cashier.
class StoreInvitation {
  const StoreInvitation({
    required this.storeCode,
    required this.email,
    this.storeName = '',
    this.fullName = '',
    this.status = 'pending',
    this.canEditProducts = false,
    this.canAdjustStock = false,
    this.expiresAt,
  });

  factory StoreInvitation.fromMap(Map<String, dynamic> data) {
    final expires = data['expiresAt'];
    return StoreInvitation(
      storeCode: (data['storeCode'] ?? '').toString(),
      email: (data['email'] ?? '').toString(),
      storeName: (data['storeName'] ?? '').toString(),
      fullName: (data['fullName'] ?? '').toString(),
      status: (data['status'] ?? '').toString(),
      canEditProducts: data['canEditProducts'] == true,
      canAdjustStock: data['canAdjustStock'] == true,
      expiresAt: expires is Timestamp ? expires.toDate() : null,
    );
  }

  final String storeCode;
  final String email;
  final String storeName;
  final String fullName;
  final String status;
  final bool canEditProducts;
  final bool canAdjustStock;
  final DateTime? expiresAt;

  /// Pending, accepted, rejected, or expired (a pending invitation past its date).
  String displayStatus(DateTime now) =>
      status == 'pending' && expiresAt != null && !expiresAt!.isAfter(now) ? 'expired' : status;
}

/// Accounts, store memberships and invitations. The security rules enforce every step:
/// only a store's owner invites, removes or sets permissions; only the invited email can
/// accept; and a person enters a store only through an active membership.
class StoreMemberships {
  StoreMemberships(this.db);

  final FirebaseFirestore db;

  /// How long an invitation stays valid.
  static const invitationLifetime = Duration(days: 7);

  static String membershipId(String storeCode, String uid) => '${storeCode}_$uid';
  static String invitationId(String storeCode, String email) => '${storeCode}_$email';
  static String normalizeEmail(String email) => email.trim().toLowerCase();

  DocumentReference<Map<String, dynamic>> _membership(String storeCode, String uid) =>
      db.collection('memberships').doc(membershipId(storeCode, uid));

  // ---------------- Owner ----------------

  /// Owner: invites [email] to the store with the chosen permissions. Inviting the same
  /// email again refreshes the one invitation (no duplicates, no new account).
  Future<void> invite({
    required String storeCode,
    required String storeName,
    required String email,
    required String fullName,
    required String ownerUid,
    bool canEditProducts = false,
    bool canAdjustStock = false,
    DateTime? now,
  }) {
    final address = normalizeEmail(email);
    final expires = (now ?? DateTime.now()).add(invitationLifetime);
    return db.collection('invitations').doc(invitationId(storeCode, address)).set({
      'storeCode': storeCode,
      'storeName': storeName,
      'email': address,
      'fullName': fullName.trim(),
      'canEditProducts': canEditProducts,
      'canAdjustStock': canAdjustStock,
      'status': 'pending',
      'invitedBy': ownerUid,
      'createdAt': FieldValue.serverTimestamp(),
      'expiresAt': Timestamp.fromDate(expires),
    });
  }

  /// Owner: the store's invitations, newest first.
  Stream<List<StoreInvitation>> storeInvitations(String storeCode) => db
      .collection('invitations')
      .where('storeCode', isEqualTo: storeCode)
      .snapshots()
      .map((s) => [for (final d in s.docs) StoreInvitation.fromMap(d.data())]);

  /// Owner: the store's memberships (including people currently working elsewhere).
  Stream<List<StoreMembership>> storeMembers(String storeCode) => db
      .collection('memberships')
      .where('storeCode', isEqualTo: storeCode)
      .snapshots()
      .map((s) => [for (final d in s.docs) StoreMembership.fromMap(d.data())]);

  /// Owner: writes the person's membership in the owner's store (approval or permissions).
  Future<void> setMembership({
    required String storeCode,
    required String storeName,
    required String uid,
    required String email,
    required String fullName,
    required String status,
    required bool canEditProducts,
    required bool canAdjustStock,
  }) => _membership(storeCode, uid).set({
    'storeCode': storeCode,
    'storeName': storeName,
    'uid': uid,
    'email': normalizeEmail(email),
    'fullName': fullName,
    'role': 'cashier',
    'status': status,
    'canEditProducts': canEditProducts,
    'canAdjustStock': canAdjustStock,
    'updatedAt': FieldValue.serverTimestamp(),
  }, SetOptions(merge: true));

  /// Owner: removes the person from the store only. Their personal account stays; if
  /// they are currently working in this store, that access ends now.
  Future<void> remove({
    required String storeCode,
    required String storeName,
    required String uid,
    required String email,
    required String fullName,
    required bool activeHere,
  }) async {
    final batch = db.batch()
      ..set(_membership(storeCode, uid), {
        'storeCode': storeCode,
        'storeName': storeName,
        'uid': uid,
        'email': normalizeEmail(email),
        'fullName': fullName,
        'role': 'cashier',
        'status': 'removed',
        'canEditProducts': false,
        'canAdjustStock': false,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    if (activeHere) {
      batch.update(db.collection('users').doc(uid), {
        'isActive': false,
        'status': 'removed',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  // ---------------- The person ----------------

  /// Creates a store-less profile for a signed-in account that has none (for example
  /// one whose profile an older version deleted), so they can join a store again.
  Future<void> ensureProfile({
    required String uid,
    required String email,
    required String fullName,
  }) async {
    final ref = db.collection('users').doc(uid);
    if ((await ref.get()).exists) return;
    await ref.set({
      'uid': uid,
      'fullName': fullName,
      'email': normalizeEmail(email),
      'role': 'cashier',
      'storeCode': '',
      'isActive': false,
      'status': 'unassigned',
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  /// Invitations waiting for this email address.
  Stream<List<StoreInvitation>> myInvitations(String email) => db
      .collection('invitations')
      .where('email', isEqualTo: normalizeEmail(email))
      .snapshots()
      .map(
        (s) => [
          for (final d in s.docs)
            if ((d.data()['status'] ?? '') == 'pending') StoreInvitation.fromMap(d.data()),
        ],
      );

  /// The stores this person may work in now.
  Future<List<StoreMembership>> myActiveMemberships(String uid) async {
    final result = await db.collection('memberships').where('uid', isEqualTo: uid).get();
    return [
      for (final d in result.docs)
        if ((d.data()['status'] ?? '') == 'active') StoreMembership.fromMap(d.data()),
    ];
  }

  /// Accepts an invitation: an active membership exactly as offered, written together
  /// with the invitation's acceptance (the rules require both in one write).
  Future<void> accept({
    required StoreInvitation invitation,
    required String uid,
    required String email,
    required String fullName,
  }) async {
    final batch = db.batch()
      ..set(_membership(invitation.storeCode, uid), {
        'storeCode': invitation.storeCode,
        'storeName': invitation.storeName,
        'uid': uid,
        'email': normalizeEmail(email),
        'fullName': fullName,
        'role': 'cashier',
        'status': 'active',
        'canEditProducts': invitation.canEditProducts,
        'canAdjustStock': invitation.canAdjustStock,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      })
      ..update(
        db.collection('invitations').doc(invitationId(invitation.storeCode, invitation.email)),
        {'status': 'accepted', 'respondedAt': FieldValue.serverTimestamp()},
      );
    await batch.commit();
  }

  /// Declines an invitation.
  Future<void> decline(StoreInvitation invitation) => db
      .collection('invitations')
      .doc(invitationId(invitation.storeCode, invitation.email))
      .update({'status': 'rejected', 'respondedAt': FieldValue.serverTimestamp()});

  /// Opens a store this person is an active member of, with the owner's permissions.
  Future<void> enter(String uid, StoreMembership membership) =>
      db.collection('users').doc(uid).update({
        'storeCode': membership.storeCode,
        'isActive': true,
        'status': 'active',
        'canEditProducts': membership.canEditProducts,
        'canAdjustStock': membership.canAdjustStock,
        'updatedAt': FieldValue.serverTimestamp(),
      });

  /// Asks to join a store by its code; the owner approves it as before.
  Future<void> requestToJoin(String uid, String storeCode) =>
      db.collection('users').doc(uid).update({
        'storeCode': storeCode.trim().toUpperCase(),
        'isActive': false,
        'status': 'pending',
        'canEditProducts': false,
        'canAdjustStock': false,
        'updatedAt': FieldValue.serverTimestamp(),
      });
}
