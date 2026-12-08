import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'package:google_fonts/google_fonts.dart';

void main() => runApp(const MyApp());

const _items = [
  {'id': 'hashi',   'name': 'لحم حاشي',   'unit': 'كيلو'},
  {'id': 'sawakni', 'name': 'لحم سواكني', 'unit': 'كيلو'},
  {'id': 'chicken', 'name': 'دجاج',       'unit': 'حبة'},
];

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'تقفيل وجرد المخزون اليومي',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1565C0), // أزرق مريح
          primary: const Color(0xFF1565C0),
        ),
        textTheme: GoogleFonts.tajawalTextTheme(Theme.of(context).textTheme),
      ),
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      supportedLocales: const [Locale('ar')],
      locale: const Locale('ar'),
      home: const ClosingScreen(),
    );
  }
}

class ClosingScreen extends StatefulWidget {
  const ClosingScreen({super.key});
  @override
  State<ClosingScreen> createState() => _ClosingScreenState();
}

class _ClosingScreenState extends State<ClosingScreen> {
  final Map<String, TextEditingController> _c = {};
  final TextEditingController _notes = TextEditingController();
  DateTime _date = DateTime.now();
  bool _locked = false;
  bool _loading = true;
  Map<String, double> _computed = {};

  String _dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String _formatArabicDate(DateTime d) {
    const days = ['الأحد','الاثنين','الثلاثاء','الأربعاء','الخميس','الجمعة','السبت'];
    const months = ['يناير','فبراير','مارس','أبريل','مايو','يونيو','يوليو','أغسطس','سبتمبر','أكتوبر','نوفمبر','ديسمبر'];
    return '${days[d.weekday % 7]} ${d.day} ${months[d.month - 1]} ${d.year}';
  }

  TextEditingController _ctrl(String key, {String def = ''}) =>
      _c.putIfAbsent(key, () => TextEditingController(text: def));

  double _val(String key) => double.tryParse(_c[key]?.text ?? '') ?? 0;
  double _rate(String key) {
    final v = double.tryParse(_c[key]?.text ?? '1');
    return (v == null || v == 0) ? 1 : v;
  }

  @override
  void initState() {
    super.initState();
    _loadDay(_date);
  }

  @override
  void dispose() {
    for (final c in _c.values) { c.dispose(); }
    _notes.dispose();
    super.dispose();
  }

  void _clearInputs() {
    for (final c in _c.values) { c.dispose(); }
    _c.clear();
    _notes.text = '';
  }

  Future<void> _loadDay(DateTime date) async {
    setState(() { _loading = true; _locked = false; _computed = {}; });
    _clearInputs();
    final prefs = await SharedPreferences.getInstance();
    final k = _dateKey(date);
    final closed = prefs.getString('closed_$k');
    final draft = prefs.getString('draft_$k');

    if (closed != null) {
      _apply(jsonDecode(closed));
      _locked = true;
    } else if (draft != null) {
      _apply(jsonDecode(draft));
    } else {
      final prevK = _dateKey(date.subtract(const Duration(days: 1)));
      final prev = prefs.getString('closed_$prevK') ?? prefs.getString('draft_$prevK');
      if (prev != null) {
        final inputs = (jsonDecode(prev)['inputs'] ?? {}) as Map<String, dynamic>;
        for (final item in _items) {
          final id = item['id']!;
          final v = inputs['closing.$id.qty']?.toString();
          if (v != null && v.isNotEmpty && (double.tryParse(v) ?? 0) > 0) {
            _ctrl('opening.$id.qty').text = v;
          }
        }
      }
    }
    setState(() => _loading = false);
    _recalc();
  }

  void _apply(Map<String, dynamic> data) {
    final inputs = (data['inputs'] ?? {}) as Map<String, dynamic>;
    for (final e in inputs.entries) {
      _ctrl(e.key, def: e.key.endsWith('.rate') ? '1' : '').text = e.value.toString();
    }
    _notes.text = data['notes'] ?? '';
  }

  Map<String, dynamic> _collect() {
    final inputs = <String, String>{};
    for (final e in _c.entries) {
      if (e.value.text.isNotEmpty) inputs[e.key] = e.value.text;
    }
    return {'inputs': inputs, 'notes': _notes.text, 'date': _dateKey(_date)};
  }

  void _recalc() {
    final newC = <String, double>{};
    for (final item in _items) {
      final id = item['id']!;
      final openT = _val('opening.$id.qty')  * _rate('opening.$id.rate');
      final purT  = _val('purchase.$id.qty') * _rate('purchase.$id.rate');
      final cloT  = _val('closing.$id.qty')  * _rate('closing.$id.rate');
      final actT  = _val('actual.$id.qty')   * _rate('actual.$id.rate');
      final work  = id == 'chicken' ? _val('actual.workers.qty') * _rate('actual.workers.rate') : 0.0;
      final byCount = openT + purT - cloT;
      final variance = id == 'chicken' ? (actT + work) - byCount : actT - byCount;
      newC['opening.$id']  = openT;
      newC['purchase.$id'] = purT;
      newC['closing.$id']  = cloT;
      newC['byCount.$id']  = byCount;
      newC['actual.$id']   = actT;
      newC['variance.$id'] = variance;
      if (id == 'chicken') newC['workers.$id'] = work;
    }
    setState(() => _computed = newC);
  }

  void _onChanged(String _) {
    _recalc();
    _saveDraft();
  }

  Future<void> _saveDraft() async {
    if (_locked) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('draft_${_dateKey(_date)}', jsonEncode(_collect()));
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2020),
      lastDate: DateTime(2030),
      locale: const Locale('ar'),
    );
    if (picked != null && _dateKey(picked) != _dateKey(_date)) {
      await _saveDraft();
      setState(() => _date = picked);
      await _loadDay(picked);
    }
  }

  Future<void> _closeDay() async {
    for (final item in _items) {
      final id = item['id']!;
      for (final sec in ['opening', 'purchase', 'closing', 'actual']) {
        if ((_c['$sec.$id.qty']?.text ?? '').isEmpty) {
          _show('⚠ يرجى تعبئة جميع الحقول المطلوبة');
          return;
        }
      }
    }
    _recalc();
    final vMeat = (_computed['variance.hashi'] ?? 0) + (_computed['variance.sawakni'] ?? 0);
    final vChick = _computed['variance.chicken'] ?? 0;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('تأكيد الإقفال', style: TextStyle(fontWeight: FontWeight.bold)),
        content: Text('فروقات اللحوم: ${vMeat.toStringAsFixed(2)}\nفرق الدجاج: ${vChick.toStringAsFixed(2)}\n\nهل تريد إقفال اليوم؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1565C0)),
            onPressed: () => Navigator.pop(ctx, true), 
            child: const Text('إقفال', style: TextStyle(color: Colors.white))
          ),
        ],
      ),
    );
    if (ok != true) return;
    final prefs = await SharedPreferences.getInstance();
    final k = _dateKey(_date);
    final data = _collect()..['closedAt'] = DateTime.now().toIso8601String();
    await prefs.setString('closed_$k', jsonEncode(data));
    await prefs.remove('draft_$k');
    setState(() => _locked = true);
    _show('✓ تم إقفال اليوم بنجاح');
  }

  Future<void> _unlockDay() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إلغاء إقفال اليوم'),
        content: const Text('هل أنت متأكد من رغبتك في التراجع عن الإقفال وتعديل البيانات؟'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('تراجع')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
            onPressed: () => Navigator.pop(ctx, true), 
            child: const Text('نعم، تعديل', style: TextStyle(color: Colors.white))
          ),
        ],
      ),
    );
    if (ok != true) return;
    
    final prefs = await SharedPreferences.getInstance();
    final k = _dateKey(_date);
    await prefs.remove('closed_$k'); 
    await _saveDraft(); 
    setState(() => _locked = false);
    _show('🔓 تم فتح اليوم للتعديل');
  }

  void _show(String m) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), behavior: SnackBarBehavior.floating),
    );
  }

  void _showHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys();
    final dates = <String>{};
    for (final k in keys) {
      if (k.startsWith('closed_') || k.startsWith('draft_')) {
        final parts = k.split('_');
        if (parts.length > 1) dates.add(parts[1]);
      }
    }
    final sortedDates = dates.toList()..sort((a, b) => b.compareTo(a));

    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) {
        return Container(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('📅 سجل التقفيلات', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              if (sortedDates.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20.0),
                  child: Text('لا توجد تقفيلات سابقة.'),
                )
              else
                Expanded(
                  child: ListView.builder(
                    itemCount: sortedDates.length,
                    itemBuilder: (context, index) {
                      final dStr = sortedDates[index];
                      final dateObj = DateTime.parse(dStr);
                      final isClosed = prefs.containsKey('closed_$dStr');
                      return Card(
                        elevation: 0,
                        color: const Color(0xFFF0F7FF),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10), side: const BorderSide(color: Color(0xFFBBDEFB))),
                        child: ListTile(
                          title: Text(_formatArabicDate(dateObj), style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(isClosed ? 'مقفل 🔒' : 'مسودة 📝'),
                          trailing: const Icon(Icons.arrow_forward_ios, size: 16),
                          onTap: () {
                            Navigator.pop(ctx);
                            setState(() => _date = dateObj);
                            _loadDay(dateObj);
                          },
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _exportPdf() async {
    try {
      // استخدام خط Amiri لضمان ظهور النص العربي في الـ PDF بدون مشاكل
      final reg  = await PdfGoogleFonts.amiriRegular();
      final bold = await PdfGoogleFonts.amiriBold();
      final doc  = pw.Document();
      
      final List<pw.Widget> pdfContent = [];

      pw.Widget buildRow(String label, String unit, String qty, String rate, String total, {bool isVariance = false}) {
        final n = double.tryParse(total) ?? 0;
        PdfColor? bg;
        if (isVariance) {
          if (n < -0.01) bg = PdfColors.red100;
          else if (n.abs() < 0.01) bg = PdfColors.green100;
          else bg = PdfColors.amber100;
        }
        return pw.Container(
          decoration: pw.BoxDecoration(border: pw.Border.all(color: PdfColors.grey400, width: 0.5), color: bg),
          padding: const pw.EdgeInsets.all(6),
          child: pw.Row(children: [
            pw.Expanded(flex: 3, child: pw.Text(label, style: pw.TextStyle(font: reg, fontSize: 10))),
            pw.Expanded(flex: 1, child: pw.Text(unit, style: pw.TextStyle(font: reg, fontSize: 10), textAlign: pw.TextAlign.center)),
            pw.Expanded(flex: 1, child: pw.Text(qty, style: pw.TextStyle(font: reg, fontSize: 10), textAlign: pw.TextAlign.center)),
            pw.Expanded(flex: 1, child: pw.Text(rate, style: pw.TextStyle(font: reg, fontSize: 10), textAlign: pw.TextAlign.center)),
            pw.Expanded(flex: 2, child: pw.Text(total, style: pw.TextStyle(font: bold, fontSize: 10), textAlign: pw.TextAlign.center)),
          ]),
        );
      }

      pw.Widget buildSection(String title) => pw.Container(
        color: PdfColors.green100,
        padding: const pw.EdgeInsets.all(6),
        child: pw.Text(title, style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.green900)),
      );

      pdfContent.add(buildSection('متبقي امس'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow('متبقي ${it['name']}', it['unit']!, _c['opening.$id.qty']?.text ?? '0', _c['opening.$id.rate']?.text ?? '1', (_computed['opening.$id'] ?? 0).toStringAsFixed(2)));
      }
      
      pdfContent.add(buildSection('مشتريات اليوم'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow(it['name']!, it['unit']!, _c['purchase.$id.qty']?.text ?? '0', _c['purchase.$id.rate']?.text ?? '1', (_computed['purchase.$id'] ?? 0).toStringAsFixed(2)));
      }
      
      pdfContent.add(buildSection('المتبقي اخر اليوم'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow('متبقي ${it['name']}', it['unit']!, _c['closing.$id.qty']?.text ?? '0', _c['closing.$id.rate']?.text ?? '1', (_computed['closing.$id'] ?? 0).toStringAsFixed(2)));
      }
      
      pdfContent.add(buildSection('المباع حسب الجرد'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow(it['name']!, it['unit']!, '—', '—', (_computed['byCount.$id'] ?? 0).toStringAsFixed(2)));
      }
      
      pdfContent.add(buildSection('المباع الفعلي'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow(it['name']!, it['unit']!, _c['actual.$id.qty']?.text ?? '0', _c['actual.$id.rate']?.text ?? '1', (_computed['actual.$id'] ?? 0).toStringAsFixed(2)));
      }
      pdfContent.add(buildRow('دجاج عمال', 'حبة', _c['actual.workers.qty']?.text ?? '0', _c['actual.workers.rate']?.text ?? '1', (_computed['workers.chicken'] ?? 0).toStringAsFixed(2)));
      
      pdfContent.add(buildSection('فروقات'));
      for (final it in _items) {
        final id = it['id']!;
        pdfContent.add(buildRow('فروقات ${it['name']}', it['unit']!, '—', '—', (_computed['variance.$id'] ?? 0).toStringAsFixed(2), isVariance: true));
      }

      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: reg, bold: bold),
        build: (_) => [
          pw.Center(child: pw.Text('فرع الحرازات', style: pw.TextStyle(font: bold, fontSize: 20, color: PdfColors.green900))),
          pw.SizedBox(height: 4),
          pw.Center(child: pw.Text('تقفيل وجرد المخزون اليومي', style: pw.TextStyle(font: reg, fontSize: 12))),
          pw.SizedBox(height: 4),
          pw.Center(child: pw.Text('التاريخ: ${_formatArabicDate(_date)}', style: pw.TextStyle(font: reg, fontSize: 11))),
          pw.SizedBox(height: 12),
          pw.Column(children: pdfContent),
          pw.SizedBox(height: 16),
          if (_notes.text.isNotEmpty)
            pw.Container(
              padding: const pw.EdgeInsets.all(8),
              decoration: pw.BoxDecoration(border: pw.Border.all()),
              child: pw.Text('ملاحظات: ${_notes.text}', style: pw.TextStyle(font: reg, fontSize: 11)),
            ),
          pw.SizedBox(height: 24),
          pw.Row(mainAxisAlignment: pw.MainAxisAlignment.spaceBetween, children: [
            pw.Text('توقيع المسؤول: ____________', style: pw.TextStyle(font: reg, fontSize: 11)),
            pw.Text('توقيع المدير: ____________', style: pw.TextStyle(font: reg, fontSize: 11)),
          ]),
        ],
      ));

      await Printing.layoutPdf(onLayout: (_) async => doc.save(), name: 'closing-${_dateKey(_date)}.pdf');
    } catch (e) {
      _show('⚠ تعذر التصدير: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasShortage = (_computed['variance.hashi'] ?? 0) < -0.01 ||
        (_computed['variance.sawakni'] ?? 0) < -0.01 ||
        (_computed['variance.chicken'] ?? 0) < -0.01;

    return Scaffold(
      backgroundColor: const Color(0xFFE3F2FD), // خلفية زرقاء مريحة للعين
      appBar: AppBar(
        backgroundColor: const Color(0xFF2E7D32),
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('تقفيل وجرد المخزون اليومي', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'سجل الأيام',
            onPressed: _showHistory,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 100),
              child: Column(
                children: [
                  _headerBar(),
                  if (_locked) _lockedBanner(),
                  _table1(),
                  const SizedBox(height: 12),
                  _table2(),
                  _notesCard(),
                  if (hasShortage) _shortageBanner(),
                  _summaryCard(),
                ],
              ),
            ),
      bottomNavigationBar: _bottomBar(),
    );
  }

  Widget _headerBar() {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 12),
      margin: const EdgeInsets.only(bottom: 8),
      child: Column(
        children: [
          const Text('فرع الحرازات', style: TextStyle(fontSize: 16, color: Colors.black87, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          InkWell(
            onTap: _locked ? null : _pickDate,
            borderRadius: BorderRadius.circular(30),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFE3F2FD), 
                borderRadius: BorderRadius.circular(30),
                border: Border.all(color: const Color(0xFF90CAF9), width: 1)
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.calendar_month, size: 20, color: Color(0xFF1565C0)),
                  const SizedBox(width: 8),
                  Text(_formatArabicDate(_date),
                      style: const TextStyle(color: Color(0xFF1565C0), fontWeight: FontWeight.bold, fontSize: 14)),
                  if (!_locked) ...const [
                    SizedBox(width: 6),
                    Icon(Icons.edit, size: 16, color: Color(0xFF1565C0)),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _shortageBanner() {
    final shortages = <String>[];
    for (final it in _items) {
      final id = it['id']!;
      final v = _computed['variance.$id'] ?? 0;
      if (v < -0.01) shortages.add('${it['name']}: نقص ${v.abs().toStringAsFixed(2)} ${it['unit']}');
    }
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFEBEE), 
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.red.shade300)
      ),
      child: Row(
        children: [
          const Text('⚠️', style: TextStyle(fontSize: 24)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('تحذير: يوجد نقص في المخزون',
                    style: TextStyle(color: Color(0xFFC62828), fontWeight: FontWeight.bold, fontSize: 14)),
                const SizedBox(height: 4),
                Text(shortages.join(' • '),
                    style: const TextStyle(color: Color(0xFFC62828), fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lockedBanner() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: const Color(0xFF455A64), borderRadius: BorderRadius.circular(12)),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          const Row(
            children: [
              Icon(Icons.lock, color: Colors.white, size: 18),
              SizedBox(width: 8),
              Text('تم إقفال اليوم — للعرض فقط',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
            ],
          ),
          TextButton.icon(
            onPressed: _unlockDay,
            icon: const Icon(Icons.lock_open, color: Colors.orange, size: 18),
            label: const Text('تعديل', style: TextStyle(color: Colors.orange, fontWeight: FontWeight.bold)),
          )
        ],
      ),
    );
  }

  Widget _tableHeader() {
    const st = TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11);
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF2e7d32),
        borderRadius: BorderRadius.vertical(top: Radius.circular(12)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
      child: Row(
        children: const [
          Expanded(flex: 4, child: Text('البيان', style: st)),
          SizedBox(width: 40, child: Text('الوحدة', style: TextStyle(fontSize: 10, color: Colors.white, fontWeight: FontWeight.bold), textAlign: TextAlign.center)),
          Expanded(flex: 2, child: Text('العدد', style: st, textAlign: TextAlign.center)),
          Expanded(flex: 1, child: Text('المعدل', style: st, textAlign: TextAlign.center)),
          Expanded(flex: 2, child: Text('الكمية', style: st, textAlign: TextAlign.center)),
        ],
      ),
    );
  }

  Widget _section(String title, {bool computed = false}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        decoration: BoxDecoration(
          color: computed ? const Color(0xFFF5F5F5) : const Color(0xFFE8F5E9),
          border: Border(bottom: BorderSide(color: computed ? Colors.grey.shade300 : const Color(0xFFC8E6C9))),
        ),
        child: Text(title,
            textAlign: TextAlign.right,
            style: TextStyle(
                color: computed ? Colors.black87 : const Color(0xFF1B5E20),
                fontWeight: FontWeight.bold,
                fontSize: 13)),
      );

  Widget _inputRow(String label, String unit, String sectionKey, String itemId) {
    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFF0F0F0)))),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(children: [
        Expanded(flex: 4, child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        SizedBox(width: 40, child: Text(unit, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.black54))),
        Expanded(flex: 2, child: _numField('$sectionKey.$itemId.qty')),
        Expanded(flex: 1, child: _numField('$sectionKey.$itemId.rate', def: '1')),
        Expanded(flex: 2, child: _computedCell('$sectionKey.$itemId')),
      ]),
    );
  }

  Widget _computedRow(String label, String unit, String computedKey, {bool isVariance = false}) {
    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFF0F0F0)))),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(children: [
        Expanded(flex: 4, child: Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        SizedBox(width: 40, child: Text(unit, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.black54))),
        const Expanded(flex: 2, child: Text('—', textAlign: TextAlign.center, style: TextStyle(color: Colors.black26))),
        const Expanded(flex: 1, child: Text('—', textAlign: TextAlign.center, style: TextStyle(color: Colors.black26))),
        Expanded(flex: 2, child: _computedCell(computedKey, variance: isVariance)),
      ]),
    );
  }

  Widget _workersRow() {
    return Container(
      decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: Color(0xFFF0F0F0)))),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      child: Row(children: [
        const Expanded(flex: 4, child: Text('دجاج عمال', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600))),
        const SizedBox(width: 40, child: Text('حبة', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.black54))),
        Expanded(flex: 2, child: _numField('actual.workers.qty')),
        Expanded(flex: 1, child: _numField('actual.workers.rate', def: '1')),
        Expanded(flex: 2, child: _computedCell('workers.chicken')),
      ]),
    );
  }

  Widget _numField(String key, {String def = ''}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: TextField(
        controller: _ctrl(key, def: def),
        enabled: !_locked,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [
          TextInputFormatter.withFunction((oldV, newV) =>
              RegExp(r'^\d*\.?\d*$').hasMatch(newV.text) ? newV : oldV),
        ],
        textAlign: TextAlign.center,
        onChanged: _onChanged,
        style: TextStyle(
          fontSize: 14, 
          fontWeight: FontWeight.bold, 
          color: _locked ? Colors.grey.shade600 : const Color(0xFF1B5E20)
        ),
        decoration: InputDecoration(
          isDense: true,
          hintText: '0',
          hintStyle: TextStyle(color: Colors.green.shade300),
          contentPadding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
          filled: true,
          fillColor: _locked ? Colors.grey.shade100 : const Color(0xFFF1F8E9),
          enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: const BorderSide(color: Color(0xFF81C784), width: 1.2)),
          focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: const BorderSide(color: Color(0xFF2E7D32), width: 2)),
          disabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(6),
              borderSide: BorderSide(color: Colors.grey.shade300)),
        ),
      ),
    );
  }

  Widget _computedCell(String key, {bool variance = false}) {
    final v = _computed[key] ?? 0;
    Color bg = const Color(0xFFF5F5F5);
    Color fg = const Color(0xFF555555);
    Color border = Colors.grey.shade300;
    String txt = v.toStringAsFixed(2);

    if (variance) {
      if (v < -0.01) {
        bg = const Color(0xFFFFEBEE);
        fg = const Color(0xFFC62828);
        border = const Color(0xFFEF9A9A);
        txt = '⚠ ${v.abs().toStringAsFixed(2)}';
      } else if (v.abs() < 0.01) {
        bg = const Color(0xFFF5F5F5); // مطابق يظهر باللون العادي
        fg = const Color(0xFF555555);
      } else {
        bg = const Color(0xFFFFF8E1);
        fg = const Color(0xFFE65100);
        border = const Color(0xFFFFE082);
        txt = '+${v.toStringAsFixed(2)}';
      }
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 2),
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 2),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: border, width: 1.2),
        borderRadius: BorderRadius.circular(6),
      ),
      alignment: Alignment.center,
      child: Text(txt,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: fg)),
    );
  }

  Widget _table1() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6, offset: Offset(0, 3))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(children: [
          _tableHeader(),
          _section('متبقي امس'),
          for (final it in _items) _inputRow('متبقي ${it['name']}', it['unit']!, 'opening', it['id']!),
          _section('مشتريات اليوم'),
          for (final it in _items) _inputRow(it['name']!, it['unit']!, 'purchase', it['id']!),
          _section('المتبقي اخر اليوم'),
          for (final it in _items) _inputRow('متبقي ${it['name']}', it['unit']!, 'closing', it['id']!),
          _section('المباع حسب الجرد', computed: true),
          for (final it in _items) _computedRow(it['name']!, it['unit']!, 'byCount.${it['id']}'),
        ]),
      ),
    );
  }

  Widget _table2() {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6, offset: Offset(0, 3))],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(children: [
          _tableHeader(),
          _section('المباع الفعلي'),
          for (final it in _items) _inputRow(it['name']!, it['unit']!, 'actual', it['id']!),
          _workersRow(),
          _section('فروقات', computed: true),
          for (final it in _items) _computedRow('فروقات ${it['name']}', it['unit']!, 'variance.${it['id']}', isVariance: true),
        ]),
      ),
    );
  }

  Widget _notesCard() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 0),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 6, offset: Offset(0, 3))],
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('ملاحظات عامة', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Colors.black87)),
          const SizedBox(height: 10),
          TextField(
            controller: _notes,
            enabled: !_locked,
            maxLines: 3,
            onChanged: (_) => _saveDraft(),
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              hintText: 'أي ملاحظات على تقفيل اليوم...',
              contentPadding: const EdgeInsets.all(12),
              filled: true,
              fillColor: _locked ? Colors.grey.shade100 : const Color(0xFFF9F9F9),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: Colors.grey.shade300)),
            ),
          ),
        ],
      ),
    );
  }

  // تم فصل الحاشي عن السواكني في الملخص
  Widget _summaryCard() {
    final hByCount = _computed['byCount.hashi'] ?? 0;
    final sByCount = _computed['byCount.sawakni'] ?? 0;
    final cByCount = _computed['byCount.chicken'] ?? 0;

    final hVar = _computed['variance.hashi'] ?? 0;
    final sVar = _computed['variance.sawakni'] ?? 0;
    final cVar = _computed['variance.chicken'] ?? 0;

    Widget row(String label, double val) {
      Color valColor = Colors.white;
      String valTxt = val.toStringAsFixed(2);
      if (val < -0.01) {
        valColor = Colors.red.shade300;
        valTxt = '⚠ $valTxt';
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween, 
          children: [
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 13)),
            Text(valTxt, style: TextStyle(color: valColor, fontWeight: FontWeight.bold, fontSize: 14)),
          ]
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF263238), 
        borderRadius: BorderRadius.circular(12),
        boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 4))],
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('ملخص اليوم', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
        const Divider(color: Colors.white24),
        const Text('المباع حسب الجرد:', style: TextStyle(color: Colors.blueGrey, fontSize: 12)),
        row('لحم حاشي', hByCount),
        row('لحم سواكني', sByCount),
        row('دجاج', cByCount),
        const Divider(color: Colors.white24),
        const Text('الفروقات:', style: TextStyle(color: Colors.blueGrey, fontSize: 12)),
        row('فرق لحم حاشي', hVar),
        row('فرق لحم سواكني', sVar),
        row('فرق الدجاج', cVar),
      ]),
    );
  }

  Widget _bottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: const BoxDecoration(
        color: Colors.white,
        boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 10, offset: Offset(0, -4))],
      ),
      child: SafeArea(
        top: false,
        child: Row(children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _locked ? null : _saveDraft,
              icon: const Icon(Icons.save, size: 18),
              label: const Text('حفظ', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF757575),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _exportPdf,
              icon: const Icon(Icons.picture_as_pdf, size: 18),
              label: const Text('PDF', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1976D2),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _locked ? null : _closeDay,
              icon: const Icon(Icons.lock, size: 18),
              label: const Text('إقفال', style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2E7D32),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}