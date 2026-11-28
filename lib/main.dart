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
  List<ResellerSummary> _allData = [];
  List<ResellerSummary> _filteredData = [];
  DatabaseStats _stats =
      DatabaseStats(masterCount: 0, depositCount: 0, phoneCount: 0);
  bool _onlyOverdue7Days = false;
  bool _onlyHasDebt = false;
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
    final list = await BillingDbHelper.instance.getAllResellerSummaries();
    final stats = await BillingDbHelper.instance.getStats();
    if (!mounted) return;
    setState(() {
      _allData = list;
      _stats = stats;
      _isLoading = false;
    });
    _applyFilter();
  }

  void _applyFilter() {
    final q = _searchCtrl.text.trim().toLowerCase();
    setState(() {
      _filteredData = _allData.where((item) {
        if (_onlyOverdue7Days && !item.isOverdue7Days) return false;
        if (_onlyHasDebt && item.tagihan <= 0) return false;
        if (q.isEmpty) return true;
        return item.kode.toLowerCase().contains(q) ||
            item.nama.toLowerCase().contains(q) ||
            item.kodeUpline.toLowerCase().contains(q) ||
            item.phones.any((p) => p.contains(q));
      }).toList();
    });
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
                    'Versi 1.0.0 • OtoMax Collection Tool',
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
                '• Menghitung tagihan otomatis dari saldo minus yang terpakai.\n'
                '• Menyaring mutasi penarikan (tarik/ditarik/batal) untuk mendeteksi jatuh tempo penagihan ≥ 7 hari.\n'
                '• Akses cepat Telepon & WhatsApp multi-nomor per akun RS.',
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

  Future<void> _pickAndImportSpreadsheet(int importType) async {
    // importType: 1 = Master RS, 2 = Histori Deposit, 3 = Data Pengirim/Telp
    Navigator.pop(context); // tutup drawer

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

      if (mounted) Navigator.pop(context); // tutup loading baca

      if (sheets.isEmpty) {
        _showResultDialog(
          'Data Kosong',
          'File "$fileName" tidak memiliki sheet atau tabel data yang terbaca.',
          false,
        );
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

      if (mounted) Navigator.pop(context); // tutup loading simpan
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

  Color _statusColor(String status) {
    final s = status.toUpperCase();
    if (s.contains('SUSPEND') || s.contains('BLOKIR')) return Colors.red;
    if (s.contains('NON') || s.contains('TIDAK') || s.contains('PASIF')) {
      return Colors.grey.shade700;
    }
    return Colors.green.shade700;
  }

  Future<void> _callPhone(String phone) async {
    final uri = Uri.parse('tel:$phone');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    }
  }

  Future<void> _openWhatsApp(String phone, ResellerSummary rs) async {
    String waNum = phone;
    if (waNum.startsWith('0')) {
      waNum = '62${waNum.substring(1)}';
    }
    final text = Uri.encodeComponent(
      'Halo ${rs.nama} (${rs.kode}), info tagihan saldo terpakai saat ini sebesar ${formatRupiah(rs.tagihan)}. Mohon konfirmasi pembayarannya ya. Terima kasih.',
    );
    final uri = Uri.parse('https://wa.me/$waNum?text=$text');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  void _openRsDetail(ResellerSummary rs) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.85,
        maxChildSize: 0.95,
        builder: (_, scrollCtrl) => FutureBuilder<List<DepositRecord>>(
          future: BillingDbHelper.instance.getDepositHistoryForRs(rs.kode),
          builder: (context, snapshot) {
            final deposits = snapshot.data ?? [];
            return ListView(
              controller: scrollCtrl,
              padding: const EdgeInsets.all(16),
              children: [
                Row(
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
                          Text(
                              'Upline: ${rs.kodeUpline} | Grup: ${rs.keterangan}'),
                        ],
                      ),
                    ),
                    Chip(
                      label: Text(
                        rs.status,
                        style: const TextStyle(
                            color: Colors.white, fontWeight: FontWeight.bold),
                      ),
                      backgroundColor: _statusColor(rs.status),
                    ),
                  ],
                ),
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
                                style: TextStyle(fontWeight: FontWeight.bold)),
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
                const SizedBox(height: 12),
                const Text(
                  'Nomor Pengirim / Telepon Terdaftar:',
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
                          leading: const Icon(Icons.phone_android),
                          title: Text(phone,
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold)),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon:
                                    const Icon(Icons.call, color: Colors.blue),
                                tooltip: 'Telepon',
                                onPressed: () => _callPhone(phone),
                              ),
                              IconButton(
                                icon: const Icon(Icons.chat,
                                    color: Colors.green),
                                tooltip: 'Kirim WA Tagihan',
                                onPressed: () => _openWhatsApp(phone, rs),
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
                          '${d.keterangan.isEmpty ? "-" : d.keterangan} ${d.isValid ? "" : "[DIABAIKAN / DITARIK]"}',
                        ),
                      )),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final overdueCount = _allData.where((e) => e.isOverdue7Days).length;

    return Scaffold(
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
            ListTile(
              leading: const Icon(Icons.search),
              title: const Text('Cek Tagihan & Cari ID RS'),
              onTap: () => Navigator.pop(context),
            ),
            const Divider(),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: Text(
                'IMPOR DATA (.XLSX / .XLS / .CSV)',
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey),
              ),
            ),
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
              leading: const Icon(Icons.contact_phone, color: Colors.deepOrange),
              title: const Text('3. Impor Pengirim / No. Telp'),
              subtitle: Text('Tersimpan: ${_stats.phoneCount} nomor'),
              onTap: () => _pickAndImportSpreadsheet(3),
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.info_outline, color: Colors.blueGrey),
              title: const Text('Tentang Aplikasi & Pembuat'),
              subtitle: const Text('v1.0.0 • Tuwuh Widadi'),
              onTap: () => _showAboutAppDialog(fromDrawer: true),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            color: Colors.indigo.shade50,
            child: Text(
              'Data Tersimpan → Master RS: ${_stats.masterCount} | Depo: ${_stats.depositCount} | No. HP: ${_stats.phoneCount}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: Colors.indigo.shade900,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => _applyFilter(),
              decoration: InputDecoration(
                hintText:
                    'Cari Kode RS (cth: BEP1531), Nama, Upline, atau HP...',
                prefixIcon: const Icon(Icons.search),
                border: const OutlineInputBorder(),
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
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                FilterChip(
                  label: Text('Semua RS (${_allData.length})'),
                  selected: !_onlyOverdue7Days && !_onlyHasDebt,
                  onSelected: (_) {
                    _onlyOverdue7Days = false;
                    _onlyHasDebt = false;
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
                    ? const Center(
                        child: Padding(
                          padding: EdgeInsets.all(24),
                          child: Text(
                            'Belum ada data RS yang tampil.\nBuka menu garis tiga (☰) di kiri atas untuk mengimpor file .xlsx, .xls, atau .csv.',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      )
                    : ListView.separated(
                        itemCount: _filteredData.length,
                        separatorBuilder: (_, __) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final rs = _filteredData[index];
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
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: _statusColor(rs.status),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Text(
                                    rs.status,
                                    style: const TextStyle(
                                        color: Colors.white, fontSize: 11),
                                  ),
                                ),
                              ],
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Upline: ${rs.kodeUpline} | Limit: ${formatRupiah(rs.limitSaldo)}',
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
