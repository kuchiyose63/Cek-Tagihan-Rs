import 'dart:io';
import 'package:excel/excel.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class ResellerSummary {
  final String kode;
  final String status;
  final String kodeUpline;
  final String nama;
  final int limitSaldo;
  final int saldo;
  final String namaPemilik;
  final String keterangan;
  final String tglAktivitas;
  final String? lastValidDepositDate;
  final int? daysSinceLastDeposit;
  final List<String> phones;

  ResellerSummary({
    required this.kode,
    required this.status,
    required this.kodeUpline,
    required this.nama,
    required this.limitSaldo,
    required this.saldo,
    required this.namaPemilik,
    required this.keterangan,
    required this.tglAktivitas,
    this.lastValidDepositDate,
    this.daysSinceLastDeposit,
    this.phones = const [],
  });

  /// Tagihan adalah saldo minus yang terpakai saat ini
  int get tagihan => saldo < 0 ? saldo.abs() : 0;

  /// Jatuh tempo jika memiliki tagihan (>0) dan deposit valid terakhir >= 7 hari
  bool get isOverdue7Days =>
      tagihan > 0 && (daysSinceLastDeposit != null && daysSinceLastDeposit! >= 7);
}

class DepositRecord {
  final int? id;
  final String kodeRs;
  final String tanggalRaw;
  final String tanggalIso;
  final int nominal;
  final String keterangan;
  final bool isValid;

  DepositRecord({
    this.id,
    required this.kodeRs,
    required this.tanggalRaw,
    required this.tanggalIso,
    required this.nominal,
    required this.keterangan,
    required this.isValid,
  });
}

class BillingDbHelper {
  static final BillingDbHelper instance = BillingDbHelper._init();
  static Database? _database;

  BillingDbHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'otomax_billing_v1.db');
    _database = await openDatabase(path, version: 1, onCreate: _createDB);
    return _database!;
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE resellers (
        kode TEXT PRIMARY KEY,
        status TEXT NOT NULL,
        kode_upline TEXT NOT NULL,
        nama TEXT NOT NULL,
        limit_saldo INTEGER NOT NULL,
        saldo INTEGER NOT NULL,
        nama_pemilik TEXT NOT NULL,
        keterangan TEXT NOT NULL,
        tgl_aktivitas TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE deposit_history (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        tanggal_raw TEXT NOT NULL,
        tanggal_iso TEXT NOT NULL,
        nominal INTEGER NOT NULL,
        keterangan TEXT NOT NULL,
        is_valid INTEGER NOT NULL
      )
    ''');

    await db.execute('''
      CREATE TABLE reseller_phones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        phone_number TEXT NOT NULL,
        label TEXT NOT NULL,
        UNIQUE(kode_rs, phone_number)
      )
    ''');
  }

  // ==========================================================================
  // PARSER ANGKA & TANGGAL OTOMAX
  // ==========================================================================
  static int parseOtomaxNumber(dynamic raw) {
    if (raw == null) return 0;
    if (raw is int) return raw;
    if (raw is double) return raw.round();
    String str = raw.toString().trim();
    if (str.isEmpty) return 0;
    // Hapus pemisah ribuan titik dan spasi, pertahankan tanda minus
    str = str.replaceAll('.', '').replaceAll(',', '').replaceAll(' ', '');
    return int.tryParse(str) ?? 0;
  }

  static DateTime? parseOtomaxDate(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) return raw;
    String s = raw.toString().trim();
    if (s.isEmpty) return null;

    // Coba format ISO (YYYY-MM-DD...)
    final isoTry = DateTime.tryParse(s);
    if (isoTry != null) return isoTry;

    // Coba format DD/MM/YYYY atau DD-MM-YYYY (dengan/tanpa jam)
    final datePart = s.split(' ').first;
    final sep = datePart.contains('/') ? '/' : (datePart.contains('-') ? '-' : '');
    if (sep.isNotEmpty) {
      final parts = datePart.split(sep);
      if (parts.length == 3) {
        final d = int.tryParse(parts[0]);
        final m = int.tryParse(parts[1]);
        final y = int.tryParse(parts[2]);
        if (d != null && m != null && y != null) {
          final fullYear = y < 100 ? 2000 + y : y;
          return DateTime(fullYear, m, d);
        }
      }
    }
    return null;
  }

  static String normalizePhone(String raw) {
    String clean = raw.replaceAll(RegExp(r'[^0-9+]'), '');
    if (clean.startsWith('62')) {
      clean = '0${clean.substring(2)}';
    } else if (clean.startsWith('+62')) {
      clean = '0${clean.substring(3)}';
    }
    return clean;
  }

  static bool isDepositValid(int nominal, String keterangan) {
    if (nominal <= 0) return false;
    final ket = keterangan.toLowerCase();
    const invalidKeywords = [
      'tarik',
      'ditarik',
      'batal',
      'cancel',
      'koreksi',
      'refund',
      'reversal',
    ];
    for (final kw in invalidKeywords) {
      if (ket.contains(kw)) return false;
    }
    return true;
  }

  String _cellStr(List<Data?> row, int idx) {
    if (idx < 0 || idx >= row.length || row[idx]?.value == null) return '';
    return row[idx]!.value.toString().trim();
  }

  // ==========================================================================
  // 1. IMPOR EXCEL MASTER RS
  // ==========================================================================
  Future<String> importMasterRsExcel(String filePath, {String? sheetName}) async {
    final bytes = File(filePath).readAsBytesSync();
    final excel = Excel.decodeBytes(bytes);
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      return 'Sheet kosong atau tidak terbaca.';
    }

    // Deteksi kolom header secara fleksibel
    final headers = table.rows.first
        .map((c) => (c?.value?.toString() ?? '').toLowerCase().trim())
        .toList();

    int idxStatus = headers.indexWhere((h) => h.contains('status'));
    int idxUpline = headers.indexWhere((h) => h.contains('upline'));
    int idxKode = headers.indexWhere((h) => h == 'kode' || h == 'kode rs' || h == 'id');
    int idxNama = headers.indexWhere((h) => h == 'nama' || h == 'nama rs');
    int idxLimit = headers.indexWhere((h) => h.contains('limit'));
    int idxSaldo = headers.indexWhere((h) => h == 'saldo');
    int idxPemilik = headers.indexWhere((h) => h.contains('pemilik'));
    int idxKet = headers.indexWhere((h) => h.contains('keterangan'));
    int idxAktivitas = headers.indexWhere((h) => h.contains('aktivitas') || h.contains('tgl'));

    // Fallback urutan kolom standar jika header tidak persis
    if (idxKode == -1) {
      if (idxStatus == 0) {
        idxUpline = 1;
        idxKode = 2;
        idxNama = 3;
        idxLimit = 4;
        idxSaldo = 5;
        idxPemilik = 6;
        idxKet = 7;
        idxAktivitas = 8;
      } else {
        idxUpline = 0;
        idxKode = 1;
        idxNama = 2;
        idxLimit = 3;
        idxSaldo = 4;
        idxPemilik = 5;
        idxKet = 6;
        idxAktivitas = 7;
      }
    }

    final db = await instance.database;
    int importedCount = 0;

    await db.transaction((txn) async {
      await txn.delete('resellers');
      for (int i = 1; i < table.rows.length; i++) {
        final row = table.rows[i];
        final kode = _cellStr(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawStatus = idxStatus >= 0 ? _cellStr(row, idxStatus).toUpperCase() : 'AKTIF';
        final statusClean = rawStatus.isEmpty ? 'AKTIF' : rawStatus;

        await txn.insert(
          'resellers',
          {
            'kode': kode,
            'status': statusClean,
            'kode_upline': _cellStr(row, idxUpline).toUpperCase(),
            'nama': _cellStr(row, idxNama),
            'limit_saldo': parseOtomaxNumber(idxLimit >= 0 && idxLimit < row.length ? row[idxLimit]?.value : 0),
            'saldo': parseOtomaxNumber(idxSaldo >= 0 && idxSaldo < row.length ? row[idxSaldo]?.value : 0),
            'nama_pemilik': _cellStr(row, idxPemilik),
            'keterangan': _cellStr(row, idxKet),
            'tgl_aktivitas': _cellStr(row, idxAktivitas),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedCount++;
      }
    });

    return 'Berhasil mengimpor $importedCount data Master RS dari sheet "$targetSheet".';
  }

  // ==========================================================================
  // 2. IMPOR EXCEL HISTORI DEPOSIT
  // ==========================================================================
  Future<String> importDepositExcel(String filePath, {String? sheetName}) async {
    final bytes = File(filePath).readAsBytesSync();
    final excel = Excel.decodeBytes(bytes);
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      return 'Sheet histori deposit kosong.';
    }

    final headers = table.rows.first
        .map((c) => (c?.value?.toString() ?? '').toLowerCase().trim())
        .toList();

    int idxKode = headers.indexWhere((h) => h.contains('kode') || h.contains('reseller') || h == 'id');
    int idxTgl = headers.indexWhere((h) => h.contains('tgl') || h.contains('tanggal') || h.contains('waktu'));
    int idxNominal = headers.indexWhere((h) => h.contains('jumlah') || h.contains('nominal') || h.contains('kredit') || h.contains('deposit'));
    int idxKet = headers.indexWhere((h) => h.contains('ket') || h.contains('catatan') || h.contains('berita'));

    if (idxKode == -1) idxKode = 1;
    if (idxTgl == -1) idxTgl = 0;
    if (idxNominal == -1) idxNominal = 2;
    if (idxKet == -1) idxKet = 3;

    final db = await instance.database;
    int totalRows = 0;
    int validRows = 0;

    await db.transaction((txn) async {
      await txn.delete('deposit_history');
      for (int i = 1; i < table.rows.length; i++) {
        final row = table.rows[i];
        final kode = _cellStr(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawDateVal = idxTgl < row.length ? row[idxTgl]?.value : null;
        final rawDateStr = rawDateVal?.toString().trim() ?? '';
        final parsedDt = parseOtomaxDate(rawDateVal);
        final isoStr = parsedDt != null ? parsedDt.toIso8601String() : '';

        final nominal = parseOtomaxNumber(idxNominal < row.length ? row[idxNominal]?.value : 0);
        final ket = _cellStr(row, idxKet);
        final valid = isDepositValid(nominal, ket);

        await txn.insert('deposit_history', {
          'kode_rs': kode,
          'tanggal_raw': rawDateStr,
          'tanggal_iso': isoStr,
          'nominal': nominal,
          'keterangan': ket,
          'is_valid': valid ? 1 : 0,
        });

        totalRows++;
        if (valid) validRows++;
      }
    });

    return 'Berhasil mengimpor $totalRows mutasi deposit ($validRows deposit valid, ${totalRows - validRows} ditarik/batal).';
  }

  // ==========================================================================
  // 3. IMPOR EXCEL DATA PENGIRIM / NO. TELP RS (MULTI-NOMOR PER RS)
  // ==========================================================================
  Future<String> importPhonesExcel(String filePath, {String? sheetName}) async {
    final bytes = File(filePath).readAsBytesSync();
    final excel = Excel.decodeBytes(bytes);
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      return 'Sheet data pengirim / nomor telp kosong.';
    }

    final headers = table.rows.first
        .map((c) => (c?.value?.toString() ?? '').toLowerCase().trim())
        .toList();

    int idxKode = headers.indexWhere((h) => h.contains('kode') || h.contains('reseller') || h == 'id');
    int idxPhone = headers.indexWhere((h) => h.contains('pengirim') || h.contains('telp') || h.contains('hp') || h.contains('nomor') || h.contains('tujuan'));
    int idxLabel = headers.indexWhere((h) => h.contains('tipe') || h.contains('jenis') || h.contains('keterangan') || h.contains('nama'));

    if (idxKode == -1) idxKode = 0;
    if (idxPhone == -1) idxPhone = 1;

    final db = await instance.database;
    int count = 0;

    await db.transaction((txn) async {
      await txn.delete('reseller_phones');
      for (int i = 1; i < table.rows.length; i++) {
        final row = table.rows[i];
        final kode = _cellStr(row, idxKode).toUpperCase();
        final rawPhone = _cellStr(row, idxPhone);
        final phone = normalizePhone(rawPhone);
        if (kode.isEmpty || phone.length < 8) continue;

        final label = idxLabel >= 0 ? _cellStr(row, idxLabel) : 'Pengirim';
        await txn.insert(
          'reseller_phones',
          {
            'kode_rs': kode,
            'phone_number': phone,
            'label': label.isEmpty ? 'Pengirim' : label,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
        count++;
      }
    });

    return 'Berhasil mengimpor $count nomor pengirim/telepon RS.';
  }

  // ==========================================================================
  // QUERY DATA GABUNGAN UNTUK PENCARIAN & JATUH TEMPO 1 MINGGU
  // ==========================================================================
  Future<List<ResellerSummary>> getAllResellerSummaries() async {
    final db = await instance.database;
    final rsRows = await db.query('resellers', orderBy: 'saldo ASC');
    final depRows = await db.query(
      'deposit_history',
      where: 'is_valid = 1',
      orderBy: 'tanggal_iso DESC',
    );
    final phoneRows = await db.query('reseller_phones');

    // Kelompokkan deposit valid terbaru per kode_rs
    final Map<String, Map<String, dynamic>> latestValidDeposit = {};
    for (final d in depRows) {
      final k = d['kode_rs'].toString();
      if (!latestValidDeposit.containsKey(k)) {
        latestValidDeposit[k] = d;
      }
    }

    // Kelompokkan multi-nomor HP per kode_rs
    final Map<String, List<String>> phoneMap = {};
    for (final p in phoneRows) {
      final k = p['kode_rs'].toString();
      phoneMap.putIfAbsent(k, () => []).add(p['phone_number'].toString());
    }

    final now = DateTime.now();
    final todayOnly = DateTime(now.year, now.month, now.day);

    return rsRows.map((r) {
      final kode = r['kode'].toString();
      final dep = latestValidDeposit[kode];
      String? lastDepRaw;
      int? diffDays;

      if (dep != null) {
        lastDepRaw = dep['tanggal_raw'].toString();
        final iso = dep['tanggal_iso'].toString();
        final dt = DateTime.tryParse(iso);
        if (dt != null) {
          final depDayOnly = DateTime(dt.year, dt.month, dt.day);
          diffDays = todayOnly.difference(depDayOnly).inDays;
        }
      }

      return ResellerSummary(
        kode: kode,
        status: r['status'].toString(),
        kodeUpline: r['kode_upline'].toString(),
        nama: r['nama'].toString(),
        limitSaldo: (r['limit_saldo'] as int?) ?? 0,
        saldo: (r['saldo'] as int?) ?? 0,
        namaPemilik: r['nama_pemilik'].toString(),
        keterangan: r['keterangan'].toString(),
        tglAktivitas: r['tgl_aktivitas'].toString(),
        lastValidDepositDate: lastDepRaw,
        daysSinceLastDeposit: diffDays,
        phones: phoneMap[kode] ?? [],
      );
    }).toList();
  }

  Future<List<DepositRecord>> getDepositHistoryForRs(String kodeRs) async {
    final db = await instance.database;
    final maps = await db.query(
      'deposit_history',
      where: 'kode_rs = ?',
      whereArgs: [kodeRs.toUpperCase()],
      orderBy: 'tanggal_iso DESC, id DESC',
    );
    return maps
        .map((m) => DepositRecord(
              id: m['id'] as int?,
              kodeRs: m['kode_rs'].toString(),
              tanggalRaw: m['tanggal_raw'].toString(),
              tanggalIso: m['tanggal_iso'].toString(),
              nominal: (m['nominal'] as int?) ?? 0,
              keterangan: m['keterangan'].toString(),
              isValid: (m['is_valid'] as int?) == 1,
            ))
        .toList();
  }
}
