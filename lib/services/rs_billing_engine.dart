import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class FollowUpNote {
  final int? id;
  final String kodeRs;
  final String statusFollowup;
  final String janjiBayarDate;
  final String catatan;
  final String createdAt;

  FollowUpNote({
    this.id,
    required this.kodeRs,
    required this.statusFollowup,
    required this.janjiBayarDate,
    required this.catatan,
    required this.createdAt,
  });
}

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
  final FollowUpNote? latestNote;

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
    this.latestNote,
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
  final String namaRs;
  final String tanggalRaw;
  final String tanggalIso;
  final int nominal;
  final String keterangan;
  final bool isValid;

  DepositRecord({
    this.id,
    required this.kodeRs,
    this.namaRs = '',
    required this.tanggalRaw,
    required this.tanggalIso,
    required this.nominal,
    required this.keterangan,
    required this.isValid,
  });
}

class PhoneRecord {
  final int? id;
  final String kodeRs;
  final String namaRs;
  final String phoneNumber;
  final String label;

  PhoneRecord({
    this.id,
    required this.kodeRs,
    this.namaRs = '',
    required this.phoneNumber,
    required this.label,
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
    _database = await openDatabase(
      path,
      version: 2,
      onCreate: _createDB,
      onUpgrade: _onUpgradeDB,
    );
    return _database!;
  }

  Future<void> _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS resellers (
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
      CREATE TABLE IF NOT EXISTS deposit_history (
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
      CREATE TABLE IF NOT EXISTS reseller_phones (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        phone_number TEXT NOT NULL,
        label TEXT NOT NULL,
        UNIQUE(kode_rs, phone_number)
      )
    ''');

    await _createNotesTable(db);
  }

  Future<void> _onUpgradeDB(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await _createNotesTable(db);
    }
  }

  Future<void> _createNotesTable(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS reseller_notes (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        kode_rs TEXT NOT NULL,
        status_followup TEXT NOT NULL,
        janji_bayar_date TEXT NOT NULL,
        catatan TEXT NOT NULL,
        created_at TEXT NOT NULL
      )
    ''');
  }

  // ==========================================================================
  // UNIVERSAL PARSER SPREADSHEET (.XLSX DIRECT XML, .XLS HTML/TEKS, .CSV)
  // ==========================================================================
  static Map<String, List<List<String>>> parseSpreadsheetBytes(
    Uint8List bytes,
    String fileName,
  ) {
    if (bytes.isEmpty) {
      throw Exception('File kosong (0 byte).');
    }

    if (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4B &&
        bytes[2] == 0x03 &&
        bytes[3] == 0x04) {
      return _parseXlsxDirectXml(bytes, fileName);
    }

    if (bytes.length >= 4 &&
        bytes[0] == 0xD0 &&
        bytes[1] == 0xCF &&
        bytes[2] == 0x11 &&
        bytes[3] == 0xE0) {
      throw Exception(
        'File "$fileName" menggunakan format biner Excel 97-2003 (.xls lama).\n'
        'Buka file ini di WPS Office / Excel lalu pilih "Simpan Sebagai (Save As)" ke format .xlsx atau .csv.',
      );
    }

    String content = utf8.decode(bytes, allowMalformed: true);
    if (content.startsWith('\uFEFF')) {
      content = content.substring(1);
    }

    final lowerPreview = content.length > 2000
        ? content.substring(0, 2000).toLowerCase()
        : content.toLowerCase();

    if (lowerPreview.contains('<table') || lowerPreview.contains('<tr')) {
      final rows = _parseHtmlTableRows(content);
      if (rows.isEmpty) {
        throw Exception('Tabel HTML di dalam file "$fileName" kosong.');
      }
      return {'Sheet1': rows};
    }

    final rows = _parseDelimitedTextRows(content);
    if (rows.isEmpty) {
      throw Exception('Tidak ada baris data terbaca dari file "$fileName".');
    }
    return {'Sheet1': rows};
  }

  static String _decodeXmlEntities(String input) {
    var out = input
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAll('&nbsp;', ' ');
    out = out.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '', radix: 16);
      return code != null ? String.fromCharCode(code) : '';
    });
    out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1) ?? '');
      return code != null ? String.fromCharCode(code) : '';
    });
    return out;
  }

  static int _colRefToIndex(String cellRef) {
    final letters = cellRef.replaceAll(RegExp(r'[^
