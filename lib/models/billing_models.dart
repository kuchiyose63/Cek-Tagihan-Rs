const String kDefaultOneDriveUrl =
    'https://1drv.ms/x/c/1dad02d2a57f3e53/IQB7c0jDcuZcRrDN-KQv-fG_AVaq4_ye-K0N5imLnxwBXv0?e=PrrPJY';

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

String toWaPhone(String phone) {
  String waNum = phone.replaceAll(RegExp(r'[^0-9]'), '');
  if (waNum.startsWith('0')) {
    waNum = '62${waNum.substring(1)}';
  }
  return waNum;
}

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

class BelumTuntasItem {
  final String kode;
  final String nama;
  final String kodeUpline;
  final String namaPemilik;
  final String jadwal;
  final String keterangan;
  final String tglAktivitas;
  final int limitSaldo;
  final int saldo;
  final int tagihan;
  final bool isAktif;
  final bool isSuspend;
  final List<String> phones;
  final List<String> rawHeaders;
  final List<String> rawValues;
  final FollowUpNote? latestNote;
  final bool isInRekap;

  BelumTuntasItem({
    required this.kode,
    required this.nama,
    required this.kodeUpline,
    required this.namaPemilik,
    required this.jadwal,
    required this.keterangan,
    required this.tglAktivitas,
    required this.limitSaldo,
    required this.saldo,
    required this.tagihan,
    required this.isAktif,
    required this.isSuspend,
    this.phones = const [],
    this.rawHeaders = const [],
    this.rawValues = const [],
    this.latestNote,
    this.isInRekap = false,
  });

  String get statusAkunLabel => isAktif ? 'AKTIF' : 'NONAKTIF';

  Map<String, String> get allColumnsMap {
    final map = <String, String>{};
    for (int i = 0; i < rawHeaders.length; i++) {
      final key = rawHeaders[i].trim().isEmpty
          ? 'Kolom ${i + 1}'
          : rawHeaders[i].trim();
      final val = i < rawValues.length ? rawValues[i].trim() : '';
      map[key] = val;
    }
    return map;
  }
}

class ResellerMaster {
  final String kode;
  final String nama;
  final String kodeUpline;
  final String namaPemilik;
  final String jadwal;
  final String keterangan;
  final String tglAktivitas;
  final int limitSaldo;
  final int saldo;
  final int tagihan;
  final bool isAktif;
  final bool isSuspend;
  final List<String> phones;
  final String lastDepositDate;
  final int lastDepositAmount;
  final int daysSinceLastDeposit;
  final bool isOverdue7Days;
  final FollowUpNote? latestNote;
  final bool isInRekap;

  ResellerMaster({
    required this.kode,
    required this.nama,
    required this.kodeUpline,
    required this.namaPemilik,
    required this.jadwal,
    required this.keterangan,
    required this.tglAktivitas,
    required this.limitSaldo,
    required this.saldo,
    required this.tagihan,
    required this.isAktif,
    required this.isSuspend,
    this.phones = const [],
    this.lastDepositDate = '-',
    this.lastDepositAmount = 0,
    this.daysSinceLastDeposit = -1,
    this.isOverdue7Days = false,
    this.latestNote,
    this.isInRekap = false,
  });

  String get statusAkunLabel => isAktif ? 'AKTIF' : 'NONAKTIF';
}

class DepositMutation {
  final int? id;
  final String kodeRs;
  final String namaRs;
  final String tanggal;
  final int jumlah;
  final String keterangan;
  final bool isPenarikan;

  DepositMutation({
    this.id,
    required this.kodeRs,
    required this.namaRs,
    required this.tanggal,
    required this.jumlah,
    required this.keterangan,
    required this.isPenarikan,
  });
}

class SenderPhoneItem {
  final int? id;
  final String kodeRs;
  final String namaRs;
  final String tipe;
  final String nomor;
  final int tagihanRs;

  SenderPhoneItem({
    this.id,
    required this.kodeRs,
    required this.namaRs,
    required this.tipe,
    required this.nomor,
    this.tagihanRs = 0,
  });
}

class ParsedBelumTuntasTable {
  final String sourceSheet;
  final List<String> headers;
  final List<List<String>> rows;
  final Map<String, List<String>> extraPhoneMap;

  ParsedBelumTuntasTable({
    required this.sourceSheet,
    required this.headers,
    required this.rows,
    this.extraPhoneMap = const {},
  });
}

class RekapReportItem {
  final String kode;
  final String nama;
  final String kodeUpline;
  final String namaPemilik;
  final String jadwal;
  final String keterangan;
  final String tglAktivitas;
  final int tagihan;
  final int saldo;
  final bool isAktif;
  final bool isSuspend;
  final List<String> phones;
  final FollowUpNote? latestNote;
  final int daysSinceLastDeposit;
  final bool isOverdue7Days;

  RekapReportItem({
    required this.kode,
    required this.nama,
    required this.kodeUpline,
    required this.namaPemilik,
    required this.jadwal,
    required this.keterangan,
    required this.tglAktivitas,
    required this.tagihan,
    required this.saldo,
    required this.isAktif,
    required this.isSuspend,
    this.phones = const [],
    this.latestNote,
    this.daysSinceLastDeposit = -1,
    this.isOverdue7Days = false,
  });

  String get statusAkunLabel => isAktif ? 'AKTIF' : 'NONAKTIF';
}
