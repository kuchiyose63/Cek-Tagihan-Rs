import 'services/build_info.dart';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'models/billing_models.dart';
import 'services/billing_database.dart';
import 'services/spreadsheet_parser.dart';

const String kAppVersion = '1.4.4';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const CekTagihanRsApp());
}

class CekTagihanRsApp extends StatelessWidget {
  const CekTagihanRsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cek Tagihan RS',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF3F51B5),
        scaffoldBackgroundColor: const Color(0xFFF4F6FA),
        appBarTheme: const AppBarTheme(
          centerTitle: false,
          elevation: 0,
          backgroundColor: Color(0xFF3F51B5),
          foregroundColor: Colors.white,
        ),
      ),
      home: const MainBillingScreen(),
    );
  }
}

class MainBillingScreen extends StatefulWidget {
  const MainBillingScreen({super.key});

  @override
  State<MainBillingScreen> createState() => _MainBillingScreenState();
}

class _MainBillingScreenState extends State<MainBillingScreen> {
  int _tabIndex = 0;
  int _loadingOpId = 0;
  bool _isLoadingData = true;
  String _oneDriveUrl = kDefaultOneDriveUrl;

  List<BelumTuntasItem> _belumTuntasList = [];
  List<ResellerMaster> _allResellers = [];
  List<DepositMutation> _allDeposits = [];
  List<SenderPhoneItem> _allSenders = [];

  final TextEditingController _searchCtrl = TextEditingController();
  String _searchQuery = '';
  String _selectedUpline = 'ALL';
  String _btFilter = 'ALL'; // ALL, REKAP, NOTE, SUSPEND
  String _rsFilter = 'ALL'; // ALL, TAGIHAN, OVERDUE, SUSPEND, REKAP
  String _depoFilter = 'ALL'; // ALL, MASUK, TARIK

  @override
  void initState() {
    super.initState();
    _loadAllFromDb();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAllFromDb() async {
    setState(() => _isLoadingData = true);
    try {
      final db = BillingDbHelper.instance;
      final url = await db.getOneDriveUrl();
      final bt = await db.getAllBelumTuntasItems();
      final rs = await db.getAllResellers();
      final dp = await db.getAllDeposits();
      final sd = await db.getAllSenders();
      if (!mounted) return;
      setState(() {
        _oneDriveUrl = url;
        _belumTuntasList = bt;
        _allResellers = rs;
        _allDeposits = dp;
        _allSenders = sd;
      });
    } finally {
      if (mounted) {
        setState(() => _isLoadingData = false);
      }
    }
  }

  String _formatRupiah(int amount) {
    final isNeg = amount < 0;
    final digits = amount.abs().toString();
    final buf = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      final revIdx = digits.length - i;
      if (i > 0 && revIdx % 3 == 0) {
        buf.write('.');
      }
      buf.write(digits[i]);
    }
    return '${isNeg ? "-Rp " : "Rp "}${buf.toString()}';
  }

  int get _rekapCount {
    final codes = <String>{};
    for (final item in _belumTuntasList) {
      if (item.isInRekap) codes.add(item.kode);
    }
    for (final rs in _allResellers) {
      if (rs.isInRekap) codes.add(rs.kode);
    }
    return codes.length;
  }

  List<String> get _uplineOptions {
    final set = <String>{};
    if (_tabIndex == 0) {
      for (final item in _belumTuntasList) {
        if (item.kodeUpline.trim().isNotEmpty) {
          set.add(item.kodeUpline.trim().toUpperCase());
        }
      }
    } else {
      for (final rs in _allResellers) {
        if (rs.kodeUpline.trim().isNotEmpty) {
          set.add(rs.kodeUpline.trim().toUpperCase());
        }
      }
    }
    final list = set.toList()..sort();
    return list;
  }

  List<BelumTuntasItem> get _filteredBelumTuntas {
    final q = _searchQuery.trim().toLowerCase();
    return _belumTuntasList.where((item) {
      if (_selectedUpline != 'ALL' &&
          item.kodeUpline.toUpperCase() != _selectedUpline) {
        return false;
      }
      if (_btFilter == 'REKAP' && !item.isInRekap) return false;
      if (_btFilter == 'NOTE' && item.latestNote == null) return false;
      if (_btFilter == 'SUSPEND' && !item.isSuspend) return false;

      if (q.isEmpty) return true;
      return item.kode.toLowerCase().contains(q) ||
          item.nama.toLowerCase().contains(q) ||
          item.namaPemilik.toLowerCase().contains(q) ||
          item.keterangan.toLowerCase().contains(q) ||
          item.phones.any((p) => p.contains(q));
    }).toList();
  }

  List<ResellerMaster> get _filteredResellers {
    final q = _searchQuery.trim().toLowerCase();
    return _allResellers.where((rs) {
      if (_selectedUpline != 'ALL' &&
          rs.kodeUpline.toUpperCase() != _selectedUpline) {
        return false;
      }
      if (_rsFilter == 'TAGIHAN' && rs.tagihan <= 0) return false;
      if (_rsFilter == 'OVERDUE' && !rs.isOverdue7Days) return false;
      if (_rsFilter == 'SUSPEND' && !rs.isSuspend) return false;
      if (_rsFilter == 'REKAP' && !rs.isInRekap) return false;

      if (q.isEmpty) return true;
      return rs.kode.toLowerCase().contains(q) ||
          rs.nama.toLowerCase().contains(q) ||
          rs.namaPemilik.toLowerCase().contains(q) ||
          rs.keterangan.toLowerCase().contains(q) ||
          rs.phones.any((p) => p.contains(q));
    }).toList();
  }

  List<DepositMutation> get _filteredDeposits {
    final q = _searchQuery.trim().toLowerCase();
    return _allDeposits.where((d) {
      if (_depoFilter == 'MASUK' && d.isPenarikan) return false;
      if (_depoFilter == 'TARIK' && !d.isPenarikan) return false;
      if (q.isEmpty) return true;
      return d.kodeRs.toLowerCase().contains(q) ||
          d.namaRs.toLowerCase().contains(q) ||
          d.keterangan.toLowerCase().contains(q) ||
          d.tanggal.toLowerCase().contains(q);
    }).toList();
  }

  List<SenderPhoneItem> get _filteredSenders {
    final q = _searchQuery.trim().toLowerCase();
    return _allSenders.where((s) {
      if (q.isEmpty) return true;
      return s.kodeRs.toLowerCase().contains(q) ||
          s.namaRs.toLowerCase().contains(q) ||
          s.nomor.toLowerCase().contains(q);
    }).toList();
  }

  // ==========================================================================
  // DIALOG LOADING (BISA DIBATALKAN DENGAN BACK ATAU TOMBOL BATAL)
  // ==========================================================================
  int _showCancellableLoadingDialog(String message) {
    final opId = ++_loadingOpId;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: true,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            _loadingOpId++;
          }
        },
        child: AlertDialog(
          content: Row(
            children: [
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Text(
                  message,
                  style: const TextStyle(fontSize: 14),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                _loadingOpId++;
                if (ctx.mounted) Navigator.of(ctx).pop();
              },
              child: const Text('Batal'),
            ),
          ],
        ),
      ),
    );
    return opId;
  }

  void _closeLoadingDialogIfActive(int opId) {
    if (_loadingOpId == opId && mounted) {
      _loadingOpId++;
      Navigator.of(context, rootNavigator: true).maybePop();
    }
  }

  Future<void> _showResultDialog({
    required bool success,
    required String title,
    required String message,
  }) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Column(
          children: [
            Icon(
              success ? Icons.check_circle : Icons.error,
              color: success ? Colors.green : Colors.red,
              size: 48,
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Text(
            message,
            style: const TextStyle(fontSize: 13.5, height: 1.4),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  // ==========================================================================
  // SYNC ONEDRIVE & PENGATURAN LINK
  // ==========================================================================
  Future<void> _syncFromOneDrive() async {
    final url = _oneDriveUrl.trim();
    if (url.isEmpty) {
      await _showOneDriveConfigDialog(autoSyncAfterSave: true);
      return;
    }

    final opId = _showCancellableLoadingDialog(
      'Mengunduh file dari OneDrive &\nmembaca tabel BELUM TUNTAS...',
    );

    try {
      final bytes = await SpreadsheetParser.downloadExcelFromOneDrive(url);
      if (_loadingOpId != opId) return;

      final parsedTables = await Isolate.run(
        () => SpreadsheetParser.parseSpreadsheetBytes(bytes, 'OneDrive.xlsx'),
      );
      if (_loadingOpId != opId) return;

      final summary = await BillingDbHelper.instance.importBelumTuntasFromSheets(
        parsedTables,
        sourceLabel: 'OneDrive',
      );
      if (_loadingOpId != opId) return;

      _closeLoadingDialogIfActive(opId);
      await _loadAllFromDb();
      await _showResultDialog(
        success: true,
        title: 'Sync OneDrive Berhasil',
        message: summary,
      );
    } catch (e) {
      if (_loadingOpId != opId) return;
      _closeLoadingDialogIfActive(opId);
      await _showResultDialog(
        success: false,
        title: 'Sync OneDrive Gagal',
        message: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  Future<void> _showOneDriveConfigDialog({bool autoSyncAfterSave = false}) async {
    final urlCtrl = TextEditingController(text: _oneDriveUrl);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Link Excel OneDrive'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tempel link berbagi publik OneDrive (1drv.ms / onedrive.live.com) yang berisi tabel BELUM TUNTAS:',
              style: TextStyle(fontSize: 12.5),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: urlCtrl,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'https://1drv.ms/x/...',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              urlCtrl.text = kDefaultOneDriveUrl;
            },
            child: const Text('Kosongkan'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Batal'),
          ),
          FilledButton(
            onPressed: () async {
              final newUrl = urlCtrl.text.trim();
              await BillingDbHelper.instance.saveOneDriveUrl(newUrl);
              if (!mounted) return;
              setState(() => _oneDriveUrl = newUrl);
              if (ctx.mounted) Navigator.pop(ctx);
              if (autoSyncAfterSave && newUrl.isNotEmpty) {
                await _syncFromOneDrive();
              }
            },
            child: const Text('Simpan & Sync'),
          ),
        ],
      ),
    );
    urlCtrl.dispose();
  }

  // ==========================================================================
  // IMPOR DATA SEKALIGUS (.XLSX / .CSV)
  // ==========================================================================
  Future<void> _importExcelSekaligus() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'xls', 'csv'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty) return;

      final file = picked.files.first;
      Uint8List? bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null || bytes.isEmpty) {
        throw Exception('Gagal membaca isi file yang dipilih.');
      }

      final fileName = file.name;
      final fileBytes = bytes;
      final opId = _showCancellableLoadingDialog(
        'Membaca All RS, Mutasi Deposit &\nPengirim...',
      );

      try {
        final parsedTables = await Isolate.run(
          () => SpreadsheetParser.parseSpreadsheetBytes(fileBytes, fileName),
        );
        if (_loadingOpId != opId) return;

        final summary = await BillingDbHelper.instance.importAllDataSekaligus(
          parsedTables,
          sourceLabel: fileName,
        );
        if (_loadingOpId != opId) return;

        _closeLoadingDialogIfActive(opId);
        await _loadAllFromDb();
        await _showResultDialog(
          success: true,
          title: 'Impor Data Berhasil',
          message: summary,
        );
      } catch (e) {
        if (_loadingOpId != opId) return;
        _closeLoadingDialogIfActive(opId);
        await _showResultDialog(
          success: false,
          title: 'Impor Data Gagal',
          message: e.toString().replaceFirst('Exception: ', ''),
        );
      }
    } catch (e) {
      await _showResultDialog(
        success: false,
        title: 'Gagal Memilih File',
        message: e.toString().replaceFirst('Exception: ', ''),
      );
    }
  }

  // ==========================================================================
  // EXPORT BACKUP BELUM TUNTAS (.XLSX)
  // ==========================================================================
  Future<void> _exportBelumTuntasXlsx() async {
    if (_belumTuntasList.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Belum ada data Belum Tuntas untuk diekspor.')),
      );
      return;
    }

    try {
      final headers = await BillingDbHelper.instance.getSavedHeaders();
      final xlsxBytes = BelumTuntasExcelExporter.buildBackupXlsx(
        headers: headers,
        items: _belumTuntasList,
      );

      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}';
      final fileName = 'Backup_Belum_Tuntas_$stamp.xlsx';

      String? savedPath;
      try {
        savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Simpan Backup Excel (.xlsx)',
          fileName: fileName,
          bytes: xlsxBytes,
        );
      } catch (_) {}

      if (savedPath == null) {
        final dir = Directory('/storage/emulated/0/Download');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final outFile = File('${dir.path}/$fileName');
        await outFile.writeAsBytes(xlsxBytes, flush: true);
        savedPath = outFile.path;
      }

      await _showResultDialog(
        success: true,
        title: 'Backup .XLSX Tersimpan',
        message: 'File berhasil disimpan:\n$savedPath',
      );
    } catch (e) {
      await _showResultDialog(
        success: false,
        title: 'Gagal Export .XLSX',
        message: e.toString(),
      );
    }
  }

  // ==========================================================================
  // WHATSAPP, CATATAN FOLLOW-UP & DETAIL RESELLER
  // ==========================================================================
  Future<void> _openWhatsApp({
    required String rawPhone,
    required String kode,
    required String nama,
    required int tagihan,
    required int saldo,
  }) async {
    var digits = rawPhone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.startsWith('0')) {
      digits = '62${digits.substring(1)}';
    } else if (digits.startsWith('8')) {
      digits = '62$digits';
    }

    final text = tagihan > 0
        ? 'Halo *$nama* ($kode),\nMenginformasikan tagihan/minus saldo saat ini sebesar *${_formatRupiah(tagihan)}* (Saldo: ${_formatRupiah(saldo)}). Mohon konfirmasi pembayarannya. Terima kasih.'
        : 'Halo *$nama* ($kode),\nInformasi saldo saat ini: *${_formatRupiah(saldo)}*. Terima kasih.';

    final uri = Uri.parse(
      'https://wa.me/$digits?text=${Uri.encodeComponent(text)}',
    );
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Tidak dapat membuka WhatsApp.')),
      );
    }
  }

  Future<void> _showPhonePickerAndWa({
    required List<String> phones,
    required String kode,
    required String nama,
    required int tagihan,
    required int saldo,
  }) async {
    if (phones.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Nomor HP/WA untuk $kode belum tersedia.')),
      );
      return;
    }
    if (phones.length == 1) {
      await _openWhatsApp(
        rawPhone: phones.first,
        kode: kode,
        nama: nama,
        tagihan: tagihan,
        saldo: saldo,
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'Pilih Nomor WA ($kode - $nama)',
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
            ),
            for (final p in phones)
              ListTile(
                leading: const Icon(Icons.chat, color: Colors.green),
                title: Text(p),
                onTap: () {
                  Navigator.pop(ctx);
                  _openWhatsApp(
                    rawPhone: p,
                    kode: kode,
                    nama: nama,
                    tagihan: tagihan,
                    saldo: saldo,
                  );
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showAddFollowUpDialog({
    required String kode,
    required String nama,
    FollowUpNote? existing,
  }) async {
    final statusOptions = <String>[
      'Janji Bayar',
      'Sudah Dihubungi',
      'Belum Respon',
      'Cicil / Bertahap',
      'Kendala / Konfirmasi',
      'Lunas / Selesai',
    ];
    String selectedStatus = existing != null &&
            statusOptions.contains(existing.statusFollowup)
        ? existing.statusFollowup
        : statusOptions.first;
    final janjiCtrl =
        TextEditingController(text: existing?.janjiBayarDate ?? '');
    final noteCtrl = TextEditingController(text: existing?.catatan ?? '');
    bool addToRekap = true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => AlertDialog(
          title: Text('Catatan Follow-Up ($kode)'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  nama,
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: selectedStatus,
                  decoration: const InputDecoration(
                    labelText: 'Status Follow-Up',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: statusOptions
                      .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) {
                      setModalState(() => selectedStatus = val);
                    }
                  },
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: janjiCtrl,
                  decoration: InputDecoration(
                    labelText: 'Tanggal Janji Bayar (opsional)',
                    hintText: 'Contoh: 30/11/2026',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.calendar_today, size: 18),
                      onPressed: () async {
                        final picked = await showDatePicker(
                          context: ctx,
                          initialDate: DateTime.now(),
                          firstDate: DateTime(2024),
                          lastDate: DateTime(2030),
                        );
                        if (picked != null) {
                          janjiCtrl.text =
                              '${picked.day.toString().padLeft(2, '0')}/${picked.month.toString().padLeft(2, '0')}/${picked.year}';
                        }
                      },
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Keterangan / Hasil Konfirmasi',
                    hintText: 'Tulis hasil chat atau keterangan penagihan...',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: addToRekap,
                  onChanged: (v) =>
                      setModalState(() => addToRekap = v ?? true),
                  title: const Text(
                    'Masukkan ke daftar Rekap',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () async {
                await BillingDbHelper.instance.addFollowUpNote(
                  kodeRs: kode,
                  statusFollowup: selectedStatus,
                  janjiBayarDate: janjiCtrl.text.trim(),
                  catatan: noteCtrl.text.trim(),
                  alsoAddToRekap: addToRekap,
                );
                if (ctx.mounted) Navigator.pop(ctx);
                await _loadAllFromDb();
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
    janjiCtrl.dispose();
    noteCtrl.dispose();
  }

  Future<void> _showDetailBottomSheet({
    required String kode,
    required String nama,
    required String upline,
    required String penjab,
    required String jadwal,
    required String keterangan,
    required String tglAktivitas,
    required int limitSaldo,
    required int saldo,
    required int tagihan,
    required List<String> phones,
    required bool isInRekap,
    String lastDepositDate = '-',
    int lastDepositAmount = 0,
  }) async {
    final notes = await BillingDbHelper.instance.getNotesForRs(kode);
    final rawDeposits = await BillingDbHelper.instance.getDepositsForRs(kode);
    final incomingDeposits = rawDeposits
        .where((d) => !d.isPenarikan && d.jumlah > 0)
        .take(20)
        .toList();

    String effectiveLastDepoDate = lastDepositDate;
    int effectiveLastDepoAmount = lastDepositAmount;
    if ((effectiveLastDepoDate == '-' || effectiveLastDepoDate.isEmpty) &&
        incomingDeposits.isNotEmpty) {
      effectiveLastDepoDate = incomingDeposits.first.tanggal;
      effectiveLastDepoAmount = incomingDeposits.first.jumlah;
    }

    if (!mounted) return;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.78,
        maxChildSize: 0.94,
        builder: (_, scrollCtrl) => ListView(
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
                        '$kode • $nama',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Upline: ${upline.isEmpty ? "-" : upline} | Penjab: ${penjab.isEmpty ? "-" : penjab}',
                        style: TextStyle(
                            color: Colors.grey.shade700, fontSize: 13),
                      ),
                    ],
                  ),
                ),
                if (phones.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showPhonePickerAndWa(
                        phones: phones,
                        kode: kode,
                        nama: nama,
                        tagihan: tagihan,
                        saldo: saldo,
                      );
                    },
                    icon: const Icon(Icons.chat, size: 18),
                    label: const Text('WA'),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () async {
                  await BillingDbHelper.instance
                      .setRekapStatus(kode, !isInRekap);
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _loadAllFromDb();
                },
                icon: Icon(
                    isInRekap ? Icons.check_circle : Icons.playlist_add),
                label: Text(isInRekap
                    ? 'Sudah Masuk Rekap Follow-Up (Ketuk untuk Hapus)'
                    : 'Tambah ke Rekap Follow-Up'),
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: tagihan > 0
                    ? const Color(0xFFFDF2F2)
                    : const Color(0xFFF1F5FB),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: tagihan > 0
                      ? Colors.red.shade100
                      : Colors.indigo.shade100,
                ),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Tagihan:', style: TextStyle(fontSize: 13.5)),
                      Text(
                        _formatRupiah(tagihan),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                          color: Color(0xFFB71C1C),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Limit Saldo:',
                          style: TextStyle(fontSize: 13)),
                      Text(
                        _formatRupiah(limitSaldo),
                        style: const TextStyle(
                            fontWeight: FontWeight.w600, fontSize: 13.5),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Deposit Terakhir:',
                          style: TextStyle(fontSize: 13)),
                      Flexible(
                        child: Text(
                          effectiveLastDepoDate == '-'
                              ? '-'
                              : '$effectiveLastDepoDate${effectiveLastDepoAmount > 0 ? " (${_formatRupiah(effectiveLastDepoAmount)})" : ""}',
                          textAlign: TextAlign.end,
                          style: const TextStyle(
                              fontWeight: FontWeight.w600, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (jadwal.isNotEmpty ||
                tglAktivitas.isNotEmpty ||
                keterangan.isNotEmpty ||
                phones.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (jadwal.isNotEmpty)
                    _infoChip('Jadwal', jadwal, Colors.teal),
                  if (tglAktivitas.isNotEmpty)
                    _infoChip('Aktivitas', tglAktivitas, Colors.blueGrey),
                  if (phones.isNotEmpty)
                    _infoChip('No. Pengirim', phones.join(', '), Colors.green),
                ],
              ),
              if (keterangan.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text('Keterangan: $keterangan',
                    style: const TextStyle(fontSize: 12.5)),
              ],
            ],
            const Divider(height: 24),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Catatan Telp & Janji Bayar:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                ),
                FilledButton.tonalIcon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _showAddFollowUpDialog(kode: kode, nama: nama);
                  },
                  icon: const Icon(Icons.add_box_outlined, size: 18),
                  label: const Text('Input Catatan'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            if (notes.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.shade100,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'Belum ada catatan telp / janji bayar.',
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
              )
            else
              for (final n in notes)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    title: Text(
                      '${n.statusFollowup}${n.janjiBayarDate.isNotEmpty ? " • Janji: ${n.janjiBayarDate}" : ""}',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${n.catatan.isEmpty ? "-" : n.catatan}\n(${n.createdAt})',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline, color: Colors.red),
                      onPressed: () async {
                        if (n.id != null) {
                          await BillingDbHelper.instance
                              .deleteFollowUpNote(n.id!);
                          if (ctx.mounted) Navigator.pop(ctx);
                          await _loadAllFromDb();
                        }
                      },
                    ),
                  ),
                ),
            const Divider(height: 24),
            Text(
              'Riwayat Mutasi Deposit Masuk (${incomingDeposits.length} Terakhir):',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            const SizedBox(height: 8),
            if (incomingDeposits.isEmpty)
              const Text('Belum ada mutasi deposit masuk untuk akun ini.',
                  style: TextStyle(color: Colors.grey))
            else
              for (final d in incomingDeposits)
                Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    dense: true,
                    leading: const Icon(
                      Icons.arrow_downward,
                      color: Colors.green,
                      size: 20,
                    ),
                    title: Text(
                      _formatRupiah(d.jumlah),
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: Colors.green.shade700,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text('${d.tanggal} • ${d.keterangan}'),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  Widget _infoChip(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$label: $value',
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w600,
          fontSize: 12,
        ),
      ),
    );
  }

  // ==========================================================================
  // DIALOG LOG VERSI & TENTANG APLIKASI
  // ==========================================================================
  void _showChangelogDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.history_edu_outlined, color: Color(0xFF3F51B5)),
            SizedBox(width: 8),
            Text('Log Versi Aplikasi'),
          ],
        ),
        content: const SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'v1.4.4 (Terbaru)',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              SizedBox(height: 4),
              Text(
                '• Perbaikan unduhan OneDrive dengan timeout otomatis & deteksi halaman web/login\n'
                '• Penambahan tombol Batal pada dialog loading agar tidak perlu Force Close\n'
                '• Proses baca Excel dipindahkan ke background Isolate agar layar tidak macet',
                style: TextStyle(fontSize: 13, height: 1.4),
              ),
              SizedBox(height: 14),
              Text(
                'v1.4.3',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              SizedBox(height: 4),
              Text(
                '• Perbaikan pencarian Data All RS agar tidak ikut memunculkan daftar downline\n'
                '• Riwayat Mutasi Deposit menampilkan 20 mutasi deposit masuk terakhir\n'
                '• Pengembalian menu Log Versi & Tentang Aplikasi di Drawer',
                style: TextStyle(fontSize: 13, height: 1.4),
              ),
              SizedBox(height: 14),
              Text(
                'v1.4.2',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              SizedBox(height: 4),
              Text(
                '• Perbaikan parser XML .xlsx & pembacaan sheet Pengirim hingga 150.000 baris\n'
                '• Pengosongan default URL OneDrive',
                style: TextStyle(fontSize: 13, height: 1.4),
              ),
              SizedBox(height: 14),
              Text(
                'v1.4.0 - v1.4.1',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
              ),
              SizedBox(height: 4),
              Text(
                '• Menu Rekap Follow-Up, ekspor gambar & backup .XLSX\n'
                '• Pemisahan modul database, parser, dan model data',
                style: TextStyle(fontSize: 13, height: 1.4),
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

  void _showAboutDialog() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.info_outline, color: Color(0xFF3F51B5)),
            SizedBox(width: 8),
            Text('Tentang Aplikasi'),
          ],
        ),
        content: const Text(
          'Cek Tagihan RS\n'
          'Versi $kAppVersion\n\n'
          'Aplikasi monitoring tagihan reseller (Belum Tuntas), master data All RS, mutasi deposit, nomor pengirim, serta rekap follow-up penagihan berbasis database offline dan sinkronisasi Excel / OneDrive.',
          style: TextStyle(fontSize: 13.5, height: 1.45),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _openRekapScreen() async {
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => const RekapScreen()),
    );
    await _loadAllFromDb();
  }

  // ==========================================================================
  // BUILD UI UTAMA
  // ==========================================================================
  @override
  Widget build(BuildContext context) {
    final titles = <String>[
      'Tagihan Belum Tuntas',
      'Data All RS',
      'Histori Deposit',
      'No. Pengirim',
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_tabIndex]),
        actions: [
          IconButton(
            tooltip: 'Sync OneDrive',
            icon: const Icon(Icons.cloud_sync_outlined),
            onPressed: _syncFromOneDrive,
          ),
          TextButton.icon(
            onPressed: _openRekapScreen,
            style: TextButton.styleFrom(foregroundColor: Colors.white),
            icon: const Icon(Icons.assignment_turned_in_outlined, size: 20),
            label: Text(
              _rekapCount > 0 ? 'Rekap ($_rekapCount)' : 'Rekap',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
      drawer: _buildDrawer(),
      body: _isLoadingData
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                if (_tabIndex == 0) _buildBelumTuntasHeader(),
                if (_tabIndex == 1) _buildAllRsHeader(),
                if (_tabIndex == 2) _buildDepoHeader(),
                if (_tabIndex == 3) _buildSenderHeader(),
                _buildSearchAndFilters(),
                Expanded(child: _buildActiveTabBody()),
              ],
            ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (idx) {
          setState(() {
            _tabIndex = idx;
            _selectedUpline = 'ALL';
          });
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.assignment_late_outlined),
            selectedIcon: Icon(Icons.assignment_late),
            label: 'Belum Tuntas',
          ),
          NavigationDestination(
            icon: Icon(Icons.store_outlined),
            selectedIcon: Icon(Icons.store),
            label: 'Data All RS',
          ),
          NavigationDestination(
            icon: Icon(Icons.receipt_long_outlined),
            selectedIcon: Icon(Icons.receipt_long),
            label: 'Histori Depo',
          ),
          NavigationDestination(
            icon: Icon(Icons.contact_phone_outlined),
            selectedIcon: Icon(Icons.contact_phone),
            label: 'No. Pengirim',
          ),
        ],
      ),
    );
  }

  Widget _buildDrawer() {
    return Drawer(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          DrawerHeader(
            decoration: const BoxDecoration(color: Color(0xFF3F51B5)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                const Icon(Icons.account_balance_wallet,
                    color: Colors.white, size: 36),
                const SizedBox(height: 10),
                const Text(
                  'Cek Tagihan RS',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Versi $kAppVersion • ${_belumTuntasList.length} Belum Tuntas | ${_allResellers.length} All RS',
                  style: const TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.cloud_download_outlined),
            title: const Text('Sync OneDrive (Belum Tuntas)'),
            subtitle: Text(
              _oneDriveUrl.isEmpty ? 'Link belum diatur' : 'Tarik data terbaru',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () {
              Navigator.pop(context);
              _syncFromOneDrive();
            },
          ),
          ListTile(
            leading: const Icon(Icons.link),
            title: const Text('Atur Link OneDrive'),
            onTap: () {
              Navigator.pop(context);
              _showOneDriveConfigDialog();
            },
          ),
          ListTile(
            leading: const Icon(Icons.upload_file_outlined),
            title: const Text('Impor Data Sekaligus (.XLSX / .CSV)'),
            subtitle: const Text('All RS, Mutasi Deposit & Pengirim'),
            onTap: () {
              Navigator.pop(context);
              _importExcelSekaligus();
            },
          ),
          ListTile(
            leading: const Icon(Icons.save_alt_outlined),
            title: const Text('Export Backup Belum Tuntas (.XLSX)'),
            onTap: () {
              Navigator.pop(context);
              _exportBelumTuntasXlsx();
            },
          ),
          ListTile(
            leading: const Icon(Icons.assignment_turned_in_outlined),
            title: const Text('Rekap & Ekspor Follow-Up'),
            trailing: CircleAvatar(
              radius: 12,
              backgroundColor: const Color(0xFF3F51B5),
              child: Text(
                '$_rekapCount',
                style: const TextStyle(color: Colors.white, fontSize: 11),
              ),
            ),
            onTap: () {
              Navigator.pop(context);
              _openRekapScreen();
            },
          ),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.history_edu_outlined),
            title: const Text('Log Versi'),
            subtitle: const Text('Riwayat pembaruan aplikasi'),
            onTap: () {
              Navigator.pop(context);
              _showChangelogDialog();
            },
          ),
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Tentang Aplikasi'),
            subtitle: const Text('Versi $kAppVersion'),
            onTap: () {
              Navigator.pop(context);
              _showAboutDialog();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildBelumTuntasHeader() {
    final filtered = _filteredBelumTuntas;
    final totalNominal =
        filtered.fold<int>(0, (sum, item) => sum + item.tagihan);

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${filtered.length} Akun Belum Tuntas',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: Colors.grey.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _formatRupiah(totalNominal),
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFFC62828),
                  ),
                ),
              ],
            ),
          ),
          OutlinedButton.icon(
            onPressed: () => _showOneDriveConfigDialog(),
            icon: const Icon(Icons.cloud_outlined, size: 18),
            label: const Text('OneDrive'),
          ),
          const SizedBox(width: 8),
          OutlinedButton.icon(
            onPressed: _exportBelumTuntasXlsx,
            icon: const Icon(Icons.download_outlined, size: 18),
            label: const Text('.XLSX'),
          ),
        ],
      ),
    );
  }

  Widget _buildAllRsHeader() {
    final filtered = _filteredResellers;
    final totalMinus = filtered.fold<int>(0, (sum, r) => sum + r.tagihan);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Data All RS: ${filtered.length} akun',
                  style: const TextStyle(
                      fontWeight: FontWeight.w600, fontSize: 13),
                ),
                const SizedBox(height: 2),
                Text(
                  'Total Minus Saldo: ${_formatRupiah(totalMinus)}',
                  style: const TextStyle(
                    color: Color(0xFFC62828),
                    fontWeight: FontWeight.bold,
                    fontSize: 15,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: _importExcelSekaligus,
            icon: const Icon(Icons.upload_file, size: 18),
            label: const Text('Impor'),
          ),
        ],
      ),
    );
  }

  Widget _buildDepoHeader() {
    final filtered = _filteredDeposits;
    int masuk = 0;
    int tarik = 0;
    for (final d in filtered) {
      if (d.isPenarikan) {
        tarik += d.jumlah.abs();
      } else {
        masuk += d.jumlah;
      }
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '${filtered.length} Transaksi\nMasuk: ${_formatRupiah(masuk)}',
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          if (tarik > 0)
            Text(
              'Tarik: ${_formatRupiah(tarik)}',
              style: const TextStyle(
                  color: Colors.red, fontWeight: FontWeight.bold, fontSize: 13),
            ),
        ],
      ),
    );
  }

  Widget _buildSenderHeader() {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Total Nomor Pengirim Terdaftar: ${_filteredSenders.length} nomor',
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13.5),
            ),
          ),
          FilledButton.tonalIcon(
            onPressed: _importExcelSekaligus,
            icon: const Icon(Icons.upload_file, size: 18),
            label: const Text('Impor'),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchAndFilters() {
    final uplines = _uplineOptions;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Column(
        children: [
          TextField(
            controller: _searchCtrl,
            onChanged: (v) => setState(() => _searchQuery = v),
            decoration: InputDecoration(
              hintText: 'Cari ID/Kode, Nama Toko, Penjab, atau HP...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchQuery.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() => _searchQuery = '');
                      },
                    )
                  : null,
              filled: true,
              fillColor: Colors.white,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
          if ((_tabIndex == 0 || _tabIndex == 1) && uplines.isNotEmpty) ...[
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              value: uplines.contains(_selectedUpline) ? _selectedUpline : 'ALL',
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.filter_list, size: 20),
                filled: true,
                fillColor: Colors.white,
                contentPadding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
              items: [
                const DropdownMenuItem(
                  value: 'ALL',
                  child: Text('Filter Upline: Semua Upline'),
                ),
                for (final u in uplines)
                  DropdownMenuItem(value: u, child: Text('Upline: $u')),
              ],
              onChanged: (val) {
                if (val != null) setState(() => _selectedUpline = val);
              },
            ),
          ],
          const SizedBox(height: 8),
          if (_tabIndex == 0) _buildBelumTuntasChips(),
          if (_tabIndex == 1) _buildAllRsChips(),
          if (_tabIndex == 2) _buildDepoChips(),
        ],
      ),
    );
  }

  Widget _buildBelumTuntasChips() {
    final total = _belumTuntasList.length;
    final rekap = _belumTuntasList.where((e) => e.isInRekap).length;
    final note = _belumTuntasList.where((e) => e.latestNote != null).length;
    final susp = _belumTuntasList.where((e) => e.isSuspend).length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            label: Text('Semua ($total)'),
            selected: _btFilter == 'ALL',
            onSelected: (_) => setState(() => _btFilter = 'ALL'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Masuk Rekap ($rekap)'),
            selected: _btFilter == 'REKAP',
            onSelected: (_) => setState(() => _btFilter = 'REKAP'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Catatan ($note)'),
            selected: _btFilter == 'NOTE',
            onSelected: (_) => setState(() => _btFilter = 'NOTE'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Suspend ($susp)'),
            selected: _btFilter == 'SUSPEND',
            onSelected: (_) => setState(() => _btFilter = 'SUSPEND'),
          ),
        ],
      ),
    );
  }

  Widget _buildAllRsChips() {
    final tagihanCount = _allResellers.where((r) => r.tagihan > 0).length;
    final overdueCount = _allResellers.where((r) => r.isOverdue7Days).length;
    final suspCount = _allResellers.where((r) => r.isSuspend).length;
    final rekapCount = _allResellers.where((r) => r.isInRekap).length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            label: Text('Semua (${_allResellers.length})'),
            selected: _rsFilter == 'ALL',
            onSelected: (_) => setState(() => _rsFilter = 'ALL'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Tagihan (-) ($tagihanCount)'),
            selected: _rsFilter == 'TAGIHAN',
            onSelected: (_) => setState(() => _rsFilter = 'TAGIHAN'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Jatuh Tempo >=7 H ($overdueCount)'),
            selected: _rsFilter == 'OVERDUE',
            onSelected: (_) => setState(() => _rsFilter = 'OVERDUE'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Suspend ($suspCount)'),
            selected: _rsFilter == 'SUSPEND',
            onSelected: (_) => setState(() => _rsFilter = 'SUSPEND'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: Text('Masuk Rekap ($rekapCount)'),
            selected: _rsFilter == 'REKAP',
            onSelected: (_) => setState(() => _rsFilter = 'REKAP'),
          ),
        ],
      ),
    );
  }

  Widget _buildDepoChips() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          ChoiceChip(
            label: const Text('Semua Transaksi'),
            selected: _depoFilter == 'ALL',
            onSelected: (_) => setState(() => _depoFilter = 'ALL'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('Deposit Masuk'),
            selected: _depoFilter == 'MASUK',
            onSelected: (_) => setState(() => _depoFilter = 'MASUK'),
          ),
          const SizedBox(width: 8),
          ChoiceChip(
            label: const Text('Penarikan / Koreksi'),
            selected: _depoFilter == 'TARIK',
            onSelected: (_) => setState(() => _depoFilter = 'TARIK'),
          ),
        ],
      ),
    );
  }

  Widget _buildActiveTabBody() {
    if (_tabIndex == 0) return _buildBelumTuntasList();
    if (_tabIndex == 1) return _buildAllResellersList();
    if (_tabIndex == 2) return _buildDepositsList();
    return _buildSendersList();
  }

  Widget _buildBelumTuntasList() {
    if (_belumTuntasList.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Belum ada data Tabel Belum Tuntas.\nKetuk "Sync OneDrive" untuk menarik tabel dari link OneDrive.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13.5, height: 1.45),
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    onPressed: _syncFromOneDrive,
                    icon: const Icon(Icons.cloud_download),
                    label: const Text('Sync OneDrive'),
                  ),
                  FilledButton.tonalIcon(
                    onPressed: _importExcelSekaligus,
                    icon: const Icon(Icons.upload_file),
                    label: const Text('Impor Data Sekaligus'),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    }

    final items = _filteredBelumTuntas;
    if (items.isEmpty) {
      return const Center(
          child: Text('Tidak ada data yang cocok dengan filter.'));
    }

    return RefreshIndicator(
      onRefresh: _syncFromOneDrive,
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        itemCount: items.length,
        itemBuilder: (_, idx) {
          final item = items[idx];
          return Card(
            margin: const EdgeInsets.only(bottom: 10),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            child: InkWell(
              borderRadius: BorderRadius.circular(14),
              onTap: () => _showDetailBottomSheet(
                kode: item.kode,
                nama: item.nama,
                upline: item.kodeUpline,
                penjab: item.namaPemilik,
                jadwal: item.jadwal,
                keterangan: item.keterangan,
                tglAktivitas: item.tglAktivitas,
                limitSaldo: item.limitSaldo,
                saldo: item.saldo,
                tagihan: item.tagihan,
                phones: item.phones,
                isInRekap: item.isInRekap,
              ),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8, vertical: 3),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFE8EAF6),
                                      borderRadius: BorderRadius.circular(6),
                                    ),
                                    child: Text(
                                      item.kode,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Color(0xFF283593),
                                        fontSize: 12,
                                      ),
                                    ),
                                  ),
                                  if (item.kodeUpline.isNotEmpty) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      'UP: ${item.kodeUpline}',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey.shade700,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ],
                                  if (item.isSuspend) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 6, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: Colors.red.shade100,
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: const Text(
                                        'SUSPEND',
                                        style: TextStyle(
                                          fontSize: 10,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.red,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                item.nama,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 15,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _formatRupiah(item.tagihan),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15.5,
                                color: Color(0xFFC62828),
                              ),
                            ),
                            if (item.jadwal.isNotEmpty)
                              Text(
                                item.jadwal,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.grey.shade600,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                    if (item.namaPemilik.isNotEmpty ||
                        item.keterangan.isNotEmpty ||
                        item.tglAktivitas.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        [
                          if (item.namaPemilik.isNotEmpty)
                            'Penjab: ${item.namaPemilik}',
                          if (item.tglAktivitas.isNotEmpty)
                            'Aktivitas: ${item.tglAktivitas}',
                          if (item.keterangan.isNotEmpty) item.keterangan,
                        ].join(' • '),
                        style: TextStyle(
                            fontSize: 12, color: Colors.grey.shade700),
                      ),
                    ],
                    if (item.latestNote != null) ...[
                      const SizedBox(height: 8),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade50,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: Colors.amber.shade200),
                        ),
                        child: Text(
                          '${item.latestNote!.statusFollowup}'
                          '${item.latestNote!.janjiBayarDate.isNotEmpty ? " (${item.latestNote!.janjiBayarDate})" : ""}'
                          '${item.latestNote!.catatan.isNotEmpty ? ": ${item.latestNote!.catatan}" : ""}',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => _showPhonePickerAndWa(
                            phones: item.phones,
                            kode: item.kode,
                            nama: item.nama,
                            tagihan: item.tagihan,
                            saldo: item.saldo,
                          ),
                          icon: const Icon(Icons.chat,
                              size: 16, color: Colors.green),
                          label: Text(
                            item.phones.isEmpty
                                ? 'No HP (-)'
                                : 'WA (${item.phones.length})',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                        const SizedBox(width: 8),
                        OutlinedButton.icon(
                          onPressed: () => _showAddFollowUpDialog(
                            kode: item.kode,
                            nama: item.nama,
                            existing: item.latestNote,
                          ),
                          icon: const Icon(Icons.edit_note, size: 18),
                          label: const Text('Catatan',
                              style: TextStyle(fontSize: 12)),
                        ),
                        const Spacer(),
                        FilledButton.tonalIcon(
                          onPressed: () async {
                            await BillingDbHelper.instance
                                .setRekapStatus(item.kode, !item.isInRekap);
                            await _loadAllFromDb();
                          },
                          icon: Icon(
                            item.isInRekap
                                ? Icons.check_circle
                                : Icons.add_circle_outline,
                            size: 16,
                          ),
                          label: Text(
                            item.isInRekap ? 'Direkap' : 'Rekap',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildAllResellersList() {
    if (_allResellers.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: _importExcelSekaligus,
          icon: const Icon(Icons.upload_file),
          label: const Text('Impor Data All RS (.XLSX)'),
        ),
      );
    }

    final items = _filteredResellers;
    if (items.isEmpty) {
      return const Center(child: Text('Tidak ada data All RS yang cocok.'));
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: items.length,
      itemBuilder: (_, idx) {
        final rs = items[idx];
        return Card(
          margin: const EdgeInsets.only(bottom: 10),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: () => _showDetailBottomSheet(
              kode: rs.kode,
              nama: rs.nama,
              upline: rs.kodeUpline,
              penjab: rs.namaPemilik,
              jadwal: rs.jadwal,
              keterangan: rs.keterangan,
              tglAktivitas: rs.tglAktivitas,
              limitSaldo: rs.limitSaldo,
              saldo: rs.saldo,
              tagihan: rs.tagihan,
              phones: rs.phones,
              isInRekap: rs.isInRekap,
              lastDepositDate: rs.lastDepositDate,
              lastDepositAmount: rs.lastDepositAmount,
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          '${rs.kode} ${rs.nama}',
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      if (rs.isOverdue7Days)
                        Container(
                          margin: const EdgeInsets.only(left: 6),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 7, vertical: 3),
                          decoration: BoxDecoration(
                            color: Colors.orange.shade600,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            '>=7 HARI',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 10,
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline} | Depo Terakhir: ${rs.lastDepositDate}',
                    style:
                        TextStyle(fontSize: 12, color: Colors.grey.shade700),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          rs.tagihan > 0
                              ? 'Tagihan: ${_formatRupiah(rs.tagihan)}'
                              : 'Saldo: ${_formatRupiah(rs.saldo)}',
                          style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color: rs.tagihan > 0
                                ? const Color(0xFFB71C1C)
                                : Colors.green.shade700,
                          ),
                        ),
                      ),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () async {
                          await BillingDbHelper.instance
                              .setRekapStatus(rs.kode, !rs.isInRekap);
                          await _loadAllFromDb();
                        },
                        icon: Icon(
                          rs.isInRekap ? Icons.check : Icons.add,
                          size: 16,
                        ),
                        label: Text(
                          rs.isInRekap ? 'Direkap' : '+ Rekap',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildDepositsList() {
    if (_allDeposits.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: _importExcelSekaligus,
          icon: const Icon(Icons.upload_file),
          label: const Text('Impor Mutasi Deposit (.XLSX)'),
        ),
      );
    }

    final items = _filteredDeposits;
    if (items.isEmpty) {
      return const Center(child: Text('Tidak ada mutasi deposit yang cocok.'));
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: items.length,
      itemBuilder: (_, idx) {
        final d = items[idx];
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: d.isPenarikan
                  ? Colors.red.shade50
                  : Colors.green.shade50,
              child: Icon(
                d.isPenarikan ? Icons.arrow_upward : Icons.arrow_downward,
                color: d.isPenarikan ? Colors.red : Colors.green,
                size: 20,
              ),
            ),
            title: Text(
              '${d.kodeRs}${d.namaRs.isNotEmpty ? " • ${d.namaRs}" : ""}',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            subtitle: Text('${d.tanggal}\n${d.keterangan}'),
            isThreeLine: true,
            trailing: Text(
              _formatRupiah(d.jumlah),
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: d.isPenarikan ? Colors.red : Colors.green.shade700,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildSendersList() {
    if (_allSenders.isEmpty) {
      return Center(
        child: FilledButton.icon(
          onPressed: _importExcelSekaligus,
          icon: const Icon(Icons.upload_file),
          label: const Text('Impor Data Pengirim (.XLSX)'),
        ),
      );
    }

    final items = _filteredSenders;
    if (items.isEmpty) {
      return const Center(child: Text('Tidak ada nomor pengirim yang cocok.'));
    }

    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
      itemCount: items.length,
      itemBuilder: (_, idx) {
        final s = items[idx];
        return Card(
          margin: const EdgeInsets.only(bottom: 8),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: const Color(0xFFE8EAF6),
              child: Text(
                s.tipe.isEmpty ? 'HP' : s.tipe,
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF283593),
                ),
              ),
            ),
            title: Text(
              s.nomor,
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
            ),
            subtitle: Text(
              '${s.kodeRs}${s.namaRs.isNotEmpty ? " • ${s.namaRs}" : ""}'
              '${s.tagihanRs > 0 ? "\nTagihan: ${_formatRupiah(s.tagihanRs)}" : ""}',
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Salin Nomor',
                  icon: const Icon(Icons.copy, size: 20),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: s.nomor));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Nomor ${s.nomor} disalin.')),
                    );
                  },
                ),
                IconButton(
                  tooltip: 'Chat WhatsApp',
                  icon: const Icon(Icons.chat, color: Colors.green),
                  onPressed: () => _openWhatsApp(
                    rawPhone: s.nomor,
                    kode: s.kodeRs,
                    nama: s.namaRs.isEmpty ? s.kodeRs : s.namaRs,
                    tagihan: s.tagihanRs,
                    saldo: -s.tagihanRs,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

// ============================================================================
// HALAMAN REKAP FOLLOW-UP & EKSPOR LAPORAN
// ============================================================================
class RekapScreen extends StatefulWidget {
  const RekapScreen({super.key});

  @override
  State<RekapScreen> createState() => _RekapScreenState();
}

class _RekapScreenState extends State<RekapScreen> {
  final GlobalKey _posterKey = GlobalKey();
  bool _loading = true;
  List<RekapReportItem> _items = [];

  @override
  void initState() {
    super.initState();
    _loadRekap();
  }

  Future<void> _loadRekap() async {
    setState(() => _loading = true);
    final list = await BillingDbHelper.instance.getAllRekapReportItems();
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  String _formatRupiah(int amount) {
    final isNeg = amount < 0;
    final digits = amount.abs().toString();
    final buf = StringBuffer();
    for (int i = 0; i < digits.length; i++) {
      final revIdx = digits.length - i;
      if (i > 0 && revIdx % 3 == 0) {
        buf.write('.');
      }
      buf.write(digits[i]);
    }
    return '${isNeg ? "-Rp " : "Rp "}${buf.toString()}';
  }

  String _buildWhatsAppSummaryText() {
    final now = DateTime.now();
    final tgl =
        '${now.day.toString().padLeft(2, '0')}/${now.month.toString().padLeft(2, '0')}/${now.year}';
    final total = _items.fold<int>(0, (sum, e) => sum + e.tagihan);

    final buf = StringBuffer();
    buf.writeln('*REKAP FOLLOW-UP TAGIHAN RS ($tgl)*');
    buf.writeln('Total Akun: ${_items.length} | Total: ${_formatRupiah(total)}');
    buf.writeln('------------------------------------');
    for (int i = 0; i < _items.length; i++) {
      final it = _items[i];
      final noteStr = it.latestNote != null
          ? '${it.latestNote!.statusFollowup}'
              '${it.latestNote!.janjiBayarDate.isNotEmpty ? " (${it.latestNote!.janjiBayarDate})" : ""}'
              '${it.latestNote!.catatan.isNotEmpty ? " - ${it.latestNote!.catatan}" : ""}'
          : 'Belum ada catatan';
      buf.writeln(
          '${i + 1}. *${it.kode}* - ${it.nama} (${_formatRupiah(it.tagihan)})');
      buf.writeln('   Status: $noteStr');
    }
    return buf.toString();
  }

  Future<void> _exportImageReport() async {
    try {
      final boundary = _posterKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 2.0);
      final byteData =
          await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final pngBytes = byteData.buffer.asUint8List();

      final now = DateTime.now();
      final fileName =
          'Rekap_Tagihan_${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}_${now.hour.toString().padLeft(2, '0')}${now.minute.toString().padLeft(2, '0')}.png';

      String? savedPath;
      try {
        savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Simpan Gambar Rekap (.PNG)',
          fileName: fileName,
          bytes: pngBytes,
        );
      } catch (_) {}

      if (savedPath == null) {
        final dir = Directory('/storage/emulated/0/Download');
        if (!await dir.exists()) {
          await dir.create(recursive: true);
        }
        final outFile = File('${dir.path}/$fileName');
        await outFile.writeAsBytes(pngBytes, flush: true);
        savedPath = outFile.path;
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gambar rekap disimpan: $savedPath')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal ekspor gambar: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final totalTagihan = _items.fold<int>(0, (sum, e) => sum + e.tagihan);

    return Scaffold(
      appBar: AppBar(
        title: Text('Rekap Follow-Up (${_items.length})'),
        actions: [
          IconButton(
            tooltip: 'Masukkan Semua Belum Tuntas',
            icon: const Icon(Icons.playlist_add_check),
            onPressed: () async {
              final bt =
                  await BillingDbHelper.instance.getAllBelumTuntasItems();
              await BillingDbHelper.instance
                  .addMultipleToRekap(bt.map((e) => e.kode));
              await _loadRekap();
            },
          ),
          if (_items.isNotEmpty)
            IconButton(
              tooltip: 'Kosongkan Rekap',
              icon: const Icon(Icons.delete_sweep),
              onPressed: () async {
                await BillingDbHelper.instance.clearRekapItems();
                await _loadRekap();
              },
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Daftar Rekap Follow-Up masih kosong.'),
                      const SizedBox(height: 12),
                      FilledButton.icon(
                        onPressed: () async {
                          final bt = await BillingDbHelper.instance
                              .getAllBelumTuntasItems();
                          await BillingDbHelper.instance
                              .addMultipleToRekap(bt.map((e) => e.kode));
                          await _loadRekap();
                        },
                        icon: const Icon(Icons.add),
                        label: const Text('Tarik Semua Belum Tuntas'),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: () {
                                Clipboard.setData(ClipboardData(
                                    text: _buildWhatsAppSummaryText()));
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                        'Teks rekap WhatsApp berhasil disalin.'),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.copy, size: 18),
                              label: const Text('Salin Teks WA'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              onPressed: _exportImageReport,
                              icon: const Icon(Icons.image, size: 18),
                              label: const Text('Simpan Gambar'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: RepaintBoundary(
                          key: _posterKey,
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: Colors.grey.shade300),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'REKAP FOLLOW-UP TAGIHAN RS',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    fontSize: 16,
                                    color: Color(0xFF283593),
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Total Akun: ${_items.length} • Total Tagihan: ${_formatRupiah(totalTagihan)}',
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFC62828),
                                    fontSize: 13.5,
                                  ),
                                ),
                                const Divider(height: 20),
                                for (int i = 0; i < _items.length; i++) ...[
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${i + 1}. ${_items[i].kode} - ${_items[i].nama}',
                                              style: const TextStyle(
                                                fontWeight: FontWeight.bold,
                                                fontSize: 13.5,
                                              ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              _items[i].latestNote != null
                                                  ? '${_items[i].latestNote!.statusFollowup}'
                                                      '${_items[i].latestNote!.janjiBayarDate.isNotEmpty ? " (${_items[i].latestNote!.janjiBayarDate})" : ""}'
                                                      '${_items[i].latestNote!.catatan.isNotEmpty ? " • ${_items[i].latestNote!.catatan}" : ""}'
                                                  : 'Belum ada catatan follow-up',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: Colors.grey.shade700,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.end,
                                        children: [
                                          Text(
                                            _formatRupiah(_items[i].tagihan),
                                            style: const TextStyle(
                                              fontWeight: FontWeight.bold,
                                              color: Color(0xFFC62828),
                                              fontSize: 13,
                                            ),
                                          ),
                                          InkWell(
                                            onTap: () async {
                                              await BillingDbHelper.instance
                                                  .setRekapStatus(
                                                      _items[i].kode, false);
                                              await _loadRekap();
                                            },
                                            child: const Padding(
                                              padding: EdgeInsets.only(top: 4),
                                              child: Text(
                                                'Hapus',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  color: Colors.grey,
                                                  decoration:
                                                      TextDecoration.underline,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                  if (i < _items.length - 1)
                                    const Divider(height: 16),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}
