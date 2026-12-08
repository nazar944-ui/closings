import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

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
      title: 'تقفيل المخزون',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2e7d32)),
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
          _show('⚠ يرجى تعبئة جميع الحقول الخضراء');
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
        title: const Text('تأكيد الإقفال'),
        content: Text('فروقات اللحوم: ${vMeat.toStringAsFixed(2)}\nفرق الدجاج: ${vChick.toStringAsFixed(2)}\n\nهل تريد إقفال اليوم؟ لن يمكن التعديل بعد ذلك.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('إقفال')),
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
    _show('✓ تم إقفال اليوم');
  }

  void _show(String m) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(m), behavior: SnackBarBehavior.floating),
    );
  }

  Future<void> _exportPdf() async {
    try {
      final reg  = await PdfGoogleFonts.cairoRegular();
      final bold = await PdfGoogleFonts.cairoBold();
      final doc  = pw.Document();
      final cells = <List<pw.Widget>>[];

      pw.Widget hdr(String t, {bool bold_ = true, PdfColor? bg}) => pw.Container(
        padding: const pw.EdgeInsets.all(4),
        color: bg,
        child: pw.Text(t, style: pw.TextStyle(font: bold_ ? bold : reg, fontSize: 10)),
      );

      List<pw.Widget> row(String label, String unit, String qty, String rate, String total,
          {bool variance = false}) {
        final n = double.tryParse(total) ?? 0;
        PdfColor? bg;
        if (variance) {
          if (n < -0.01) bg = PdfColors.red100;
          else if (n.abs() < 0.01) bg = PdfColors.green100;
          else bg = PdfColors.amber100;
        }
        return [
          hdr(label, bold_: false),
          hdr(unit, bold_: false),
          hdr(qty, bold_: false),
          hdr(rate, bold_: false),
          hdr(total, bold_: true, bg: bg),
        ];
      }

      void addSection(String t) => cells.add([
        pw.Container(colSpan: 5, padding: const pw.EdgeInsets.all(4),
          color: PdfColors.green100,
          child: pw.Text(t, style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.green900)))
      ]);

      addSection('متبقي امس');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row('متبقي ${it['name']}', it['unit']!, _c['opening.$id.qty']?.text ?? '0',
            _c['opening.$id.rate']?.text ?? '1', (_computed['opening.$id'] ?? 0).toStringAsFixed(2)));
      }
      addSection('مشتريات اليوم');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row(it['name']!, it['unit']!, _c['purchase.$id.qty']?.text ?? '0',
            _c['purchase.$id.rate']?.text ?? '1', (_computed['purchase.$id'] ?? 0).toStringAsFixed(2)));
      }
      addSection('المتبقي اخر اليوم');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row('متبقي ${it['name']}', it['unit']!, _c['closing.$id.qty']?.text ?? '0',
            _c['closing.$id.rate']?.text ?? '1', (_computed['closing.$id'] ?? 0).toStringAsFixed(2)));
      }
      addSection('المباع حسب الجرد');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row(it['name']!, it['unit']!, '—', '—', (_computed['byCount.$id'] ?? 0).toStringAsFixed(2)));
      }
      addSection('المباع الفعلي');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row(it['name']!, it['unit']!, _c['actual.$id.qty']?.text ?? '0',
            _c['actual.$id.rate']?.text ?? '1', (_computed['actual.$id'] ?? 0).toStringAsFixed(2)));
      }
      cells.add(row('دجاج عمال', 'حبة', _c['actual.workers.qty']?.text ?? '0',
          _c['actual.workers.rate']?.text ?? '1', (_computed['workers.chicken'] ?? 0).toStringAsFixed(2)));
      addSection('فروقات');
      for (final it in _items) {
        final id = it['id']!;
        cells.add(row('فروقات ${it['name']}', it['unit']!, '—', '—',
            (_computed['variance.$id'] ?? 0).toStringAsFixed(2), variance: true));
      }

      doc.addPage(pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(base: reg, bold: bold),
        build: (_) => [
          pw.Center(child: pw.Text('فرع الحرازات', style: pw.TextStyle(font: bold, fontSize: 20, color: PdfColors.green900))),
          pw.SizedBox(height: 4),
          pw.Center(child: pw.Text('تقفيل مبيعات لحم الحاشي', style: pw.TextStyle(font: reg, fontSize: 12))),
          pw.SizedBox(height: 4),
          pw.Center(child: pw.Text('التاريخ: ${_formatArabicDate(_date)}', style: pw.TextStyle(font: reg, fontSize: 11))),
          pw.SizedBox(height: 12),
          pw.Table(
            border: pw.TableBorder.all(color: PdfColors.grey600, width: 0.5),
            children: [
              pw.TableRow(repeat: true, decoration: const pw.BoxDecoration(color: PdfColors.green800), children: [
                pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('البيان', style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.white))),
                pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('الوحدة', style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.white))),
                pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('العدد', style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.white))),
                pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('المعدل', style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.white))),
                pw.Padding(padding: const pw.EdgeInsets.all(4), child: pw.Text('الكمية', style: pw.TextStyle(font: bold, fontSize: 11, color: PdfColors.white))),
              ]),
              ...cells.map((r) => pw.TableRow(children: r)),
            ],
          ),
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
      _show('⚠ تعذر التصدير — تحقق من الاتصال بالإنترنت');
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasShortage = (_computed['variance.hashi'] ?? 0) < -0.01 ||
        (_computed['variance.sawakni'] ?? 0) < -0.01 ||
        (_computed['variance.chicken'] ?? 0) < -0.01;

    return Scaffold(
      backgroundColor: const Color(0xFFeef0f2),
      appBar: AppBar(
        backgroundColor: const Color(0xFF2e7d32),
        foregroundColor: Colors.white,
        title: const Text('فرع الحرازات', style: TextStyle(fontWeight: FontWeight.bold)),
        centerTitle: true,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: const EdgeInsets.only(bottom: 90),
              child: Column(
                children: [
                  _headerBar(),
                  if (hasShortage) _shortageBanner(),
                  if (_locked) _lockedBanner(),
                  _table1(),
                  const SizedBox(height: 12),
                  _table2(),
                  _notesCard(),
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
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 10),
      child: Column(
        children: [
          const Text('تقفيل مبيعات لحم الحاشي', style: TextStyle(fontSize: 13, color: Colors.black54)),
          const SizedBox(height: 8),
          InkWell(
            onTap: _locked ? null : _pickDate,
            borderRadius: BorderRadius.circular(20),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(color: const Color(0xFFf1f8e9), borderRadius: BorderRadius.circular(20)),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.calendar_today, size: 16, color: Color(0xFF2e7d32)),
                  const SizedBox(width: 8),
                  Text(_formatArabicDate(_date),
                      style: const TextStyle(color: Color(0xFF2e7d32), fontWeight: FontWeight.bold, fontSize: 13)),
                  if (!_locked) ...const [
                    SizedBox(width: 6),
                    Icon(Icons.arrow_drop_down, size: 18, color: Color(0xFF2e7d32)),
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
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFc62828), borderRadius: BorderRadius.circular(10)),
      child: Row(
        children: [
          const Text('⚠️', style: TextStyle(fontSize: 22)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('تحذير: يوجد نقص في المخزون',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                const SizedBox(height: 4),
                Text(shortages.join(' • '),
                    style: const TextStyle(color: Colors.white, fontSize: 12)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _lockedBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFF37474f), borderRadius: BorderRadius.circular(10)),
      child: const Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.lock, color: Colors.white, size: 16),
          SizedBox(width: 8),
          Text('تم إقفال اليوم — للعرض فقط (يمكن تصدير PDF)',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
        ],
      ),
    );
  }

  Widget _tableHeader() {
    const st = TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 11);
    return Container(
      color: const Color(0xFF2e7d32),
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
      child: const Row(children: [
        Expanded(flex: 3, child: Text('البيان', style: st)),
        SizedBox(width: 40, child: Text('الوحدة', style: st, textAlign: TextAlign.center)),
        SizedBox(width: 60, child: Text('العدد',  style: st, textAlign: TextAlign.center)),
        SizedBox(width: 50, child: Text('المعدل', style: st, textAlign: TextAlign.center)),
        SizedBox(width: 66, child: Text('الكمية', style: st, textAlign: TextAlign.center)),
      ]),
    );
  }

  Widget _section(String title, {bool computed = false}) => Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
        decoration: BoxDecoration(
          color: computed ? const Color(0xFFf5f5f5) : const Color(0xFFe8f5e9),
          border: Border(bottom: BorderSide(color: computed ? Colors.grey.shade300 : const Color(0xFFc8e6c9))),
        ),
        child: Text(title,
            textAlign: TextAlign.right,
            style: TextStyle(
                color: computed ? Colors.black87 : const Color(0xFF1b5e20),
                fontWeight: FontWeight.bold,
                fontSize: 12)),
      );

  Widget _inputRow(String label, String unit, String sectionKey, String itemId) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: Row(children: [
        Expanded(flex: 3, child: Text(label, style: const TextStyle(fontSize: 13))),
        SizedBox(width: 40, child: Text(unit, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.black54))),
        SizedBox(width: 60, child: _numField('$sectionKey.$itemId.qty')),
        SizedBox(width: 50, child: _numField('$sectionKey.$itemId.rate', def: '1')),
        SizedBox(width: 66, child: _computedCell('$sectionKey.$itemId')),
      ]),
    );
  }

  Widget _computedRow(String label, String unit, String computedKey) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: Row(children: [
        Expanded(flex: 3, child: Text(label, style: const TextStyle(fontSize: 13))),
        SizedBox(width: 40, child: Text(unit, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.black54))),
        const SizedBox(width: 60, child: Text('—', textAlign: TextAlign.center, style: TextStyle(color: Colors.black26))),
        const SizedBox(width: 50, child: Text('—', textAlign: TextAlign.center, style: TextStyle(color: Colors.black26))),
        SizedBox(width: 66, child: _computedCell(computedKey, variance: true)),
      ]),
    );
  }

  Widget _workersRow() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
      child: Row(children: [
        const Expanded(flex: 3, child: Text('دجاج عمال', style: TextStyle(fontSize: 13))),
        const SizedBox(width: 40, child: Text('حبة', textAlign: TextAlign.center, style: TextStyle(fontSize: 11, color: Colors.black54))),
        SizedBox(width: 60, child: _numField('actual.workers.qty')),
        SizedBox(width: 50, child: _numField('actual.workers.rate', def: '1')),
        SizedBox(width: 66, child: _computedCell('workers.chicken')),
      ]),
    );
  }

  Widget _numField(String key, {String def = ''}) {
    return TextField(
      controller: _ctrl(key, def: def),
      enabled: !_locked,
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      inputFormatters: [
        TextInputFormatter.withFunction((oldV, newV) =>
            RegExp(r'^\d*\.?\d*$').hasMatch(newV.text) ? newV : oldV),
      ],
      textAlign: TextAlign.center,
      onChanged: _onChanged,
      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold, color: Color(0xFF1b5e20)),
      decoration: InputDecoration(
        isDense: true,
        hintText: '0',
        hintStyle: TextStyle(color: Colors.green.shade300),
        contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        filled: true,
        fillColor: _locked ? Colors.grey.shade100 : const Color(0xFFe8f5e9),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(5),
            borderSide: const BorderSide(color: Color(0xFF2e7d32), width: 1.4)),
        focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(5),
            borderSide: const BorderSide(color: Color(0xFF1b5e20), width: 2)),
        disabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(5),
            borderSide: BorderSide(color: Colors.grey.shade400)),
      ),
    );
  }

  Widget _computedCell(String key, {bool variance = false}) {
    final v = _computed[key] ?? 0;
    Color bg = const Color(0xFFf5f5f5);
    Color fg = const Color(0xFF555555);
    String txt = v.toStringAsFixed(2);

    if (variance) {
      if (v < -0.01) {
        bg = const Color(0xFFFFEBEE);
        fg = const Color(0xFFC62828);
        txt = '⚠ ${v.abs().toStringAsFixed(2)}';
      } else if (v.abs() < 0.01) {
        bg = const Color(0xFFE8F5E9);
        fg = const Color(0xFF2E7D32);
      } else {
        bg = const Color(0xFFFFF8E1);
        fg = const Color(0xFFE65100);
        txt = '+${v.toStringAsFixed(2)}';
      }
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 9, horizontal: 4),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: fg.withOpacity(0.3), width: 1.2),
        borderRadius: BorderRadius.circular(5),
      ),
      alignment: Alignment.center,
      child: Text(txt,
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: fg)),
    );
  }

  Widget _table1() {
    return Container(
      color: Colors.white,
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
    );
  }

  Widget _table2() {
    return Container(
      color: Colors.white,
      child: Column(children: [
        _tableHeader(),
        _section('المباع الفعلي'),
        for (final it in _items) _inputRow(it['name']!, it['unit']!, 'actual', it['id']!),
        _workersRow(),
        _section('فروقات', computed: true),
        for (final it in _items) _computedRow('فروقات ${it['name']}', it['unit']!, 'variance.${it['id']}'),
      ]),
    );
  }

  Widget _notesCard() {
    return Container(
      color: Colors.white,
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('ملاحظات عامة', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.black54)),
          const SizedBox(height: 8),
          TextField(
            controller: _notes,
            enabled: !_locked,
            maxLines: 3,
            onChanged: (_) => _saveDraft(),
            style: const TextStyle(fontSize: 14),
            decoration: InputDecoration(
              hintText: 'أي ملاحظات على تقفيل اليوم...',
              contentPadding: const EdgeInsets.all(10),
              filled: true,
              fillColor: _locked ? Colors.grey.shade100 : const Color(0xFFe8f5e9),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: const BorderSide(color: Color(0xFF2e7d32))),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard() {
    final vMeat = (_computed['variance.hashi'] ?? 0) + (_computed['variance.sawakni'] ?? 0);
    final vChick = _computed['variance.chicken'] ?? 0;
    final byCountMeat = (_computed['byCount.hashi'] ?? 0) + (_computed['byCount.sawakni'] ?? 0);
    final actualMeat = (_computed['actual.hashi'] ?? 0) + (_computed['actual.sawakni'] ?? 0);

    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        Text(value, style: const TextStyle(color: Color(0xFFa5d6a7), fontWeight: FontWeight.bold, fontSize: 13)),
      ]),
    );

    return Container(
      margin: const EdgeInsets.fromLTRB(8, 12, 8, 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFF263238), borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('ملخص اليوم', style: TextStyle(color: Colors.white54, fontWeight: FontWeight.bold, fontSize: 12)),
        const SizedBox(height: 8),
        row('إجمالي المباع حسب الجرد (لحوم)', byCountMeat.toStringAsFixed(2)),
        row('إجمالي المباع الفعلي (لحوم)',   actualMeat.toStringAsFixed(2)),
        row('فروقات اللحوم',                  vMeat.toStringAsFixed(2)),
        row('فرق الدجاج',                     vChick.toStringAsFixed(2)),
      ]),
    );
  }

  Widget _bottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      decoration: const BoxDecoration(
        color: Colors.white,
        boxShadow: [BoxShadow(color: Colors.black12, blurRadius: 6, offset: Offset(0, -2))],
      ),
      child: SafeArea(
        top: false,
        child: Row(children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _locked ? null : _saveDraft,
              icon: const Icon(Icons.save, size: 18),
              label: const Text('حفظ', style: TextStyle(fontSize: 13)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF757575),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _exportPdf,
              icon: const Icon(Icons.picture_as_pdf, size: 18),
              label: const Text('PDF', style: TextStyle(fontSize: 13)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1976d2),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _locked ? null : _closeDay,
              icon: const Icon(Icons.lock, size: 18),
              label: const Text('إقفال', style: TextStyle(fontSize: 13)),
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF2e7d32),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
        ]),
      ),
    );
  }
}
