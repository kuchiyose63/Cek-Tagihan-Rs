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
  String? _selectedUpline;
  bool _onlyOverdue7Days = false;
  bool _onlyHasDebt = false;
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
        if (_onlyInRekap && !item.isInRekap) return false;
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

  Future<void> _toggleRekapForRs(ResellerSummary rs,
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

  // ==========================================================================
  // DIALOG PILIH MANUAL RS YANG MAU DIMASUKKAN KE REKAP FOLLOW-UP
  // ==========================================================================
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
                          label: const Text('Pilih Semua Ber-Catatan',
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
                        const SizedBox(width: 6),
                        ActionChip(
                          avatar: const Icon(Icons.event_available, size: 16),
                          label: const Text('Pilih Janji Bayar',
                              style: TextStyle(fontSize: 11.5)),
                          onPressed: () {
                            setDialogState(() {
                              for (final rs in _allData) {
                                if (rs.latestNote != null &&
                                    (rs.latestNote!.statusFollowup
                                            .toLowerCase()
                                            .contains('janji') ||
                                        rs.latestNote!.janjiBayarDate
                                            .isNotEmpty)) {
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

  // ==========================================================================
  // SIMPAN FILE JPG / PDF KE PENYIMPANAN HP
  // ==========================================================================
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

      // Pada Android & iOS, FilePicker.platform.saveFile(..., bytes: bytes)
      // sudah langsung menyimpan isi file ke SAF Uri (/document/...).
      if (!Platform.isAndroid && !Platform.isIOS) {
        final file = File(outputPath);
        await file.writeAsBytes(bytes);
      }

      if (!mounted) return;
      _showResultDialog(
        'Ekspor Berhasil',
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
    List<ResellerSummary> rekapItems, {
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

  Future<void> _previewRekapDialog(List<ResellerSummary> rekapItems) async {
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

  // ==========================================================================
  // MODAL KELOLA & EKSPOR REKAP FOLLOW-UP
  // ==========================================================================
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

  // ==========================================================================
  // DIALOG TENTANG APLIKASI & CHANGELOG
  // ==========================================================================
  Widget _buildChangelogItem({
    required String version,
    required String dateLabel,
    required List<String> changes,
    bool isLatest = false,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: isLatest ? Colors.indigo.shade50 : Colors.grey.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: isLatest ? Colors.indigo.shade200 : Colors.grey.shade300,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                version,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12.5,
                  color: isLatest ? Colors.indigo.shade900 : Colors.black87,
                ),
              ),
              Text(
                dateLabel,
                style: const TextStyle(fontSize: 11, color: Colors.black54),
              ),
            ],
          ),
          const SizedBox(height: 4),
          ...changes.map(
            (c) => Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '• $c',
                style: const TextStyle(fontSize: 12, height: 1.35),
              ),
            ),
          ),
        ],
      ),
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
          radius: 26,
          backgroundColor: Colors.indigo.shade100,
          child: const Icon(Icons.fact_check, size: 30, color: Colors.indigo),
        ),
        title: const Text(
          'Cek Data & Tagihan RS',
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
                      'Versi 1.4.1 • OtoMax Collection Tool',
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
                  'Fungsi Utama Aplikasi:',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                const Text(
                  '• Membaca file ekspor OtoMax (.xlsx, .xls, .csv) secara offline.\n'
                  '• Filter khusus Upline, status Akun (AKTIF/NONAKTIF), dan status SUSPEND.\n'
                  '• Menyaring mutasi penarikan untuk deteksi jatuh tempo ≥ 7 hari.\n'
                  '• Panggilan & Chat WhatsApp, catatan janji bayar permanen, serta ekspor rekap ke JPG/PDF.',
                  style: TextStyle(fontSize: 12, height: 1.4),
                ),
                const SizedBox(height: 14),
                const Row(
                  children: [
                    Icon(Icons.history_toggle_off,
                        size: 17, color: Colors.indigo),
                    SizedBox(width: 6),
                    Text(
                      'Changelog / Riwayat Pembaruan:',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                _buildChangelogItem(
                  version: 'v1.4.1 (Terbaru)',
                  dateLabel: 'Nov 2026',
                  isLatest: true,
                  changes: [
                    'Perbaikan penyimpanan file JPG & PDF melalui Android Storage Access Framework (SAF).',
                    'Perbaikan tampilan gambar Pratinjau Hasil Rekap (PNG tajam & JPEG kompatibel Galeri/WA).',
                  ],
                ),
                _buildChangelogItem(
                  version: 'v1.4.0',
                  dateLabel: 'Nov 2026',
                  changes: [
                    'Tambah menu Rekap Follow-Up (pilih manual RS mana saja yang masuk daftar rekap).',
                    'Tambah Ekspor Hasil Follow-Up ke format gambar JPG dan dokumen PDF multi-halaman.',
                  ],
                ),
                _buildChangelogItem(
                  version: 'v1.3.2',
                  dateLabel: 'Nov 2026',
                  changes: [
                    'Tambah kotak Filter Upline beserta pencarian cepat & jumlah downline.',
                  ],
                ),
                _buildChangelogItem(
                  version: 'v1.3.1',
                  dateLabel: 'Nov 2026',
                  changes: [
                    'Pemisahan badge status akun (AKTIF / NONAKTIF) dan status SUSPEND.',
                    'Perbaikan pembacaan koordinat sel kosong Excel (.xlsx) agar seluruh Master RS terbaca lengkap.',
                  ],
                ),
                _buildChangelogItem(
                  version: 'v1.2.0',
                  dateLabel: 'Nov 2026',
                  changes: [
                    'Tambah catatan hasil telp & tanggal janji bayar permanen per ID RS.',
                    'Tambah pintasan Telp WA dan Chat Tagihan otomatis via WhatsApp.',
                  ],
                ),
                _buildChangelogItem(
                  version: 'v1.0.0',
                  dateLabel: 'Nov 2026',
                  changes: [
                    'Rilis awal pembaca data Master RS, Histori Deposit, No. Pengirim, dan deteksi jatuh tempo ≥ 7 hari.',
                  ],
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

  Future<void> _pickAndImportSpreadsheet(int importType,
      {bool fromDrawer = true}) async {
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

  void _openRsDetail(ResellerSummary rs) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentRs = _findOrBuildRs(rs.kode, namaRs: rs.nama);

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.88,
            maxChildSize: 0.96,
            builder: (_, scrollCtrl) => FutureBuilder<List<dynamic>>(
              future: Future.wait([
                BillingDbHelper.instance.getDepositHistoryForRs(currentRs.kode),
                BillingDbHelper.instance.getNotesForRs(currentRs.kode),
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
                                '${currentRs.kode} • ${currentRs.nama}',
                                style: const TextStyle(
                                    fontSize: 18, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                  'Upline: ${currentRs.kodeUpline.isEmpty ? "-" : currentRs.kodeUpline} | Pemilik: ${currentRs.namaPemilik}'),
                              if (currentRs.keterangan.isNotEmpty &&
                                  currentRs.keterangan != '-')
                                Text(
                                  'Jadwal/Ket: ${currentRs.keterangan} | Aktif Terakhir: ${currentRs.tglAktivitas}',
                                  style: const TextStyle(
                                      fontSize: 12, color: Colors.black54),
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
                    if (currentRs.isSuspend) ...[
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
                                const Text('Tagihan (Saldo Minus):',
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
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Saldo Saat Ini:'),
                                Text(formatRupiah(currentRs.saldo)),
                              ],
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Limit Saldo:'),
                                Text(formatRupiah(currentRs.limitSaldo)),
                              ],
                            ),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                const Text('Deposit Valid Terakhir:'),
                                Flexible(
                                  child: Text(
                                    currentRs.lastValidDepositDate != null
                                        ? '${currentRs.lastValidDepositDate} (${currentRs.daysSinceLastDeposit ?? 0} hari lalu)'
                                        : 'Belum ada data deposit',
                                    textAlign: TextAlign.end,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w600,
                                      color: currentRs.isOverdue7Days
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
                          'Belum ada catatan telp / janji bayar. Ketuk "Input Catatan" untuk mencatat hasil konfirmasi RS.',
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
                    const SizedBox(height: 14),
                    const Text(
                      'Kontak WhatsApp Terdaftar (Telp WA & Chat WA):',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                    ),
                    const SizedBox(height: 6),
                    if (currentRs.phones.isEmpty)
                      const Text(
                        'Belum ada nomor HP (Impor dari menu Data Pengirim / No. Telp).',
                        style: TextStyle(color: Colors.grey, fontSize: 13),
                      )
                    else
                      ...currentRs.phones.map((phone) => Card(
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
                    const SizedBox(height: 16),
                    const Text(
                      'Histori Deposit (Otomatis Filter Penarikan):',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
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
          );
        },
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
                    !_onlySuspended &&
                    !_onlyInRekap,
                onSelected: (_) {
                  _onlyOverdue7Days = false;
                  _onlyHasDebt = false;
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
                              const SizedBox(height: 2),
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
                                  if (rs.daysSinceLastDeposit != null) ...[
                                    Text(
                                      'Depo: ${rs.daysSinceLastDeposit} hr lalu',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: rs.isOverdue7Days
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                        color: rs.isOverdue7Days
                                            ? Colors.red
                                            : Colors.grey.shade700,
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                  ],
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
                                        borderRadius: BorderRadius.circular(14),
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
                                            rs.isInRekap ? 'Rekap' : '+ Rekap',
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
    final rekapCount = _allData.where((e) => e.isInRekap).length;

    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Cek Data & Tagihan RS'),
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
          actions: [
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
            IconButton(
              icon: const Icon(Icons.info_outline),
              tooltip: 'Tentang Aplikasi & Changelog',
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
                  'LAPORAN & FOLLOW-UP',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.assignment_turned_in,
                    color: Colors.indigo),
                title: const Text('Rekap & Ekspor Follow-Up'),
                subtitle: Text('$rekapCount RS terpilih • Ekspor JPG / PDF'),
                onTap: () => _openRekapManagerSheet(fromDrawer: true),
              ),
              const Divider(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 6, 16, 6),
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
                title: const Text('Tentang Aplikasi & Changelog'),
                subtitle: const Text('v1.4.1 • Tuwuh Widadi'),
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
