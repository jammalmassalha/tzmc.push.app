import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/dashboard_data.dart';

class AnalyticsDashboardScreen extends ConsumerStatefulWidget {
  const AnalyticsDashboardScreen({super.key});

  @override
  ConsumerState<AnalyticsDashboardScreen> createState() =>
      _AnalyticsDashboardScreenState();
}

class _AnalyticsDashboardScreenState
    extends ConsumerState<AnalyticsDashboardScreen> {
  DashboardFilter _filter = (range: '7d', start: null, end: null);
  bool _live = true;
  Timer? _timer;
  final _userController = TextEditingController();
  String? _lookupUser;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) {
      if (_live && ref.read(analyticsAccessProvider)) {
        ref.invalidate(dashboardDataProvider(_filter));
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _userController.dispose();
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

  String _date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String _metricLabel(String key) {
    final labels = <String, (String, String, String)>{
      'dau': ('Daily active', 'פעילים יומיים', 'نشط يوميًا'),
      'wau': ('Weekly active', 'פעילים שבועיים', 'نشط أسبوعيًا'),
      'mau': ('Monthly active', 'פעילים חודשיים', 'نشط شهريًا'),
      'smsLogins': ('SMS logins', 'כניסות SMS', 'دخول SMS'),
      'windowsLogins': ('Windows logins', 'כניסות Windows', 'دخول Windows'),
      'sent': ('Messages sent', 'הודעות שנשלחו', 'رسائل مرسلة'),
      'delivered': ('Delivered records', 'מסירות שנרשמו', 'عمليات التسليم المسجلة'),
      'read': ('Read records', 'קריאות שנרשמו', 'عمليات القراءة المسجلة'),
      'unread': ('Unread records', 'רשומות שלא נקראו', 'سجلات غير مقروءة'),
      'grouped': ('Group messages', 'הודעות בקבוצות', 'رسائل المجموعات'),
      'attachments': ('With attachments', 'עם קבצים מצורפים', 'مع مرفقات'),
      'tickets': ('Tickets', 'קריאות', 'الطلبات'),
      'terminal': ('Resolved/closed', 'טופלו או נסגרו', 'تم حلها أو إغلاقها'),
      'open': ('Open', 'פתוחות', 'مفتوحة'),
      'requested': ('Requested', 'בקשות', 'الطلبات'),
      'birthYearVerified': ('Birth year verified', 'שנת לידה אומתה', 'تم التحقق من سنة الميلاد'),
      'smsVerified': ('SMS verified', 'SMS אומת', 'تم التحقق من SMS'),
      'encrypted': ('Encrypted', 'הוצפנו', 'مشفرة'),
      'adSuccess': ('AD successful', 'AD הצליח', 'نجاح AD'),
      'adFailed': ('AD failed', 'AD נכשל', 'فشل AD'),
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
      _filter = (
        range: 'custom',
        start: _date(result.start),
        end: _date(result.end),
      );
    });
  }

  Future<void> _export(DashboardData data, bool json) async {
    final values = <String, Object>{
      'range': _filter.range,
      if (_filter.start != null) 'start': _filter.start!,
      if (_filter.end != null) 'end': _filter.end!,
      'total': data.total,
      'approved': data.approved,
      'statusZero': data.statusZero,
      'registered': data.registered,
      'registration': data.registration
          .map((point) => {'day': point.day, 'registered': point.count})
          .toList(),
      'sections': data.sections,
    };
    final String output;
    if (json) {
      output = const JsonEncoder.withIndent('  ').convert(values);
    } else {
      final lines = <String>[
        'metric,value',
        'total,${data.total}',
        'approved,${data.approved}',
        'status_zero,${data.statusZero}',
        'registered,${data.registered}',
        '',
        'date,registered',
        ...data.registration.map((point) => '${point.day},${point.count}'),
        '',
        'section_metric,value',
        ...data.sections.entries.expand(
          (section) => section.value == null
              ? ['${section.key},unavailable']
              : section.value!.entries.map(
                  (value) => '${section.key}_${value.key},${value.value}',
                ),
        ),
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
                          _filter = (range: item.$1, start: null, end: null);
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
                      onPressed: () =>
                          ref.invalidate(dashboardDataProvider(_filter)),
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: result.when(
                loading: () => const Center(child: CircularProgressIndicator()),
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

  Widget _buildContent(DashboardData data) {
    final theme = Theme.of(context);
    final cards = [
      (
        _text('Total subscribers', 'כלל הרשומים', 'إجمالي المشتركين'),
        data.total,
        Icons.people_outline,
      ),
      (
        _text('Approved status', 'סטטוס מאושר', 'الحالة المعتمدة'),
        data.approved,
        Icons.verified_user_outlined,
      ),
      (
        _text(
          'Status 0 / no exception',
          'סטטוס 0 ללא חריג',
          'الحالة 0 دون استثناء',
        ),
        data.statusZero,
        Icons.person_outline,
      ),
      (
        _text('New in period', 'נרשמו בתקופה', 'مسجلون خلال الفترة'),
        data.registered,
        Icons.person_add_alt,
      ),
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
                    Semantics(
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
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (data.registration.isNotEmpty)
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(data.registration.first.day),
                          Text(data.registration.last.day),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),
            for (final section in [
              (
                'activity',
                _text(
                  'Activity (since collection started)',
                  'פעילות (מאז תחילת האיסוף)',
                  'النشاط منذ بدء الجمع',
                ),
              ),
              ('messages', _text('Messages', 'הודעות', 'الرسائل')),
              ('helpdesk', _text('Helpdesk', 'מוקד תמיכה', 'الدعم الفني')),
              (
                'passwordReset',
                _text(
                  'Password resets',
                  'איפוסי סיסמה',
                  'إعادة تعيين كلمات المرور',
                ),
              ),
              ('shuttle', _text('Shuttle', 'הסעות', 'النقل')),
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
                      else
                        Wrap(
                          spacing: 16,
                          runSpacing: 8,
                          children: data.sections[section.$1]!.entries
                              .map(
                                (entry) => Chip(
                                  label: Text('${_metricLabel(entry.key)}: ${entry.value}'),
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

  Widget _buildDetails() {
    return Card.outlined(
      child: ExpansionTile(
        title: Text(
          _text('Operations details', 'פירוט תפעולי', 'تفاصيل التشغيل'),
        ),
        children: [
          DefaultTabController(
            length: 4,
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

  _RegistrationPainter(this.points, this.color);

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
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..strokeWidth = 3
        ..style = PaintingStyle.stroke,
    );
  }

  @override
  bool shouldRepaint(covariant _RegistrationPainter oldDelegate) =>
      oldDelegate.points != points || oldDelegate.color != color;
}
