// lib/services/order_service.dart
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../models/order.dart';
import '../providers/cart_provider.dart';

class OrderService {
  OrderService._();
  static final instance = OrderService._();

  final _db = FirebaseFirestore.instance;
  CollectionReference<Map<String, dynamic>> get _orders =>
      _db.collection('orders');
  CollectionReference<Map<String, dynamic>> get _products =>
      _db.collection('products');

  /* =================== Helpers =================== */
  OrderStatus _fromStr(String s) {
    try {
      return OrderStatus.values.byName(s);
    } catch (_) {
      return OrderStatus.pending;
    }
  }

  bool _isValidTransition(OrderStatus from, OrderStatus to) {
    // Flow: pending -> paid -> preparing -> delivering -> completed (+ cancelled)
    return switch ((from, to)) {
      (OrderStatus.pending, OrderStatus.paid) ||
      (OrderStatus.pending, OrderStatus.cancelled) ||
      (OrderStatus.paid, OrderStatus.preparing) ||
      (OrderStatus.paid, OrderStatus.cancelled) ||
      (OrderStatus.preparing, OrderStatus.delivering) ||
      (OrderStatus.preparing, OrderStatus.cancelled) ||
      (OrderStatus.delivering, OrderStatus.completed) =>
        true,
      _ => false,
    };
  }

  // คืนสต๊อกจากรายการ lines ในเอกสารออเดอร์
  void _restockFromOrderDoc(
    Transaction tx,
    DocumentSnapshot<Map<String, dynamic>> orderSnap,
  ) {
    final data = orderSnap.data()!;
    final List lines = (data['lines'] as List?) ?? const [];
    for (final raw in lines) {
      if (raw is! Map) continue;
      final pid = (raw['productId'] ?? '').toString();
      final qty = ((raw['qty'] ?? 0) as num).toInt();
      if (pid.isEmpty || qty <= 0) continue;

      final pRef = _products.doc(pid);
      // อ่านปัจจุบันเพื่อคำนวณใหม่อย่างปลอดภัย
      // (อ่านซ้ำใน tx เพื่อกันชนกัน)
      tx.get(pRef).then((pSnap) {
        if (!pSnap.exists) return;
        final cur = pSnap.data()!;
        final curStock = (cur['stock'] ?? 0) is int
            ? (cur['stock'] as int)
            : int.tryParse((cur['stock'] ?? 0).toString()) ?? 0;
        tx.update(pRef, {
          'stock': curStock + qty,
          'sold': FieldValue.increment(-qty),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      });
    }
  }

  /* =================== Create =================== */
  /// ต้องส่ง destLat/destLng ด้วย และ **ต้องมี userId** ให้ผ่านกฎ Firestore
  /// ✅ ฉบับนี้จะ "หักสต๊อกทันที" ด้วย runTransaction และสร้างเอกสารออเดอร์ในทรานแซกชันเดียวกัน
  Future<String> createOrderFromCart({
    required CartProvider cart,
    required String addressText,
    required String paymentText,
    required double destLat,
    required double destLng,
    num shippingFee = 0,
    bool markPaid = true, // COD = true, PromptPay = false
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception('ต้องล็อกอินก่อนทำรายการสั่งซื้อ');
    }
    if (cart.isEmpty) {
      throw Exception('ตะกร้าว่าง ไม่สามารถสร้างออเดอร์ได้');
    }

    // แปลง Cart เป็น OrderLine (คงโครงสร้างเดิมของโปรเจกต์)
    final lines = cart.lines.map((l) {
      final p = l.product;
      return OrderLine(
        productId: p.id,
        name: p.name,
        imageUrl: p.imageUrl,
        qty: l.qty,
        price: p.price,
      );
    }).toList();

    // ยอดรวม
    final num subTotal = cart.totalPrice;
    final num grandTotal = subTotal + shippingFee;
    final num totalForRules = grandTotal * 1.0; // ให้เป็น number ตรง Rules

    // สถานะและวิธีชำระให้ตรงกับ Rules
    final initialStatus = markPaid ? OrderStatus.paid : OrderStatus.pending;
    final String paymentMethod = markPaid ? 'cod' : 'promptpay';

    final ref = _orders.doc(); // สร้าง id ล่วงหน้า
    final orderData = <String, dynamic>{
      'id': ref.id,
      'userId': user.uid, // <<< สำคัญ: ต้องตรง request.auth.uid

      // --- ตัวเลขให้เป็น number ---
      'subTotal': subTotal * 1.0,
      'shippingFee': shippingFee * 1.0,
      'grandTotal': grandTotal * 1.0,

      // ✅ ฟิลด์ที่ Rules เช็คตอน create
      'total': totalForRules,

      // --- ข้อมูลแสดงผล/อื่น ๆ ---
      'lines': lines.map((e) => e.toMap()).toList(),
      'addressText': addressText,
      'paymentText': paymentText,
      'status': initialStatus.name, // 'pending' | 'paid' | ...
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'dest': {'lat': destLat, 'lng': destLng},
      'trackingActive': false,
      'timeline': [
        {'status': initialStatus.name, 'at': Timestamp.now()},
      ],

      // ✅ ให้ตรง Rules
      'payment': {
        'method': paymentMethod, // 'cod' หรือ 'promptpay'
      },

      // ฟิลด์เสริม
      'statusClientNote': null,
    };

    // ---------- ทำทุกอย่างแบบอะตอมมิก ----------
    await _db.runTransaction((tx) async {
      // 1) ตรวจและหักสต๊อกทุกชิ้นในตะกร้า
      for (final l in lines) {
        final pRef = _products.doc(l.productId);
        final pSnap = await tx.get(pRef);
        if (!pSnap.exists) {
          throw Exception('ไม่พบสินค้า: ${l.name}');
        }
        final pdata = pSnap.data()!;
        // แปลงให้เป็น int อย่างปลอดภัย
        final curStock = (pdata['stock'] ?? 0) is int
            ? (pdata['stock'] as int)
            : int.tryParse((pdata['stock'] ?? 0).toString()) ?? 0;

        if (curStock < l.qty) {
          throw Exception('สินค้า "${l.name}" คงเหลือไม่พอ (${curStock})');
        }

        tx.update(pRef, {
          'stock': curStock - l.qty,
          'sold': FieldValue.increment(l.qty),
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }

      // 2) สร้างเอกสารออเดอร์
      tx.set(ref, orderData);

      // (ไม่สร้าง subcollection items เพราะโปรเจกต์เดิมใช้ lines ใน doc อยู่แล้ว)
    });

    // นอกทรานแซกชัน: ล้างตะกร้า/แจ้งเตือน
    cart.clear();
    return ref.id;
  }

  /* =================== Read =================== */
  Future<OrderModel> getOrder(String orderId) async {
    final doc = await _orders.doc(orderId).get();
    if (!doc.exists) throw Exception('ไม่พบคำสั่งซื้อ');
    return OrderModel.fromDoc(doc);
  }

  Stream<OrderModel> watchOrder(String orderId) =>
      _orders.doc(orderId).snapshots().map(OrderModel.fromDoc);

  Stream<List<OrderModel>> watchMyOrders(String userId) => _orders
      .where('userId', isEqualTo: userId)
      .orderBy('createdAt', descending: true)
      .snapshots()
      .map((s) => s.docs.map(OrderModel.fromDoc).toList());

  Stream<List<OrderModel>> watchAll({OrderStatus? status}) {
    Query<Map<String, dynamic>> q =
        _orders.orderBy('createdAt', descending: true);
    if (status != null) q = q.where('status', isEqualTo: status.name);
    return q.snapshots().map((s) => s.docs.map(OrderModel.fromDoc).toList());
  }

  /* =================== Update (status) =================== */
  Future<void> updateStatus(
    String orderId,
    OrderStatus to, {
    String? cancelReason,
    bool force = false,
  }) async {
    final ref = _orders.doc(orderId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw Exception('ไม่พบคำสั่งซื้อ');

      final data = snap.data()!;
      final cur = _fromStr((data['status'] ?? 'pending').toString());
      if (!force && !_isValidTransition(cur, to)) {
        throw Exception('เปลี่ยนสถานะไม่ได้: ${cur.name} → ${to.name}');
      }

      // ถ้าจะยกเลิก: คืนสต๊อกก่อน แล้วค่อยอัปเดตสถานะ
      if (to == OrderStatus.cancelled) {
        _restockFromOrderDoc(tx, snap);
      }

      // อัปเดตสถานะ + ไทม์ไลน์
      tx.update(ref, {
        'status': to.name,
        'updatedAt': FieldValue.serverTimestamp(),
        if (to == OrderStatus.cancelled) 'cancelReason': cancelReason ?? '—',
      });

      final timeline = (data['timeline'] as List?) ?? [];
      timeline.add({'status': to.name, 'at': Timestamp.now()});
      tx.update(ref, {'timeline': timeline});
    });
  }

  Future<void> adminUpdateStatus(
    String orderId,
    OrderStatus to, {
    String? cancelReason,
  }) =>
      updateStatus(orderId, to, cancelReason: cancelReason, force: true);

  Future<void> cancelMyOrder(
    String orderId,
    String userId, {
    String reason = 'ผู้ใช้ยกเลิก',
  }) async {
    final ref = _orders.doc(orderId);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (!snap.exists) throw Exception('ไม่พบคำสั่งซื้อ');

      final data = snap.data()!;
      if (data['userId'] != userId) {
        throw Exception('ไม่มีสิทธิ์ยกเลิกออเดอร์นี้');
      }

      final cur = _fromStr((data['status'] ?? 'pending').toString());
      final canCancel = {
        OrderStatus.pending,
        OrderStatus.paid,
        OrderStatus.preparing
      }.contains(cur);
      if (!canCancel) throw Exception('ไม่สามารถยกเลิกในสถานะปัจจุบันได้');

      // คืนสต๊อก ก่อนอัปเดตสถานะ
      _restockFromOrderDoc(tx, snap);

      tx.update(ref, {
        'status': OrderStatus.cancelled.name,
        'updatedAt': FieldValue.serverTimestamp(),
        'cancelReason': reason,
      });

      final timeline = (data['timeline'] as List?) ?? [];
      timeline.add({
        'status': OrderStatus.cancelled.name,
        'at': FieldValue.serverTimestamp()
      });
      tx.update(ref, {'timeline': timeline});
    });
  }

  /* =================== Payment helpers =================== */
  /// ลูกค้าแนบสลิป: อัปเดตเฉพาะคีย์ที่กฎอนุญาต (payment + statusClientNote)
  Future<void> attachPaymentSlip({
    required String orderId,
    required String slipUrl,
    required String note, // ข้อความแจ้งลูกค้า
  }) async {
    final uid = FirebaseAuth.instance.currentUser!.uid;
    await _orders.doc(orderId).set({
      'payment': {
        'method': 'promptpay',
        'slipUrl': slipUrl,
        'submittedBy': uid,
        'submittedAt': FieldValue.serverTimestamp(),
        'reviewStatus': 'pending',
      },
      'statusClientNote': note,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  /// แอดมินอนุมัติ/ปฏิเสธสลิป
  Future<void> adminReviewSlip({
    required String orderId,
    required bool approve,
    String? rejectReason,
    bool setPaidWhenApprove = true,
  }) async {
    final updates = <String, dynamic>{
      'payment.reviewStatus': approve ? 'approved' : 'rejected',
      'updatedAt': FieldValue.serverTimestamp(),
      if (!approve) 'statusClientNote': rejectReason ?? 'แอดมินปฏิเสธสลิป',
    };
    if (approve && setPaidWhenApprove) {
      updates['status'] = 'paid';
      // ไม่แตะสต๊อกที่นี่ เพราะเราหักไปตอนสร้างออเดอร์แล้ว
    }
    await _orders.doc(orderId).update(updates);
  }

  /* =================== Driver helpers =================== */
  Future<void> setDriver(String orderId, String driverId) async {
    await _orders.doc(orderId).set({
      'driverId': driverId,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> setTrackingActive(
    String orderId,
    bool active, {
    String? sessionId,
  }) async {
    await _orders.doc(orderId).set({
      'trackingActive': active,
      if (sessionId != null) 'current': {'sessionId': sessionId},
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Future<void> updateCurrentLocation(
    String orderId, {
    required double lat,
    required double lng,
    double? speed,
    double? heading,
    double? acc,
  }) async {
    await _orders.doc(orderId).set({
      'current': {
        'lat': lat,
        'lng': lng,
        if (speed != null) 'speed': speed,
        if (heading != null) 'heading': heading,
        if (acc != null) 'acc': acc,
        'ts': FieldValue.serverTimestamp(),
      },
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  Stream<Map<String, dynamic>?> watchRider(String orderId) {
    return _orders.doc(orderId).snapshots().map((d) {
      final data = d.data();
      if (data == null) return null;
      final r = data['rider'];
      return (r is Map<String, dynamic>) ? r : null;
    });
  }
}
