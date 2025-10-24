// lib/services/driver_location_service.dart
import 'dart:async';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:geolocator/geolocator.dart';

class DriverLocationService {
  DriverLocationService._();
  static final instance = DriverLocationService._();

  final _db = FirebaseFirestore.instance;

  StreamSubscription<Position>? _sub;
  Position? _lastPos; // ใช้สำหรับ current
  DateTime _lastWrite = DateTime.fromMillisecondsSinceEpoch(0);

  // ---- เส้นทาง (trail) ----
  int _trailIdx = 0; // running index บน subcollection trail
  DateTime _lastTrailWrite = DateTime.fromMillisecondsSinceEpoch(0);
  Position? _lastTrailPos;

  // เก็บค่าไว้ใช้ตอน restart stream
  String? _lastOrderId;
  String? _sessionId;

  bool get isRunning => _sub != null;

  /// true = โหมดนำทาง, false = โหมดประหยัด
  bool navigationMode = true;

  // ---- ปรับแต่งพฤติกรรมการเขียน ----
  int distanceFilter = 10; // m (สำหรับ stream)
  Duration minWriteInterval = const Duration(seconds: 1); // current
  double maxAcceptableAccuracyMeters = 100; // m (กรองพิกัดมั่ว)
  double minDisplacementToWrite = 3; // m (current)

  // เงื่อนไขสำหรับ trail (ค้างไว้ให้ user ดูย้อนหลัง)
  double trailMinDisplacementMeters = 10; // m
  Duration trailMinInterval = const Duration(seconds: 5);

  /* ---------------- Permission & Settings ---------------- */

  Future<bool> _ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;

    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return false;
    }
    return true;
  }

  LocationSettings _buildSettings() {
    final acc = navigationMode
        ? LocationAccuracy.bestForNavigation
        : LocationAccuracy.best;

    if (kIsWeb) {
      return LocationSettings(accuracy: acc, distanceFilter: distanceFilter);
    }

    if (defaultTargetPlatform == TargetPlatform.android) {
      return AndroidSettings(
        accuracy: acc,
        distanceFilter: distanceFilter,
        intervalDuration: const Duration(seconds: 1),
        foregroundNotificationConfig: const ForegroundNotificationConfig(
          notificationTitle: 'กำลังติดตามตำแหน่ง',
          notificationText: 'อัปเดตพิกัดสำหรับงานจัดส่ง',
          enableWakeLock: true,
          setOngoing: true,
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.iOS) {
      return AppleSettings(
        accuracy: acc,
        activityType: ActivityType.automotiveNavigation,
        pauseLocationUpdatesAutomatically: false,
        showBackgroundLocationIndicator: true,
      );
    }

    // Desktop/อื่น ๆ
    return LocationSettings(accuracy: acc, distanceFilter: distanceFilter);
  }

  /* ---------------- Firestore writes ---------------- */

  // เขียนสถานะปัจจุบันของไรเดอร์ (ใช้คำนวณเส้นคาดการณ์/แสดงไอคอน)
  Future<void> _writeOrderCurrent(String orderId, Position pos) async {
    final now = DateTime.now();
    if (now.difference(_lastWrite) < minWriteInterval) return;

    if (_lastPos != null) {
      final d = Geolocator.distanceBetween(
        _lastPos!.latitude,
        _lastPos!.longitude,
        pos.latitude,
        pos.longitude,
      );
      if (d < minDisplacementToWrite) return;
    }
    _lastWrite = now;
    _lastPos = pos;

    await _db.collection('orders').doc(orderId).set({
      'trackingActive': true, // เผื่อฝั่งอื่นยังไม่ได้ตั้ง
      'current': {
        'lat': pos.latitude,
        'lng': pos.longitude,
        'speed': pos.speed, // m/s
        'heading': pos.heading,
        'acc': pos.accuracy, // m
        'sessionId': _sessionId, // เขียน session เสมอ
        'ts': FieldValue.serverTimestamp(),
      },
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));
  }

  // เขียน “จุดเส้นทางค้างไว้” ลง subcollection trail
  Future<void> _appendTrailPoint(String orderId, Position pos) async {
    _trailIdx++;
    final ref = _db.collection('orders').doc(orderId).collection('trail').doc();
    await ref.set({
      'idx': _trailIdx, // ใช้ orderBy('idx') เรียงสวย ๆ
      'lat': pos.latitude,
      'lng': pos.longitude,
      'speed': pos.speed,
      'heading': pos.heading,
      'acc': pos.accuracy,
      'sessionId': _sessionId,
      'ts': FieldValue.serverTimestamp(),
    });
  }

  // โหลดค่า idx ล่าสุด เมื่อเริ่มแชร์ใหม่/กลับมาแชร์ต่อ
  Future<void> _seedTrailIndex(String orderId) async {
    try {
      final q = await _db
          .collection('orders')
          .doc(orderId)
          .collection('trail')
          .orderBy('idx', descending: true)
          .limit(1)
          .get();
      if (q.docs.isNotEmpty) {
        _trailIdx = (q.docs.first.data()['idx'] as num?)?.toInt() ?? 0;
      } else {
        _trailIdx = 0;
      }
    } catch (_) {
      _trailIdx = 0; // fallback
    }
  }

  /* ---------------- Public API ---------------- */

  /// เริ่มแชร์พิกัดของ [orderId]
  /// ต้องส่ง [sessionId] มาทุกครั้ง (สร้างใหม่ทุกครั้งที่กดเริ่มแชร์)
  /// [alsoAppendHistory] = true จะบันทึกลง trail ด้วย
  Future<void> startTrackingOrder(
    String orderId, {
    required String sessionId,
    bool alsoAppendHistory = true,
  }) async {
    final ok = await _ensurePermission();
    if (!ok) return;

    _lastOrderId = orderId;
    _sessionId = sessionId;

    // โหลด idx ล่าสุดของ trail (เพื่อเรียงต่อเนื่อง)
    await _seedTrailIndex(orderId);

    // เปิดแฟลกไว้ก่อน
    await _db.collection('orders').doc(orderId).set({
      'trackingActive': true,
      'current': {'sessionId': sessionId},
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true));

    // seed จุดแรก
    try {
      final first = await Geolocator.getCurrentPosition(
        desiredAccuracy: navigationMode
            ? LocationAccuracy.bestForNavigation
            : LocationAccuracy.best,
        timeLimit: const Duration(seconds: 8),
      );
      if (!first.accuracy.isNaN &&
          first.accuracy <= maxAcceptableAccuracyMeters) {
        await _writeOrderCurrent(orderId, first);
        if (alsoAppendHistory) {
          await _appendTrailPoint(orderId, first);
          _lastTrailWrite = DateTime.now();
          _lastTrailPos = first;
        }
      }
    } catch (_) {
      // ปล่อยให้ไปตาม stream
    }

    await _sub?.cancel();
    _lastPos = null;
    _lastWrite = DateTime.fromMillisecondsSinceEpoch(0);

    _sub = Geolocator.getPositionStream(
      locationSettings: _buildSettings(),
    ).listen(
      (pos) async {
        try {
          // กรองพิกัดมั่ว
          if (pos.accuracy.isNaN ||
              pos.accuracy > maxAcceptableAccuracyMeters) {
            return;
          }

          // อัปเดต current เสมอ (ตามเงื่อนไข min interval + move)
          await _writeOrderCurrent(orderId, pos);

          // ---- เงื่อนไขเขียน trail (ค้างไว้) ----
          if (alsoAppendHistory) {
            final now = DateTime.now();

            final movedEnough = _lastTrailPos == null
                ? true
                : Geolocator.distanceBetween(
                        _lastTrailPos!.latitude,
                        _lastTrailPos!.longitude,
                        pos.latitude,
                        pos.longitude) >=
                    trailMinDisplacementMeters;

            final spacedOut =
                now.difference(_lastTrailWrite) >= trailMinInterval;

            // เขียนเมื่อ “ขยับพอสมควร” และ “เว้นระยะเวลาแล้ว” หรือ “วิ่งเร็ว”
            if ((movedEnough && spacedOut) || pos.speed > 1.5) {
              await _appendTrailPoint(orderId, pos);
              _lastTrailWrite = now;
              _lastTrailPos = pos;
            }
          }
        } catch (_) {
          // กันสตรีมหลุดเงียบ ๆ ได้ ใส่ log ถ้าต้องการ
        }
      },
      onError: (e, st) {/* ใส่ log ได้ */},
      cancelOnError: false,
    );
  }

  /// หยุดแชร์
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    _lastPos = null;
    _lastTrailPos = null;

    final id = _lastOrderId;
    if (id != null) {
      await _db.collection('orders').doc(id).set({
        'trackingActive': false,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    }
  }

  /// สลับความแม่นยำระหว่างงาน — ถ้ากำลังรันอยู่จะ restart ให้โดยใช้ order/session เดิม
  Future<void> setNavigationMode(bool enabled) async {
    navigationMode = enabled;
    if (_sub != null && _lastOrderId != null && _sessionId != null) {
      final orderId = _lastOrderId!;
      final session = _sessionId!;
      await stop();
      await startTrackingOrder(orderId,
          sessionId: session, alsoAppendHistory: true);
    }
  }
}
