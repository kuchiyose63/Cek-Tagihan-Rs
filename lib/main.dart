import 'dart:io';
import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import 'services/rs_billing_engine.dart';

void main() {
  runApp(const CekTagihanBelumTuntasApp());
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

class CekTagihanBelumTuntasApp extends StatelessWidget {
  const CekTagihanBelumTuntasApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Cek Tagihan Belum Tuntas',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const BelumTuntasHomeScreen(),
    );
  }
}

class BelumTuntasHomeScreen extends StatefulWidget {
  const BelumTuntasHomeScreen({super.key});

  @override
  State<BelumTuntasHomeScreen> createState() => _BelumTuntasHomeScreenState();
}

class _BelumTuntasHomeScreenState extends State<BelumTuntasHomeScreen> {
  final TextEditingController _searchCtrl = TextEditingController();

  List<BelumTuntasItem> _allData = [];
  List<BelumTuntasItem> _filteredData = [];
  List<String> _savedHeaders = [];
  String _oneDriveUrl = kDefaultOneDriveUrl;

  String? _selectedUpline;
  bool _onlyHasNote = false;
  bool _onlySuspended = false;
  bool _onlyInRekap = false;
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
      BillingDbHelper.instance.getSavedHeaders(),
      BillingDbHelper.instance.getOneDriveUrl(),
    ]);
    if (!mounted) return;
    final loadedItems = results[0] as List<BelumTuntasItem>;
    if (_selectedUpline != null &&
        !loadedItems
            .any((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)) {
      _selectedUpline = null;
    }
    setState(() {
      _allData = loadedItems;
      _savedHeaders = results[1] as List<String>;
      _oneDriveUrl = results[2] as String;
      _isLoading = false;
    });
    _applyFilter();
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
        if (_onlyHasNote && item.latestNote == null) return false;
        if (_onlySuspended && !item.isSuspend) return false;
        if (_onlyInRekap && !item.isInRekap) return false;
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
    });
  }

  // ==========================================================================
  // 1. SINKRONISASI LANGSUNG DARI ONEDRIVE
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
      final bytes = await BillingDbHelper.downloadExcelFromOneDrive(url);
      final parsedTables =
          BillingDbHelper.parseSpreadsheetBytes(bytes, 'OneDrive.xlsx');
      final msg = await BillingDbHelper.instance.importBelumTuntasWorkbook(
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
      _showResultDialog(
        'Sync OneDrive Gagal',
        '$e',
        false,
      );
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
  // 2. IMPOR 1 PINTU (IMPOR DATA SEKALIGUS DARI FILE LOKAL)
  // ==========================================================================
  Future<void> _importLocalSpreadsheet({bool fromDrawer = true}) async {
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
              Expanded(child: Text('Membaca tabel BELUM TUNTAS...')),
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
      final msg = await BillingDbHelper.instance.importBelumTuntasWorkbook(
        parsedTables,
        sourceLabel: fileName,
      );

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

  // ==========================================================================
  // 3. EKSPOR CADANGAN EXCEL (.XLSX) PERSIS STRUKTUR TABEL BELUM TUNTAS
  // ==========================================================================
  Future<void> _exportBackupExcel({bool fromDrawer = false}) async {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }

    if (_allData.isEmpty) {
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
        items: _allData,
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

  Future<void> _toggleRekapForRs(BelumTuntasItem rs,
      {VoidCallback? onUpdated}) async {
    final targetState = !rs.isInRekap;
    await BillingDbHelper.instance.setRekapStatus(rs.kode, targetState);
    await _loadData();
    onUpdated?.call();
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          targetState
              ? '${rs.kode} (${rs.nama}) ditambahkan ke Rekap Follow-Up'
              : '${rs.kode} dihapus dari Rekap Follow-Up',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _showPickRekapItemsDialog({VoidCallback? onUpdated}) async {
    final Set<String> selectedKodes = {
      for (final rs in _allData)
        if (rs.isInRekap) rs.kode.toUpperCase()
    };
    final pickSearchCtrl = TextEditingController();
    bool onlyNotedFilter = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final q = pickSearchCtrl.text.trim().toLowerCase();
          final candidates = _allData.where((rs) {
            if (onlyNotedFilter && rs.latestNote == null) return false;
            if (q.isEmpty) return true;
            final noteText = rs.latestNote != null
                ? '${rs.latestNote!.statusFollowup} ${rs.latestNote!.catatan} ${rs.latestNote!.janjiBayarDate}'
                    .toLowerCase()
                : '';
            return rs.kode.toLowerCase().contains(q) ||
                rs.nama.toLowerCase().contains(q) ||
                rs.kodeUpline.toLowerCase().contains(q) ||
                noteText.contains(q);
          }).toList();

          return AlertDialog(
            title: Row(
              children: [
                const Expanded(
                  child: Text(
                    'Pilih RS ke Rekap Follow-Up',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.indigo.shade100,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '${selectedKodes.length} dipilih',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.indigo,
                    ),
                  ),
                ),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              height: 440,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  TextField(
                    controller: pickSearchCtrl,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: InputDecoration(
                      hintText: 'Cari kode, nama RS, upline, atau catatan...',
                      prefixIcon: const Icon(Icons.search, size: 20),
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: pickSearchCtrl.text.isNotEmpty
                          ? IconButton(
                              icon: const Icon(Icons.clear, size: 18),
                              onPressed: () {
                                pickSearchCtrl.clear();
                                setDialogState(() {});
                              },
                            )
                          : null,
                    ),
                  ),
                  const SizedBox(height: 6),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        FilterChip(
                          label: const Text('Hanya Ber-Catatan',
                              style: TextStyle(fontSize: 11.5)),
                          selected: onlyNotedFilter,
                          onSelected: (v) =>
                              setDialogState(() => onlyNotedFilter = v),
                        ),
                        const SizedBox(width: 6),
                        ActionChip(
                          avatar: const Icon(Icons.done_all, size: 16),
                          label: const Text('Pilih Semua',
                              style: TextStyle(fontSize: 11.5)),
                          onPressed: () {
                            setDialogState(() {
                              for (final rs in _allData) {
                                selectedKodes.add(rs.kode.toUpperCase());
                              }
                            });
                          },
                        ),
                        const SizedBox(width: 6),
                        ActionChip(
                          avatar: const Icon(Icons.event_available, size: 16),
                          label: const Text('Pilih Ber-Catatan',
                              style: TextStyle(fontSize: 11.5)),
                          onPressed: () {
                            setDialogState(() {
                              for (final rs in _allData) {
                                if (rs.latestNote != null) {
                                  selectedKodes.add(rs.kode.toUpperCase());
                                }
                              }
                            });
                          },
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 10),
                  Expanded(
                    child: candidates.isEmpty
                        ? const Center(
                            child: Text(
                              'Tidak ada RS yang cocok dengan pencarian.',
                              style: TextStyle(color: Colors.grey),
                            ),
                          )
                        : ListView.separated(
                            itemCount: candidates.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (_, index) {
                              final rs = candidates[index];
                              final upper = rs.kode.toUpperCase();
                              final isChecked = selectedKodes.contains(upper);
                              final note = rs.latestNote;

                              return CheckboxListTile(
                                dense: true,
                                value: isChecked,
                                controlAffinity:
                                    ListTileControlAffinity.leading,
                                title: Text(
                                  '${rs.kode} • ${rs.nama}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13),
                                ),
                                subtitle: Text(
                                  note != null
                                      ? '${note.statusFollowup}${note.janjiBayarDate.isNotEmpty ? " (${note.janjiBayarDate})" : ""}: ${note.catatan}'
                                      : 'Tagihan: ${formatRupiah(rs.tagihan)} | Upline: ${rs.kodeUpline.isEmpty ? "-" : rs.kodeUpline}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 11.5),
                                ),
                                onChanged: (val) {
                                  setDialogState(() {
                                    if (val == true) {
                                      selectedKodes.add(upper);
                                    } else {
                                      selectedKodes.remove(upper);
                                    }
                                  });
                                },
                              );
                            },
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
              FilledButton.icon(
                icon: const Icon(Icons.check, size: 18),
                label: Text('Simpan Pilihan (${selectedKodes.length})'),
                onPressed: () => Navigator.pop(ctx, true),
              ),
            ],
          );
        },
      ),
    );

    pickSearchCtrl.dispose();

    if (confirmed == true) {
      await BillingDbHelper.instance.clearRekapItems();
      await BillingDbHelper.instance.addMultipleToRekap(selectedKodes);
      await _loadData();
      onUpdated?.call();
    }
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
    List<BelumTuntasItem> rekapItems, {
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

  Future<void> _previewRekapDialog(List<BelumTuntasItem> rekapItems) async {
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
          final rekapList = _allData.where((rs) => rs.isInRekap).toList();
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
                                  fontSize: 17, fontWeight: FontWeight.bold),
                            ),
                            Text(
                              'Pilih RS lalu ekspor laporan ke JPG atau PDF',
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
                              style:
                                  TextStyle(color: Colors.red, fontSize: 12.5)),
                          onPressed: () async {
                            await BillingDbHelper.instance.clearRekapItems();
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
                          FilledButton.icon(
                            icon:
                                const Icon(Icons.playlist_add_check, size: 20),
                            label: const Text('Pilih RS'),
                            onPressed: () => _showPickRekapItemsDialog(
                              onUpdated: () => setSheetState(() {}),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Divider(height: 12),
                Expanded(
                  child: rekapList.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.playlist_add,
                                    size: 54, color: Colors.grey.shade400),
                                const SizedBox(height: 10),
                                const Text(
                                  'Belum ada RS yang dimasukkan ke Rekap Follow-Up.\nKetuk tombol "Pilih RS" di atas atau tombol "+ Rekap" pada daftar tagihan.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(color: Colors.black54),
                                ),
                                const SizedBox(height: 14),
                                FilledButton.tonalIcon(
                                  icon: const Icon(Icons.checklist),
                                  label: const Text('Pilih RS Sekarang'),
                                  onPressed: () => _showPickRekapItemsDialog(
                                    onUpdated: () => setSheetState(() {}),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollCtrl,
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          itemCount: rekapList.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, index) {
                            final rs = rekapList[index];
                            final note = rs.latestNote;
                            return ListTile(
                              onTap: () => _openRsDetail(rs),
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
                                crossAxisAlignment: CrossAxisAlignment.start,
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
                                icon: const Icon(Icons.remove_circle_outline,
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
                              : () => _exportRekapNow(rekapList, asPdf: false),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FilledButton.icon(
                          icon: const Icon(Icons.picture_as_pdf, size: 18),
                          label: const Text('Ekspor PDF'),
                          onPressed: rekapList.isEmpty
                              ? null
                              : () => _exportRekapNow(rekapList, asPdf: true),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showUplineFilterDialog() async {
    final nameMap = <String, String>{};
    final counts = <String, int>{};
    for (final rs in _allData) {
      nameMap[rs.kode.trim().toUpperCase()] = rs.nama;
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

  BelumTuntasItem _findCurrentRs(BelumTuntasItem fallback) {
    final upper = fallback.kode.toUpperCase();
    for (final item in _allData) {
      if (item.kode.toUpperCase() == upper) return item;
    }
    return fallback;
  }

  void _showAboutAppDialog({bool fromDrawer = false}) {
    if (fromDrawer && Navigator.canPop(context)) {
      Navigator.pop(context);
    }
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: CircleAvatar(
          radius: 26,
          backgroundColor: Colors.indigo.shade100,
          child: const Icon(Icons.fact_check, size: 30, color: Colors.indigo),
        ),
        title: const Text(
          'Cek Tagihan Belum Tuntas',
          textAlign: TextAlign.center,
          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
        ),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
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
                      'Versi 2.0.0 • Khusus Tabel Belum Tuntas',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.indigo,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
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
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14.5),
                      ),
                      Text(
                        'New Label Store Dev',
                        style: TextStyle(fontSize: 12, color: Colors.black54),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text(
                  'Fitur Utama Versi Khusus Ini:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                const Text(
                  '• Sinkronisasi langsung tabel "BELUM TUNTAS" dari link publik OneDrive (1drv.ms).\n'
                  '• Impor 1 pintu (Impor Data Sekaligus) membaca semua kolom tabel Belum Tuntas.\n'
                  '• Ekspor cadangan file Excel (.xlsx) persis struktur aslinya agar siap diimpor ulang kapan saja.\n'
                  '• Catatan follow-up, janji bayar, serta ekspor rekap ke JPG & PDF.',
                  style: TextStyle(fontSize: 12, height: 1.4),
                ),
              ],
            ),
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

  Widget _buildStatusBadges(BelumTuntasItem rs, {bool isLarge = false}) {
    final fontSize = isLarge ? 12.0 : 10.5;
    final padH = isLarge ? 10.0 : 7.0;
    final padV = isLarge ? 4.0 : 2.0;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (rs.jadwal.isNotEmpty && rs.jadwal != '-')
          Container(
            padding: EdgeInsets.symmetric(horizontal: padH, vertical: padV),
            decoration: BoxDecoration(
              color: Colors.indigo.shade600,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              rs.jadwal,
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
    BelumTuntasItem rs, {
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
    BelumTuntasItem rs, {
    VoidCallback? onNoteAdded,
  }) async {
    final waNum = _toWaPhone(phone);
    final text = Uri.encodeComponent(
      'Halo ${rs.nama} (${rs.kode}), info tagihan belum tuntas saat ini sebesar ${formatRupiah(rs.tagihan)}. Mohon konfirmasi pembayarannya ya. Terima kasih.',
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
    BelumTuntasItem rs, {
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
                  kodeRs: rs.kode,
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

  void _openRsDetail(BelumTuntasItem rs) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentRs = _findCurrentRs(rs);
          final colsMap = currentRs.allColumnsMap;

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.88,
            maxChildSize: 0.96,
            builder: (_, scrollCtrl) => FutureBuilder<List<FollowUpNote>>(
              future: BillingDbHelper.instance.getNotesForRs(currentRs.kode),
              builder: (context, snapshot) {
                final notes = snapshot.data ?? [];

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
                                '${currentRs.kode} • ${currentRs.nama}',
                                style: const TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                'Upline: ${currentRs.kodeUpline.isEmpty ? "-" : currentRs.kodeUpline}'
                                '${currentRs.namaPemilik.isNotEmpty ? " | Penjab: ${currentRs.namaPemilik}" : ""}',
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        _buildStatusBadges(currentRs, isLarge: true),
                      ],
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: currentRs.isInRekap
                          ? FilledButton.icon(
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.teal.shade700,
                              ),
                              icon: const Icon(Icons.check_circle, size: 19),
                              label: const Text(
                                  'Terdaftar di Rekap Follow-Up (Ketuk untuk Hapus)'),
                              onPressed: () => _toggleRekapForRs(
                                currentRs,
                                onUpdated: () => setSheetState(() {}),
                              ),
                            )
                          : OutlinedButton.icon(
                              icon: const Icon(Icons.playlist_add, size: 20),
                              label: const Text('Tambah ke Rekap Follow-Up'),
                              onPressed: () => _toggleRekapForRs(
                                currentRs,
                                onUpdated: () => setSheetState(() {}),
                              ),
                            ),
                    ),
                    const Divider(height: 20),
                    Card(
                      color: currentRs.tagihan > 0
                          ? Colors.red.shade50
                          : Colors.green.shade50,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Tagihan Belum Tuntas:',
                                    style:
                                        TextStyle(fontWeight: FontWeight.bold)),
                                Text(
                                  formatRupiah(currentRs.tagihan),
                                  style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.bold,
                                    color: currentRs.tagihan > 0
                                        ? Colors.red.shade900
                                        : Colors.green.shade800,
                                  ),
                                ),
                              ],
                            ),
                            if (currentRs.limitSaldo != 0) ...[
                              const SizedBox(height: 4),
                              Row(
                                mainAxisAlignment:
                                    MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Limit Saldo:'),
                                  Text(formatRupiah(currentRs.limitSaldo)),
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
                            currentRs,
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
                    if (currentRs.phones.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      const Text(
                        'Kontak WhatsApp:',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 15),
                      ),
                      const SizedBox(height: 6),
                      ...currentRs.phones.map((phone) => Card(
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
                                      currentRs,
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
                                      currentRs,
                                      onNoteAdded: () => setSheetState(() {}),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )),
                    ],
                    const SizedBox(height: 14),
                    const Text(
                      'Semua Kolom Asli Tabel Belum Tuntas:',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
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
                        children: colsMap.entries.map((entry) {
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
                );
              },
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseScope = _selectedUpline == null
        ? _allData
        : _allData
            .where((e) => e.kodeUpline.trim().toUpperCase() == _selectedUpline)
            .toList();
    final totalTagihanScope =
        baseScope.fold<int>(0, (sum, e) => sum + e.tagihan);
    final notedCount = baseScope.where((e) => e.latestNote != null).length;
    final suspendCount = baseScope.where((e) => e.isSuspend).length;
    final rekapCount = _allData.where((e) => e.isInRekap).length;

    String uplineName = '';
    if (_selectedUpline != null && _selectedUpline!.isNotEmpty) {
      for (final rs in _allData) {
        if (rs.kode.trim().toUpperCase() == _selectedUpline) {
          uplineName = rs.nama;
          break;
        }
      }
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tagihan Belum Tuntas'),
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        actions: [
          IconButton(
            icon: const Icon(Icons.cloud_sync),
            tooltip: 'Sync dari OneDrive',
            onPressed: _syncFromOneDrive,
          ),
          TextButton.icon(
            icon: Badge(
              isLabelVisible: rekapCount > 0,
              label: Text('$rekapCount'),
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
                    'Tagihan Belum Tuntas',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  Text(
                    'Sync OneDrive & Cadangan Excel',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Text(
                'SUMBER DATA',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey),
              ),
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download, color: Colors.blue),
              title: const Text('Sync dari OneDrive'),
              subtitle: const Text('Ambil otomatis tabel Belum Tuntas'),
              onTap: () => _syncFromOneDrive(fromDrawer: true),
            ),
            ListTile(
              leading: const Icon(Icons.upload_file, color: Colors.indigo),
              title: const Text('Impor Data Sekaligus'),
              subtitle: const Text('Pilih file .xlsx / .xls / .csv dari HP'),
              onTap: () => _importLocalSpreadsheet(fromDrawer: true),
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
              subtitle: const Text('Format persis untuk impor ulang'),
              onTap: () => _exportBackupExcel(fromDrawer: true),
            ),
            ListTile(
              leading: const Icon(Icons.assignment_turned_in,
                  color: Colors.deepPurple),
              title: const Text('Rekap & Ekspor Follow-Up'),
              subtitle: Text('$rekapCount RS terpilih • JPG / PDF'),
              onTap: () => _openRekapManagerSheet(fromDrawer: true),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline, color: Colors.blueGrey),
              title: const Text('Tentang Aplikasi'),
              subtitle: const Text('v2.0.0 • Tuwuh Widadi'),
              onTap: () => _showAboutAppDialog(fromDrawer: true),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          // Banner Ringkasan Total Tagihan Belum Tuntas + Tombol Cepat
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

          // Kotak Pencarian
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => _applyFilter(),
              decoration: InputDecoration(
                hintText:
                    'Cari ID/Kode, Nama Toko, Upline, Penjab, Jadwal, atau Catatan...',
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

          // Kotak Filter Upline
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

          // Filter Chips Ringkas
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                FilterChip(
                  label: Text('Semua (${baseScope.length})'),
                  selected: !_onlyHasNote && !_onlySuspended && !_onlyInRekap,
                  onSelected: (_) {
                    _onlyHasNote = false;
                    _onlySuspended = false;
                    _onlyInRekap = false;
                    _applyFilter();
                  },
                ),
                const SizedBox(width: 8),
                FilterChip(
                  label: Text('Masuk Rekap ($rekapCount)'),
                  selected: _onlyInRekap,
                  selectedColor: Colors.teal.shade100,
                  onSelected: (v) {
                    _onlyInRekap = v;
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
                  label: Text('Suspend ($suspendCount)'),
                  selected: _onlySuspended,
                  selectedColor: Colors.red.shade100,
                  onSelected: (v) {
                    _onlySuspended = v;
                    _applyFilter();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 8),

          // Daftar RS Belum Tuntas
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
                                'Belum ada data Tagihan Belum Tuntas.\nAmbil langsung dari OneDrive atau impor file Excel lokal.',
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
                                    onPressed: () => _importLocalSpreadsheet(
                                        fromDrawer: false),
                                  ),
                                ],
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
                                    InkWell(
                                      onTap: () => _toggleRekapForRs(rs),
                                      borderRadius: BorderRadius.circular(14),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: rs.isInRekap
                                              ? Colors.teal.shade700
                                              : Colors.indigo.shade50,
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                            color: rs.isInRekap
                                                ? Colors.teal.shade700
                                                : Colors.indigo.shade200,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Icon(
                                              rs.isInRekap
                                                  ? Icons.check
                                                  : Icons.add,
                                              size: 13,
                                              color: rs.isInRekap
                                                  ? Colors.white
                                                  : Colors.indigo,
                                            ),
                                            const SizedBox(width: 3),
                                            Text(
                                              rs.isInRekap
                                                  ? 'Rekap'
                                                  : '+ Rekap',
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.bold,
                                                color: rs.isInRekap
                                                    ? Colors.white
                                                    : Colors.indigo,
                                              ),
                                            ),
                                          ],
                                        ),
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
      ),
    );
  }
}
