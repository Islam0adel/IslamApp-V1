// frontend/lib/views/widgets/sync_status_chip.dart
// مؤشر الرفع: يعرض عدد العمليات المحفوظة محليًا والتي لم تُرفع بعد،
// ويظهر دوّارًا صغيرًا أثناء الرفع الفعلي. لا يظهر إطلاقًا عندما لا يوجد شيء معلّق.
// يقرأ صناديق المعلّقات مباشرةً (نفس مصدر الحقيقة الذي يستخدمه طابور الكتابة).

import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/cache_partitions.dart';
import '../../services/offline_write_queue.dart';
import '../dashboard/sync_page.dart';

class SyncStatusChip extends StatefulWidget {
  final String companyCode;
  const SyncStatusChip({super.key, required this.companyCode});

  @override
  State<SyncStatusChip> createState() => _SyncStatusChipState();
}

class _SyncStatusChipState extends State<SyncStatusChip> {
  static const List<String> _pendingBoxes = [
    'commercial_pending_box',
    'purchases_pending_box',
    'inventory_pending_box',
    'supplier_settlement_pending_box',
    'treasury_pending_box',
    'coding_pending_box',
    'vacations_pending_box',
    'employees_pending_box',
    'adjustments_pending_box',
    'journal_pending_box',
    'employee_settings_pending_box',
    'hr_pending_box',
  ];

  Timer? _timer;
  int _pending = 0;
  int _rejected = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _tick();
    _timer = Timer.periodic(const Duration(milliseconds: 1500), (_) => _tick());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _tick() {
    int pending = 0;
    int rejected = 0;
    for (final name in _pendingBoxes) {
      try {
        if (!CachePartitions.isBoxOpen(name)) continue;
        final box = CachePartitions.box(name);
        for (final key in box.keys) {
          final raw = box.get(key);
          if (raw is! Map) continue;
          if (raw['discarded'] == true) continue;
          if (raw['company_code']?.toString() != widget.companyCode) continue;
          if (raw['blocked_conflict'] == true) {
            rejected++;
          } else {
            pending++;
          }
        }
      } catch (_) {
        // صندوق غير متاح في هذه اللحظة — لا نعطّل الواجهة بسببه
      }
    }
    final busy = OfflineWriteQueue.instance.isBusy;
    if (!mounted) return;
    if (pending != _pending || rejected != _rejected || busy != _busy) {
      setState(() {
        _pending = pending;
        _rejected = rejected;
        _busy = busy;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_pending == 0 && _rejected == 0 && !_busy) return const SizedBox.shrink();

    final String label;
    if (_busy) {
      label = _pending > 0
          ? 'جارٍ الرفع… ($_pending في الانتظار)'
          : 'جارٍ الرفع…';
    } else {
      label = '$_pending ${_pending == 1 ? 'عملية' : 'عمليات'} في انتظار الرفع';
    }

    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 12, right: 12),
      child: Align(
        alignment: Alignment.centerRight,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => SyncPage(
                      companyCode: widget.companyCode,
                      initialTab: _pending == 0 && _rejected > 0 ? 1 : 0)),
            );
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white24),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_busy)
                  const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      valueColor: AlwaysStoppedAnimation<Color>(Colors.white70),
                    ),
                  )
                else
                  const Icon(Icons.cloud_upload_outlined,
                      size: 14, color: Colors.white70),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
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
