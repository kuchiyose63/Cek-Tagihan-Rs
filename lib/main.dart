import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'models/billing_models.dart';
import 'services/spreadsheet_parser.dart';
import 'services/billing_database.dart';
import 'services/rekap_exporter.dart';

void main() {
  runApp(const CekTagihanRsApp());
}

class CekTagihanRsApp extends StatelessWidget {
  const CekTagihanRsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cek Tagihan Rs',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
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
  final TextEditingController _searchCtrl = TextEditingController();

  int _currentTab = 0; // 0: Belum Tuntas, 1: All RS, 2: Histori Depo, 3: Pengirim

  List<BelumTuntasItem> _belumTuntasList = [];
  List<BelumTuntasItem> _filteredBelumTuntas = [];

  List<ResellerMaster> _allResellers = [];
  List<ResellerMaster> _filteredResellers = [];

  List<DepositMutation> _allDeposits = [];
  List<DepositMutation> _filteredDeposits = [];

  List<SenderPhoneItem> _allSenders = [];
  List<SenderPhoneItem> _filteredSenders = [];

  List<String> _savedHeaders = [];
  String _oneDriveUrl = kDefaultOneDriveUrl;
  int _rekapCount = 0;

  String? _selectedUpline;
  int _rsSubFilter = 0; // 0: Semua, 1: Tagihan (-), 2: Jatuh Tempo (>=7 Hr), 3: Catatan, 4: Suspend
  bool _btOnlyHasNote = false;
  bool _btOnlySuspended = false;
  bool _btOnlyInRekap = false;
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() => _isLoading = true);
    final results = await Future.wait([
      BillingDbHelper.instance.getAllBelumTuntasItems(),
      BillingDbHelper.instance.getAllResellers(),
      BillingDbHelper.instance.getAllDeposits(),
      BillingDbHelper.instance.getAllSenders(),
      BillingDbHelper.instance.getSavedHeaders(),
      BillingDbHelper.instance.getOneDriveUrl(),
      BillingDbHelper.instance.getAllRekapReportItems(),
    ]);
    if (!mounted) return;

    final btItems = results[0] as List<BelumTuntasItem>;
    final rsItems = results[1] as List<ResellerMaster>;

    if (_selectedUpline != null &&
        !btItems.any((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline) &&
        !rsItems.any((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)) {
      _selectedUpline = null;
    }

    setState(() {
      _belumTuntasList = btItems;
      _allResellers = rsItems;
      _allDeposits = results[2] as List<DepositMutation>;
      _allSenders = results[3] as List<SenderPhoneItem>;
      _savedHeaders = results[4] as List<String>;
      _oneDriveUrl = results[5] as String;
      _rekapCount = (results[6] as List<RekapReportItem>).length;
      _isLoading = false;
    });
    _applyFilter();
  }

  void _applyFilter() {
    final q = _searchCtrl.text.trim().toLowerCase();
    setState(() {
      // 1. Filter Belum Tuntas
      _filteredBelumTuntas = _belumTuntasList.where((item) {
        if (_selectedUpline != null &&
            item.kodeUpline.trim().toUpperCase() != _selectedUpline) {
          return false;
        }
        if (_btOnlyHasNote && item.latestNote == null) return false;
        if (_btOnlySuspended && !item.isSuspend) return false;
        if (_btOnlyInRekap && !item.isInRekap) return false;
        if (q.isEmpty) return true;

        final noteMatch = item.latestNote != null &&
            (item.latestNote!.catatan.toLowerCase().contains(q) ||
                item.latestNote!.statusFollowup.toLowerCase().contains(q) ||
                item.latestNote!.janjiBayarDate.toLowerCase().contains(q));
        final rawMatch =
            item.rawValues.any((v) => v.toLowerCase().contains(q));

        return item.kode.toLowerCase().contains(q) ||
            item.nama.toLowerCase().contains(q) ||
            item.kodeUpline.toLowerCase().contains(q) ||
            item.namaPemilik.toLowerCase().contains(q) ||
            item.jadwal.toLowerCase().contains(q) ||
            item.phones.any((p) => p.contains(q)) ||
            rawMatch ||
            noteMatch;
      }).toList();

      // 2. Filter Data All RS
      _filteredResellers = _allResellers.where((rs) {
        if (_selectedUpline != null &&
            rs.kodeUpline.trim().toUpperCase() != _selectedUpline) {
          return false;
        }
        if (_rsSubFilter == 1 && rs.tagihan <= 0) return false;
        if (_rsSubFilter == 2 && !rs.isOverdue7Days) return false;
        if (_rsSubFilter == 3 && rs.latestNote == null) return false;
        if (_rsSubFilter == 4 && !rs.isSuspend) return false;
        if (q.isEmpty) return true;

        final noteMatch = rs.latestNote != null &&
            (rs.latestNote!.catatan.toLowerCase().contains(q) ||
                rs.latestNote!.statusFollowup.toLowerCase().contains(q) ||
                rs.latestNote!.janjiBayarDate.toLowerCase().contains(q));

        return rs.kode.toLowerCase().contains(q) ||
            rs.nama.toLowerCase().contains(q) ||
            rs.kodeUpline.toLowerCase().contains(q) ||
            rs.namaPemilik.toLowerCase().contains(q) ||
            rs.phones.any((p) => p.contains(q)) ||
            noteMatch;
      }).toList();

      // 3. Filter Histori Depo
      _filteredDeposits = _allDeposits.where((d) {
        if (q.isEmpty) return true;
        return d.kodeRs.toLowerCase().contains(q) ||
            d.namaRs.toLowerCase().contains(q) ||
            d.tanggal.toLowerCase().contains(q) ||
            d.keterangan.toLowerCase().contains(q);
      }).toList();

      // 4. Filter No. Pengirim
      _filteredSenders = _allSenders.where((s) {
        if (q.isEmpty) return true;
        return s.kodeRs.toLowerCase().contains(q) ||
            s.namaRs.toLowerCase().contains(q) ||
            s.nomor.toLowerCase().contains(q);
      }).toList();
    });
  }

  // ==========================================================================
  // 1. SYNC ONEDRIVE (KHUSUS TABEL BELUM TUNTAS)
  // ==========================================================================
  Future<void> _syncFromOneDrive({bool fromDrawer = false}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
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
            Expanded(
              child: Text(
                'Mengunduh file dari OneDrive & membaca tabel BELUM TUNTAS...',
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final url = await BillingDbHelper.instance.getOneDriveUrl();
      final bytes = await SpreadsheetParser.downloadExcelFromOneDrive(url);
      final parsedTables =
          SpreadsheetParser.parseSpreadsheetBytes(bytes, 'OneDrive.xlsx');
      final msg = await BillingDbHelper.instance.importBelumTuntasFromSheets(
        parsedTables,
        sourceLabel: 'OneDrive',
      );

      if (mounted) Navigator.pop(context);
      await _loadData();
      _showResultDialog('Sync OneDrive Berhasil', msg, true);
    } catch (e) {
      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
      _showResultDialog('Sync OneDrive Gagal', '$e', false);
    }
  }

  Future<void> _showConfigureOneDriveDialog({bool fromDrawer = false}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    final urlCtrl = TextEditingController(text: _oneDriveUrl);

    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text(
          'Pengaturan Link OneDrive',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tempel link berbagi publik Excel OneDrive (1drv.ms):',
              style: TextStyle(fontSize: 12.5, color: Colors.black54),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: urlCtrl,
              maxLines: 3,
              style: const TextStyle(fontSize: 12.5),
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'https://1drv.ms/x/...',
              ),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              icon: const Icon(Icons.restore, size: 18),
              label: const Text('Kembalikan ke Link Default'),
              onPressed: () {
                urlCtrl.text = kDefaultOneDriveUrl;
              },
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, null),
            child: const Text('Batal'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, 'SAVE'),
            child: const Text('Simpan'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.cloud_download, size: 18),
            label: const Text('Simpan & Sync'),
            onPressed: () => Navigator.pop(ctx, 'SYNC'),
          ),
        ],
      ),
    );

    final newUrl = urlCtrl.text.trim();
    urlCtrl.dispose();

    if (action != null && newUrl.isNotEmpty) {
      await BillingDbHelper.instance.saveOneDriveUrl(newUrl);
      await _loadData();
      if (action == 'SYNC') {
        await _syncFromOneDrive();
      }
    }
  }

  // ==========================================================================
  // 2. IMPOR DATA SEKALIGUS (ALL RS, MUTASI DEPOSIT, PENGIRIM, + BELUM TUNTAS)
  // ==========================================================================
  Future<void> _importDataSekaligus({bool fromDrawer = true}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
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
              Expanded(
                child: Text(
                  'Membaca All RS, Mutasi Deposit & Pengirim...',
                ),
              ),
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
          SpreadsheetParser.parseSpreadsheetBytes(bytes, fileName);
      final msg = await BillingDbHelper.instance.importAllDataSekaligus(
        parsedTables,
        sourceLabel: fileName,
      );

      if (mounted) Navigator.pop(context);
      await _loadData();
      _showResultDialog('Impor Data Berhasil', msg, true);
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

  // ==========================================================================
  // 3. EKSPOR CADANGAN EXCEL (.XLSX) PERSIS STRUKTUR TABEL BELUM TUNTAS
  // ==========================================================================
  Future<void> _exportBackupExcel({bool fromDrawer = false}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }

    if (_belumTuntasList.isEmpty) {
      _showResultDialog(
        'Data Kosong',
        'Belum ada data tabel Belum Tuntas untuk diekspor ke Excel.',
        false,
      );
      return;
    }

    try {
      final xlsxBytes = BelumTuntasExcelExporter.buildBackupXlsx(
        headers: _savedHeaders,
        items: _belumTuntasList,
      );

      final now = DateTime.now();
      final d = now.day.toString().padLeft(2, '0');
      final m = now.month.toString().padLeft(2, '0');
      final h = now.hour.toString().padLeft(2, '0');
      final min = now.minute.toString().padLeft(2, '0');
      final fileName = 'Belum_Tuntas_Backup_${now.year}$m${d}_$h$min.xlsx';

      await _saveBytesToDevice(
        bytes: xlsxBytes,
        suggestedFileName: fileName,
        dialogTitle: 'Simpan Cadangan Excel (.xlsx)',
      );
    } catch (e) {
      _showResultDialog(
        'Gagal Ekspor Excel',
        'Terjadi kendala saat membuat file .xlsx:\n$e',
        false,
      );
    }
  }

  Future<void> _toggleRekapByKode(String kode, String nama, bool currentlyInRekap,
      {VoidCallback? onUpdated}) async {
    final targetState = !currentlyInRekap;
    await BillingDbHelper.instance.setRekapStatus(kode, targetState);
    await _loadData();
    onUpdated?.call();
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          targetState
              ? '$kode ($nama) ditambahkan ke Rekap Follow-Up'
              : '$kode dihapus dari Rekap Follow-Up',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _saveBytesToDevice({
    required Uint8List bytes,
    required String suggestedFileName,
    required String dialogTitle,
  }) async {
    try {
      final outputPath = await FilePicker.platform.saveFile(
        dialogTitle: dialogTitle,
        fileName: suggestedFileName,
        bytes: bytes,
      );

      if (!mounted) return;
      if (outputPath == null) return;

      if (!Platform.isAndroid && !Platform.isIOS) {
        final file = File(outputPath);
        await file.writeAsBytes(bytes);
      }

      if (!mounted) return;
      _showResultDialog(
        'Simpan File Berhasil',
        'File "$suggestedFileName" berhasil disimpan ke folder yang Anda pilih.',
        true,
      );
    } catch (e) {
      if (!mounted) return;
      _showResultDialog(
        'Gagal Menyimpan File',
        'Terjadi kendala saat menyimpan "$suggestedFileName":\n$e',
        false,
      );
    }
  }

  Future<void> _exportRekapNow(
    List<RekapReportItem> rekapItems, {
    required bool asPdf,
  }) async {
    if (rekapItems.isEmpty) {
      _showResultDialog(
        'Daftar Rekap Kosong',
        'Pilih minimal 1 RS terlebih dahulu untuk dimasukkan ke Rekap Follow-Up.',
        false,
      );
      return;
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        content: Row(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                asPdf
                    ? 'Membuat dokumen PDF rekap (${rekapItems.length} RS)...'
                    : 'Membuat gambar JPG rekap (${rekapItems.length} RS)...',
              ),
            ),
          ],
        ),
      ),
    );

    try {
      final bundle = await RekapExporter.generateReport(rekapItems);
      if (mounted) Navigator.pop(context);
      if (!mounted) return;

      if (asPdf) {
        await _saveBytesToDevice(
          bytes: bundle.pdfBytes,
          suggestedFileName: '${bundle.fileBaseName}.pdf',
          dialogTitle: 'Simpan Rekap Follow-Up (PDF)',
        );
      } else {
        if (bundle.jpegPages.length == 1) {
          await _saveBytesToDevice(
            bytes: bundle.jpegPages.first,
            suggestedFileName: '${bundle.fileBaseName}.jpg',
            dialogTitle: 'Simpan Rekap Follow-Up (JPG)',
          );
        } else {
          for (int i = 0; i < bundle.jpegPages.length; i++) {
            await _saveBytesToDevice(
              bytes: bundle.jpegPages[i],
              suggestedFileName: '${bundle.fileBaseName}_Hal${i + 1}.jpg',
              dialogTitle:
                  'Simpan Rekap JPG Halaman ${i + 1} dari ${bundle.jpegPages.length}',
            );
          }
        }
      }
    } catch (e) {
      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
      if (!mounted) return;
      _showResultDialog(
        'Ekspor Gagal',
        'Terjadi kesalahan saat membuat laporan:\n$e',
        false,
      );
    }
  }

  Future<void> _previewRekapDialog(List<RekapReportItem> rekapItems) async {
    if (rekapItems.isEmpty) {
      _showResultDialog(
        'Daftar Rekap Kosong',
        'Pilih minimal 1 RS terlebih dahulu untuk dipratinjau.',
        false,
      );
      return;
    }

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Expanded(child: Text('Menyiapkan pratinjau laporan...')),
          ],
        ),
      ),
    );

    try {
      final bundle = await RekapExporter.generateReport(rekapItems);
      if (mounted) Navigator.pop(context);
      if (!mounted) return;

      int currentPageIdx = 0;

      await showDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setPreviewState) => AlertDialog(
            title: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Pratinjau Hasil Rekap',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                Text(
                  'Hal ${currentPageIdx + 1}/${bundle.pngPages.length}',
                  style: const TextStyle(fontSize: 13, color: Colors.indigo),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      border: Border.all(color: Colors.grey.shade400),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: AspectRatio(
                      aspectRatio:
                          RekapExporter.pageWidth / RekapExporter.pageHeight,
                      child: InteractiveViewer(
                        minScale: 1.0,
                        maxScale: 5.0,
                        child: Image.memory(
                          bundle.pngPages[currentPageIdx],
                          fit: BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                  if (bundle.pngPages.length > 1) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          icon: const Icon(Icons.chevron_left),
                          onPressed: currentPageIdx > 0
                              ? () => setPreviewState(() => currentPageIdx--)
                              : null,
                        ),
                        Text(
                          'Halaman ${currentPageIdx + 1} dari ${bundle.pngPages.length}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                        IconButton(
                          icon: const Icon(Icons.chevron_right),
                          onPressed:
                              currentPageIdx < bundle.pngPages.length - 1
                                  ? () =>
                                      setPreviewState(() => currentPageIdx++)
                                  : null,
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 6),
                  const Text(
                    'Cubit layar untuk memperbesar (zoom) teks laporan.',
                    style: TextStyle(fontSize: 11.5, color: Colors.black54),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Tutup'),
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.image, size: 18),
                label: const Text('Simpan JPG'),
                onPressed: () async {
                  final name = bundle.jpegPages.length == 1
                      ? '${bundle.fileBaseName}.jpg'
                      : '${bundle.fileBaseName}_Hal${currentPageIdx + 1}.jpg';
                  await _saveBytesToDevice(
                    bytes: bundle.jpegPages[currentPageIdx],
                    suggestedFileName: name,
                    dialogTitle: 'Simpan Gambar JPG Rekap',
                  );
                },
              ),
              FilledButton.icon(
                icon: const Icon(Icons.picture_as_pdf, size: 18),
                label: const Text('Simpan PDF'),
                onPressed: () async {
                  await _saveBytesToDevice(
                    bytes: bundle.pdfBytes,
                    suggestedFileName: '${bundle.fileBaseName}.pdf',
                    dialogTitle: 'Simpan Dokumen PDF Rekap',
                  );
                },
              ),
            ],
          ),
        ),
      );
    } catch (e) {
      if (mounted && Navigator.canPop(context)) {
        Navigator.pop(context);
      }
      if (!mounted) return;
      _showResultDialog('Gagal Pratinjau', '$e', false);
    }
  }

  void _openRekapManagerSheet({bool fromDrawer = false}) {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          return FutureBuilder<List<RekapReportItem>>(
            future: BillingDbHelper.instance.getAllRekapReportItems(),
            builder: (_, snap) {
              final rekapList = snap.data ?? [];
              final totalTagihan =
                  rekapList.fold<int>(0, (sum, rs) => sum + rs.tagihan);

              return DraggableScrollableSheet(
                expand: false,
                initialChildSize: 0.88,
                maxChildSize: 0.96,
                builder: (_, scrollCtrl) => Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.assignment_turned_in,
                              color: Colors.indigo, size: 26),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Rekap & Ekspor Follow-Up',
                                  style: TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  'Ekspor laporan ke JPG atau PDF',
                                  style: TextStyle(
                                      fontSize: 12, color: Colors.black54),
                                ),
                              ],
                            ),
                          ),
                          if (rekapList.isNotEmpty)
                            TextButton.icon(
                              icon: const Icon(Icons.delete_sweep,
                                  size: 18, color: Colors.red),
                              label: const Text('Kosongkan',
                                  style: TextStyle(
                                      color: Colors.red, fontSize: 12.5)),
                              onPressed: () async {
                                await BillingDbHelper.instance
                                    .clearRekapItems();
                                await _loadData();
                                setSheetState(() {});
                              },
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Card(
                        color: Colors.indigo.shade50,
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '${rekapList.length} RS Masuk Rekap',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 14.5,
                                      color: Colors.indigo,
                                    ),
                                  ),
                                  Text(
                                    'Total Tagihan: ${formatRupiah(totalTagihan)}',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13,
                                      color: Colors.red.shade800,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const Divider(height: 12),
                    Expanded(
                      child: rekapList.isEmpty
                          ? const Center(
                              child: Padding(
                                padding: EdgeInsets.all(24),
                                child: Text(
                                  'Belum ada RS yang dimasukkan ke Rekap Follow-Up.\nKetuk tombol "+ Rekap" pada daftar Belum Tuntas atau Data All RS.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.black54),
                                ),
                              ),
                            )
                          : ListView.separated(
                              controller: scrollCtrl,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              itemCount: rekapList.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (_, index) {
                                final rs = rekapList[index];
                                final note = rs.latestNote;
                                return ListTile(
                                  leading: CircleAvatar(
                                    radius: 15,
                                    backgroundColor: Colors.indigo.shade100,
                                    child: Text(
                                      '${index + 1}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: Colors.indigo,
                                      ),
                                    ),
                                  ),
                                  title: Text(
                                    '${rs.kode} • ${rs.nama}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 13.5),
                                  ),
                                  subtitle: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Tagihan: ${formatRupiah(rs.tagihan)} | Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w600,
                                          color: rs.tagihan > 0
                                              ? Colors.red.shade800
                                              : Colors.green.shade800,
                                        ),
                                      ),
                                      Text(
                                        note != null
                                            ? '${note.statusFollowup}${note.janjiBayarDate.isNotEmpty ? " (${note.janjiBayarDate})" : ""}: ${note.catatan}'
                                            : 'Belum ada catatan follow-up',
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                    ],
                                  ),
                                  trailing: IconButton(
                                    icon: const Icon(
                                        Icons.remove_circle_outline,
                                        color: Colors.red),
                                    tooltip: 'Keluarkan dari Rekap',
                                    onPressed: () async {
                                      await BillingDbHelper.instance
                                          .setRekapStatus(rs.kode, false);
                                      await _loadData();
                                      setSheetState(() {});
                                    },
                                  ),
                                );
                              },
                            ),
                    ),
                    Container(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
                      decoration: BoxDecoration(
                        color: Colors.grey.shade100,
                        border:
                            Border(top: BorderSide(color: Colors.grey.shade300)),
                      ),
                      child: Row(
                        children: [
                          OutlinedButton.icon(
                            icon: const Icon(Icons.visibility, size: 18),
                            label: const Text('Preview'),
                            onPressed: rekapList.isEmpty
                                ? null
                                : () => _previewRekapDialog(rekapList),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.tonalIcon(
                              icon: const Icon(Icons.image, size: 18),
                              label: const Text('Ekspor JPG'),
                              onPressed: rekapList.isEmpty
                                  ? null
                                  : () =>
                                      _exportRekapNow(rekapList, asPdf: false),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: FilledButton.icon(
                              icon: const Icon(Icons.picture_as_pdf, size: 18),
                              label: const Text('Ekspor PDF'),
                              onPressed: rekapList.isEmpty
                                  ? null
                                  : () =>
                                      _exportRekapNow(rekapList, asPdf: true),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _showUplineFilterDialog() async {
    final nameMap = <String, String>{};
    final counts = <String, int>{};

    final sourceList = _currentTab == 0
        ? _belumTuntasList.map((e) => MapEntry(e.kode, e.kodeUpline))
        : _allResellers.map((e) => MapEntry(e.kode, e.kodeUpline));

    for (final rs in _allResellers) {
      nameMap[rs.kode.trim().toUpperCase()] = rs.nama;
    }
    for (final bt in _belumTuntasList) {
      nameMap.putIfAbsent(bt.kode.trim().toUpperCase(), () => bt.nama);
    }

    int totalCount = 0;
    for (final entry in sourceList) {
      totalCount++;
      final up = entry.value.trim().toUpperCase();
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
                              '$totalCount RS',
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
                            style: const TextStyle(fontWeight: FontWeight.bold),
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

  Future<void> _callWhatsApp(
    String phone,
    String kode,
    String nama,
    int tagihan, {
    VoidCallback? onNoteAdded,
  }) async {
    final waNum = toWaPhone(phone);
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
        content: Text('Telp WA ke $nama ($phone)'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Catat Hasil',
          onPressed: () => _showAddNoteDialog(
            kode,
            nama,
            initialStatus: 'Sudah Ditelp WA',
            onSaved: onNoteAdded,
          ),
        ),
      ),
    );
  }

  Future<void> _chatWhatsApp(
    String phone,
    String kode,
    String nama,
    int tagihan, {
    VoidCallback? onNoteAdded,
  }) async {
    final waNum = toWaPhone(phone);
    final text = Uri.encodeComponent(
      'Halo $nama ($kode), info tagihan saat ini sebesar ${formatRupiah(tagihan)}. Mohon konfirmasi pembayarannya ya. Terima kasih.',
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
        content: Text('Chat WA ke $nama ($phone)'),
        duration: const Duration(seconds: 6),
        action: SnackBarAction(
          label: 'Catat Hasil',
          onPressed: () => _showAddNoteDialog(
            kode,
            nama,
            initialStatus: 'Chat WA Terkirim',
            onSaved: onNoteAdded,
          ),
        ),
      ),
    );
  }

  Future<void> _showAddNoteDialog(
    String kode,
    String nama, {
    String initialStatus = 'Janji Bayar',
    VoidCallback? onSaved,
  }) async {
    final noteCtrl = TextEditingController();
    String selectedStatus = initialStatus;
    String janjiDateStr = '';
    bool addToRekap = true;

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
          title: Text('Catatan & Janji Bayar\n$kode • $nama',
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
                const SizedBox(height: 6),
                CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  value: addToRekap,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text(
                    'Otomatis masukkan ke Rekap Follow-Up',
                    style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                  onChanged: (v) =>
                      setDialogState(() => addToRekap = v ?? true),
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
                  kodeRs: kode,
                  statusFollowup: selectedStatus,
                  janjiBayarDate: janjiDateStr,
                  catatan: text.isEmpty ? selectedStatus : text,
                  alsoAddToRekap: addToRekap,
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

  // ==========================================================================
  // DETAIL SHEET UNTUK RS (MENDUKUNG ITEM BELUM TUNTAS MAUPUN ALL RS)
  // ==========================================================================
  void _openDetailSheet({
    required String kode,
    required String nama,
    required String kodeUpline,
    required String namaPemilik,
    required String jadwal,
    required String keterangan,
    required String tglAktivitas,
    required int limitSaldo,
    required int saldo,
    required int tagihan,
    required bool isAktif,
    required bool isSuspend,
    required List<String> phones,
    required bool isInRekap,
    Map<String, String> allColumns = const {},
    String lastDepositDate = '-',
    int lastDepositAmount = 0,
    int daysSinceLastDeposit = -1,
    bool isOverdue7Days = false,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentInRekap = _belumTuntasList.any(
                  (e) => e.kode == kode && e.isInRekap) ||
              _allResellers.any((e) => e.kode == kode && e.isInRekap);

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.88,
            maxChildSize: 0.96,
            builder: (_, scrollCtrl) => FutureBuilder<List<dynamic>>(
              future: Future.wait([
                BillingDbHelper.instance.getNotesForRs(kode),
                BillingDbHelper.instance.getDepositsForRs(kode),
              ]),
              builder: (context, snapshot) {
                final notes =
                    (snapshot.data?[0] as List<FollowUpNote>?) ?? [];
                final depos =
                    (snapshot.data?[1] as List<DepositMutation>?) ?? [];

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
                                '$kode • $nama',
                                style: const TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Upline: ${kodeUpline.isEmpty ? "-" : kodeUpline}'
                                '${namaPemilik.isNotEmpty ? " | Penjab: $namaPemilik" : ""}',
                              ),
                            ],
                          ),
                        ),
                        if (isSuspend)
                          Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.red.shade700,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'SUSPEND',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 11.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: currentInRekap
                          ? FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.teal.shade700,
                              ),
                              icon: const Icon(Icons.check_circle, size: 19),
                              label: const Text(
                                  'Terdaftar di Rekap Follow-Up (Ketuk untuk Hapus)'),
                              onPressed: () => _toggleRekapByKode(
                                kode,
                                nama,
                                currentInRekap,
                                onUpdated: () => setSheetState(() {}),
                              ),
                            )
                          : OutlinedButton.icon(
                              icon: const Icon(Icons.playlist_add, size: 20),
                              label: const Text('Tambah ke Rekap Follow-Up'),
                              onPressed: () => _toggleRekapByKode(
                                kode,
                                nama,
                                currentInRekap,
                                onUpdated: () => setSheetState(() {}),
                              ),
                            ),
                    ),
                    const Divider(height: 20),
                    Card(
                      color: tagihan > 0
                          ? Colors.red.shade50
                          : Colors.green.shade50,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Tagihan:',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                                Text(
                                  formatRupiah(tagihan),
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    color: tagihan > 0
                                        ? Colors.red.shade900
                                        : Colors.green.shade800,
                                  ),
                                ),
                              ],
                            ),
                            if (limitSaldo != 0) ...[
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Limit Saldo:'),
                                  Text(formatRupiah(limitSaldo)),
                                ],
                              ),
                            ],
                            if (lastDepositDate != '-') ...[
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Deposit Terakhir:'),
                                  Text(
                                    '$lastDepositDate (${formatRupiah(lastDepositAmount)})',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: isOverdue7Days
                                          ? Colors.deepOrange
                                          : Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                            ],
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
                            kode,
                            nama,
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
                          'Belum ada catatan telp / janji bayar.',
                          style:
                              TextStyle(color: Colors.black54, fontSize: 12.5),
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
                    if (phones.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Kontak WhatsApp (Dari Sheet Pengirim):',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      ...phones.map((phone) => Card(
                            child: ListTile(
                              dense: true,
                              leading: const Icon(Icons.phone_android,
                                  color: Colors.green),
                              title: Text(phone,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton.filledTonal(
                                    icon: const Icon(Icons.call,
                                        color: Colors.teal, size: 20),
                                    tooltip: 'Telepon via WhatsApp',
                                    onPressed: () => _callWhatsApp(
                                      phone,
                                      kode,
                                      nama,
                                      tagihan,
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
                                      kode,
                                      nama,
                                      tagihan,
                                      onNoteAdded: () => setSheetState(() {}),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )),
                    ],
                    if (allColumns.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Semua Kolom Asli Tabel Belum Tuntas:',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.grey.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.grey.shade300),
                        ),
                        child: Column(
                          children: allColumns.entries.map((entry) {
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Expanded(
                                    flex: 4,
                                    child: Text(
                                      entry.key,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: Colors.black54,
                                      ),
                                    ),
                                  ),
                                  const Text(': ',
                                      style: TextStyle(color: Colors.black54)),
                                  Expanded(
                                    flex: 6,
                                    child: Text(
                                      entry.value.isEmpty ? '-' : entry.value,
                                      style: const TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                    if (depos.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      Text(
                        'Riwayat Mutasi Deposit (${depos.length}):',
                        style: const TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      ...depos.take(15).map((d) => Card(
                            child: ListTile(
                              dense: true,
                              leading: Icon(
                                d.isPenarikan
                                    ? Icons.arrow_upward
                                    : Icons.arrow_downward,
                                color:
                                    d.isPenarikan ? Colors.red : Colors.green,
                              ),
                              title: Text(
                                formatRupiah(d.jumlah),
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  color: d.isPenarikan
                                      ? Colors.red.shade800
                                      : Colors.green.shade800,
                                ),
                              ),
                              subtitle: Text('${d.tanggal} • ${d.keterangan}'),
                            ),
                          )),
                    ],
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _buildBelumTuntasTab() {
    final baseScope = _selectedUpline == null
        ? _belumTuntasList
        : _belumTuntasList
            .where((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)
            .toList();
    final totalTagihanScope =
        baseScope.fold<int>(0, (sum, e) => sum + e.tagihan);
    final notedCount = baseScope.where((e) => e.latestNote != null).length;
    final suspendCount = baseScope.where((e) => e.isSuspend).length;
    final inRekapBtCount = baseScope.where((e) => e.isInRekap).length;

    return Column(
      children: [
        Container(
          margin: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.indigo.shade50,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.indigo.shade100),
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${baseScope.length} Akun Belum Tuntas',
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.indigo,
                      ),
                    ),
                    Text(
                      formatRupiah(totalTagihanScope),
                      style: TextStyle(
                        fontSize: 16.5,
                        fontWeight: FontWeight.bold,
                        color: Colors.red.shade800,
                      ),
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                icon: const Icon(Icons.cloud_download, size: 18),
                label: const Text('OneDrive', style: TextStyle(fontSize: 12)),
                onPressed: _syncFromOneDrive,
              ),
              const SizedBox(width: 6),
              OutlinedButton.icon(
                icon: const Icon(Icons.download, size: 18),
                label: const Text('.XLSX', style: TextStyle(fontSize: 12)),
                onPressed: _exportBackupExcel,
              ),
            ],
          ),
        ),
        _buildSearchAndUplineBar(),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              FilterChip(
                label: Text('Semua (${baseScope.length})'),
                selected: !_btOnlyHasNote && !_btOnlySuspended && !_btOnlyInRekap,
                onSelected: (_) {
                  _btOnlyHasNote = false;
                  _btOnlySuspended = false;
                  _btOnlyInRekap = false;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Masuk Rekap ($inRekapBtCount)'),
                selected: _btOnlyInRekap,
                selectedColor: Colors.teal.shade100,
                onSelected: (v) {
                  _btOnlyInRekap = v;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Catatan ($notedCount)'),
                selected: _btOnlyHasNote,
                selectedColor: Colors.amber.shade100,
                onSelected: (v) {
                  _btOnlyHasNote = v;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Suspend ($suspendCount)'),
                selected: _btOnlySuspended,
                selectedColor: Colors.red.shade100,
                onSelected: (v) {
                  _btOnlySuspended = v;
                  _applyFilter();
                },
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: _filteredBelumTuntas.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Belum ada data Tabel Belum Tuntas.\nKetuk "Sync OneDrive" untuk menarik tabel dari link OneDrive.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 10,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              icon: const Icon(Icons.cloud_download),
                              label: const Text('Sync OneDrive'),
                              onPressed: _syncFromOneDrive,
                            ),
                            FilledButton.tonalIcon(
                              icon: const Icon(Icons.upload_file),
                              label: const Text('Impor Data Sekaligus'),
                              onPressed: () =>
                                  _importDataSekaligus(fromDrawer: false),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: _filteredBelumTuntas.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final rs = _filteredBelumTuntas[index];
                    final note = rs.latestNote;
                    return ListTile(
                      onTap: () => _openDetailSheet(
                        kode: rs.kode,
                        nama: rs.nama,
                        kodeUpline: rs.kodeUpline,
                        namaPemilik: rs.namaPemilik,
                        jadwal: rs.jadwal,
                        keterangan: rs.keterangan,
                        tglAktivitas: rs.tglAktivitas,
                        limitSaldo: rs.limitSaldo,
                        saldo: rs.saldo,
                        tagihan: rs.tagihan,
                        isAktif: rs.isAktif,
                        isSuspend: rs.isSuspend,
                        phones: rs.phones,
                        isInRekap: rs.isInRekap,
                        allColumns: rs.allColumnsMap,
                      ),
                      title: Row(
                        children: [
                          Text(rs.kode,
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(rs.nama,
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (rs.jadwal.isNotEmpty && rs.jadwal != '-')
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.indigo.shade600,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Text(
                                rs.jadwal,
                                style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline}'
                            '${rs.namaPemilik.isNotEmpty ? " | Penjab: ${rs.namaPemilik}" : ""}'
                            '${rs.tglAktivitas.isNotEmpty ? " | ${rs.tglAktivitas}" : ""}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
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
                              ),
                              _buildRekapChip(
                                isInRekap: rs.isInRekap,
                                onTap: () => _toggleRekapByKode(
                                    rs.kode, rs.nama, rs.isInRekap),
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

  Widget _buildAllRsTab() {
    final baseScope = _selectedUpline == null
        ? _allResellers
        : _allResellers
            .where((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)
            .toList();
    final minusCount = baseScope.where((e) => e.tagihan > 0).length;
    final overdueCount = baseScope.where((e) => e.isOverdue7Days).length;
    final notedCount = baseScope.where((e) => e.latestNote != null).length;
    final suspendCount = baseScope.where((e) => e.isSuspend).length;

    return Column(
      children: [
        const SizedBox(height: 8),
        _buildSearchAndUplineBar(),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              FilterChip(
                label: Text('Semua (${baseScope.length})'),
                selected: _rsSubFilter == 0,
                onSelected: (_) {
                  _rsSubFilter = 0;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Tagihan (-) ($minusCount)'),
                selected: _rsSubFilter == 1,
                selectedColor: Colors.red.shade100,
                onSelected: (_) {
                  _rsSubFilter = 1;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Jatuh Tempo ≥7 Hr ($overdueCount)'),
                selected: _rsSubFilter == 2,
                selectedColor: Colors.orange.shade100,
                onSelected: (_) {
                  _rsSubFilter = 2;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Catatan ($notedCount)'),
                selected: _rsSubFilter == 3,
                selectedColor: Colors.amber.shade100,
                onSelected: (_) {
                  _rsSubFilter = 3;
                  _applyFilter();
                },
              ),
              const SizedBox(width: 8),
              FilterChip(
                label: Text('Suspend ($suspendCount)'),
                selected: _rsSubFilter == 4,
                selectedColor: Colors.red.shade100,
                onSelected: (_) {
                  _rsSubFilter = 4;
                  _applyFilter();
                },
              ),
            ],
          ),
        ),
        const Divider(height: 8),
        Expanded(
          child: _filteredResellers.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Belum ada data All RS.\nGunakan "Impor Data Sekaligus" untuk mengimpor All RS, Mutasi & Pengirim.',
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          icon: const Icon(Icons.upload_file),
                          label: const Text('Impor Data Sekaligus'),
                          onPressed: () =>
                              _importDataSekaligus(fromDrawer: false),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: _filteredResellers.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final rs = _filteredResellers[index];
                    final note = rs.latestNote;
                    return ListTile(
                      onTap: () => _openDetailSheet(
                        kode: rs.kode,
                        nama: rs.nama,
                        kodeUpline: rs.kodeUpline,
                        namaPemilik: rs.namaPemilik,
                        jadwal: rs.jadwal,
                        keterangan: rs.keterangan,
                        tglAktivitas: rs.tglAktivitas,
                        limitSaldo: rs.limitSaldo,
                        saldo: rs.saldo,
                        tagihan: rs.tagihan,
                        isAktif: rs.isAktif,
                        isSuspend: rs.isSuspend,
                        phones: rs.phones,
                        isInRekap: rs.isInRekap,
                        lastDepositDate: rs.lastDepositDate,
                        lastDepositAmount: rs.lastDepositAmount,
                        daysSinceLastDeposit: rs.daysSinceLastDeposit,
                        isOverdue7Days: rs.isOverdue7Days,
                      ),
                      title: Row(
                        children: [
                          Text(rs.kode,
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(rs.nama,
                                overflow: TextOverflow.ellipsis),
                          ),
                          if (rs.isOverdue7Days)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 7, vertical: 2),
                              decoration: BoxDecoration(
                                color: Colors.deepOrange,
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: const Text(
                                '≥7 HARI',
                                style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold),
                              ),
                            ),
                        ],
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline} | Depo Terakhir: ${rs.lastDepositDate}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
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
                              ),
                              _buildRekapChip(
                                isInRekap: rs.isInRekap,
                                onTap: () => _toggleRekapByKode(
                                    rs.kode, rs.nama, rs.isInRekap),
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

  Widget _buildHistoriDepoTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (_) => _applyFilter(),
            decoration: InputDecoration(
              hintText: 'Cari kode RS, nama, tanggal, atau keterangan mutasi...',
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'Menampilkan ${_filteredDeposits.length} Mutasi Deposit',
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54),
              ),
              const Text(
                'Merah = Penarikan / Koreksi',
                style: TextStyle(fontSize: 11.5, color: Colors.red),
              ),
            ],
          ),
        ),
        const Divider(height: 6),
        Expanded(
          child: _filteredDeposits.isEmpty
              ? const Center(
                  child: Text(
                    'Belum ada data Mutasi Deposit.\nImpor melalui menu "Impor Data Sekaligus".',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  itemCount: _filteredDeposits.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final d = _filteredDeposits[index];
                    return ListTile(
                      dense: true,
                      leading: CircleAvatar(
                        radius: 17,
                        backgroundColor: d.isPenarikan
                            ? Colors.red.shade100
                            : Colors.green.shade100,
                        child: Icon(
                          d.isPenarikan
                              ? Icons.arrow_upward
                              : Icons.arrow_downward,
                          size: 18,
                          color: d.isPenarikan ? Colors.red : Colors.green,
                        ),
                      ),
                      title: Text(
                        '${d.kodeRs}${d.namaRs.isNotEmpty ? " • ${d.namaRs}" : ""}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        '${d.tanggal} • ${d.keterangan}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Text(
                        formatRupiah(d.jumlah),
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          fontSize: 13.5,
                          color: d.isPenarikan
                              ? Colors.red.shade800
                              : Colors.green.shade800,
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildNoPengirimTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (_) => _applyFilter(),
            decoration: InputDecoration(
              hintText: 'Cari kode RS, nama toko, atau nomor HP/WA...',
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Row(
            children: [
              Text(
                'Total ${_filteredSenders.length} Nomor Pengirim Terdaftar',
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: Colors.black54),
              ),
            ],
          ),
        ),
        const Divider(height: 6),
        Expanded(
          child: _filteredSenders.isEmpty
              ? const Center(
                  child: Text(
                    'Belum ada data No. Pengirim.\nImpor melalui menu "Impor Data Sekaligus".',
                    textAlign: TextAlign.center,
                  ),
                )
              : ListView.separated(
                  itemCount: _filteredSenders.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final s = _filteredSenders[index];
                    return ListTile(
                      leading: const CircleAvatar(
                        backgroundColor: Color(0xFFDCFCE7),
                        child: Icon(Icons.phone_android, color: Colors.green),
                      ),
                      title: Text(
                        s.nomor,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        '${s.kodeRs}${s.namaRs.isNotEmpty ? " • ${s.namaRs}" : ""}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton.filledTonal(
                            icon: const Icon(Icons.call,
                                color: Colors.teal, size: 20),
                            tooltip: 'Telp WA',
                            onPressed: () => _callWhatsApp(
                                s.nomor, s.kodeRs, s.namaRs, s.tagihanRs),
                          ),
                          const SizedBox(width: 6),
                          IconButton.filledTonal(
                            icon: const Icon(Icons.chat,
                                color: Colors.green, size: 20),
                            tooltip: 'Chat WA',
                            onPressed: () => _chatWhatsApp(
                                s.nomor, s.kodeRs, s.namaRs, s.tagihanRs),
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

  Widget _buildSearchAndUplineBar() {
    String uplineName = '';
    if (_selectedUpline != null && _selectedUpline!.isNotEmpty) {
      for (final rs in _allResellers) {
        if (rs.kode.trim().toUpperCase() == _selectedUpline) {
          uplineName = rs.nama;
          break;
        }
      }
      if (uplineName.isEmpty) {
        for (final bt in _belumTuntasList) {
          if (bt.kode.trim().toUpperCase() == _selectedUpline) {
            uplineName = bt.nama;
            break;
          }
        }
      }
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
          child: TextField(
            controller: _searchCtrl,
            onChanged: (_) => _applyFilter(),
            decoration: InputDecoration(
              hintText: 'Cari ID/Kode, Nama Toko, Upline, Penjab, atau Catatan...',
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
            onTap: _showUplineFilterDialog,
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
      ],
    );
  }

  Widget _buildRekapChip({
    required bool isInRekap,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: isInRekap ? Colors.teal.shade700 : Colors.indigo.shade50,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isInRekap ? Colors.teal.shade700 : Colors.indigo.shade200,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isInRekap ? Icons.check : Icons.add,
              size: 13,
              color: isInRekap ? Colors.white : Colors.indigo,
            ),
            const SizedBox(width: 3),
            Text(
              isInRekap ? 'Rekap' : '+ Rekap',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.bold,
                color: isInRekap ? Colors.white : Colors.indigo,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final titles = [
      'Tagihan Belum Tuntas',
      'Data All RS',
      'Histori Deposit',
      'No. Pengirim',
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text(titles[_currentTab]),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_sync),
            tooltip: 'Sync Belum Tuntas dari OneDrive',
            onPressed: _syncFromOneDrive,
          ),
          TextButton.icon(
            icon: Badge(
              isLabelVisible: _rekapCount > 0,
              label: Text('$_rekapCount'),
              child: const Icon(Icons.assignment_turned_in),
            ),
            label: const Text(
              'Rekap',
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
            onPressed: () => _openRekapManagerSheet(),
          ),
        ],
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
                    'Cek Tagihan Rs',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    'Belum Tuntas • All RS • Mutasi • Pengirim',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Text(
                'IMPOR & SINKRONISASI DATA',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download, color: Colors.blue),
              title: const Text('Sync OneDrive (Belum Tuntas)'),
              subtitle: const Text('Tarik otomatis tabel Belum Tuntas'),
              onTap: () => _syncFromOneDrive(fromDrawer: true),
            ),
            ListTile(
              leading: const Icon(Icons.upload_file, color: Colors.indigo),
              title: const Text('Impor Data Sekaligus'),
              subtitle: const Text('All RS, Mutasi Deposit & Pengirim'),
              onTap: () => _importDataSekaligus(fromDrawer: true),
            ),
            ListTile(
              leading: const Icon(Icons.link, color: Colors.blueGrey),
              title: const Text('Atur Link OneDrive'),
              subtitle: const Text('Ubah atau cek tautan 1drv.ms'),
              onTap: () => _showConfigureOneDriveDialog(fromDrawer: true),
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 6, 16, 6),
              child: Text(
                'EKSPOR & LAPORAN',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.table_view, color: Colors.green),
              title: const Text('Ekspor Cadangan Excel (.xlsx)'),
              subtitle: const Text('Format persis tabel Belum Tuntas'),
              onTap: () => _exportBackupExcel(fromDrawer: true),
            ),
            ListTile(
              leading: const Icon(Icons.assignment_turned_in,
                  color: Colors.deepPurple),
              title: const Text('Rekap & Ekspor Follow-Up'),
              subtitle: Text('$_rekapCount RS terpilih • JPG / PDF'),
              onTap: () => _openRekapManagerSheet(fromDrawer: true),
            ),
          ],
        ),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : IndexedStack(
              index: _currentTab,
              children: [
                _buildBelumTuntasTab(),
                _buildAllRsTab(),
                _buildHistoriDepoTab(),
                _buildNoPengirimTab(),
              ],
            ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentTab,
        onDestinationSelected: (idx) {
          setState(() => _currentTab = idx);
          _applyFilter();
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.pending_actions_outlined),
            selectedIcon: Icon(Icons.pending_actions),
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
}
