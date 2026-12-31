import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/realtime/realtime_transport_service.dart';
import '../data/dashboard_data.dart';

class AnalyticsDashboardScreen extends ConsumerStatefulWidget {
  const AnalyticsDashboardScreen({super.key});

  @override
  ConsumerState<AnalyticsDashboardScreen> createState() =>
      _AnalyticsDashboardScreenState();
}

class _AnalyticsDashboardScreenState
    extends ConsumerState<AnalyticsDashboardScreen> {
  DashboardFilter _filter = (range: '7d', start: null, end: null, platform: null, department: null);
  bool _live = true;
  int _registrationIndex = -1;
  Timer? _timer;
  StreamSubscription<void>? _analyticsSubscription;
  final _userController = TextEditingController();
  final _departmentController = TextEditingController();
  String? _lookupUser;

  @override
  void initState() {
    super.initState();
    _analyticsSubscription = ref.read(realtimeTransportServiceProvider)
        .analyticsInvalidation$.listen((_) {
      if (_live && ref.read(analyticsAccessProvider)) {
        ref.invalidate(dashboardDataProvider(_filter));
        ref.invalidate(dashboardHeatmapProvider(_filter));
      }
    });
    _timer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (_live && ref.read(analyticsAccessProvider)) {
        ref.invalidate(dashboardDataProvider(_filter));
        ref.invalidate(dashboardHeatmapProvider(_filter));
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _analyticsSubscription?.cancel();
    _userController.dispose();
    _departmentController.dispose();
    super.dispose();
  }

  String _text(String english, String hebrew, String arabic) {
    switch (Localizations.localeOf(context).languageCode) {
      case 'he':
        return hebrew;
      case 'ar':
        return arabic;
      default:
        return english;
    }
  }

  String _unmeasuredLabel(String key) {
    final labels = <String, (String, String, String)>{
      'pendingSuspended': ('Pending and suspended users', 'משתמשים ממתינים ומושעים', 'المستخدمون المعلقون والموقوفون'),
      'dormantHighValue': ('Dormant high-value users', 'משתמשים בעלי ערך שאינם פעילים', 'المستخدمون ذوو القيمة غير النشطين'),
      'ipad': ('iPad device breakdown', 'פילוח מכשירי iPad', 'تفصيل أجهزة iPad'),
      'pushDeliveryCtr': ('Push delivery and open rate', 'מסירת התראות ושיעור פתיחה', 'تسليم الإشعارات ومعدل فتحها'),
      'broadcastMessages': ('Broadcast messages separate from grouped messages', 'הודעות שידור בנפרד מהודעות קבוצתיות', 'رسائل البث منفصلة عن الرسائل الجماعية'),
      'staleThreads': ('Unanswered and stale threads', 'שיחות שלא נענו או התיישנו', 'المحادثات المتأخرة أو دون رد'),
      'helpdeskDeflection': ('Helpdesk AI deflection', 'פניות שנפתרו בידי בינה מלאכותית', 'حل طلبات الدعم بالذكاء الاصطناعي'),
      'resetAbandonment': ('Abandoned password resets', 'איפוסי סיסמה שננטשו', 'طلبات إعادة تعيين كلمة المرور المتروكة'),
      'shuttleOutcomesCapacity': ('Shuttle cancellations, no-shows and utilization', 'ביטולים, אי־הגעה וניצולת הסעות', 'إلغاء الرحلات وعدم الحضور ونسبة الاستخدام'),
      'offlineConflicts': ('Offline sync conflicts', 'התנגשויות סנכרון לא מקוון', 'تعارضات المزامنة دون اتصال'),
    };
    final label = labels[key];
    return label == null ? key : _text(label.$1, label.$2, label.$3);
  }

  String _date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String _metricLabel(String key) {
    final labels = <String, (String, String, String)>{
      'dau': ('Daily active', 'פעילים יומיים', 'نشط يوميًا'),
      'wau': ('Weekly active', 'פעילים שבועיים', 'نشط أسبوعيًا'),
      'mau': ('Monthly active', 'פעילים חודשיים', 'نشط شهريًا'),
      'stickinessPercent': ('DAU / MAU (%, rounded)', 'DAU / MAU (%, מעוגל)', 'DAU / MAU (٪، مقرب)'),
      'httpRequests': ('Completed HTTP requests', 'בקשות HTTP שהושלמו', 'طلبات HTTP المكتملة'),
      'httpRateLimited': ('HTTP 429 responses', 'תגובות HTTP 429', 'استجابات HTTP 429'),
      'httpServerErrors': ('HTTP 5xx responses', 'תגובות HTTP 5xx', 'استجابات HTTP 5xx'),
      'httpP95UpperMs': ('p95 upper bound (ms)', 'גבול עליון p95 (מ״ש)', 'الحد الأعلى p95 (مللي ثانية)'),
      'httpP99UpperMs': ('p99 upper bound (ms)', 'גבול עליון p99 (מ״ש)', 'الحد الأعلى p99 (مللي ثانية)'),
      'httpP95AtLeastMs': ('p95 exceeds (ms)', 'p95 מעל (מ״ש)', 'p95 يتجاوز (مللي ثانية)'),
      'httpP99AtLeastMs': ('p99 exceeds (ms)', 'p99 מעל (מ״ש)', 'p99 يتجاوز (مللي ثانية)'),
      'readLatencySamples': ('Read latency samples', 'דגימות זמן קריאה', 'عينات وقت القراءة'),
      'medianReadLatencyMs': ('Median read latency (ms)', 'זמן חציוני עד קריאה (מ״ש)', 'وسيط وقت القراءة (مللي ثانية)'),
      'syncLagSamples': ('Synced orders with timing', 'הזמנות מסונכרנות עם תזמון', 'الطلبات المتزامنة ذات التوقيت'),
      'avgSyncLagSeconds': ('Average sync delay (seconds)', 'זמן סנכרון ממוצע (שניות)', 'متوسط تأخير المزامنة (ثوان)'),
      'backlogPending': ('Pending now', 'ממתינות כעת', 'المعلقة الآن'),
      'backlogProcessing': ('Processing now', 'בטיפול כעת', 'قيد المعالجة الآن'),
      'backlogFailed': ('Failed now', 'נכשלו כעת', 'الفاشلة الآن'),
      'oldestBacklogSeconds': ('Oldest backlog age (seconds)', 'גיל התור הישן ביותר (שניות)', 'عمر أقدم طلب (ثوان)'),
      'operationsOrders': ('Recorded operation orders', 'הזמנות תפעול שנרשמו', 'طلبات التشغيل المسجلة'),
      'operationsBookingRequests': ('Recorded booking submissions', 'בקשות הזמנה שנרשמו', 'طلبات الحجز المسجلة'),
      'operationsCancelRequests': ('Recorded cancellation submissions', 'בקשות ביטול שנרשמו', 'طلبات الإلغاء المسجلة'),
      'operationsPending': ('Pending sync', 'ממתינות לסנכרון', 'بانتظار المزامنة'),
      'operationsProcessing': ('Syncing', 'בטיפול סנכרון', 'قيد المزامنة'),
      'operationsFailed': ('Sync failed', 'סנכרון נכשל', 'فشلت المزامنة'),
      'operationsSynced': ('Synced', 'סונכרנו', 'تمت المزامنة'),
      'operationsSyncSamples': ('Synced orders with timing', 'הזמנות מסונכרנות עם תזמון', 'الطلبات المتزامنة ذات التوقيت'),
      'operationsAvgSyncSeconds': ('Average sync delay (seconds)', 'זמן סנכרון ממוצע (שניות)', 'متوسط تأخير المزامنة (ثوان)'),
      'operationsBacklogPending': ('Pending now', 'ממתינות כעת', 'المعلقة الآن'),
      'operationsBacklogProcessing': ('Syncing now', 'בטיפול כעת', 'قيد المزامنة الآن'),
      'operationsBacklogFailed': ('Failed now', 'נכשלו כעת', 'الفاشلة الآن'),
      'operationsOldestBacklogSeconds': ('Oldest backlog age (seconds)', 'גיל התור הישן ביותר (שניות)', 'عمر أقدم طلب (ثوان)'),
      'firstNoteSamples': ('Tickets with a non-creator note', 'קריאות עם הערה מגורם אחר', 'طلبات ذات ملاحظة من غير المنشئ'),
      'firstNoteP50Seconds': ('First non-creator note p50 (seconds)', 'הערה ראשונה מגורם אחר p50 (שניות)', 'الملاحظة الأولى من غير المنشئ p50 (ثوان)'),
      'firstNoteP90Seconds': ('First non-creator note p90 (seconds)', 'הערה ראשונה מגורם אחר p90 (שניות)', 'الملاحظة الأولى من غير المنشئ p90 (ثوان)'),
      'resolutionSamples': ('Terminal tickets with status history', 'קריאות סגורות עם היסטוריה', 'الطلبات المنتهية ذات سجل الحالة'),
      'resolutionP50Seconds': ('Last terminal transition p50 (seconds)', 'מעבר אחרון לסיום p50 (שניות)', 'آخر انتقال للإنهاء p50 (ثوان)'),
      'resolutionP90Seconds': ('Last terminal transition p90 (seconds)', 'מעבר אחרון לסיום p90 (שניות)', 'آخر انتقال للإنهاء p90 (ثوان)'),
      'scanPassed': ('Passed inspections', 'בדיקות שעברו', 'الفحوصات الناجحة'),
      'scanRejected': ('Rejected inspections', 'בדיקות שנדחו', 'الفحوصات المرفوضة'),
      'scanErrors': ('Inspection errors', 'שגיאות בבדיקה', 'أخطاء الفحص'),
      'scanKnownSizes': ('Inspections with known size', 'בדיקות עם גודל ידוע', 'فحوصات ذات حجم معروف'),
      'scanBytes': ('Inspected bytes (known sizes)', 'בתים שנבדקו (גודל ידוע)', 'البايتات المفحوصة (الأحجام المعروفة)'),
      'scanPassPercent': ('Pass rate of completed inspections (%)', 'שיעור הצלחה בבדיקות שהושלמו (%)', 'نسبة نجاح الفحوصات المكتملة (٪)'),
      'scanRejectedPercent': ('Rejection rate of completed inspections (%)', 'שיעור דחייה בבדיקות שהושלמו (%)', 'نسبة رفض الفحوصات المكتملة (٪)'),
      'openTickets': ('Open tickets in period', 'קריאות פתוחות בתקופה', 'الطلبات المفتوحة في الفترة'),
      'atRisk': ('Approaching configured deadline', 'מתקרבות למועד שהוגדר', 'تقترب من الموعد المحدد'),
      'overdue': ('Past configured deadline', 'עברו את המועד שהוגדר', 'تجاوزت الموعد المحدد'),
      'slaTargetMinutes': ('SLA target (minutes)', 'יעד SLA (דקות)', 'هدف SLA (دقائق)'),
      'slaRiskWindowMinutes': ('Risk window (minutes)', 'חלון סיכון (דקות)', 'نافذة الخطر (دقائق)'),
      'pendingPastExpiry': ('Incomplete requests past expiry', 'בקשות שלא הושלמו ותוקפן פג', 'الطلبات غير المكتملة بعد انتهاء صلاحيتها'),
      'direct': ('Records without group ID', 'רשומות ללא מזהה קבוצה', 'سجلات بدون معرّف مجموعة'),
      'smsLogins': ('SMS logins', 'כניסות SMS', 'دخول SMS'),
      'windowsLogins': ('Windows logins', 'כניסות Windows', 'دخول Windows'),
      'reportingUsers': (
        'Users reporting platform',
        'משתמשים שדיווחו פלטפורמה',
        'المستخدمون الذين أبلغوا عن المنصة',
      ),
      'android': ('Android', 'Android', 'Android'),
      'ios': ('iOS (including iPad)', 'iOS כולל iPad', 'iOS بما في ذلك iPad'),
      'web': ('Web', 'דפדפן', 'الويب'),
      'windows': ('Windows', 'Windows', 'Windows'),
      'macos': ('macOS', 'macOS', 'macOS'),
      'linux': ('Linux', 'Linux', 'Linux'),
      'fuchsia': ('Fuchsia', 'Fuchsia', 'Fuchsia'),
      'barcode': ('Barcode scans', 'סריקות ברקוד', 'مسح الباركود'),
      'ocr': ('OCR completions', 'פעולות OCR שהושלמו', 'عمليات OCR المكتملة'),
      'reportingDevices': (
        'Recent reports',
        'דיווחים עדכניים',
        'التقارير الحديثة',
      ),
      'staleDevices': (
        'Stale reports',
        'דיווחים לא עדכניים',
        'التقارير القديمة',
      ),
      'outboxPending': (
        'Pending in recent reports',
        'ממתינות בדיווחים עדכניים',
        'المعلّقة في التقارير الحديثة',
      ),
      'outboxRetrying': (
        'Retrying in recent reports',
        'בניסיון חוזר בדיווחים עדכניים',
        'إعادة المحاولة في التقارير الحديثة',
      ),
      'streamConsumers': ('Consumers', 'צרכנים', 'المستهلكون'),
      'streamPending': ('Pending acknowledgements', 'ממתינות לאישור', 'بانتظار الإقرار'),
      'streamLag': ('Undelivered stream entries', 'רשומות זרם שטרם נמסרו', 'عناصر الدفق غير المسلّمة'),
      'fcmQueueWaiting': ('Waiting jobs', 'משימות ממתינות', 'المهام المنتظرة'),
      'fcmQueuePaused': ('Paused jobs', 'משימות מושהות', 'المهام الموقوفة'),
      'fcmQueueActive': ('Active jobs', 'משימות פעילות', 'المهام النشطة'),
      'fcmQueueDelayed': ('Delayed jobs (including retries)', 'משימות מושהות בזמן (כולל ניסיונות חוזרים)', 'المهام المؤجلة (تشمل إعادة المحاولة)'),
      'fcmQueueFailed': ('Retained failed jobs', 'משימות כושלות שנשמרו', 'المهام الفاشلة المحتفظ بها'),
      'fcmQueuePrioritized': ('Prioritized jobs', 'משימות בעדיפות', 'المهام ذات الأولوية'),
      'fcmAccepted': (
        'FCM accepted attempts',
        'ניסיונות FCM שהתקבלו',
        'محاولات FCM المقبولة',
      ),
      'fcmFailed': (
        'FCM failed attempts',
        'ניסיונות FCM שנכשלו',
        'محاولات FCM الفاشلة',
      ),
      'fcmPruned': (
        'FCM invalid tokens pruned',
        'אסימוני FCM לא תקינים שהוסרו',
        'رموز FCM غير الصالحة المحذوفة',
      ),
      'webPushAccepted': (
        'Web push accepted attempts',
        'ניסיונות דחיפת דפדפן שהתקבלו',
        'محاولات دفع الويب المقبولة',
      ),
      'webPushFailed': (
        'Web push failed or skipped attempts',
        'ניסיונות דחיפת דפדפן שנכשלו או דולגו',
        'محاولات دفع الويب الفاشلة أو المتجاوزة',
      ),
      'pushOpen': (
        'Reported notification opens',
        'פתיחות התראות שדווחו',
        'فتح الإشعارات المبلغ عنه',
      ),
      'pushForegroundReceived': (
        'Reported foreground receipts',
        'קבלות בחזית שדווחו',
        'الاستلام في المقدمة المبلغ عنه',
      ),
      'sent': ('Messages sent', 'הודעות שנשלחו', 'رسائل مرسلة'),
      'delivered': (
        'Delivered records',
        'מסירות שנרשמו',
        'عمليات التسليم المسجلة',
      ),
      'read': ('Read records', 'קריאות שנרשמו', 'عمليات القراءة المسجلة'),
      'unread': ('Unread records', 'רשומות שלא נקראו', 'سجلات غير مقروءة'),
      'grouped': ('Group messages', 'הודעות בקבוצות', 'رسائل المجموعات'),
      'attachments': ('With attachments', 'עם קבצים מצורפים', 'مع مرفقات'),
      'tickets': ('Tickets', 'קריאות', 'الطلبات'),
      'terminal': ('Resolved/closed', 'טופלו או נסגרו', 'تم حلها أو إغلاقها'),
      'open': ('Open', 'פתוחות', 'مفتوحة'),
      'requested': ('Requested', 'בקשות', 'الطلبات'),
      'birthYearVerified': (
        'Birth year verified',
        'שנת לידה אומתה',
        'تم التحقق من سنة الميلاد',
      ),
      'smsVerified': ('SMS verified', 'SMS אומת', 'تم التحقق من SMS'),
      'encrypted': ('Encrypted', 'הוצפנו', 'مشفرة'),
      'adSuccess': ('AD successful', 'AD הצליח', 'نجاح AD'),
      'adFailed': ('AD failed', 'AD נכשל', 'فشل AD'),
      'adLatencySamples': (
        'Successful AD timings',
        'דגימות זמן AD מוצלחות',
        'عينات وقت AD الناجحة',
      ),
      'avgAdLatencySeconds': (
        'Average AD completion (seconds)',
        'משך ממוצע עד השלמת AD (שניות)',
        'متوسط إكمال AD (بالثواني)',
      ),
      'expired': ('Expired', 'פג תוקף', 'منتهية الصلاحية'),
      'bookings': ('Bookings', 'הזמנות', 'الحجوزات'),
      'pending': ('Pending', 'ממתינות', 'قيد الانتظار'),
      'processing': ('Processing', 'בטיפול', 'قيد المعالجة'),
      'failed': ('Failed', 'נכשלו', 'فاشلة'),
      'synced': ('Synced', 'סונכרנו', 'تمت المزامنة'),
    };
    final label = labels[key];
    return label == null ? key : _text(label.$1, label.$2, label.$3);
  }

  Future<void> _selectCustomRange() async {
    final today = DateTime.now();
    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: today,
      initialDateRange: DateTimeRange(
        start: today.subtract(const Duration(days: 6)),
        end: today,
      ),
    );
    if (!mounted || result == null) return;
    if (result.end.difference(result.start).inDays >= 366) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _text(
              'Maximum range is 366 days',
              'טווח מרבי: 366 ימים',
              'الحد الأقصى 366 يومًا',
            ),
          ),
        ),
      );
      return;
    }
    setState(() {
      _registrationIndex = -1;
      _filter = (
        range: 'custom',
        start: _date(result.start),
        end: _date(result.end),
        platform: _filter.platform,
        department: _filter.department,
      );
    });
  }

  void _applyDepartment() {
    final value = _departmentController.text.trim();
    if (RegExp(r'[\x00-\x1f\x7f]').hasMatch(value)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(_text('Invalid department', 'מחלקה לא תקינה', 'قسم غير صالح')),
      ));
      return;
    }
    setState(() {
      _filter = (range: _filter.range, start: _filter.start, end: _filter.end,
        platform: _filter.platform, department: value.isEmpty ? null : value);
    });
  }

  Future<void> _export(DashboardData data, bool json) async {
    final heatmap = ref.read(dashboardHeatmapProvider(_filter)).value;
    final values = <String, Object>{
      'range': _filter.range,
      if (_filter.start != null) 'start': _filter.start!,
      if (_filter.end != null) 'end': _filter.end!,
      if (_filter.platform != null) 'platform': _filter.platform!,
      if (_filter.department != null) 'department': _filter.department!,
      'total': data.total,
      'approved': data.approved,
      'statusZero': data.statusZero,
      'registered': data.registered,
      'previousRegistered': data.previousRegistered,
      if (data.registeredToday != null) 'registeredToday': data.registeredToday!,
      if (data.registeredLast7Days != null) 'registeredLast7Days': data.registeredLast7Days!,
      if (data.registeredLast30Days != null) 'registeredLast30Days': data.registeredLast30Days!,
      'registration': data.registration
          .map((point) => {'day': point.day, 'registered': point.count})
          .toList(),
      'sections': data.sections,
      'unmeasured': data.unmeasured,
      'messageHeatmap':
          heatmap
              ?.map(
                (cell) => {
                  'weekday': cell.weekday,
                  'hour': cell.hour,
                  'sent': cell.sent,
                },
              )
              .toList() ??
          'unavailable',
    };
    final String output;
    if (json) {
      output = const JsonEncoder.withIndent('  ').convert(values);
    } else {
      String csvCell(String value) {
        final safe = RegExp(r'^\s*[=+\-@]').hasMatch(value) ? "'$value" : value;
        return '"${safe.replaceAll('"', '""')}"';
      }
      final lines = <String>[
        'metric,value',
        'range,${csvCell(_filter.range)}',
        if (_filter.start != null) 'start,${csvCell(_filter.start!)}',
        if (_filter.end != null) 'end,${csvCell(_filter.end!)}',
        if (_filter.platform != null) 'platform,${csvCell(_filter.platform!)}',
        if (_filter.department != null) 'department,${csvCell(_filter.department!)}',
        'total,${data.total}',
        'approved,${data.approved}',
        'status_zero,${data.statusZero}',
        'registered,${data.registered}',
        'previous_registered,${data.previousRegistered}',
        if (data.registeredToday != null) 'registered_today,${data.registeredToday}',
        if (data.registeredLast7Days != null) 'registered_last_7_days,${data.registeredLast7Days}',
        if (data.registeredLast30Days != null) 'registered_last_30_days,${data.registeredLast30Days}',
        '',
        'date,registered',
        ...data.registration.map((point) => '${point.day},${point.count}'),
        '',
        'section_metric,value',
        ...data.sections.entries.expand(
          (section) => section.value == null
              ? ['${csvCell(section.key)},unavailable']
              : section.value!.entries.map(
                  (value) => '${csvCell('${section.key}_${value.key}')},${value.value}',
                ),
        ),
        ...data.unmeasured.map((name) => '${csvCell(name)},not_collected'),
        '',
        'weekday_utc,hour_utc,messages_sent',
        if (heatmap == null)
          'unavailable'
        else
          ...heatmap.map((cell) => '${cell.weekday},${cell.hour},${cell.sent}'),
      ];
      output = lines.join('\r\n');
    }
    try {
      await FilePicker.saveFile(
        fileName: 'analytics.${json ? 'json' : 'csv'}',
        bytes: Uint8List.fromList(utf8.encode(output)),
        mimeType: json ? 'application/json' : 'text/csv',
      );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_text('Export failed', 'הייצוא נכשל', 'فشل التصدير')),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final language = Localizations.localeOf(context).languageCode;
    final rtl = language == 'he' || language == 'ar';
    if (!ref.watch(analyticsAccessProvider)) {
      return Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: Scaffold(
          appBar: AppBar(),
          body: Center(
            child: Text(_text('Access denied', 'הגישה נדחתה', 'تم رفض الوصول')),
          ),
        ),
      );
    }
    final result = ref.watch(dashboardDataProvider(_filter));
    final data = result.value;
    return Directionality(
      textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(
          title: Text(
            _text('Executive activity', 'פעילות ניהולית', 'النشاط الإداري'),
          ),
          actions: [
            if (data != null)
              PopupMenuButton<bool>(
                tooltip: _text('Export', 'ייצוא', 'تصدير'),
                onSelected: (json) => unawaited(_export(data, json)),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: false, child: Text('CSV')),
                  PopupMenuItem(value: true, child: Text('JSON')),
                ],
              ),
          ],
        ),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Theme.of(context).colorScheme.surfaceContainerLow,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: math.min(250, MediaQuery.sizeOf(context).height * 0.4)),
                child: SingleChildScrollView(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final item in [
                          ('today', _text('Today', 'היום', 'اليوم')),
                          ('7d', _text('Last 7 days', '7 ימים', 'آخر 7 أيام')),
                          ('30d', _text('Last 30 days', '30 ימים', 'آخر 30 يومًا')),
                        ])
                          ChoiceChip(
                            label: Text(item.$2),
                            selected: _filter.range == item.$1,
                            onSelected: (_) => setState(() {
                              _registrationIndex = -1;
                              _filter = (range: item.$1, start: null, end: null,
                                platform: _filter.platform, department: _filter.department);
                            }),
                          ),
                        ActionChip(
                          label: Text(
                            _filter.range == 'custom'
                                ? '${_filter.start} – ${_filter.end}'
                                : _text('Custom', 'מותאם', 'مخصص'),
                          ),
                          onPressed: _selectCustomRange,
                        ),
                        DropdownButton<String>(
                          value: _filter.platform ?? '',
                          hint: Text(_text('Client platform', 'פלטפורמת לקוח', 'منصة العميل')),
                          items: [
                            DropdownMenuItem(value: '', child: Text(_text('All platforms', 'כל הפלטפורמות', 'كل المنصات'))),
                            for (final platform in ['android', 'ios', 'web', 'windows', 'macos', 'linux', 'fuchsia'])
                              DropdownMenuItem(value: platform, child: Text(platform)),
                          ],
                          onChanged: (value) => setState(() {
                            _filter = (range: _filter.range, start: _filter.start, end: _filter.end,
                              platform: value == null || value.isEmpty ? null : value,
                              department: _filter.department);
                          }),
                        ),
                        SizedBox(
                          width: 200,
                          child: TextField(
                            controller: _departmentController,
                            maxLength: 64,
                            decoration: InputDecoration(
                              labelText: _text('Helpdesk department', 'מחלקת מוקד', 'قسم الدعم'),
                              counterText: '',
                            ),
                            onSubmitted: (_) => _applyDepartment(),
                          ),
                        ),
                        IconButton(
                          tooltip: _text('Apply department', 'החל מחלקה', 'تطبيق القسم'),
                          onPressed: _applyDepartment,
                          icon: const Icon(Icons.check),
                        ),
                        FilterChip(
                          avatar: Icon(_live ? Icons.sync : Icons.pause, size: 18),
                          label: Text(
                            _live
                                ? _text('Live', 'חי', 'مباشر')
                                : _text('Paused', 'מושהה', 'متوقف'),
                          ),
                          selected: _live,
                          onSelected: (value) => setState(() => _live = value),
                        ),
                        IconButton(
                          tooltip: _text('Refresh', 'רענון', 'تحديث'),
                          onPressed: () {
                            ref.invalidate(dashboardDataProvider(_filter));
                            ref.invalidate(dashboardHeatmapProvider(_filter));
                          },
                          icon: const Icon(Icons.refresh),
                        ),
                        Text(_text(
                          'Platform filters platform and version counts; department filters helpdesk metrics only.',
                          'הפלטפורמה מסננת ספירות פלטפורמות וגרסאות; המחלקה מסננת מדדי מוקד בלבד.',
                          'تصفّي المنصة أعداد المنصات والإصدارات؛ ويصفّي القسم مقاييس الدعم فقط.',
                        )),
                        if (_filter.department != null)
                          Text('${_text('Applied department', 'מחלקה פעילה', 'القسم المطبّق')}: ${_filter.department}'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: result.when(
                loading: _buildSkeleton,
                error: (error, stack) => Center(
                  child: Text(
                    _text(
                      'Unable to load analytics',
                      'לא ניתן לטעון נתונים',
                      'تعذر تحميل البيانات',
                    ),
                  ),
                ),
                data: (data) => _buildContent(data),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSkeleton() {
    final color = Theme.of(context).colorScheme.surfaceContainerHighest;
    return Semantics(
      label: _text('Loading analytics', 'טוען נתונים', 'جار تحميل البيانات'),
      liveRegion: true,
      child: ExcludeSemantics(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var index = 0; index < 4; index++)
                  Container(
                    width: 180,
                    height: 110,
                    decoration: BoxDecoration(
                      color: color,
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Container(
              height: 180,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildContent(DashboardData data) {
    final theme = Theme.of(context);
    final selectedIndex = data.registration.isEmpty
        ? -1
        : _registrationIndex.clamp(0, data.registration.length - 1);
    final cards = <(String, int, IconData, int?)>[
      (
        _text('Total subscribers', 'כלל הרשומים', 'إجمالي المشتركين'),
        data.total,
        Icons.people_outline,
        null,
      ),
      (
        _text('Approved status', 'סטטוס מאושר', 'الحالة المعتمدة'),
        data.approved,
        Icons.verified_user_outlined,
        null,
      ),
      (
        _text(
          'Status 0 / no exception',
          'סטטוס 0 ללא חריג',
          'الحالة 0 دون استثناء',
        ),
        data.statusZero,
        Icons.person_outline,
        null,
      ),
      (
        _text('New in period', 'נרשמו בתקופה', 'مسجلون خلال الفترة'),
        data.registered,
        Icons.person_add_alt,
        data.registered - data.previousRegistered,
      ),
      if (data.registeredToday case final count?)
        (_text('New today (UTC)', 'נרשמו היום (UTC)', 'الجدد اليوم (UTC)'), count, Icons.today, null),
      if (data.registeredLast7Days case final count?)
        (_text('New last 7 days (UTC)', 'נרשמו ב־7 ימים (UTC)', 'الجدد آخر 7 أيام (UTC)'), count, Icons.date_range, null),
      if (data.registeredLast30Days case final count?)
        (_text('New last 30 days (UTC)', 'נרשמו ב־30 ימים (UTC)', 'الجدد آخر 30 يومًا (UTC)'), count, Icons.calendar_month, null),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1000
            ? 4
            : constraints.maxWidth >= 600
            ? 2
            : 1;
        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(
              _text('Overview', 'סקירה כללית', 'نظرة عامة'),
              style: theme.textTheme.headlineSmall,
            ),
            const SizedBox(height: 8),
            Text(
              _text(
                'Current status counts; registrations use UTC calendar days.',
                'נתוני הסטטוס עדכניים; הרישום מוצג לפי ימים ב־UTC.',
                'أعداد الحالة الحالية؛ التسجيل حسب أيام UTC.',
              ),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
            GridView.count(
              crossAxisCount: columns,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              mainAxisExtent: 140,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (final card in cards)
                  Card.outlined(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(card.$3, color: theme.colorScheme.primary),
                          const Spacer(),
                          TweenAnimationBuilder<double>(
                            tween: Tween(begin: 0, end: card.$2.toDouble()),
                            duration: const Duration(milliseconds: 350),
                            builder: (_, value, __) => Text(
                              value.round().toString(),
                              style: theme.textTheme.headlineMedium,
                            ),
                          ),
                          Text(card.$1, style: theme.textTheme.labelLarge),
                          if (card.$4 case final delta?)
                            Text(
                              '${delta >= 0 ? '+' : ''}$delta ${_text('vs previous period', 'לעומת התקופה הקודמת', 'مقارنة بالفترة السابقة')}',
                              style: theme.textTheme.labelSmall,
                            ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 20),
            Card.outlined(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _text(
                        'Registrations by day',
                        'רישומים לפי יום',
                        'التسجيلات اليومية',
                      ),
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 18),
                    LayoutBuilder(
                      builder: (context, constraints) => GestureDetector(
                        key: const ValueKey('registration-chart'),
                        behavior: HitTestBehavior.opaque,
                        onTapDown: data.registration.isEmpty ? null : (details) {
                          final max = data.registration.length - 1;
                          final position = constraints.maxWidth > 0
                              ? details.localPosition.dx / constraints.maxWidth : 0.0;
                          setState(() => _registrationIndex = (position * max).round().clamp(0, max));
                        },
                        child: Semantics(
                          label: _text(
                            'Registration trend chart',
                            'תרשים מגמת רישום',
                            'مخطط التسجيل',
                          ),
                          child: SizedBox(
                            height: 150,
                            width: double.infinity,
                            child: CustomPaint(
                              painter: _RegistrationPainter(
                                data.registration,
                                theme.colorScheme.primary,
                                selectedIndex,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (data.registration.isNotEmpty)
                      Directionality(
                        textDirection: TextDirection.ltr,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(data.registration.first.day),
                            Text(data.registration.last.day),
                          ],
                        ),
                      ),
                    if (selectedIndex >= 0) ...[
                      Text(
                        '${data.registration[selectedIndex].day}: ${data.registration[selectedIndex].count}',
                        key: const ValueKey('registration-selection'),
                      ),
                      if (data.registration.length > 1)
                        Semantics(
                          label: _text('Select registration day', 'בחירת יום רישום', 'اختيار يوم التسجيل'),
                          child: Directionality(
                            textDirection: TextDirection.ltr,
                            child: Slider(
                              key: const ValueKey('registration-slider'),
                              value: selectedIndex.toDouble(),
                              max: (data.registration.length - 1).toDouble(),
                              divisions: data.registration.length - 1,
                              label: '${data.registration[selectedIndex].day}: ${data.registration[selectedIndex].count}',
                              semanticFormatterCallback: (value) {
                                final point = data.registration[value.round()];
                                return '${point.day}: ${point.count}';
                              },
                              onChanged: (value) => setState(() => _registrationIndex = value.round()),
                            ),
                          ),
                        ),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            _buildHeatmap(),
            const SizedBox(height: 16),
            if (data.unmeasured.isNotEmpty)
              Card.outlined(
                child: ExpansionTile(
                  title: Text(_text('Metrics not collected', 'מדדים שאינם נאספים', 'مقاييس غير مجمعة')),
                  subtitle: Text(_text(
                    'These metrics are not available; they are not zero.',
                    'המדדים אינם זמינים; אין פירוש הדבר שערכם אפס.',
                    'هذه المقاييس غير متاحة، وليست صفراً.',
                  )),
                  children: data.unmeasured.map((key) => ListTile(
                    title: Text(_unmeasuredLabel(key)),
                  )).toList(),
                ),
              ),
            if (data.sections['passwordReset'] case final reset?)
              _buildResetStages(reset),
            if (data.sections['messages'] case final messages?)
              _buildMessageChart(messages),
            for (final section in [
              (
                'activity',
                _text(
                  'Activity (since collection started)',
                  'פעילות (מאז תחילת האיסוף)',
                  'النشاط منذ بدء الجمع',
                ),
              ),
              (
                'platforms',
                _text(
                  'Reporting platforms (users may overlap)',
                  'פלטפורמות מדווחות (תיתכן חפיפה)',
                  'المنصات المبلّغ عنها (قد يتكرر المستخدم)',
                ),
              ),
              (
                'versions',
                _text(
                  'Reported app versions (users may overlap)',
                  'גרסאות אפליקציה מדווחות (תיתכן חפיפה)',
                  'إصدارات التطبيق المبلّغ عنها (قد يتكرر المستخدم)',
                ),
              ),
              (
                'scanner',
                _text(
                  'Scanner reports (online only)',
                  'דיווחי סריקה (בחיבור בלבד)',
                  'تقارير المسح (عبر الاتصال فقط)',
                ),
              ),
              (
                'uploadScans',
                _text('Upload inspections (includes thumbnails)', 'בדיקות העלאה (כולל תמונות ממוזערות)', 'فحوصات الرفع (تشمل الصور المصغرة)'),
              ),
              (
                'clientOutbox',
                _text(
                  'Client outbox (reports under 10 minutes)',
                  'תור לקוח (דיווחים עד 10 דקות)',
                  'قائمة العميل (تقارير أقل من 10 دقائق)',
                ),
              ),
              (
                'pushAttempts',
                _text(
                  'Push attempts (accepted, not delivered)',
                  'ניסיונות דחיפה (התקבלו, לא בהכרח נמסרו)',
                  'محاولات الدفع (مقبولة، لا تعني التسليم)',
                ),
              ),
              (
                'workerStream',
                _text('Worker stream (current snapshot)', 'זרם עובדים (מצב נוכחי)', 'دفق العمال (الحالة الحالية)'),
              ),
              (
                'fcmQueue',
                _text('FCM queue (current snapshot)', 'תור FCM (מצב נוכחי)', 'قائمة FCM (الحالة الحالية)'),
              ),
              (
                'pushClientEvents',
                _text(
                  'Push client reports (online only)',
                  'דיווחי דחיפה מהלקוח (בחיבור בלבד)',
                  'تقارير الدفع من العميل (عبر الاتصال فقط)',
                ),
              ),
              (
                'httpHealth',
                _text('HTTP health (bucketed latency)', 'מצב HTTP (זמני תגובה מקובצים)', 'حالة HTTP (زمن الاستجابة التقريبي)'),
              ),
              (
                'messageReadLatency',
                _text('Read latency for messages with receipts', 'זמן קריאה להודעות עם אישור', 'زمن قراءة الرسائل ذات الإيصالات'),
              ),
              ('messages', _text('Messages', 'הודעות', 'الرسائل')),
              ('helpdesk', _text('Helpdesk', 'מוקד תמיכה', 'الدعم الفني')),
              (
                'helpdeskSla',
                _text('Helpdesk SLA (configured policy)', 'SLA מוקד (מדיניות מוגדרת)', 'SLA الدعم (السياسة المحددة)'),
              ),
              (
                'helpdeskFirstNote',
                _text('Time to first non-creator note', 'זמן עד להערה ראשונה מגורם אחר', 'الوقت حتى أول ملاحظة من غير المنشئ'),
              ),
              (
                'helpdeskResolution',
                _text('Time to latest terminal status', 'זמן עד לסטטוס סופי אחרון', 'الوقت حتى آخر حالة نهائية'),
              ),
              (
                'helpdeskDepartments',
                _text(
                  'All tickets by department (top 100)',
                  'כל הקריאות לפי מחלקה (100 מובילות)',
                  'كل الطلبات حسب القسم (أعلى 100)',
                ),
              ),
              (
                'passwordReset',
                _text(
                  'Password resets',
                  'איפוסי סיסמה',
                  'إعادة تعيين كلمات المرور',
                ),
              ),
              (
                'resetErrors',
                _text(
                  'AD failures by error code (top 100)',
                  'כשלי AD לפי קוד שגיאה (100 מובילים)',
                  'إخفاقات AD حسب رمز الخطأ (أعلى 100)',
                ),
              ),
              ('shuttle', _text('Shuttle', 'הסעות', 'النقل')),
              (
                'shuttleBacklog',
                _text('Current shuttle outbox backlog', 'תור סנכרון הסעות נוכחי', 'قائمة مزامنة النقل الحالية'),
              ),
              (
                'shuttleOperations',
                _text('Recorded shuttle operations orders', 'הזמנות תפעול הסעות שנרשמו', 'طلبات تشغيل النقل المسجلة'),
              ),
              (
                'shuttleOperationsBacklog',
                _text('Current shuttle operations outbox', 'תור תפעול הסעות נוכחי', 'قائمة تشغيل النقل الحالية'),
              ),
            ])
              Card.outlined(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(section.$2, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 8),
                      if (data.sections[section.$1] == null)
                        Text(
                          _text(
                            'Data unavailable',
                            'הנתונים אינם זמינים',
                            'البيانات غير متاحة',
                          ),
                        )
                      else if (data.sections[section.$1]!.isEmpty)
                        Text(_text('No records', 'אין נתונים', 'لا توجد سجلات'))
                      else
                        Wrap(
                          spacing: 16,
                          runSpacing: 8,
                          children: data.sections[section.$1]!.entries
                              .map(
                                (entry) => Chip(
                                  label: Text(
                                    '${_metricLabel(entry.key)}: ${entry.value}',
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 16),
            _buildDetails(),
            const SizedBox(height: 16),
            Text(
              _text(
                'Other operational telemetry is not yet available.',
                'נתוני פעילות נוספים אינם זמינים עדיין.',
                'بيانات التشغيل الأخرى غير متاحة بعد.',
              ),
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildHeatmap() {
    final theme = Theme.of(context);
    final result = ref.watch(dashboardHeatmapProvider(_filter));
    final weekdays = [
      _text('Mon', 'ב׳', 'الاثنين'),
      _text('Tue', 'ג׳', 'الثلاثاء'),
      _text('Wed', 'ד׳', 'الأربعاء'),
      _text('Thu', 'ה׳', 'الخميس'),
      _text('Fri', 'ו׳', 'الجمعة'),
      _text('Sat', 'ש׳', 'السبت'),
      _text('Sun', 'א׳', 'الأحد'),
    ];
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _text(
                'Message peak hours (UTC)',
                'שעות שיא בהודעות (UTC)',
                'ساعات ذروة الرسائل (UTC)',
              ),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            result.when(
              loading: () => const LinearProgressIndicator(),
              error: (_, _) => Text(
                _text(
                  'Data unavailable',
                  'הנתונים אינם זמינים',
                  'البيانات غير متاحة',
                ),
              ),
              data: (cells) {
                final maximum = math.max(
                  1,
                  cells.map((cell) => cell.sent).reduce(math.max),
                );
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Directionality(
                    textDirection: TextDirection.ltr,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const SizedBox(width: 55),
                            for (var hour = 0; hour < 24; hour++)
                              SizedBox(
                                width: 24,
                                child: Text(
                                  hour % 3 == 0 ? '$hour' : '',
                                  style: theme.textTheme.labelSmall,
                                ),
                              ),
                          ],
                        ),
                        for (var day = 0; day < 7; day++)
                          Row(
                            children: [
                              SizedBox(
                                width: 55,
                                child: Text(
                                  weekdays[day],
                                  style: theme.textTheme.labelSmall,
                                ),
                              ),
                              for (var hour = 0; hour < 24; hour++)
                                Tooltip(
                                  message:
                                      '${weekdays[day]} ${hour.toString().padLeft(2, '0')}:00 UTC: ${cells[day * 24 + hour].sent}',
                                  child: Semantics(
                                    label:
                                        '${weekdays[day]} $hour UTC: ${cells[day * 24 + hour].sent}',
                                    child: Container(
                                      width: 22,
                                      height: 22,
                                      margin: const EdgeInsets.all(1),
                                      decoration: BoxDecoration(
                                        color: Color.lerp(
                                          theme
                                              .colorScheme
                                              .surfaceContainerHighest,
                                          theme.colorScheme.primary,
                                          cells[day * 24 + hour].sent / maximum,
                                        ),
                                        borderRadius: BorderRadius.circular(3),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessageChart(Map<String, int> counts) {
    final theme = Theme.of(context);
    const keys = ['sent', 'delivered', 'read', 'unread'];
    if (keys.any((key) => !counts.containsKey(key)) ||
        counts['read']! + counts['unread']! != counts['sent']!) {
      return Card.outlined(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _text(
              'Message chart unavailable',
              'תרשים ההודעות אינו זמין',
              'مخطط الرسائل غير متاح',
            ),
          ),
        ),
      );
    }
    final sent = counts['sent']!;
    final read = counts['read']!;
    final unread = counts['unread']!;
    final delivered = counts['delivered']!;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _text(
                'Message receipt status',
                'סטטוס מסירת הודעות',
                'حالة تسليم الرسائل',
              ),
              style: theme.textTheme.titleLarge,
            ),
            Text(
              _text(
                'Counts are per message record; receipt categories may overlap.',
                'הספירה לפי רשומות הודעה; קטגוריות המסירה עשויות לחפוף.',
                'الأعداد لكل سجل رسالة وقد تتداخل فئات التسليم.',
              ),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            Text(
              '${_metricLabel('sent')}: $sent  ·  ${_metricLabel('delivered')}: $delivered',
            ),
            const SizedBox(height: 6),
            LinearProgressIndicator(
              value: sent == 0 ? 0 : (delivered / sent).clamp(0, 1).toDouble(),
            ),
            const SizedBox(height: 12),
            Semantics(
              label:
                  '${_metricLabel('read')}: $read, ${_metricLabel('unread')}: $unread',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 12,
                  child: sent == 0
                      ? ColoredBox(
                          color: theme.colorScheme.surfaceContainerHighest,
                        )
                      : Row(
                          children: [
                            if (read > 0)
                              Expanded(
                                flex: read,
                                child: ColoredBox(
                                  color: theme.colorScheme.primary,
                                ),
                              ),
                            if (unread > 0)
                              Expanded(
                                flex: unread,
                                child: ColoredBox(
                                  color: theme.colorScheme.tertiary,
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${_metricLabel('read')}: $read  ·  ${_metricLabel('unread')}: $unread',
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResetStages(Map<String, int> counts) {
    final theme = Theme.of(context);
    const stages = [
      'requested',
      'birthYearVerified',
      'smsVerified',
      'encrypted',
      'adSuccess',
    ];
    if (stages.any((key) => !counts.containsKey(key))) {
      return Card.outlined(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            _text(
              'Reset stage data unavailable',
              'נתוני שלבי האיפוס אינם זמינים',
              'بيانات مراحل إعادة التعيين غير متاحة',
            ),
          ),
        ),
      );
    }
    final total = counts['requested']!;
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _text('Reset stages', 'שלבי איפוס', 'مراحل إعادة التعيين'),
              style: theme.textTheme.titleLarge,
            ),
            Text(
              _text(
                'Current flags for the selected cohort, not conversion rates.',
                'נתונים עדכניים לתקופה שנבחרה, לא שיעורי המרה.',
                'الحالات الحالية للفترة المحددة، وليست معدلات تحويل.',
              ),
              style: theme.textTheme.bodySmall,
            ),
            for (final key in stages)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Row(
                  children: [
                    Expanded(flex: 2, child: Text(_metricLabel(key))),
                    Expanded(
                      flex: 3,
                      child: LinearProgressIndicator(
                        value: total == 0
                            ? 0
                            : (counts[key]! / total).clamp(0, 1).toDouble(),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text('${counts[key]}'),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetails() {
    return Card.outlined(
      child: ExpansionTile(
        title: Text(
          _text('Operations details', 'פירוט תפעולי', 'تفاصيل التشغيل'),
        ),
        children: [
          DefaultTabController(
            length: 6,
            child: Column(
              children: [
                TabBar(
                  isScrollable: true,
                  tabs: [
                    Tab(
                      text: _text(
                        'Failed resets',
                        'איפוסים שנכשלו',
                        'إعادة تعيين فاشلة',
                      ),
                    ),
                    Tab(
                      text: _text(
                        'Stuck outbox',
                        'תורים תקועים',
                        'الطلبات العالقة',
                      ),
                    ),
                    Tab(text: _text('Workers', 'עובדים', 'العمّال')),
                    Tab(text: _text('HTTP errors', 'שגיאות HTTP', 'أخطاء HTTP')),
                    Tab(text: _text('Worker heartbeats', 'פעימות עובדים', 'نبضات العمال')),
                    Tab(
                      text: _text(
                        'User activity',
                        'פעילות משתמש',
                        'نشاط المستخدم',
                      ),
                    ),
                  ],
                ),
                SizedBox(
                  height: 320,
                  child: TabBarView(
                    children: [
                      _detailResults('failed-resets'),
                      _detailResults('stuck-outbox'),
                      _detailResults('workers'),
                      _detailResults('http-errors'),
                      _detailResults('worker-heartbeats'),
                      Column(
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: TextField(
                              controller: _userController,
                              keyboardType: TextInputType.phone,
                              decoration: InputDecoration(
                                labelText: _text(
                                  'Phone number',
                                  'מספר טלפון',
                                  'رقم الهاتف',
                                ),
                                suffixIcon: IconButton(
                                  icon: const Icon(Icons.search),
                                  onPressed: () => setState(() {
                                    _lookupUser = _userController.text.trim();
                                  }),
                                ),
                              ),
                              onSubmitted: (value) =>
                                  setState(() => _lookupUser = value.trim()),
                            ),
                          ),
                          Expanded(
                            child: _lookupUser == null
                                ? Center(
                                    child: Text(
                                      _text(
                                        'Enter a phone number',
                                        'הזינו מספר טלפון',
                                        'أدخل رقم هاتف',
                                      ),
                                    ),
                                  )
                                : _detailResults(
                                    'user-activity',
                                    userId: _lookupUser,
                                  ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _detailResults(String kind, {String? userId}) {
    if (kind == 'user-activity' &&
        !RegExp(r'^05\d{8}$').hasMatch(userId ?? '')) {
      return Center(
        child: Text(
          _text(
            'Invalid phone number',
            'מספר טלפון לא תקין',
            'رقم الهاتف غير صالح',
          ),
        ),
      );
    }
    final result = ref.watch(
      dashboardDetailProvider((kind: kind, filter: _filter, userId: userId)),
    );
    return result.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => Center(
        child: Text(
          _text(
            'Data unavailable',
            'הנתונים אינם זמינים',
            'البيانات غير متاحة',
          ),
        ),
      ),
      data: (data) {
        final rows = <Map<String, dynamic>>[];
        var unavailable = false;
        if (kind == 'workers') {
          final workers = data['workers'] as Map<String, dynamic>;
          rows.addAll(
            workers.entries.map(
              (entry) => {
                'worker': entry.key,
                ...(entry.value as Map<String, dynamic>),
              },
            ),
          );
        } else if (kind == 'stuck-outbox') {
          final sections = data['sections'] as Map<String, dynamic>;
          for (final entry in sections.entries) {
            final section = entry.value as Map<String, dynamic>;
            if (section['available'] != true) {
              unavailable = true;
              continue;
            }
            rows.addAll(
              (section['rows'] as List<dynamic>).map(
                (row) => {
                  'source': entry.key,
                  ...(row as Map<String, dynamic>),
                },
              ),
            );
          }
        } else {
          rows.addAll(
            (data['rows'] as List<dynamic>).cast<Map<String, dynamic>>(),
          );
        }
        if (rows.isEmpty) {
          return Center(
            child: Text(
              unavailable
                  ? _text(
                      'Data unavailable',
                      'הנתונים אינם זמינים',
                      'البيانات غير متاحة',
                    )
                  : _text('No records', 'אין נתונים', 'لا توجد سجلات'),
            ),
          );
        }
        return ListView(
          children: [
            if (unavailable)
              ListTile(
                title: Text(
                  _text(
                    'Some data is unavailable',
                    'חלק מהנתונים אינם זמינים',
                    'بعض البيانات غير متاحة',
                  ),
                ),
              ),
            for (final row in rows)
              ListTile(
                title: Text(
                  row.entries
                      .map((entry) => '${entry.key}: ${entry.value ?? '—'}')
                      .join('  ·  '),
                ),
                trailing: kind == 'http-errors' && row['CorrelationId'] is String
                    ? IconButton(
                        tooltip: _text('Copy correlation ID', 'העתקת מזהה מעקב', 'نسخ معرف التتبع'),
                        icon: const Icon(Icons.copy),
                        onPressed: () => Clipboard.setData(
                          ClipboardData(text: row['CorrelationId'] as String),
                        ),
                      )
                    : null,
              ),
          ],
        );
      },
    );
  }
}

class _RegistrationPainter extends CustomPainter {
  final List<RegistrationPoint> points;
  final Color color;
  final int selectedIndex;

  _RegistrationPainter(this.points, this.color, this.selectedIndex);

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final maxValue = math.max(
      1,
      points.map((point) => point.count).reduce(math.max),
    );
    final path = Path();
    for (var index = 0; index < points.length; index++) {
      final x = points.length == 1
          ? size.width / 2
          : size.width * index / (points.length - 1);
      final y =
          size.height - (points[index].count / maxValue) * (size.height - 4);
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    if (points.length > 1) {
      final area = Path.from(path)
        ..lineTo(size.width, size.height)
        ..lineTo(0, size.height)
        ..close();
      canvas.drawPath(area, Paint()..color = color.withValues(alpha: 0.18));
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
    if (selectedIndex >= 0 && selectedIndex < points.length) {
      final x = points.length == 1 ? size.width / 2 : size.width * selectedIndex / (points.length - 1);
      final y = size.height - (points[selectedIndex].count / maxValue) * (size.height - 4);
      canvas.drawCircle(Offset(x, y), 4, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(covariant _RegistrationPainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.color != color ||
      oldDelegate.selectedIndex != selectedIndex;
}
