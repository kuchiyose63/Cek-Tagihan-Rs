import 'dart:typed_data';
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

class DatabaseStats {
  final int masterCount;
  final int depositCount;
  final int phoneCount;

  DatabaseStats({
    required this.masterCount,
    required this.depositCount,
    required this.phoneCount,
  });
}

class BillingDbHelper {
  static final BillingDbHelper instance = BillingDbHelper._init();
  static Database? _database;

  BillingDbHelper._init();

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'otomax_billing_v2.db');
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
  // EKSTRAKTOR SEL EXCEL v4 (AMAN UNTUK SEMUA TIPE CELLVALUE)
  // ==========================================================================
  static String _extractTextSpan(dynamic span) {
    if (span == null) return '';
    try {
      final text = span.text?.toString() ?? '';
      final children = span.children as List?;
      if (children == null || children.isEmpty) return text;
      return text + children.map(_extractTextSpan).join();
    } catch (_) {
      return span.toString();
    }
  }

  static String cellToString(Data? cell) {
    final val = cell?.value;
    if (val == null) return '';
    switch (val) {
      case TextCellValue():
        return _extractTextSpan(val.value).trim();
      case IntCellValue():
        return val.value.toString();
      case DoubleCellValue():
        if (val.value == val.value.roundToDouble()) {
          return val.value.round().toString();
        }
        return val.value.toString();
      case BoolCellValue():
        return val.value.toString();
      case DateCellValue():
        final d = val.day.toString().padLeft(2, '0');
        final m = val.month.toString().padLeft(2, '0');
        return '$d/$m/${val.year}';
      case DateTimeCellValue():
        final d = val.day.toString().padLeft(2, '0');
        final m = val.month.toString().padLeft(2, '0');
        final h = val.hour.toString().padLeft(2, '0');
        final min = val.minute.toString().padLeft(2, '0');
        return '$d/$m/${val.year} $h.$min';
      case TimeCellValue():
        final h = val.hour.toString().padLeft(2, '0');
        final min = val.minute.toString().padLeft(2, '0');
        return '$h:$min';
      case FormulaCellValue():
        return val.formula.trim();
    }
  }

  static int cellToInt(Data? cell) {
    final val = cell?.value;
    if (val == null) return 0;
    switch (val) {
      case IntCellValue():
        return val.value;
      case DoubleCellValue():
        return val.value.round();
      default:
        String str = cellToString(cell);
        if (str.isEmpty) return 0;
        str = str.replaceAll('.', '').replaceAll(',', '').replaceAll(' ', '');
        return int.tryParse(str) ?? 0;
    }
  }

  static DateTime? cellToDate(Data? cell) {
    final val = cell?.value;
    if (val == null) return null;
    if (val is DateCellValue) {
      return DateTime(val.year, val.month, val.day);
    }
    if (val is DateTimeCellValue) {
      return DateTime(val.year, val.month, val.day, val.hour, val.minute);
    }

    final s = cellToString(cell);
    if (s.isEmpty) return null;

    final isoTry = DateTime.tryParse(s);
    if (isoTry != null) return isoTry;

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

  String _rowStr(List<Data?> row, int idx) {
    if (idx < 0 || idx >= row.length) return '';
    return cellToString(row[idx]);
  }

  // ==========================================================================
  // 1. IMPOR EXCEL MASTER RS (DARI BYTES)
  // ==========================================================================
  Future<String> importMasterRsBytes(Uint8List bytes, {String? sheetName}) async {
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) {
      throw Exception('File Excel tidak memiliki sheet yang terbaca.');
    }
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      throw Exception('Sheet "$targetSheet" kosong atau hanya berisi header.');
    }

    final headers = table.rows.first
        .map((c) => cellToString(c).toLowerCase())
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
        final kode = _rowStr(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final rawStatus = idxStatus >= 0 ? _rowStr(row, idxStatus).toUpperCase() : 'AKTIF';
        final statusClean = rawStatus.isEmpty ? 'AKTIF' : rawStatus;

        await txn.insert(
          'resellers',
          {
            'kode': kode,
            'status': statusClean,
            'kode_upline': _rowStr(row, idxUpline).toUpperCase(),
            'nama': _rowStr(row, idxNama),
            'limit_saldo': (idxLimit >= 0 && idxLimit < row.length) ? cellToInt(row[idxLimit]) : 0,
            'saldo': (idxSaldo >= 0 && idxSaldo < row.length) ? cellToInt(row[idxSaldo]) : 0,
            'nama_pemilik': _rowStr(row, idxPemilik),
            'keterangan': _rowStr(row, idxKet),
            'tgl_aktivitas': _rowStr(row, idxAktivitas),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        importedCount++;
      }
    });

    if (importedCount == 0) {
      throw Exception('0 baris berhasil dibaca dari "$targetSheet". Pastikan kolom "Kode" tersedia.');
    }

    return 'Berhasil mengimpor $importedCount akun Master RS dari sheet "$targetSheet".';
  }

  // ==========================================================================
  // 2. IMPOR EXCEL HISTORI DEPOSIT (DARI BYTES)
  // ==========================================================================
  Future<String> importDepositBytes(Uint8List bytes, {String? sheetName}) async {
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) {
      throw Exception('File Excel tidak memiliki sheet.');
    }
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      throw Exception('Sheet "$targetSheet" kosong.');
    }

    final headers = table.rows.first
        .map((c) => cellToString(c).toLowerCase())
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
        final kode = _rowStr(row, idxKode).toUpperCase();
        if (kode.isEmpty) continue;

        final dateCell = idxTgl < row.length ? row[idxTgl] : null;
        final rawDateStr = cellToString(dateCell);
        final parsedDt = cellToDate(dateCell);
        final isoStr = parsedDt != null ? parsedDt.toIso8601String() : '';

        final nominal = idxNominal < row.length ? cellToInt(row[idxNominal]) : 0;
        final ket = _rowStr(row, idxKet);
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

    if (totalRows == 0) {
      throw Exception('0 mutasi deposit terbaca dari sheet "$targetSheet".');
    }

    return 'Berhasil mengimpor $totalRows mutasi deposit ($validRows deposit valid, ${totalRows - validRows} ditarik/batal).';
  }

  // ==========================================================================
  // 3. IMPOR EXCEL DATA PENGIRIM / NO. TELP RS (DARI BYTES)
  // ==========================================================================
  Future<String> importPhonesBytes(Uint8List bytes, {String? sheetName}) async {
    final excel = Excel.decodeBytes(bytes);
    if (excel.tables.isEmpty) {
      throw Exception('File Excel tidak memiliki sheet.');
    }
    final targetSheet = sheetName ?? excel.tables.keys.first;
    final table = excel.tables[targetSheet];
    if (table == null || table.rows.length < 2) {
      throw Exception('Sheet "$targetSheet" kosong.');
    }

    final headers = table.rows.first
        .map((c) => cellToString(c).toLowerCase())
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
        final kode = _rowStr(row, idxKode).toUpperCase();
        final rawPhone = _rowStr(row, idxPhone);
        final phone = normalizePhone(rawPhone);
        if (kode.isEmpty || phone.length < 8) continue;

        final label = idxLabel >= 0 ? _rowStr(row, idxLabel) : 'Pengirim';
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

    if (count == 0) {
      throw Exception('0 nomor telepon terbaca dari sheet "$targetSheet".');
    }

    return 'Berhasil mengimpor $count nomor pengirim/telepon RS.';
  }

  // ==========================================================================
  // STATISTIK & QUERY DATA GABUNGAN
  // ==========================================================================
  Future<DatabaseStats> getStats() async {
    final db = await instance.database;
    final mCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM resellers')) ??
        0;
    final dCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM deposit_history')) ??
        0;
    final pCount = Sqflite.firstIntValue(
            await db.rawQuery('SELECT COUNT(*) FROM reseller_phones')) ??
        0;
    return DatabaseStats(
      masterCount: mCount,
      depositCount: dCount,
      phoneCount: pCount,
    );
  }

  Future<List<ResellerSummary>> getAllResellerSummaries() async {
    final db = await instance.database;
    final rsRows = await db.query('resellers', orderBy: 'saldo ASC, nama ASC');
    final depRows = await db.query(
      'deposit_history',
      where: 'is_valid = 1',
      orderBy: 'tanggal_iso DESC',
    );
    final phoneRows = await db.query('reseller_phones');

    final Map<String, Map<String, dynamic>> latestValidDeposit = {};
    for (final d in depRows) {
      final k = d['kode_rs'].toString();
      if (!latestValidDeposit.containsKey(k)) {
        latestValidDeposit[k] = d;
      }
    }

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
