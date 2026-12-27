import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';

void main() {
  runApp(const CarObdApp());
}

class CarObdApp extends StatelessWidget {
  const CarObdApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'OBD2 Dashboard',
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0E1117),
        colorScheme: const ColorScheme.dark(
          primary: Colors.cyanAccent,
          secondary: Colors.orangeAccent,
        ),
      ),
      home: const Directionality(
        textDirection: TextDirection.rtl,
        child: DashboardScreen(),
      ),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  final String obdIp = '192.168.0.10';
  final int obdPort = 35000;

  bool isDemoMode = true;
  bool isConnected = false;
  String statusText = 'وضع المحاكاة (Demo)';

  int coolantTemp = 88;
  int vehicleSpeed = 0;

  Socket? _socket;
  Timer? _pollingTimer;
  String _buffer = '';
  Completer<String>? _responseCompleter;
  final Random _random = Random();

  final Map<String, String> dtcDictionary = {
    'P0300': 'فقدان إشعال عشوائي في الأسطوانات (Misfire)',
    'P0301': 'فقدان إشعال في الأسطوانة رقم 1',
    'P0302': 'فقدان إشعال في الأسطوانة رقم 2',
    'P0303': 'فقدان إشعال في الأسطوانة رقم 3',
    'P0304': 'فقدان إشعال في الأسطوانة رقم 4',
    'P0420': 'ضعف كفاءة دبة التلوث / الكاتاليزر',
    'P0171': 'خليط الوقود فقير (نسبة الهواء عالية)',
    'P0172': 'خليط الوقود غني (نسبة البنزين عالية)',
    'P0115': 'عطل في حساس حرارة سائل التبريد',
    'P0128': 'حرارة المحرك أقل من المطلوب (الثرموستات مفتوح)',
    'P0500': 'عطل في حساس سرعة السيارة',
  };

  final List<String> _demoDtcs = ['P0300', 'P0420'];

  @override
  void initState() {
    super.initState();
    _startDemoLoop();
  }

  @override
  void dispose() {
    _disconnect();
    super.dispose();
  }

  void _startDemoLoop() {
    _pollingTimer?.cancel();
    setState(() {
      isConnected = true;
      statusText = 'وضع المحاكاة (Demo)';
    });

    _pollingTimer = Timer.periodic(const Duration(milliseconds: 600), (_) {
      if (!mounted || !isDemoMode) return;
      setState(() {
        vehicleSpeed = (vehicleSpeed + _random.nextInt(9) - 3).clamp(0, 220);
        coolantTemp = (coolantTemp + _random.nextInt(3) - 1).clamp(60, 130);
      });
    });
  }

  Future<void> _connectToObd() async {
    _pollingTimer?.cancel();
    setState(() {
      isConnected = false;
      statusText = 'جاري الاتصال بالقطعة ($obdIp)...';
    });

    try {
      _socket = await Socket.connect(
        obdIp,
        obdPort,
        timeout: const Duration(seconds: 5),
      );

      _socket!.listen(
        (data) {
          _buffer += utf8.decode(data, allowMalformed: true);
          if (_buffer.contains('>')) {
            final res = _buffer.replaceAll('>', '').trim();
            _buffer = '';
            if (_responseCompleter != null && !_responseCompleter!.isCompleted) {
              _responseCompleter!.complete(res);
            }
          }
        },
        onError: (e) {
          _disconnect();
          if (mounted) {
            setState(() => statusText = 'خطأ في الاتصال');
          }
        },
        onDone: () {
          _disconnect();
          if (mounted) {
            setState(() => statusText = 'انقطع الاتصال بالقطعة');
          }
        },
      );

      await _sendCommand('ATZ');
      await Future.delayed(const Duration(milliseconds: 300));
      await _sendCommand('ATE0');
      await _sendCommand('ATSP0');

      if (!mounted) return;
      setState(() {
        isConnected = true;
        statusText = 'متصل بالسيارة ✅';
      });

      _startLivePolling();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        isConnected = false;
        statusText = 'فشل الاتصال: تأكد من ربط واي فاي القطعة';
      });
    }
  }

  void _disconnect() {
    _pollingTimer?.cancel();
    _socket?.destroy();
    _socket = null;
    if (mounted) {
      setState(() {
        isConnected = false;
      });
    }
  }

  Future<String> _sendCommand(String cmd) async {
    if (_socket == null) return '';
    _buffer = '';
    _responseCompleter = Completer<String>();
    _socket!.write('$cmd\r');

    try {
      return await _responseCompleter!.future.timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {
      return '';
    }
  }

  void _startLivePolling() {
    bool isBusy = false;
    _pollingTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (isBusy || !isConnected || isDemoMode) return;
      isBusy = true;

      try {
        final tempRes = await _sendCommand('0105');
        final parsedTemp = _parseCoolantTemp(tempRes);
        if (parsedTemp != null && mounted) {
          setState(() => coolantTemp = parsedTemp);
        }

        final speedRes = await _sendCommand('010D');
        final parsedSpeed = _parseSpeed(speedRes);
        if (parsedSpeed != null && mounted) {
          setState(() => vehicleSpeed = parsedSpeed);
        }
      } finally {
        isBusy = false;
      }
    });
  }

  int? _parseCoolantTemp(String response) {
    final clean = response.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    final idx = clean.indexOf('4105');
    if (idx != -1 && clean.length >= idx + 6) {
      final hexVal = clean.substring(idx + 4, idx + 6);
      final val = int.tryParse(hexVal, radix: 16);
      if (val != null) return val - 40;
    }
    return null;
  }

  int? _parseSpeed(String response) {
    final clean = response.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    final idx = clean.indexOf('410D');
    if (idx != -1 && clean.length >= idx + 6) {
      final hexVal = clean.substring(idx + 4, idx + 6);
      return int.tryParse(hexVal, radix: 16);
    }
    return null;
  }

  Future<void> _readDtcs() async {
    List<String> foundCodes = [];

    if (isDemoMode) {
      foundCodes = List.from(_demoDtcs);
    } else {
      if (!isConnected) {
        _showSnack('يرجى الاتصال بالسيارة أولاً');
        return;
      }
      final res = await _sendCommand('03');
      foundCodes = _parseDtcResponse(res);
    }

    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: const Text('أكواد الأعطال'),
          content: foundCodes.isEmpty
              ? const Text(
                  '✅ لا توجد أعطال مسجلة في المحرك.',
                  style: TextStyle(color: Colors.greenAccent, fontSize: 18),
                )
              : SizedBox(
                  width: 380,
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: foundCodes.length,
                    separatorBuilder: (context, index) => const Divider(),
                    itemBuilder: (_, i) {
                      final code = foundCodes[i];
                      final desc =
                          dtcDictionary[code] ?? 'عطل مسجل (ابحث عن الكود للمزيد)';
                      return ListTile(
                        leading: const Icon(
                          Icons.warning_amber_rounded,
                          color: Colors.orangeAccent,
                        ),
                        title: Text(
                          code,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            color: Colors.orangeAccent,
                            fontSize: 18,
                          ),
                        ),
                        subtitle: Text(desc),
                      );
                    },
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
          ],
        ),
      ),
    );
  }

  List<String> _parseDtcResponse(String response) {
    final clean = response.replaceAll(RegExp(r'\s+'), '').toUpperCase();
    final List<String> codes = [];
    final idx = clean.indexOf('43');
    if (idx == -1) return codes;

    final data = clean.substring(idx + 2);
    for (int i = 0; i + 3 < data.length; i += 4) {
      final chunk = data.substring(i, i + 4);
      if (chunk == '0000') continue;

      final firstNibble = int.tryParse(chunk[0], radix: 16);
      if (firstNibble == null) continue;

      const prefixes = ['P', 'C', 'B', 'U'];
      final prefix = prefixes[(firstNibble >> 2) & 0x03];
      final secondDigit = firstNibble & 0x03;
      codes.add('$prefix$secondDigit${chunk.substring(1)}');
    }
    return codes;
  }

  Future<void> _confirmClearDtcs() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: const Text('تأكيد مسح الأعطال'),
          content: const Text(
            'هل أنت متأكد من مسح جميع أكواد الأعطال وإطفاء لمبة التشيك إنجن؟\n(يفضل أن يكون السويتش ON والمحرك مطفأ)',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('نعم، امسح'),
            ),
          ],
        ),
      ),
    );

    if (confirm != true) return;

    if (isDemoMode) {
      _demoDtcs.clear();
      _showSnack('تم مسح الأعطال الوهمية بنجاح ✅');
    } else {
      if (!isConnected) {
        _showSnack('يرجى الاتصال بالسيارة أولاً');
        return;
      }
      final res = await _sendCommand('04');
      if (res.replaceAll(' ', '').contains('44')) {
        _showSnack('تم مسح الأعطال بنجاح ✅');
      } else {
        _showSnack('لم يتم تأكيد المسح، حاول مجدداً');
      }
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool isOverheating = coolantTemp >= 105;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: const Color(0xFF161B22),
        title: Row(
          children: [
            Icon(
              isConnected ? Icons.circle : Icons.circle_outlined,
              color: isConnected ? Colors.greenAccent : Colors.redAccent,
              size: 14,
            ),
            const SizedBox(width: 8),
            Text(statusText, style: const TextStyle(fontSize: 16)),
          ],
        ),
        actions: [
          Row(
            children: [
              const Text('تجريبي', style: TextStyle(fontSize: 14)),
              Switch(
                value: isDemoMode,
                onChanged: (val) {
                  setState(() => isDemoMode = val);
                  if (val) {
                    _disconnect();
                    _startDemoLoop();
                  } else {
                    _connectToObd();
                  }
                },
              ),
              if (!isDemoMode)
                IconButton(
                  icon: const Icon(Icons.refresh),
                  onPressed: _connectToObd,
                  tooltip: 'إعادة الاتصال',
                ),
            ],
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          children: [
            Expanded(
              child: Row(
                children: [
                  Expanded(
                    child: _GaugeCard(
                      title: 'السرعة',
                      value: vehicleSpeed.toDouble(),
                      minValue: 0,
                      maxValue: 220,
                      unit: 'كم / ساعة',
                      accentColor: Colors.cyanAccent,
                      dangerStartValue: 180,
                      step: 20,
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: _GaugeCard(
                      title: 'حرارة المحرك',
                      value: coolantTemp.toDouble(),
                      minValue: 50,
                      maxValue: 130,
                      unit: isOverheating ? 'تحذير: حرارة مرتفعة!' : 'درجة مئوية',
                      accentColor: isOverheating ? Colors.redAccent : Colors.orangeAccent,
                      dangerStartValue: 105,
                      step: 10,
                      isAlert: isOverheating,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 68,
              child: Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1F6FEB),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _readDtcs,
                      icon: const Icon(Icons.search, size: 28),
                      label: const Text(
                        'فحص الأعطال',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFD73A49),
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _confirmClearDtcs,
                      icon: const Icon(Icons.delete_forever, size: 28),
                      label: const Text(
                        'مسح الأعطال',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _GaugeCard extends StatelessWidget {
  final String title;
  final double value;
  final double minValue;
  final double maxValue;
  final String unit;
  final Color accentColor;
  final double dangerStartValue;
  final double step;
  final bool isAlert;

  const _GaugeCard({
    required this.title,
    required this.value,
    required this.minValue,
    required this.maxValue,
    required this.unit,
    required this.accentColor,
    required this.dangerStartValue,
    required this.step,
    this.isAlert = false,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: isAlert
            ? Colors.red.withValues(alpha: 0.16)
            : const Color(0xFF161B22),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: isAlert
              ? Colors.redAccent
              : accentColor.withValues(alpha: 0.35),
          width: isAlert ? 3 : 1.5,
        ),
      ),
      child: Column(
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 20,
              color: Colors.grey[200],
              fontWeight: FontWeight.bold,
            ),
          ),
          Expanded(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(end: value.clamp(minValue, maxValue)),
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOutCubic,
              builder: (context, animatedValue, _) {
                return CustomPaint(
                  painter: _AnalogGaugePainter(
                    value: animatedValue,
                    minValue: minValue,
                    maxValue: maxValue,
                    accentColor: accentColor,
                    dangerStartValue: dangerStartValue,
                    step: step,
                  ),
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 72),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            animatedValue.round().toString(),
                            style: TextStyle(
                              fontSize: 32,
                              fontWeight: FontWeight.bold,
                              color: isAlert ? Colors.redAccent : Colors.white,
                            ),
                          ),
                          Text(
                            unit,
                            style: TextStyle(
                              fontSize: 13,
                              color: isAlert ? Colors.redAccent : Colors.grey[400],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _AnalogGaugePainter extends CustomPainter {
  final double value;
  final double minValue;
  final double maxValue;
  final Color accentColor;
  final double dangerStartValue;
  final double step;

  _AnalogGaugePainter({
    required this.value,
    required this.minValue,
    required this.maxValue,
    required this.accentColor,
    required this.dangerStartValue,
    required this.step,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2 + 12);
    final radius = min(size.width, size.height) * 0.42;

    const startAngle = 135 * pi / 180;
    const sweepAngle = 270 * pi / 180;

    // الخلفية الدائرية للكيج
    final bgPaint = Paint()
      ..color = const Color(0xFF0E1117)
      ..style = PaintingStyle.fill;
    canvas.drawCircle(center, radius * 1.08, bgPaint);

    // قوس القراءة الأساسي
    final trackPaint = Paint()
      ..color = Colors.white12
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      startAngle,
      sweepAngle,
      false,
      trackPaint,
    );

    // منطقة الخطر الحمراء
    final dangerRatioStart =
        ((dangerStartValue - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);
    final dangerPaint = Paint()
      ..color = Colors.redAccent.withValues(alpha: 0.75)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 12;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      startAngle + sweepAngle * dangerRatioStart,
      sweepAngle * (1 - dangerRatioStart),
      false,
      dangerPaint,
    );

    // التدريجات والأرقام
    final totalTicks = ((maxValue - minValue) / step).round();
    final textPainter = TextPainter(textDirection: TextDirection.ltr);

    for (int i = 0; i <= totalTicks; i++) {
      final t = i / totalTicks;
      final angle = startAngle + sweepAngle * t;
      final isMajor = i % 2 == 0;
      final innerR = radius - (isMajor ? 18 : 11);
      final outerR = radius - 3;

      final tickPaint = Paint()
        ..color = (minValue + i * step) >= dangerStartValue
            ? Colors.redAccent
            : Colors.white70
        ..strokeWidth = isMajor ? 2.5 : 1.2;

      canvas.drawLine(
        Offset(center.dx + cos(angle) * innerR, center.dy + sin(angle) * innerR),
        Offset(center.dx + cos(angle) * outerR, center.dy + sin(angle) * outerR),
        tickPaint,
      );

      if (isMajor) {
        final label = (minValue + i * step).round().toString();
        textPainter.text = TextSpan(
          text: label,
          style: const TextStyle(color: Colors.white70, fontSize: 11),
        );
        textPainter.layout();
        final labelR = radius - 34;
        final offset = Offset(
          center.dx + cos(angle) * labelR - textPainter.width / 2,
          center.dy + sin(angle) * labelR - textPainter.height / 2,
        );
        textPainter.paint(canvas, offset);
      }
    }

    // المؤشر (الإبرة)
    final ratio = ((value - minValue) / (maxValue - minValue)).clamp(0.0, 1.0);
    final needleAngle = startAngle + sweepAngle * ratio;
    final needleLength = radius - 22;

    final needlePaint = Paint()
      ..color = value >= dangerStartValue ? Colors.redAccent : accentColor
      ..strokeWidth = 4
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      Offset(center.dx - cos(needleAngle) * 14, center.dy - sin(needleAngle) * 14),
      Offset(center.dx + cos(needleAngle) * needleLength, center.dy + sin(needleAngle) * needleLength),
      needlePaint,
    );

    // محور الإبرة
    canvas.drawCircle(center, 9, Paint()..color = const Color(0xFF1F2937));
    canvas.drawCircle(center, 4.5, Paint()..color = accentColor);
  }

  @override
  bool shouldRepaint(covariant _AnalogGaugePainter oldDelegate) {
    return oldDelegate.value != value || oldDelegate.accentColor != accentColor;
  }
}
