import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pos_app/app/theme.dart';
import 'package:pos_app/screens/auth/store_access_screen.dart';
import 'package:pos_app/services/store_memberships.dart';

// Data-level checks of accounts, store memberships and invitations. The security rules
// for the same steps are tested against the emulator in test/security.
void main() {
  late FakeFirebaseFirestore db;
  late StoreMemberships service;
  const nora = 'nora';
  const email = 'nora@example.com';

  Future<Map<String, dynamic>?> profile() async => (await db.doc('users/$nora').get()).data();
  Future<Map<String, dynamic>?> membership(String store) async =>
      (await db.doc('memberships/${store}_$nora').get()).data();

  setUp(() async {
    db = FakeFirebaseFirestore();
    service = StoreMemberships(db);
    // Nora registered with Aisha's store A code and was approved.
    await db.doc('users/$nora').set({
      'uid': nora,
      'fullName': 'Nora',
      'email': email,
      'role': 'cashier',
      'storeCode': 'A',
      'isActive': true,
      'status': 'active',
    });
    await service.setMembership(
      storeCode: 'A',
      storeName: "Aisha's",
      uid: nora,
      email: email,
      fullName: 'Nora',
      status: 'active',
      canEditProducts: false,
      canAdjustStock: false,
    );
  });

  test('removal ends the store membership only; the account and profile stay', () async {
    await service.remove(
      storeCode: 'A',
      storeName: "Aisha's",
      uid: nora,
      email: email,
      fullName: 'Nora',
      activeHere: true,
    );
    expect((await membership('A'))!['status'], 'removed');
    final p = (await profile())!;
    expect(p['email'], email); // personal account intact
    expect(p['status'], 'removed');
    expect(p['isActive'], isFalse);
    expect(await service.myActiveMemberships(nora), isEmpty);
  });

  test('Fahad invites the same email; Nora accepts and works in store B, not A', () async {
    await service.remove(
      storeCode: 'A',
      storeName: "Aisha's",
      uid: nora,
      email: email,
      fullName: 'Nora',
      activeHere: true,
    );
    await service.invite(
      storeCode: 'B',
      storeName: "Fahad's",
      email: 'Nora@Example.com ', // normalized: one invitation per email
      fullName: 'Nora',
      ownerUid: 'fahad',
      canAdjustStock: true,
    );
    final invitations = await service.myInvitations(email).first;
    expect(invitations.single.storeCode, 'B');
    await service.accept(invitation: invitations.single, uid: nora, email: email, fullName: 'Nora');
    expect((await db.doc('invitations/B_$email').get()).data()!['status'], 'accepted');
    final stores = await service.myActiveMemberships(nora);
    expect(stores.map((s) => s.storeCode), ['B']);
    await service.enter(nora, stores.single);
    final p = (await profile())!;
    expect(p['storeCode'], 'B');
    expect(p['isActive'], isTrue);
    expect(p['canAdjustStock'], isTrue); // exactly what Fahad chose
    expect(p['canEditProducts'], isFalse);
  });

  test('inviting the same email twice keeps one invitation', () async {
    for (final edit in [false, true]) {
      await service.invite(
        storeCode: 'B',
        storeName: "Fahad's",
        email: email,
        fullName: 'Nora',
        ownerUid: 'fahad',
        canEditProducts: edit,
      );
    }
    final all = await db.collection('invitations').get();
    expect(all.docs, hasLength(1));
    expect(all.docs.single.data()['canEditProducts'], isTrue);
  });

  test(
    'one person in two stores with independent permissions; removing one keeps the other',
    () async {
      await service.setMembership(
        storeCode: 'B',
        storeName: "Fahad's",
        uid: nora,
        email: email,
        fullName: 'Nora',
        status: 'active',
        canEditProducts: true,
        canAdjustStock: false,
      );
      final stores = {for (final s in await service.myActiveMemberships(nora)) s.storeCode: s};
      expect(stores.keys, unorderedEquals(['A', 'B']));
      await service.enter(nora, stores['B']!);
      expect((await profile())!['canEditProducts'], isTrue);
      await service.enter(nora, stores['A']!);
      expect((await profile())!['canEditProducts'], isFalse);
      // Fahad removes her while she works in A: store A is unaffected.
      await service.remove(
        storeCode: 'B',
        storeName: "Fahad's",
        uid: nora,
        email: email,
        fullName: 'Nora',
        activeHere: false,
      );
      expect((await service.myActiveMemberships(nora)).map((s) => s.storeCode), ['A']);
      expect((await profile())!['storeCode'], 'A');
      expect((await profile())!['isActive'], isTrue);
    },
  );

  test('invitations for other emails are not listed, and expired ones read as expired', () async {
    await service.invite(
      storeCode: 'B',
      storeName: 'B',
      email: 'someone@example.com',
      fullName: 'X',
      ownerUid: 'fahad',
    );
    expect(await service.myInvitations(email).first, isEmpty);
    final old = DateTime(2026, 1, 1);
    await service.invite(
      storeCode: 'C',
      storeName: 'C',
      email: email,
      fullName: 'Nora',
      ownerUid: 'c',
      now: old,
    );
    final inv = (await service.myInvitations(email).first).single;
    expect(inv.displayStatus(old.add(const Duration(days: 8))), 'expired');
    expect(inv.displayStatus(old.add(const Duration(days: 1))), 'pending');
  });

  test(
    'a missing profile is recreated without a store; an existing one is never replaced',
    () async {
      await db.doc('users/$nora').delete(); // what the old version did on removal
      await service.ensureProfile(uid: nora, email: email, fullName: 'Nora');
      final p = (await profile())!;
      expect(p['storeCode'], '');
      expect(p['status'], 'unassigned');
      expect(p['isActive'], isFalse);
      expect(p['role'], 'cashier');
      await service.ensureProfile(uid: nora, email: 'other@example.com', fullName: 'Other');
      expect((await profile())!['email'], email);
    },
  );

  test('joining with a store code asks the owner; it grants nothing yet', () async {
    await service.requestToJoin(nora, ' b ');
    final p = (await profile())!;
    expect(p['storeCode'], 'B');
    expect(p['status'], 'pending');
    expect(p['isActive'], isFalse);
  });

  testWidgets('a signed-in account with no profile sees how to join, then accepts', (tester) async {
    var entered = false;
    await db.doc('users/$nora').delete();
    await service.invite(
      storeCode: 'B',
      storeName: "Fahad's store",
      email: email,
      fullName: 'Nora',
      ownerUid: 'fahad',
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: StoreAccessScreen(
          uid: nora,
          email: email,
          fullName: 'Nora',
          missingProfile: true,
          onStoreEntered: () => entered = true,
          firestore: db,
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    // Never a silent return to sign-in: it explains and lists the invitation.
    expect(find.text('You are not in a store yet'), findsOneWidget);
    expect(find.text("Fahad's store"), findsOneWidget);
    expect((await profile())!['status'], 'unassigned');

    await tester.tap(find.text('Accept'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    final p = (await profile())!;
    expect(p['storeCode'], 'B');
    expect(p['status'], 'active');
    expect((await membership('B'))!['status'], 'active');
    expect(entered, isTrue);
  });

  Future<void> openAccess(WidgetTester tester, {String pendingStore = ''}) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light,
        home: StoreAccessScreen(
          uid: nora,
          email: email,
          fullName: 'Nora',
          pendingStore: pendingStore,
          firestore: db,
        ),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
  }

  testWidgets('a join request waiting for approval is explained, not a dead end', (tester) async {
    await service.requestToJoin(nora, 'B');
    await openAccess(tester, pendingStore: 'B');
    expect(
      find.text("Your request to join B is waiting for the store owner's approval."),
      findsOneWidget,
    );
    // Her other store (A) is still listed so she can keep working there meanwhile.
    expect(find.text("Aisha's"), findsOneWidget);
    expect(find.text('Join with a store code'), findsOneWidget);
  });

  testWidgets(
    'entering the code of a store she already belongs to opens it (no duplicate request)',
    (tester) async {
      await service.requestToJoin(nora, 'B'); // she is waiting on store B
      await openAccess(tester, pendingStore: 'B');
      await tester.enterText(find.byType(TextField), 'a');
      await tester.tap(find.text('Send join request'));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      final p = (await profile())!;
      expect(p['storeCode'], 'A');
      expect(p['status'], 'active'); // entered through her membership, not a new request
      expect(
        (await db.collection('memberships').where('uid', isEqualTo: nora).get()).docs,
        hasLength(1),
      );
    },
  );
}
