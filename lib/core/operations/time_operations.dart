import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

/// YouTube-style relative dates ("2 hours ago", "há 9 dias", "5 месяцев
/// назад") for upload and comment timestamps.
///
/// Extractors deliver timestamps in a mix of shapes:
///  * ISO 8601 with or without offset ("2026-12-10T02:08Z",
///    "2026-12-10 02:08", "2026-12-10")
///  * epoch seconds or milliseconds ("1733818080")
///  * YouTube's own English relative text ("9 days ago",
///    "Streamed 1 year ago", "2 days ago (edited)")
///
/// [formatRelativeDate] normalizes every shape into the app language the way
/// YouTube renders it. Text that already looks relative (a localized
/// extractor string or a live marker) is kept as-is; unparseable
/// placeholders such as Piped's "0" and empty strings collapse to ''.
///
/// The strings live here instead of the ARB files so the feature works
/// without regenerating the intl code.
String formatRelativeDate(BuildContext context, String? rawDate) {
  return formatRelativeDateIn(
    rawDate,
    languageCode: Localizations.localeOf(context).languageCode,
  );
}

/// Same as [formatRelativeDate] without a [BuildContext].
String formatRelativeDateIn(String? rawDate, {required String languageCode}) {
  final raw = rawDate?.trim() ?? '';
  if (raw.isEmpty) return '';

  final date = _tryParseDate(raw);
  if (date == null) {
    // YouTube's own English relative text from the extractors: re-localize.
    if (_justNowText.hasMatch(raw)) return _justNow(languageCode);

    final relative = _relativeText.firstMatch(raw);
    if (relative != null) {
      final unit = _englishUnits[relative.group(2)!.toLowerCase()]!;
      final count = int.tryParse(relative.group(1)!) ?? 1;
      final suffix = raw.substring(relative.end).trim();
      return _render(languageCode, unit, count, suffix: suffix);
    }

    // Piped uses "0" as the uploadDate placeholder; hide bare numbers.
    if (_bareNumber.hasMatch(raw)) return '';
    // Localized relative text or live markers ("Streaming", "Ao vivo"...)
    // pass through untouched — strip verbose live-start prefixes so the
    // compact watch metadata row doesn't truncate.
    return raw.replaceFirst(_verboseRelativePrefix, '').trim();
  }

  final now = DateTime.now();
  var delta = now.difference(date);
  if (delta.isNegative) delta = Duration.zero; // tolerate clock skew

  final seconds = delta.inSeconds;
  if (seconds < 1) return _justNow(languageCode);
  if (seconds < 60) return _render(languageCode, 0, seconds);

  final minutes = delta.inMinutes;
  if (minutes < 60) return _render(languageCode, 1, minutes);

  final hours = delta.inHours;
  if (hours < 24) return _render(languageCode, 2, hours);

  final days = delta.inDays;
  // YouTube shows days up to 13 ("7 days ago", never "1 week ago") and
  // switches to weeks from 14 ("2 weeks ago" ... "4 weeks ago").
  if (days < 14) return _render(languageCode, 3, days);
  if (days < 30) return _render(languageCode, 4, days ~/ 7);

  // 30-day months and 365-day years, like YouTube; the cap keeps
  // "12 months ago" from showing up instead of "1 year ago".
  if (days < 365) {
    var months = days ~/ 30;
    if (months < 1) months = 1;
    if (months > 11) months = 11;
    return _render(languageCode, 5, months);
  }
  return _render(languageCode, 6, days ~/ 365);
}

String _justNow(String languageCode) =>
    (_locales[languageCode] ?? _en).justNow;

String _render(
  String languageCode,
  int unit,
  int count, {
  String suffix = '',
}) {
  final texts = _locales[languageCode] ?? _en;
  final forms = texts.units[unit];
  final n = '$count';
  final text = Intl.plural(
    count,
    locale: languageCode,
    one: forms.one?.replaceAll('{n}', n),
    two: forms.two?.replaceAll('{n}', n),
    few: forms.few?.replaceAll('{n}', n),
    many: forms.many?.replaceAll('{n}', n),
    other: forms.other.replaceAll('{n}', n),
  );

  var tail = suffix;
  if (tail.toLowerCase().contains('edited')) tail = texts.edited;
  return tail.isEmpty ? text : '$text $tail';
}

DateTime? _tryParseDate(String raw) {
  // Epoch seconds ("1733818080") or milliseconds ("1733818080000").
  if (_bareNumber.hasMatch(raw)) {
    final value = int.tryParse(raw);
    if (value == null) return null;
    // Anything shorter than 10 digits is a placeholder like Piped's "0".
    if (raw.length < 10) return null;
    final milliseconds = raw.length >= 14
        ? value ~/ 1000
        : raw.length >= 13
            ? value
            : value * 1000;
    try {
      return DateTime.fromMillisecondsSinceEpoch(milliseconds);
    } catch (_) {
      return null;
    }
  }

  final parsed = DateTime.tryParse(raw);
  if (parsed != null) return parsed;
  // Retry without an "AM"/"PM" suffix some extractors append.
  final cleaned = raw.replaceFirst(
    RegExp(r'[ ]?(am|pm|a\.m\.|p\.m\.)$', caseSensitive: false),
    '',
  );
  if (cleaned != raw) {
    final retry = DateTime.tryParse(cleaned);
    if (retry != null) return retry;
  }
  return _tryParseLocalizedDate(raw);
}

DateTime? _tryParseLocalizedDate(String raw) {
  final stripped = raw
      .trim()
      .replaceFirst(_datePrefix, '')
      .trim();

  // "27 de out. de 2026", "27 Oct 2026", "27 oct. 2026"
  final dmy = _dmyDate.firstMatch(stripped);
  if (dmy != null) {
    final day = int.tryParse(dmy.group(1)!);
    final month = _monthNumbers[dmy.group(2)!.toLowerCase()];
    final year = int.tryParse(dmy.group(3)!);
    if (day != null && month != null && year != null) {
      return _validDate(year, month, day);
    }
  }

  // "Oct 27, 2026", "October 27, 2026"
  final mdy = _mdyDate.firstMatch(stripped);
  if (mdy != null) {
    final month = _monthNumbers[mdy.group(1)!.toLowerCase()];
    final day = int.tryParse(mdy.group(2)!);
    final year = int.tryParse(mdy.group(3)!);
    if (day != null && month != null && year != null) {
      return _validDate(year, month, day);
    }
  }

  return null;
}

DateTime? _validDate(int year, int month, int day) {
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final date = DateTime(year, month, day);
  if (date.year != year || date.month != month || date.day != day) return null;
  return date;
}

final RegExp _datePrefix = RegExp(
  r'^(?:'
  r'transmiss[ãa]o ao vivo iniciada em|transmiss[ãa]o iniciada em|'
  r'transmitido ao vivo em|transmitido em|estreou em|publicado em|ao vivo desde|'
  r'iniciada em|iniciado em|'
  r'streamed live on|streamed live|streamed on|streamed|premiered on|premiered|'
  r'published on|started streaming on|started streaming|live since|'
  r'transmisi[óo]n en vivo iniciada el|transmisi[óo]n iniciada el|'
  r'transmitido en vivo el|emitido en directo el|estrenado el|publicado el|en vivo desde|'
  r'diffusion commenc[ée]e le|diffus[ée] en direct le|diffus[ée] le|publi[ée] le'
  r')\s+',
  caseSensitive: false,
);

final RegExp _verboseRelativePrefix = RegExp(
  r'^(?:'
  r'transmiss[ãa]o ao vivo iniciada|transmiss[ãa]o iniciada|'
  r'transmitido ao vivo|transmitido|'
  r'started streaming|streamed live|streamed|'
  r'transmisi[óo]n iniciada|transmitido en vivo|emitido en directo|'
  r'diffusion commenc[ée]e|diffus[ée] en direct'
  r')\s+',
  caseSensitive: false,
);

final RegExp _dmyDate = RegExp(
  r'^(\d{1,2})\s+(?:de\s+)?([a-zà-ü]+)\.?\s+(?:de\s+)?(\d{4})$',
  caseSensitive: false,
);

final RegExp _mdyDate = RegExp(
  r'^([a-zà-ü]+)\.?\s+(\d{1,2}),?\s+(\d{4})$',
  caseSensitive: false,
);

const Map<String, int> _monthNumbers = {
  // English
  'jan': 1, 'january': 1,
  'feb': 2, 'february': 2,
  'mar': 3, 'march': 3,
  'apr': 4, 'april': 4,
  'may': 5,
  'jun': 6, 'june': 6,
  'jul': 7, 'july': 7,
  'aug': 8, 'august': 8,
  'sep': 9, 'sept': 9, 'september': 9,
  'oct': 10, 'october': 10,
  'nov': 11, 'november': 11,
  'dec': 12, 'december': 12,
  // Portuguese
  'jan.': 1, 'janeiro': 1,
  'fev': 2, 'fev.': 2, 'fevereiro': 2,
  'mar.': 3, 'março': 3, 'marco': 3,
  'abr': 4, 'abr.': 4, 'abril': 4,
  'mai': 5, 'mai.': 5, 'maio': 5,
  'jun.': 6, 'junho': 6,
  'jul.': 7, 'julho': 7,
  'ago': 8, 'ago.': 8, 'agosto': 8,
  'set': 9, 'set.': 9, 'setembro': 9,
  'out': 10, 'out.': 10, 'outubro': 10,
  'nov.': 11, 'novembro': 11,
  'dez': 12, 'dez.': 12, 'dezembro': 12,
  // Spanish
  'ene': 1, 'enero': 1,
  'febrero': 2,
  'marzo': 3,
  'mayo': 5,
  'junio': 6,
  'julio': 7,
  'septiembre': 9, 'setiembre': 9,
  'octubre': 10,
  'noviembre': 11,
  'dic': 12, 'diciembre': 12,
  // French
  'janv': 1, 'janvier': 1,
  'févr': 2, 'fevr': 2, 'février': 2, 'fevrier': 2,
  'mars': 3,
  'avr': 4, 'avril': 4,
  'juin': 6,
  'juil': 7, 'juillet': 7,
  'août': 8, 'aout': 8,
  'septembre': 9,
  'octobre': 10,
  'novembre': 11,
  'déc': 12, 'décembre': 12, 'decembre': 12,
};

final RegExp _bareNumber = RegExp(r'^\d+$');
final RegExp _justNowText = RegExp(r'^just\s*now$', caseSensitive: false);
final RegExp _relativeText = RegExp(
  r'^(?:streamed\s+)?(\d+)\s+(second|minute|hour|day|week|month|year)s?\s+ago\b',
  caseSensitive: false,
);

const Map<String, int> _englishUnits = {
  'second': 0,
  'minute': 1,
  'hour': 2,
  'day': 3,
  'week': 4,
  'month': 5,
  'year': 6,
};

/// Plural forms for one unit; `{n}` is the count placeholder. The optional
/// categories follow CLDR and fall back to [other] when the locale doesn't
/// select them.
class _UnitForms {
  const _UnitForms({
    this.one,
    this.two,
    this.few,
    this.many,
    required this.other,
  });

  final String? one;
  final String? two;
  final String? few;
  final String? many;
  final String other;
}

class _LocaleForms {
  const _LocaleForms(this.justNow, this.edited, this.units);

  final String justNow;
  final String edited;

  /// second, minute, hour, day, week, month, year — in that order.
  final List<_UnitForms> units;
}

const _en = _LocaleForms('Just now', '(edited)', [
  _UnitForms(one: '{n} second ago', other: '{n} seconds ago'),
  _UnitForms(one: '{n} minute ago', other: '{n} minutes ago'),
  _UnitForms(one: '{n} hour ago', other: '{n} hours ago'),
  _UnitForms(one: '{n} day ago', other: '{n} days ago'),
  _UnitForms(one: '{n} week ago', other: '{n} weeks ago'),
  _UnitForms(one: '{n} month ago', other: '{n} months ago'),
  _UnitForms(one: '{n} year ago', other: '{n} years ago'),
]);

const _pt = _LocaleForms('Agora', '(editado)', [
  _UnitForms(one: 'há {n} segundo', other: 'há {n} segundos'),
  _UnitForms(one: 'há {n} minuto', other: 'há {n} minutos'),
  _UnitForms(one: 'há {n} hora', other: 'há {n} horas'),
  _UnitForms(one: 'há {n} dia', other: 'há {n} dias'),
  _UnitForms(one: 'há {n} semana', other: 'há {n} semanas'),
  _UnitForms(one: 'há {n} mês', other: 'há {n} meses'),
  _UnitForms(one: 'há {n} ano', other: 'há {n} anos'),
]);

const _fr = _LocaleForms("À l'instant", '(modifié)', [
  _UnitForms(one: 'il y a {n} seconde', other: 'il y a {n} secondes'),
  _UnitForms(one: 'il y a {n} minute', other: 'il y a {n} minutes'),
  _UnitForms(one: 'il y a {n} heure', other: 'il y a {n} heures'),
  _UnitForms(one: 'il y a {n} jour', other: 'il y a {n} jours'),
  _UnitForms(one: 'il y a {n} semaine', other: 'il y a {n} semaines'),
  _UnitForms(one: 'il y a {n} mois', other: 'il y a {n} mois'),
  _UnitForms(one: 'il y a {n} an', other: 'il y a {n} ans'),
]);

const _ru = _LocaleForms('Только что', '(изменено)', [
  _UnitForms(
    one: '{n} секунду назад',
    few: '{n} секунды назад',
    many: '{n} секунд назад',
    other: '{n} секунд назад',
  ),
  _UnitForms(
    one: '{n} минуту назад',
    few: '{n} минуты назад',
    many: '{n} минут назад',
    other: '{n} минут назад',
  ),
  _UnitForms(
    one: '{n} час назад',
    few: '{n} часа назад',
    many: '{n} часов назад',
    other: '{n} часов назад',
  ),
  _UnitForms(
    one: '{n} день назад',
    few: '{n} дня назад',
    many: '{n} дней назад',
    other: '{n} дней назад',
  ),
  _UnitForms(
    one: '{n} неделю назад',
    few: '{n} недели назад',
    many: '{n} недель назад',
    other: '{n} недель назад',
  ),
  _UnitForms(
    one: '{n} месяц назад',
    few: '{n} месяца назад',
    many: '{n} месяцев назад',
    other: '{n} месяцев назад',
  ),
  _UnitForms(
    one: '{n} год назад',
    few: '{n} года назад',
    many: '{n} лет назад',
    other: '{n} лет назад',
  ),
]);

const _uk = _LocaleForms('Щойно', '(змінено)', [
  _UnitForms(
    one: '{n} секунду тому',
    few: '{n} секунди тому',
    many: '{n} секунд тому',
    other: '{n} секунд тому',
  ),
  _UnitForms(
    one: '{n} хвилину тому',
    few: '{n} хвилини тому',
    many: '{n} хвилин тому',
    other: '{n} хвилин тому',
  ),
  _UnitForms(
    one: '{n} годину тому',
    few: '{n} години тому',
    many: '{n} годин тому',
    other: '{n} годин тому',
  ),
  _UnitForms(
    one: '{n} день тому',
    few: '{n} дні тому',
    many: '{n} днів тому',
    other: '{n} днів тому',
  ),
  _UnitForms(
    one: '{n} тиждень тому',
    few: '{n} тижні тому',
    many: '{n} тижнів тому',
    other: '{n} тижнів тому',
  ),
  _UnitForms(
    one: '{n} місяць тому',
    few: '{n} місяці тому',
    many: '{n} місяців тому',
    other: '{n} місяців тому',
  ),
  _UnitForms(
    one: '{n} рік тому',
    few: '{n} роки тому',
    many: '{n} років тому',
    other: '{n} років тому',
  ),
]);

const _pl = _LocaleForms('Teraz', '(edytowany)', [
  _UnitForms(
    one: '{n} sekundę temu',
    few: '{n} sekundy temu',
    many: '{n} sekund temu',
    other: '{n} sekund temu',
  ),
  _UnitForms(
    one: '{n} minutę temu',
    few: '{n} minuty temu',
    many: '{n} minut temu',
    other: '{n} minut temu',
  ),
  _UnitForms(
    one: '{n} godzinę temu',
    few: '{n} godziny temu',
    many: '{n} godzin temu',
    other: '{n} godzin temu',
  ),
  _UnitForms(
    one: '{n} dzień temu',
    few: '{n} dni temu',
    many: '{n} dni temu',
    other: '{n} dni temu',
  ),
  _UnitForms(
    one: '{n} tydzień temu',
    few: '{n} tygodnie temu',
    many: '{n} tygodni temu',
    other: '{n} tygodni temu',
  ),
  _UnitForms(
    one: '{n} miesiąc temu',
    few: '{n} miesiące temu',
    many: '{n} miesięcy temu',
    other: '{n} miesięcy temu',
  ),
  _UnitForms(
    one: '{n} rok temu',
    few: '{n} lata temu',
    many: '{n} lat temu',
    other: '{n} lat temu',
  ),
]);

const _ar = _LocaleForms('الآن', '(معدّل)', [
  _UnitForms(
    one: 'قبل ثانية',
    two: 'قبل ثانيتين',
    few: 'قبل {n} ثوانٍ',
    many: 'قبل {n} ثانية',
    other: 'قبل {n} ثانية',
  ),
  _UnitForms(
    one: 'قبل دقيقة',
    two: 'قبل دقيقتين',
    few: 'قبل {n} دقائق',
    many: 'قبل {n} دقيقة',
    other: 'قبل {n} دقيقة',
  ),
  _UnitForms(
    one: 'قبل ساعة',
    two: 'قبل ساعتين',
    few: 'قبل {n} ساعات',
    many: 'قبل {n} ساعة',
    other: 'قبل {n} ساعة',
  ),
  _UnitForms(
    one: 'قبل يوم',
    two: 'قبل يومين',
    few: 'قبل {n} أيام',
    many: 'قبل {n} يوم',
    other: 'قبل {n} يوم',
  ),
  _UnitForms(
    one: 'قبل أسبوع',
    two: 'قبل أسبوعين',
    few: 'قبل {n} أسابيع',
    many: 'قبل {n} أسبوع',
    other: 'قبل {n} أسبوع',
  ),
  _UnitForms(
    one: 'قبل شهر',
    two: 'قبل شهرين',
    few: 'قبل {n} أشهر',
    many: 'قبل {n} شهر',
    other: 'قبل {n} شهر',
  ),
  _UnitForms(
    one: 'قبل سنة',
    two: 'قبل سنتين',
    few: 'قبل {n} سنوات',
    many: 'قبل {n} سنة',
    other: 'قبل {n} سنة',
  ),
]);

const _ja = _LocaleForms('たった今', '(編集済み)', [
  _UnitForms(one: '{n}秒前', other: '{n}秒前'),
  _UnitForms(one: '{n}分前', other: '{n}分前'),
  _UnitForms(one: '{n}時間前', other: '{n}時間前'),
  _UnitForms(one: '{n}日前', other: '{n}日前'),
  _UnitForms(one: '{n}週間前', other: '{n}週間前'),
  _UnitForms(one: '{n}ヶ月前', other: '{n}ヶ月前'),
  _UnitForms(one: '{n}年前', other: '{n}年前'),
]);

const _ko = _LocaleForms('방금 전', '(편집됨)', [
  _UnitForms(one: '{n}초 전', other: '{n}초 전'),
  _UnitForms(one: '{n}분 전', other: '{n}분 전'),
  _UnitForms(one: '{n}시간 전', other: '{n}시간 전'),
  _UnitForms(one: '{n}일 전', other: '{n}일 전'),
  _UnitForms(one: '{n}주 전', other: '{n}주 전'),
  _UnitForms(one: '{n}개월 전', other: '{n}개월 전'),
  _UnitForms(one: '{n}년 전', other: '{n}년 전'),
]);

const _zh = _LocaleForms('刚刚', '(已编辑)', [
  _UnitForms(one: '{n}秒前', other: '{n}秒前'),
  _UnitForms(one: '{n}分钟前', other: '{n}分钟前'),
  _UnitForms(one: '{n}小时前', other: '{n}小时前'),
  _UnitForms(one: '{n}天前', other: '{n}天前'),
  _UnitForms(one: '{n}周前', other: '{n}周前'),
  _UnitForms(one: '{n}个月前', other: '{n}个月前'),
  _UnitForms(one: '{n}年前', other: '{n}年前'),
]);

const _ml = _LocaleForms('ഇപ്പോൾ', '(എഡിറ്റ് ചെയ്തു)', [
  _UnitForms(one: '{n} സെക്കൻഡ് മുമ്പ്', other: '{n} സെക്കൻഡ് മുമ്പ്'),
  _UnitForms(one: '{n} മിനിറ്റ് മുമ്പ്', other: '{n} മിനിറ്റ് മുമ്പ്'),
  _UnitForms(one: '{n} മണിക്കൂർ മുമ്പ്', other: '{n} മണിക്കൂർ മുമ്പ്'),
  _UnitForms(one: '{n} ദിവസം മുമ്പ്', other: '{n} ദിവസം മുമ്പ്'),
  _UnitForms(one: '{n} ആഴ്ച മുമ്പ്', other: '{n} ആഴ്ച മുമ്പ്'),
  _UnitForms(one: '{n} മാസം മുമ്പ്', other: '{n} മാസം മുമ്പ്'),
  _UnitForms(one: '{n} വർഷം മുമ്പ്', other: '{n} വർഷം മുമ്പ്'),
]);

const _tr = _LocaleForms('şimdi', '(düzenlendi)', [
  _UnitForms(one: '{n} saniye önce', other: '{n} saniye önce'),
  _UnitForms(one: '{n} dakika önce', other: '{n} dakika önce'),
  _UnitForms(one: '{n} saat önce', other: '{n} saat önce'),
  _UnitForms(one: '{n} gün önce', other: '{n} gün önce'),
  _UnitForms(one: '{n} hafta önce', other: '{n} hafta önce'),
  _UnitForms(one: '{n} ay önce', other: '{n} ay önce'),
  _UnitForms(one: '{n} yıl önce', other: '{n} yıl önce'),
]);

const Map<String, _LocaleForms> _locales = {
  'ar': _ar,
  'en': _en,
  'fr': _fr,
  'ja': _ja,
  'ko': _ko,
  'ml': _ml,
  'pl': _pl,
  'pt': _pt,
  'ru': _ru,
  'tr': _tr,
  'uk': _uk,
  'zh': _zh,
};
