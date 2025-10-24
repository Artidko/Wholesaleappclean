// lib/services/auth_service.dart
import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';

/// บทบาทผู้ใช้
enum UserRole { user, admin }

/// โมเดลผู้ใช้ที่ล็อกอินอยู่
class AuthUser {
  final String id;
  final String email;
  final String name;
  final String phone;
  final UserRole role;

  const AuthUser({
    required this.id,
    required this.email,
    required this.name,
    required this.phone,
    required this.role,
  });

  AuthUser copyWith({
    String? email,
    String? name,
    String? phone,
    UserRole? role,
  }) {
    return AuthUser(
      id: id,
      email: email ?? this.email,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      role: role ?? this.role,
    );
  }

  factory AuthUser.fromFirebase(
    User u, {
    UserRole role = UserRole.user,
    String phone = '',
  }) {
    return AuthUser(
      id: u.uid,
      email: u.email ?? '',
      name: u.displayName ?? (u.email?.split('@').first ?? 'ผู้ใช้'),
      phone: phone.isNotEmpty ? phone : (u.phoneNumber ?? ''),
      role: role,
    );
  }
}

/// บริการยืนยันตัวตน (Firebase) แบบ Singleton
class AuthService {
  AuthService._();
  static final AuthService instance = AuthService._();

  final FirebaseAuth _fa = FirebaseAuth.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  AuthUser? _currentUser;
  AuthUser? get currentUser => _currentUser;
  bool get isSignedIn => _fa.currentUser != null;
  bool get isEmailVerified => _fa.currentUser?.emailVerified == true;

  /// stream สถานะการล็อกอิน (emit AuthUser ที่ resolve role/phone แล้ว)
  Stream<AuthUser?> get onAuthStateChanged async* {
    await for (final u in _fa.authStateChanges()) {
      if (u == null) {
        _currentUser = null;
        yield null;
      } else {
        await _ensureUserDoc(u); // seed โปรไฟล์ถ้ายังไม่มี
        // รีเฟรช token เพื่อให้ custom claims ใหม่ๆ มีผล
        try {
          await u.getIdToken(true);
        } catch (_) {}
        final role = await _resolveRole(u);
        final phone = await _fetchPhone(u.uid) ?? (u.phoneNumber ?? '');
        _currentUser = AuthUser.fromFirebase(u, role: role, phone: phone);
        yield _currentUser;
      }
    }
  }

  /* ---------------------------- LOGIN ---------------------------- */
  Future<void> login(
    String email,
    String password, {
    UserRole? forceRole,
  }) async {
    if (email.isEmpty || password.isEmpty) {
      throw Exception('กรุณากรอกอีเมลและรหัสผ่าน');
    }
    try {
      final cred = await _fa.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final u = cred.user!;
      await _ensureUserDoc(u);
      await u.getIdToken(true); // รีเฟรช claims

      final role = await _resolveRole(u);

      // ถ้ามี forceRole ให้ตรวจสอบ
      if (forceRole != null && role != forceRole) {
        await _fa.signOut();
        throw Exception(forceRole == UserRole.user
            ? 'บัญชีนี้ไม่ใช่ผู้ใช้ทั่วไป'
            : 'บัญชีนี้ไม่ใช่ผู้ดูแลระบบ');
      }

      final phone = await _fetchPhone(u.uid) ?? (u.phoneNumber ?? '');
      _currentUser = AuthUser.fromFirebase(u, role: role, phone: phone);
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /* ---------------------------- SIGN UP ---------------------------- */
  Future<void> signUpWithEmail({
    required String email,
    required String password,
    required String fullName,
    String? phone,
    bool sendVerificationEmail = true,
    bool signOutAfterSignUp = true, // เข้ากับ flow ที่พากลับหน้าเลือกล็อกอิน
  }) async {
    if (email.isEmpty || password.isEmpty || fullName.isEmpty) {
      throw Exception('กรุณากรอกข้อมูลให้ครบ');
    }
    try {
      final cred = await _fa.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final u = cred.user!;
      await u.updateDisplayName(fullName.trim());

      final now = FieldValue.serverTimestamp();
      await _db.collection('users').doc(u.uid).set({
        // top-level ไว้ให้ query รวมสะดวก
        'uid': u.uid,
        'email': email.trim(),
        'role': 'user',
        'createdAt': now,
        'updatedAt': now,
        // เก็บซ้ำใน profile เพื่อเข้ากับโครงสร้างเดิมของโปรเจกต์
        'profile': {
          'name': fullName.trim(),
          'email': email.trim(),
          'phone': phone?.trim() ?? '',
          'role': 'user',
          'createdAt': now,
          'updatedAt': now,
        }
      }, SetOptions(merge: true));

      if (sendVerificationEmail) {
        try {
          await u.sendEmailVerification();
        } catch (_) {}
      }

      if (signOutAfterSignUp) {
        await _fa.signOut();
        _currentUser = null;
      } else {
        await u.getIdToken(true);
        final role = await _resolveRole(u);
        final phoneValue = phone ?? (u.phoneNumber ?? '');
        _currentUser = AuthUser.fromFirebase(u, role: role, phone: phoneValue);
      }
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /* ---------------------------- UPDATE PROFILE ---------------------------- */
  Future<AuthUser> updateProfile({
    String? name,
    String? email,
    String? phone,
  }) async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');

    // FirebaseAuth (displayName / verify email)
    if (name != null && name.trim().isNotEmpty && name != u.displayName) {
      await u.updateDisplayName(name.trim());
    }
    if (email != null && email.trim().isNotEmpty && email != u.email) {
      await _fa.setLanguageCode('th');
      await u.verifyBeforeUpdateEmail(email.trim());
    }

    // Firestore profile
    final profileUpdate = <String, dynamic>{
      if (name != null) 'name': name.trim(),
      if (email != null) 'email': email.trim(),
      if (phone != null) 'phone': phone.trim(),
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (profileUpdate.isNotEmpty) {
      await _db.collection('users').doc(u.uid).set(
        {
          // อัปเดตซ้ำทั้ง top-level และ profile
          if (email != null) 'email': email.trim(),
          'updatedAt': FieldValue.serverTimestamp(),
          'profile': profileUpdate,
        },
        SetOptions(merge: true),
      );
    }

    await u.reload(); // refresh FirebaseAuth (displayName/emailVerified)
    final reloaded = _fa.currentUser!;

    await reloaded.getIdToken(true);
    final role = await _resolveRole(reloaded);
    final phoneValue = phone ??
        (await _fetchPhone(reloaded.uid)) ??
        (reloaded.phoneNumber ?? '');
    _currentUser =
        AuthUser.fromFirebase(reloaded, role: role, phone: phoneValue)
            .copyWith(name: name, email: email, phone: phoneValue);
    return _currentUser!;
  }

  /* ---------------------------- CHANGE PASSWORD ---------------------------- */
  Future<void> changePassword({
    required String oldPassword,
    required String newPassword,
  }) async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');
    if ((u.email ?? '').isEmpty) {
      throw Exception('บัญชีนี้ไม่มีอีเมล จึงไม่สามารถเปลี่ยนรหัสผ่านได้');
    }
    if (newPassword.length < 6) {
      throw Exception('รหัสผ่านควรยาวอย่างน้อย 6 ตัวอักษร');
    }
    if (newPassword == oldPassword) {
      throw Exception('รหัสผ่านใหม่ต้องไม่ซ้ำกับรหัสเดิม');
    }

    try {
      // ✅ Reauthenticate ก่อน
      final cred = EmailAuthProvider.credential(
        email: u.email!,
        password: oldPassword,
      );
      await u.reauthenticateWithCredential(cred);

      // ✅ แล้วค่อยอัปเดตรหัสผ่าน
      await u.updatePassword(newPassword);

      await u.reload();
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /* ------------------------ PASSWORD RESET / VERIFY ----------------------- */
  Future<void> sendPasswordResetEmail(String email) async {
    if (email.trim().isEmpty) throw Exception('กรุณากรอกอีเมล');
    try {
      await _fa.setLanguageCode('th');
      await _fa.sendPasswordResetEmail(email: email.trim());
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  Future<void> resendEmailVerification() async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');
    try {
      await _fa.setLanguageCode('th');
      await u.sendEmailVerification();
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /// เรียกใช้ก่อนเข้า flow สำคัญ ๆ ถ้าต้องการบังคับอีเมลยืนยัน
  Future<void> requireVerifiedEmailOrThrow() async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');
    await u.reload();
    if (!u.emailVerified) {
      throw Exception('กรุณายืนยันอีเมลก่อนทำรายการนี้');
    }
  }

  /* --------------------- SET INITIAL PASSWORD (link) --------------------- */
  Future<void> setInitialPassword({
    required String email,
    required String newPassword,
  }) async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');
    if (newPassword.length < 6) {
      throw Exception('รหัสผ่านควรยาวอย่างน้อย 6 ตัวอักษร');
    }

    try {
      final methods = await _fa.fetchSignInMethodsForEmail(email.trim());
      if (methods.contains('password')) {
        throw Exception('บัญชีนี้มีรหัสผ่านอยู่แล้ว');
      }
      final cred = EmailAuthProvider.credential(
          email: email.trim(), password: newPassword);
      await u
          .linkWithCredential(cred); // ผูก email+password เข้ากับผู้ใช้ปัจจุบัน
      await u.reload();
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /* ---------------------------- LOGOUT / DELETE --------------------------- */
  Future<void> logout() async {
    await _fa.signOut();
    _currentUser = null;
  }

  Future<void> deleteAccount({
    String? reauthEmail,
    String? reauthPassword,
  }) async {
    final u = _fa.currentUser;
    if (u == null) throw Exception('ยังไม่ได้เข้าสู่ระบบ');
    try {
      if ((reauthEmail?.isNotEmpty ?? false) &&
          (reauthPassword?.isNotEmpty ?? false)) {
        final cred = EmailAuthProvider.credential(
          email: reauthEmail!.trim(),
          password: reauthPassword!.trim(),
        );
        await u.reauthenticateWithCredential(cred);
      }
      final uid = u.uid;
      await u.delete();
      // (ทางเลือก) ลบเอกสาร users/{uid} ของ Firestore ด้วย หากนโยบายอนุญาต
      // await _db.collection('users').doc(uid).delete();
      _currentUser = null;
    } on FirebaseAuthException catch (e) {
      throw Exception(_friendlyAuthError(e));
    }
  }

  /* ---------------------------- UTILITIES ---------------------------- */

  /// ✅ อ่าน role แบบ claims-first แล้วค่อย fallback ที่ Firestore (profile.role → top-level role)
  Future<UserRole> _resolveRole(User u) async {
    try {
      // 1) Custom Claims
      final token = await u.getIdTokenResult(true);
      final claim = (token.claims?['role'] as String?)?.toLowerCase();
      if (claim == 'admin') return UserRole.admin;
    } catch (_) {
      // เงียบไว้ ไม่ให้พัง flow
    }

    // 2) Firestore fallback
    final r = await _fetchRoleFromFirestore(u.uid);
    return r ?? UserRole.user;
  }

  /// รองรับทั้งโครงสร้าง profile.role และ top-level role
  Future<UserRole?> _fetchRoleFromFirestore(String uid) async {
    final snap = await _db.collection('users').doc(uid).get();
    if (!snap.exists) return null;
    final data = snap.data() ?? <String, dynamic>{};

    String? roleStr;
    if (data['profile'] is Map<String, dynamic>) {
      roleStr = (data['profile']['role'] as String?);
    }
    roleStr ??= (data['role'] as String?);

    final r = (roleStr ?? 'user').toLowerCase();
    return r == 'admin' ? UserRole.admin : UserRole.user;
  }

  Future<String?> _fetchPhone(String uid) async {
    final snap = await _db.collection('users').doc(uid).get();
    if (!snap.exists) return null;
    final data = snap.data() ?? <String, dynamic>{};
    if (data['profile'] is Map<String, dynamic>) {
      return data['profile']['phone'] as String?;
    }
    return data['phone'] as String?;
  }

  /// สร้างเอกสาร users/{uid} แบบปลอดภัยถ้ายังไม่มี (ไม่ทับข้อมูลเดิม)
  Future<void> _ensureUserDoc(User u) async {
    final ref = _db.collection('users').doc(u.uid);
    final snap = await ref.get();
    if (!snap.exists) {
      final now = FieldValue.serverTimestamp();
      await ref.set({
        'uid': u.uid,
        'email': u.email ?? '',
        'role': 'user',
        'createdAt': now,
        'updatedAt': now,
        'profile': {
          'name': u.displayName ?? (u.email?.split('@').first ?? 'ผู้ใช้'),
          'email': u.email ?? '',
          'phone': u.phoneNumber ?? '',
          'role': 'user',
          'createdAt': now,
          'updatedAt': now,
        }
      }, SetOptions(merge: true));
    } else {
      await ref.set({
        'updatedAt': FieldValue.serverTimestamp(),
        'profile': {'updatedAt': FieldValue.serverTimestamp()}
      }, SetOptions(merge: true));
    }
  }

  /// ดึง sign-in methods ของอีเมล (ช่วยเช็คว่าบัญชีนี้เป็น password-account ไหม)
  Future<List<String>> getSignInMethods(String email) {
    return _fa.fetchSignInMethodsForEmail(email.trim());
  }

  /// reload ผู้ใช้ และ sync `_currentUser`
  Future<AuthUser?> reloadCurrentUser() async {
    final u = _fa.currentUser;
    if (u == null) {
      _currentUser = null;
      return null;
    }
    await u.reload();
    await _ensureUserDoc(u);
    await u.getIdToken(true);
    final role = await _resolveRole(u);
    final phone = await _fetchPhone(u.uid) ?? (u.phoneNumber ?? '');
    _currentUser =
        AuthUser.fromFirebase(_fa.currentUser!, role: role, phone: phone);
    return _currentUser;
  }

  String _friendlyAuthError(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'รูปแบบอีเมลไม่ถูกต้อง';
      case 'user-disabled':
        return 'บัญชีนี้ถูกระงับการใช้งาน';
      case 'user-not-found':
      case 'wrong-password':
        return 'อีเมลหรือรหัสผ่านไม่ถูกต้อง';
      case 'email-already-in-use':
        return 'อีเมลนี้ถูกใช้ไปแล้ว';
      case 'weak-password':
        return 'รหัสผ่านอ่อนเกินไป';
      case 'requires-recent-login':
        return 'กรุณาล็อกอินใหม่ก่อนทำรายการนี้';
      case 'too-many-requests':
        return 'พยายามมากเกินไป โปรดลองใหม่ภายหลัง';
      case 'network-request-failed':
        return 'เครือข่ายมีปัญหา โปรดลองใหม่อีกครั้ง';
      default:
        return e.message ?? 'เกิดข้อผิดพลาดจาก FirebaseAuth (${e.code})';
    }
  }
}
