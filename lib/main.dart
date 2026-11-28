import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/rs_billing_engine.dart';

void main() {
  runApp(const CekTagihanRsApp());
}

String formatRupiah(int amount) {
  final isNeg = amount < 0;
  final digits = amount.abs().toString();
  final buffer = StringBuffer();
  for (int i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) {
      buffer.write('.');
    }
    buffer.write(digits[i]);
  }
  return '${isNeg ? "-Rp " : "Rp "}${buffer.toString()}';
}

class CekTagihanRsApp extends StatelessWidget {
  const CekTagihanRsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cek Tagihan RS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const BillingHomeScreen(),
    );
  }
}

class BillingHomeScreen extends StatefulWidget {
  const BillingHomeScreen({super.key});

  @override
  State<BillingHomeScreen> createState() => _BillingHomeScreenState();
}

class _BillingHomeScreenState extends State<BillingHomeScreen> {
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _depoSearchCtrl = TextEditingController();
  final TextEditingController _phoneSearchCtrl = TextEditingController();

  List<ResellerSummary> _allData = [];
  List<ResellerSummary> _filteredData = [];

  List<DepositRecord> _allDeposits = [];
  List<DepositRecord> _filteredDeposits = [];
  int _depoFilterMode = 0; // 0 = Semua, 1 = Valid, 2 = Ditarik/Batal

  List<PhoneRecord> _allPhones = [];
  List<PhoneRecord> _filteredPhones = [];

  DatabaseStats _stats =
      DatabaseStats(masterCount: 0, depositCount: 0, phoneCount: 0);
  String? _selectedUpline; // null = Semua Upline, '' = Tanpa Upline
  bool _onlyOverdue7Days = false;
  bool _onlyHasDebt = false;
  bool _onlyHasNote = false;
  bool _onlySuspended = false;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _depoSearchCtrl.dispose();
    _phoneSearchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    final results = await Future.wait([
      BillingDbHelper.instance.getAllResellerSummaries(),
      BillingDbHelper.instance.getAllDepositRecords(),
      BillingDbHelper.instance.getAllPhoneRecords(),
      BillingDbHelper.instance.getStats(),
    ]);
    if (!mounted) return;
    final loadedRs = results[0] as List<ResellerSummary>;
    if (_selectedUpline != null &&
        !loadedRs
            .any((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)) {
      _selectedUpline = null;
    }
    setState(() {
      _allData = loadedRs;
      _allDeposits = results[1] as List<DepositRecord>;
      _allPhones = results[2] as List<PhoneRecord>;
      _stats = results[3] as DatabaseStats;
      _isLoading = false;
    });
    _applyFilter();
    _applyDepoFilter();
    _applyPhoneFilter();
  }

  void _applyFilter() {
    final q = _searchCtrl.text.trim().toLowerCase();
    setState(() {
      _filteredData = _allData.where((item) {
        if (_selectedUpline != null) {
          if (item.kodeUpline.trim().toUpperCase() != _selectedUpline) {
            return false;
          }
        }
        if (_onlyOverdue7Days && !item.isOverdue7Days) return false;
        if (_onlyHasDebt && item.tagihan <= 0) return false;
        if (_onlyHasNote && item.latestNote == null) return false;
        if (_onlySuspended && !item.isSuspend) return false;
        if (q.isEmpty) return true;
        final noteMatch = item.latestNote != null &&
            (item.latestNote!.catatan.toLowerCase().contains(q) ||
                item.latestNote!.statusFollowup.toLowerCase().contains(q) ||
                item.latestNote!.janjiBayarDate.toLowerCase().contains(q));
        return item.kode.toLowerCase().contains(q) ||
            item.nama.toLowerCase().contains(q) ||
            item.kodeUpline.toLowerCase().contains(q) ||
            item.namaPemilik.toLowerCase().contains(q) ||
            item.phones.any((p) => p.contains(q)) ||
            noteMatch;
      }).toList();
    });
  }

  void _applyDepoFilter() {
    final q = _depoSearchCtrl.text.trim().toLowerCase();
    setState(() {
      _filteredDeposits = _allDeposits.where((d) {
        if (_depoFilterMode == 1 && !d.isValid) return false;
        if (_depoFilterMode == 2 && d.isValid) return false;
        if (q.isEmpty) return true;
        return d.kodeRs.toLowerCase().contains(q) ||
            d.namaRs.toLowerCase().contains(q) ||
            d.keterangan.toLowerCase().contains(q) ||
            d.tanggalRaw.toLowerCase().contains(q) ||
            d.nominal.toString().contains(q);
      }).toList();
    });
  }

  void _applyPhoneFilter() {
    final q = _phoneSearchCtrl.text.trim().toLowerCase();
    setState(() {
      _filteredPhones = _allPhones.where((p) {
        if (q.isEmpty) return true;
        return p.kodeRs.toLowerCase().contains(q) ||
            p.namaRs.toLowerCase().contains(q) ||
            p.phoneNumber.toLowerCase().contains(q) ||
            p.label.toLowerCase().contains(q);
      }).toList();
    });
  }

  Map<String, String> _buildRsNameMap() {
    final map = <String, String>{};
    for (final rs in _allData) {
      map[rs.kode.trim().toUpperCase()] = rs.nama;
    }
    return map;
  }

  Future<void> _showUplineFilterDialog() async {
    final nameMap = _buildRsNameMap();
    final counts = <String, int>{};
    for (final rs in _allData) {
      final up = rs.kodeUpline.trim().toUpperCase();
      counts[up] = (counts[up] ?? 0) + 1;
    }

    final entries = counts.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        if (cmp != 0) return cmp;
        return a.key.compareTo(b.key);
      });

    final dialogSearchCtrl = TextEditingController();

    final picked = await showDialog<String?>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final q = dialogSearchCtrl.text.trim().toLowerCase();
          final filteredEntries = entries.where((e) {
            if (q.isEmpty) return true;
            final label = e.key.isEmpty ? 'tanpa upline' : e.key.toLowerCase();
            final upName = (nameMap[e.key] ?? '').toLowerCase();
            return label.contains(q) || upName.contains(q);
          }).toList();

          return AlertDialog(
            title: const Text(
              'Filter Berdasarkan Upline',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 400,
              child: Column(
                children: [
                  TextField(
                    controller: dialogSearchCtrl,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Cari kode atau nama upline...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: dialogSearchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                dialogSearchCtrl.clear();
                                setDialogState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.separated(
                      itemCount: filteredEntries.length + 1,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, index) {
                        if (index == 0) {
                          final isSel = _selectedUpline == null;
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              isSel
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_off,
                              color: isSel ? Colors.indigo : Colors.grey,
                            ),
                            title: const Text(
                              'Semua Upline',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            trailing: Text(
                              '${_allData.length} RS',
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.black54),
                            ),
                            onTap: () => Navigator.pop(ctx, '__ALL__'),
                          );
                        }

                        final item = filteredEntries[index - 1];
                        final code = item.key;
                        final count = item.value;
                        final upName = nameMap[code] ?? '';
                        final isSel = _selectedUpline == code;

                        return ListTile(
                          dense: true,
                          leading: Icon(
                            isSel
                                ? Icons.radio_button_checked
                                : Icons.radio_button_off,
                            color: isSel ? Colors.indigo : Colors.grey,
                          ),
                          title: Text(
                            code.isEmpty ? '(Tanpa Upline)' : code,
                            style:
                                const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: upName.isNotEmpty
                              ? Text(
                                  upName,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                )
                              : null,
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.indigo.shade50,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            child: Text(
                              '$count RS',
                              style: const TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w600,
                                color: Colors.indigo,
                              ),
                            ),
                          ),
                          onTap: () => Navigator.pop(ctx, code),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, null),
                child: const Text('Tutup'),
              ),
            ],
          );
        },
      ),
    );

    dialogSearchCtrl.dispose();

    if (picked != null) {
      setState(() {
        _selectedUpline = (picked == '__ALL__') ? null : picked;
      });
      _applyFilter();
    }
  }

  ResellerSummary _findOrBuildRs(String kodeRs, {String namaRs = ''}) {
    final upper = kodeRs.toUpperCase();
    for (final item in _allData) {
      if (item.kode.toUpperCase() == upper) return item;
    }
    final phones = _allPhones
        .where((p) => p.kodeRs.toUpperCase() == upper)
        .map((p) => p.phoneNumber)
        .toList();
    return ResellerSummary(
      kode: upper,
      isAktif: true,
      isSuspend: false,
      kodeUpline: '-',
      nama: namaRs.isEmpty ? upper : namaRs,
      limitSaldo: 0,
      saldo: 0,
      namaPemilik: '-',
      keterangan: '-',
      tglAktivitas: '-',
      phones: phones,
    );
  }

  void _showAboutAppDialog({bool fromDrawer = false}) {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: CircleAvatar(
          radius: 28,
          backgroundColor: Colors.indigo.shade100,
          child: const Icon(Icons.fact_check, size: 32, color: Colors.indigo),
        ),
        title: const Text(
          'Cek Data & Tagihan RS',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.indigo.shade50,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Versi 1.3.2 • OtoMax Collection Tool',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Colors.indigo,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Tentang Pembuat:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 4),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Tuwuh Widadi',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    Text(
                      'New Label Store Dev',
                      style: TextStyle(fontSize: 12, color: Colors.black54),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              const Text(
                'Fungsi Utama Aplikasi:',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
              ),
              const SizedBox(height: 4),
              const Text(
                '• Membaca file ekspor OtoMax (.xlsx, .xls, .csv) secara offline.\n'
                '• Filter khusus Upline, status Akun (AKTIF/NONAKTIF), dan status SUSPEND.\n'
                '• Menyaring mutasi penarikan (tarik/ditarik/batal) untuk deteksi jatuh tempo ≥ 7 hari.\n'
                '• Panggilan & Chat langsung via WhatsApp disertai catatan follow-up & janji bayar permanen.',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Tutup'),
          ),
        ],
      ),
    );
  }

  void _showResultDialog(String title, String message, bool isSuccess) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(
          isSuccess ? Icons.check_circle : Icons.error,
          color: isSuccess ? Colors.green : Colors.red,
          size: 44,
        ),
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _pickAndImportSpreadsheet(int importType,
      {bool fromDrawer = true}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context); // tutup drawer
    }

    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;

      final picked = result.files.single;
      final fileName = picked.name;
      final lowerName = fileName.toLowerCase();
      const allowedExt = ['.xlsx', '.xls', '.csv', '.tsv', '.txt'];
      if (!allowedExt.any((ext) => lowerName.endsWith(ext))) {
        _showResultDialog(
          'Format File Tidak Didukung',
          'File yang dipilih adalah "$fileName". Harap pilih file .xlsx, .xls, atau .csv.',
          false,
        );
        return;
      }

      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => const AlertDialog(
          content: Row(
            children: [
              CircularProgressIndicator(),
              SizedBox(width: 16),
              Expanded(child: Text('Membaca & memproses file...')),
            ],
          ),
        ),
      );

      Uint8List? bytes = picked.bytes;
      final filePath = picked.path;
      if (bytes == null && filePath != null) {
        bytes = await File(filePath).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        if (mounted) Navigator.pop(context);
        _showResultDialog(
          'Gagal Membaca File',
          'Isi file kosong atau tidak dapat diakses dari penyimpanan HP.',
          false,
        );
        return;
      }

      final parsedTables =
          BillingDbHelper.parseSpreadsheetBytes(bytes, fileName);
      final sheets = parsedTables.keys.toList();

      if (mounted) Navigator.pop(context);

      if (sheets.isEmpty) {
        _showResultDialog(
          'Data Kosong',
          'File "$fileName" tidak memiliki sheet atau tabel data yang terbaca.',
          false,
        );
        return;
      }

      // Mode 0: Impor Semua Sheet Sekaligus
      if (importType == 0) {
        if (!mounted) return;
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (_) => const AlertDialog(
            content: Row(
              children: [
                CircularProgressIndicator(),
                SizedBox(width: 16),
                Expanded(
                    child: Text('Mengimpor seluruh tab Excel ke database...')),
              ],
            ),
          ),
        );

        final msg =
            await BillingDbHelper.instance.importAllFromWorkbook(parsedTables);
        if (mounted) Navigator.pop(context);
        await _loadData();
        _showResultDialog('Impor Semua Berhasil', msg, true);
        return;
      }

      String? chosenSheet = sheets.first;
      if (sheets.length > 1 && mounted) {
        chosenSheet = await showDialog<String>(
          context: context,
          barrierDismissible: false,
          builder: (ctx) => SimpleDialog(
            title: const Text('Pilih Tab / Sheet Excel'),
            children: sheets
                .map((s) => SimpleDialogOption(
                      onPressed: () => Navigator.pop(ctx, s),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            const Icon(Icons.table_chart, color: Colors.indigo),
                            const SizedBox(width: 10),
                            Expanded(
                              child:
                                  Text(s, style: const TextStyle(fontSize: 16)),
                            ),
                          ],
                        ),
                      ),
                    ))
                .toList(),
          ),
        );
        if (chosenSheet == null) return;
      }

      final rows = parsedTables[chosenSheet];
      if (rows == null || rows.isEmpty) {
        _showResultDialog(
          'Data Kosong',
          'Sheet "$chosenSheet" tidak berisi data.',
          false,
        );
        return;
      }

      if (!mounted) return;
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (_) => AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Expanded(child: Text('Menyimpan data dari "$chosenSheet"...')),
            ],
          ),
        ),
      );

      String msg = '';
      if (importType == 1) {
        msg = await BillingDbHelper.instance
            .importMasterRsRows(rows, chosenSheet);
      } else if (importType == 2) {
        msg = await BillingDbHelper.instance
            .importDepositRows(rows, chosenSheet);
      } else {
        msg =
            await BillingDbHelper.instance.importPhoneRows(rows, chosenSheet);
      }

      if (mounted) Navigator.pop(context);
      await _loadData();
      _showResultDialog('Impor Berhasil', msg, true);
    } catch (e) {
      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
      _showResultDialog(
        'Impor Gagal',
        'Terjadi kesalahan saat memproses file:\n$e',
        false,
      );
    }
  }

  Widget _buildStatusBadges(ResellerSummary rs, {bool isLarge = false}) {
    final fontSize = isLarge ? 12.0 : 10.5;
    final padH = isLarge ? 10.0 : 7.0;
    final padV = isLarge ? 4.0 : 2.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
          decoration: BoxDecoration(
            color: rs.isAktif ? Colors.green.shade700 : Colors.grey.shade600,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            rs.statusAkunLabel,
            style: TextStyle(
              color: Colors.white,
              fontSize: fontSize,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        if (rs.isSuspend) ...[
          const SizedBox(width: 4),
          Container(
            padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
            decoration: BoxDecoration(
              color: Colors.red.shade700,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'SUSPEND',
              style: TextStyle(
                color: Colors.white,
                fontSize: fontSize,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _toWaPhone(String phone) {
    String waNum = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (waNum.startsWith('0')) {
      waNum = '62${waNum.substring(1)}';
    }
    return waNum;
  }

  Future<void> _callWhatsApp(
    String phone,
    ResellerSummary rs, {
    VoidCallback? onNoteAdded,
  }) async {
    final waNum = _toWaPhone(phone);
    bool launched = false;

    try {
      launched = await launchUrl(
        Uri.parse('whatsapp://call?phone=$waNum'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }

    if (!launched) {
      try {
        launched = await launchUrl(
          Uri.parse('https://wa.me/$waNum'),
          mode: LaunchMode.externalApplication,
        );
      } catch (_) {
        launched = false;
      }
    }

    if (!mounted) return;
    if (!launched) {
      _showResultDialog(
        'WhatsApp Tidak Terbuka',
        'Pastikan aplikasi WhatsApp sudah terpasang di HP ini.',
        false,
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Telp WA ke ${rs.nama} ($phone)'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Catat Hasil',
          onPressed: () => _showAddNoteDialog(
            rs,
            initialStatus: 'Sudah Ditelp WA',
            onSaved: onNoteAdded,
          ),
        ),
      ),
    );
  }

  Future<void> _chatWhatsApp(
    String phone,
    ResellerSummary rs, {
    VoidCallback? onNoteAdded,
  }) async {
    final waNum = _toWaPhone(phone);
    final text = Uri.encodeComponent(
      'Halo ${rs.nama} (${rs.kode}), info tagihan saldo terpakai saat ini sebesar ${formatRupiah(rs.tagihan)}. Mohon konfirmasi pembayarannya ya. Terima kasih.',
    );
    bool launched = false;

    try {
      launched = await launchUrl(
        Uri.parse('https://wa.me/$waNum?text=$text'),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      launched = false;
    }

    if (!mounted) return;
    if (!launched) {
      _showResultDialog(
        'WhatsApp Tidak Terbuka',
        'Pastikan aplikasi WhatsApp sudah terpasang di HP ini.',
        false,
      );
      return;
    }

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Chat WA ke ${rs.nama} ($phone)'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Catat Hasil',
          onPressed: () => _showAddNoteDialog(
            rs,
            initialStatus: 'Chat WA Terkirim',
            onSaved: onNoteAdded,
          ),
        ),
      ),
    );
  }

  Future<void> _showAddNoteDialog(
    ResellerSummary rs, {
    String initialStatus = 'Janji Bayar',
    VoidCallback? onSaved,
  }) async {
    final noteCtrl = TextEditingController();
    String selectedStatus = initialStatus;
    String janjiDateStr = '';

    const statusOptions = [
      'Janji Bayar',
      'Sudah Ditelp WA',
      'Chat WA Terkirim',
      'Tidak Diangkat / Sibuk',
      'Minta Tempo',
    ];

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('Catatan & Janji Bayar\n${rs.kode} • ${rs.nama}',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Status Komunikasi:',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: statusOptions.map((st) {
                    final isSel = selectedStatus == st;
                    return ChoiceChip(
                      label: Text(st, style: const TextStyle(fontSize: 12)),
                      selected: isSel,
                      onSelected: (_) {
                        setDialogState(() => selectedStatus = st);
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 12),
                const Text('Tanggal Janji Bayar (Opsional):',
                    style:
                        TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        icon: const Icon(Icons.event, size: 18),
                        label: Text(
                          janjiDateStr.isEmpty
                              ? 'Pilih Tanggal Janji Bayar'
                              : 'Janji Tgl: $janjiDateStr',
                        ),
                        onPressed: () async {
                          final now = DateTime.now();
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: now.add(const Duration(days: 1)),
                            firstDate: now.subtract(const Duration(days: 7)),
                            lastDate: now.add(const Duration(days: 365)),
                          );
                          if (picked != null) {
                            final d = picked.day.toString().padLeft(2, '0');
                            final m = picked.month.toString().padLeft(2, '0');
                            setDialogState(() {
                              janjiDateStr = '$d/$m/${picked.year}';
                            });
                          }
                        },
                      ),
                    ),
                    if (janjiDateStr.isNotEmpty)
                      IconButton(
                        icon: const Icon(Icons.clear, size: 18),
                        onPressed: () =>
                            setDialogState(() => janjiDateStr = ''),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: noteCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Keterangan Telp / Janji Bayar',
                    hintText:
                        'Cth: Janji transfer besok jam 2 siang via BCA...',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () async {
                final text = noteCtrl.text.trim();
                await BillingDbHelper.instance.addFollowUpNote(
                  kodeRs: rs.kode,
                  statusFollowup: selectedStatus,
                  janjiBayarDate: janjiDateStr,
                  catatan: text.isEmpty ? selectedStatus : text,
                );
                if (ctx.mounted) Navigator.pop(ctx, true);
              },
              child: const Text('Simpan Catatan'),
            ),
          ],
        ),
      ),
    );

    noteCtrl.dispose();
    if (saved == true) {
      await _loadData();
      onSaved?.call();
    }
  }

  void _openRsDetail(ResellerSummary rs) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.88,
          maxChildSize: 0.96,
          builder: (_, scrollCtrl) => FutureBuilder<List<dynamic>>(
            future: Future.wait([
              BillingDbHelper.instance.getDepositHistoryForRs(rs.kode),
              BillingDbHelper.instance.getNotesForRs(rs.kode),
            ]),
            builder: (context, snapshot) {
              final deposits =
                  (snapshot.data?[0] as List<DepositRecord>?) ?? [];
              final notes = (snapshot.data?[1] as List<FollowUpNote>?) ?? [];

              return ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.all(16),
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${rs.kode} • ${rs.nama}',
                              style: const TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.bold),
                            ),
                            const SizedBox(height: 2),
                            Text(
                                'Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline} | Pemilik: ${rs.namaPemilik}'),
                            if (rs.keterangan.isNotEmpty &&
                                rs.keterangan != '-')
                              Text(
                                'Jadwal/Ket: ${rs.keterangan} | Aktif Terakhir: ${rs.tglAktivitas}',
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.black54),
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _buildStatusBadges(rs, isLarge: true),
                    ],
                  ),
                  if (rs.isSuspend) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.red.shade100,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.red.shade300),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.block,
                              color: Colors.red.shade800, size: 20),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Status Suspend: TERCEKLIS (Akun tidak dapat dipakai transaksi di OtoMax).',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.red.shade900,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const Divider(height: 24),
                  Card(
                    color: rs.tagihan > 0
                        ? Colors.red.shade50
                        : Colors.green.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Tagihan (Saldo Minus):',
                                  style:
                                      TextStyle(fontWeight: FontWeight.bold)),
                              Text(
                                formatRupiah(rs.tagihan),
                                style: TextStyle(
                                  fontSize: 18,
                                  fontWeight: FontWeight.bold,
                                  color: rs.tagihan > 0
                                      ? Colors.red.shade900
                                      : Colors.green.shade800,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Saldo Saat Ini:'),
                              Text(formatRupiah(rs.saldo)),
                            ],
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Limit Saldo:'),
                              Text(formatRupiah(rs.limitSaldo)),
                            ],
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('Deposit Valid Terakhir:'),
                              Flexible(
                                child: Text(
                                  rs.lastValidDepositDate != null
                                      ? '${rs.lastValidDepositDate} (${rs.daysSinceLastDeposit ?? 0} hari lalu)'
                                      : 'Belum ada data deposit',
                                  textAlign: TextAlign.end,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: rs.isOverdue7Days
                                        ? Colors.red.shade800
                                        : Colors.black87,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Catatan Telp & Janji Bayar:',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      FilledButton.tonalIcon(
                        icon: const Icon(Icons.add_comment, size: 18),
                        label: const Text('Input Catatan'),
                        onPressed: () => _showAddNoteDialog(
                          rs,
                          onSaved: () => setSheetState(() {}),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (notes.isEmpty)
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Belum ada catatan telp / janji bayar. Ketuk "Input Catatan" untuk mencatat hasil konfirmasi RS.',
                        style: TextStyle(color: Colors.black54, fontSize: 12.5),
                      ),
                    )
                  else
                    ...notes.map((n) => Card(
                          color: Colors.amber.shade50,
                          margin: const EdgeInsets.only(bottom: 6),
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.event_note,
                                color: Colors.deepOrange),
                            title: Text(
                              n.janjiBayarDate.isNotEmpty
                                  ? '${n.statusFollowup} • Janji Tgl: ${n.janjiBayarDate}'
                                  : n.statusFollowup,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            subtitle: Text(
                              '${n.catatan}\n(Dicatat: ${n.createdAt})',
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: IconButton(
                              icon: const Icon(Icons.delete_outline,
                                  size: 20, color: Colors.grey),
                              tooltip: 'Hapus Catatan',
                              onPressed: () async {
                                if (n.id != null) {
                                  await BillingDbHelper.instance
                                      .deleteFollowUpNote(n.id!);
                                  await _loadData();
                                  setSheetState(() {});
                                }
                              },
                            ),
                          ),
                        )),
                  const SizedBox(height: 14),
                  const Text(
                    'Kontak WhatsApp Terdaftar (Telp WA & Chat WA):',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  const SizedBox(height: 6),
                  if (rs.phones.isEmpty)
                    const Text(
                      'Belum ada nomor HP (Impor dari menu Data Pengirim / No. Telp).',
                      style: TextStyle(color: Colors.grey, fontSize: 13),
                    )
                  else
                    ...rs.phones.map((phone) => Card(
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.phone_android,
                                color: Colors.green),
                            title: Text(phone,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold)),
                            subtitle: const Text('Telp WA / Chat WA',
                                style: TextStyle(fontSize: 11)),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton.filledTonal(
                                  icon: const Icon(Icons.call,
                                      color: Colors.teal, size: 20),
                                  tooltip: 'Telepon via WhatsApp',
                                  onPressed: () => _callWhatsApp(
                                    phone,
                                    rs,
                                    onNoteAdded: () => setSheetState(() {}),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                IconButton.filledTonal(
                                  icon: const Icon(Icons.chat,
                                      color: Colors.green, size: 20),
                                  tooltip: 'Chat Tagihan via WhatsApp',
                                  onPressed: () => _chatWhatsApp(
                                    phone,
                                    rs,
                                    onNoteAdded: () => setSheetState(() {}),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )),
                  const SizedBox(height: 16),
                  const Text(
                    'Histori Deposit (Otomatis Filter Penarikan):',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  const SizedBox(height: 6),
                  if (snapshot.connectionState == ConnectionState.waiting)
                    const Center(child: CircularProgressIndicator())
                  else if (deposits.isEmpty)
                    const Text(
                      'Belum ada histori deposit untuk ID RS ini.',
                      style: TextStyle(color: Colors.grey, fontSize: 13),
                    )
                  else
                    ...deposits.map((d) => ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(
                            d.isValid ? Icons.check_circle : Icons.block,
                            color: d.isValid ? Colors.green : Colors.orange,
                          ),
                          title: Text(
                            '${formatRupiah(d.nominal)} • ${d.tanggalRaw}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              decoration: d.isValid
                                  ? null
                                  : TextDecoration.lineThrough,
                              color: d.isValid ? Colors.black : Colors.grey,
                            ),
                          ),
                          subtitle: Text(
                            'Saldo Akhir: ${formatRupiah(d.saldoAkhir)} | ${d.keterangan.isEmpty ? "-" : d.keterangan} ${d.isValid ? "" : "[DIABAIKAN]"}',
                          ),
                        )),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  // ==========================================================================
  // TAB 1: CEK TAGIHAN RS
  // ==========================================================================
  Widget _buildCekTagihanTab() {
    final baseScope = _selectedUpline == null
        ? _allData
        : _allData
            .where((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)
            .toList();
    final overdueCount = baseScope.where((e) => e.isOverdue7Days).length;
    final notedCount = baseScope.where((e) => e.latestNote != null).length;
    final suspendCount = baseScope.where((e) => e.isSuspend).length;

    String uplineName = '';
    if (_selectedUpline != null && _selectedUpline!.isNotEmpty) {
      for (final rs in _allData) {
        if (rs.kode.trim().toUpperCase() == _selectedUpline) {
          uplineName = rs.nama;
          break;
        }
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (_) => _applyFilter(),
            decoration: InputDecoration(
              hintText:
                  'Cari Kode RS, Nama, Upline, Pemilik, HP, atau Catatan...',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: _searchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        _applyFilter();
                      },
                    )
                  : null,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
          child: InkWell(
            onTap: _allData.isEmpty ? null : _showUplineFilterDialog,
            borderRadius: BorderRadius.circular(4),
            child: InputDecorator(
              decoration: InputDecoration(
                prefixIcon: Icon(
                  Icons.account_tree_outlined,
                  color: _selectedUpline != null ? Colors.indigo : null,
                ),
                border: const OutlineInputBorder(),
                isDense: true,
                filled: _selectedUpline != null,
                fillColor:
                    _selectedUpline != null ? Colors.indigo.shade50 : null,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                suffixIcon: _selectedUpline != null
                    ? IconButton(
                        icon: const Icon(Icons.clear, size: 20),
                        tooltip: 'Hapus Filter Upline',
                        onPressed: () {
                          setState(() => _selectedUpline = null);
                          _applyFilter();
                        },
                      )
                    : const Icon(Icons.arrow_drop_down),
              ),
              child: Text(
                _selectedUpline == null
                    ? 'Filter Upline: Semua Upline'
                    : _selectedUpline!.isEmpty
                        ? 'Upline: (Tanpa Upline)'
                        : 'Upline: $_selectedUpline${uplineName.isNotEmpty ? " • $uplineName" : ""}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: _selectedUpline != null
                      ? FontWeight.bold
                      : FontWeight.normal,
                  color: _selectedUpline != null
                      ? Colors.indigo.shade900
                      : Colors.black87,
                ),
              ),
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              FilterChip(
                label: Text('Semua RS (${baseScope.length})'),
                selected: !_onlyOverdue7Days &&
                    !_onlyHasDebt &&
                    !_onlyHasNote &&
                    !_onlySuspended,
                onSelected: (_) {
                  _onlyOverdue7Days = false;
                  _onlyHasDebt = false;
                  _onlyHasNote = false;
                  _onlySuspended = false;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Jatuh Tempo ≥ 7 Hari ($overdueCount)'),
                selected: _onlyOverdue7Days,
                selectedColor: Colors.red.shade100,
                onSelected: (v) {
                  _onlyOverdue7Days = v;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Suspend ($suspendCount)'),
                selected: _onlySuspended,
                selectedColor: Colors.red.shade100,
                onSelected: (v) {
                  _onlySuspended = v;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Janji Bayar / Catatan ($notedCount)'),
                selected: _onlyHasNote,
                selectedColor: Colors.amber.shade100,
                onSelected: (v) {
                  _onlyHasNote = v;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: const Text('Semua Saldo Minus'),
                selected: _onlyHasDebt,
                onSelected: (v) {
                  _onlyHasDebt = v;
                  _applyFilter();
                },
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _filteredData.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Belum ada data RS yang tampil.\nBuka menu (☰) atau tekan tombol di bawah untuk mengimpor file Excel.',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            FilledButton.icon(
                              icon: const Icon(Icons.upload_file),
                              label: const Text('Impor Excel Sekarang'),
                              onPressed: () => _pickAndImportSpreadsheet(0,
                                  fromDrawer: false),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _filteredData.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final rs = _filteredData[index];
                        final note = rs.latestNote;
                        return ListTile(
                          onTap: () => _openRsDetail(rs),
                          title: Row(
                            children: [
                              Text(
                                rs.kode,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  rs.nama,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              const SizedBox(width: 4),
                              _buildStatusBadges(rs),
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline} | Pemilik: ${rs.namaPemilik} | Limit: ${formatRupiah(rs.limitSaldo)}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  Text(
                                    rs.tagihan > 0
                                        ? 'Tagihan: ${formatRupiah(rs.tagihan)}'
                                        : 'Saldo: ${formatRupiah(rs.saldo)}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: rs.tagihan > 0
                                          ? Colors.red.shade800
                                          : Colors.green.shade800,
                                    ),
                                  ),
                                  if (rs.daysSinceLastDeposit != null)
                                    Text(
                                      'Depo: ${rs.daysSinceLastDeposit} hr lalu',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: rs.isOverdue7Days
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                        color: rs.isOverdue7Days
                                            ? Colors.red
                                            : Colors.grey.shade700,
                                      ),
                                    ),
                                ],
                              ),
                              if (note != null)
                                Container(
                                  margin: const EdgeInsets.only(top: 4),
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 3),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.shade100,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    note.janjiBayarDate.isNotEmpty
                                        ? '📌 ${note.statusFollowup} (${note.janjiBayarDate}): ${note.catatan}'
                                        : '📌 ${note.statusFollowup}: ${note.catatan}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.brown.shade900,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  // ==========================================================================
  // TAB 2: HISTORI DEPOSIT
  // ==========================================================================
  Widget _buildHistoriDepositTab() {
    final validCount = _allDeposits.where((d) => d.isValid).length;
    final invalidCount = _allDeposits.length - validCount;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _depoSearchCtrl,
            onChanged: (_) => _applyDepoFilter(),
            decoration: InputDecoration(
              hintText: 'Cari Kode RS, Nama RS, Tanggal, atau Keterangan...',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: _depoSearchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _depoSearchCtrl.clear();
                        _applyDepoFilter();
                      },
                    )
                  : null,
            ),
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              FilterChip(
                label: Text('Semua Mutasi (${_allDeposits.length})'),
                selected: _depoFilterMode == 0,
                onSelected: (_) {
                  _depoFilterMode = 0;
                  _applyDepoFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Deposit Valid ($validCount)'),
                selected: _depoFilterMode == 1,
                selectedColor: Colors.green.shade100,
                onSelected: (_) {
                  _depoFilterMode = 1;
                  _applyDepoFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Ditarik / Batal ($invalidCount)'),
                selected: _depoFilterMode == 2,
                selectedColor: Colors.orange.shade100,
                onSelected: (_) {
                  _depoFilterMode = 2;
                  _applyDepoFilter();
                },
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _filteredDeposits.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Belum ada data Histori Deposit.\nImpor file Histori Deposit dari menu (☰) atau tombol di bawah.',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.upload_file),
                              label: const Text('Impor Histori Deposit'),
                              onPressed: () => _pickAndImportSpreadsheet(2,
                                  fromDrawer: false),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _filteredDeposits.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final d = _filteredDeposits[index];
                        return ListTile(
                          onTap: () => _openRsDetail(
                            _findOrBuildRs(d.kodeRs, namaRs: d.namaRs),
                          ),
                          leading: CircleAvatar(
                            backgroundColor: d.isValid
                                ? Colors.green.shade100
                                : Colors.orange.shade100,
                            child: Icon(
                              d.isValid ? Icons.check_circle : Icons.block,
                              color: d.isValid ? Colors.green : Colors.orange,
                            ),
                          ),
                          title: Row(
                            children: [
                              Text(
                                d.kodeRs,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold),
                              ),
                              if (d.namaRs.isNotEmpty) ...[
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    d.namaRs,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 13),
                                  ),
                                ),
                              ] else
                                const Spacer(),
                              Text(
                                formatRupiah(d.nominal),
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  decoration: d.isValid
                                      ? null
                                      : TextDecoration.lineThrough,
                                  color: d.isValid
                                      ? Colors.green.shade800
                                      : Colors.grey,
                                ),
                              ),
                            ],
                          ),
                          subtitle: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '${d.tanggalRaw}  •  Saldo Akhir: ${formatRupiah(d.saldoAkhir)}',
                                style: const TextStyle(
                                    fontSize: 12, fontWeight: FontWeight.w500),
                              ),
                              Text(
                                '${d.keterangan.isEmpty ? "-" : d.keterangan} ${d.isValid ? "" : "[DIABAIKAN]"}',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: d.isValid
                                      ? Colors.black54
                                      : Colors.deepOrange,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  // ==========================================================================
  // TAB 3: NO. PENGIRIM / TELEPON RS
  // ==========================================================================
  Widget _buildNoPengirimTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _phoneSearchCtrl,
            onChanged: (_) => _applyPhoneFilter(),
            decoration: InputDecoration(
              hintText: 'Cari Kode RS, Nama RS, Nomor HP, atau WA/SMS...',
              prefixIcon: const Icon(Icons.search),
              border: const OutlineInputBorder(),
              isDense: true,
              suffixIcon: _phoneSearchCtrl.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _phoneSearchCtrl.clear();
                        _applyPhoneFilter();
                      },
                    )
                  : null,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Menampilkan ${_filteredPhones.length} dari ${_allPhones.length} nomor',
                style: const TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const Text(
                'Pintasan Telp WA & Chat WA',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Colors.teal),
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : _filteredPhones.isEmpty
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Text(
                              'Belum ada data No. Pengirim / Telp RS.\nImpor file Data Pengirim dari menu (☰) atau tombol di bawah.',
                              textAlign: TextAlign.center,
                            ),
                            const SizedBox(height: 12),
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.upload_file),
                              label: const Text('Impor No. Pengirim'),
                              onPressed: () => _pickAndImportSpreadsheet(3,
                                  fromDrawer: false),
                            ),
                          ],
                        ),
                      ),
                    )
                  : ListView.separated(
                      itemCount: _filteredPhones.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final p = _filteredPhones[index];
                        final rs = _findOrBuildRs(p.kodeRs, namaRs: p.namaRs);
                        return ListTile(
                          onTap: () => _openRsDetail(rs),
                          leading: CircleAvatar(
                            backgroundColor: p.label == 'WA'
                                ? Colors.green.shade50
                                : Colors.teal.shade50,
                            child: Text(
                              p.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                color: p.label == 'WA'
                                    ? Colors.green.shade800
                                    : Colors.teal.shade800,
                              ),
                            ),
                          ),
                          title: Text(
                            p.phoneNumber,
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          subtitle: Text(
                            '${p.kodeRs}${p.namaRs.isNotEmpty ? " • ${p.namaRs}" : ""}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton.filledTonal(
                                icon: const Icon(Icons.call,
                                    color: Colors.teal, size: 20),
                                tooltip: 'Telp via WhatsApp',
                                onPressed: () => _callWhatsApp(
                                  p.phoneNumber,
                                  rs,
                                ),
                              ),
                              const SizedBox(width: 6),
                              IconButton.filledTonal(
                                icon: const Icon(Icons.chat,
                                    color: Colors.green, size: 20),
                                tooltip: 'Chat Tagihan via WhatsApp',
                                onPressed: () => _chatWhatsApp(
                                  p.phoneNumber,
                                  rs,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Cek Data & Tagihan RS'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
          actions: [
            IconButton(
              icon: const Icon(Icons.info_outline),
              tooltip: 'Tentang Aplikasi & Pembuat',
              onPressed: () => _showAboutAppDialog(),
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(
                icon: const Icon(Icons.receipt_long, size: 20),
                text: 'Cek Tagihan (${_stats.masterCount})',
              ),
              Tab(
                icon: const Icon(Icons.history, size: 20),
                text: 'Histori Depo (${_stats.depositCount})',
              ),
              Tab(
                icon: const Icon(Icons.contact_phone, size: 20),
                text: 'No. Pengirim (${_stats.phoneCount})',
              ),
            ],
          ),
        ),
        drawer: Drawer(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              DrawerHeader(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary,
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Icon(Icons.fact_check, color: Colors.white, size: 40),
                    SizedBox(height: 8),
                    Text(
                      'Monitoring Piutang RS',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      'Impor Excel / CSV OtoMax',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
                child: Text(
                  'IMPOR DATA (.XLSX / .XLS / .CSV)',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.auto_awesome, color: Colors.purple),
                title: const Text('Impor Semua Sekaligus (3 Tab)'),
                subtitle: const Text('1 file Excel isi Master, Mutasi & Pengirim'),
                onTap: () => _pickAndImportSpreadsheet(0),
              ),
              const Divider(height: 8),
              ListTile(
                leading: const Icon(Icons.people_alt, color: Colors.indigo),
                title: const Text('1. Impor Data Master RS'),
                subtitle: Text('Tersimpan: ${_stats.masterCount} akun'),
                onTap: () => _pickAndImportSpreadsheet(1),
              ),
              ListTile(
                leading: const Icon(Icons.history_edu, color: Colors.teal),
                title: const Text('2. Impor Histori Deposit'),
                subtitle: Text('Tersimpan: ${_stats.depositCount} mutasi'),
                onTap: () => _pickAndImportSpreadsheet(2),
              ),
              ListTile(
                leading:
                    const Icon(Icons.contact_phone, color: Colors.deepOrange),
                title: const Text('3. Impor Pengirim / No. Telp'),
                subtitle: Text('Tersimpan: ${_stats.phoneCount} nomor'),
                onTap: () => _pickAndImportSpreadsheet(3),
              ),
              const Divider(),
              ListTile(
                leading:
                    const Icon(Icons.info_outline, color: Colors.blueGrey),
                title: const Text('Tentang Aplikasi & Pembuat'),
                subtitle: const Text('v1.3.2 • Tuwuh Widadi'),
                onTap: () => _showAboutAppDialog(fromDrawer: true),
              ),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildCekTagihanTab(),
            _buildHistoriDepositTab(),
            _buildNoPengirimTab(),
          ],
        ),
      ),
    );
  }
}
