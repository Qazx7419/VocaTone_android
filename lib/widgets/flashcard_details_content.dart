import 'package:flutter/material.dart';

import '../services/dictionary_store.dart';

/// Единый раскрытый вид карточки: используется в упражнениях и при просмотре
/// слова непосредственно из списка словаря.
class FlashcardDetailsContent extends StatelessWidget {
  const FlashcardDetailsContent({
    super.key,
    required this.entry,
    this.loading = false,
    this.typedResult,
    this.typedCorrect,
  });

  final DictionaryEntry entry;
  final bool loading;
  final String? typedResult;
  final bool? typedCorrect;

  List<bool> _wrongCharacterMask(String expected, String actual) {
    final a = expected.runes.toList();
    final b = actual.runes.toList();
    final dp = List.generate(a.length + 1, (_) => List<int>.filled(b.length + 1, 0));
    for (var i = 0; i <= a.length; i++) dp[i][0] = i;
    for (var j = 0; j <= b.length; j++) dp[0][j] = j;
    for (var i = 1; i <= a.length; i++) {
      for (var j = 1; j <= b.length; j++) {
        final cost = a[i - 1] == b[j - 1] ? 0 : 1;
        dp[i][j] = [
          dp[i - 1][j] + 1,
          dp[i][j - 1] + 1,
          dp[i - 1][j - 1] + cost,
        ].reduce((x, y) => x < y ? x : y);
      }
    }
    final wrong = List<bool>.filled(b.length, false);
    var i = a.length;
    var j = b.length;
    while (i > 0 || j > 0) {
      if (i > 0 && j > 0 && a[i - 1] == b[j - 1] && dp[i][j] == dp[i - 1][j - 1]) {
        i--; j--;
      } else if (i > 0 && j > 0 && dp[i][j] == dp[i - 1][j - 1] + 1) {
        wrong[j - 1] = true;
        i--; j--;
      } else if (j > 0 && dp[i][j] == dp[i][j - 1] + 1) {
        wrong[j - 1] = true;
        j--;
      } else {
        // Пропущенная буква: подсвечиваем соседнюю позицию, чтобы ошибка была заметна.
        if (j > 0) wrong[j - 1] = true;
        i--;
      }
    }
    return wrong;
  }

  @override
  Widget build(BuildContext context) {
    final meanings = entry.meanings.isEmpty
        ? (entry.translation.isEmpty ? ['—'] : [entry.translation])
        : entry.meanings;
    final examples = entry.examples.take(2).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(entry.english,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        Text(
          entry.transcription.trim().isEmpty
              ? (loading ? 'Загружаем транскрипцию…' : 'Транскрипция пока недоступна')
              : entry.transcription,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 18, color: Colors.blueGrey),
        ),
        if (typedResult != null && typedCorrect != null) ...[
          const SizedBox(height: 6),
          Builder(builder: (context) {
            if (typedCorrect == true) {
              return Text(
                typedResult!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.green.shade700),
              );
            }
            final wrong = _wrongCharacterMask(entry.english.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' '), typedResult!.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' '));
            final normalized = typedResult!.trim().replaceAll(RegExp(r'\s+'), ' ');
            final normalizedRunes = normalized.runes.toList();
            return Text.rich(
              TextSpan(children: [
                for (var i = 0; i < normalizedRunes.length; i++)
                  TextSpan(
                    text: String.fromCharCode(normalizedRunes[i]),
                    style: TextStyle(color: i < wrong.length && wrong[i] ? Colors.red.shade700 : Colors.black87),
                  ),
              ]),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            );
          }),
        ],
        const SizedBox(height: 10),
        ...meanings.map((meaning) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(meaning,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w500)),
            )),
        if (entry.verbForms != null && entry.verbForms!.isNotEmpty) ...[
          const SizedBox(height: 18),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final item in const [
                ('V1', 'Infinitive'),
                ('V2', 'Past Simple'),
                ('V3', 'Past Participle'),
              ])
                Expanded(
                  child: Tooltip(
                    message: item.$2,
                    waitDuration: const Duration(milliseconds: 350),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        children: [
                          Text(item.$1,
                              style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.blueGrey,
                                  fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text(entry.verbForms![item.$1] ?? '—',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 18, fontWeight: FontWeight.w700)),
                          const SizedBox(height: 3),
                          Text(_verbTranslation(entry, item.$1),
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                  fontSize: 12, color: Colors.black54)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        const Text('Примеры употребления',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
        if (loading && examples.isEmpty)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (examples.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text('Примеры пока недоступны. Проверьте подключение к интернету.',
                style: TextStyle(color: Colors.black54, fontSize: 13)),
          )
        else
          for (var i = 0; i < examples.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            Text(examples[i].english,
                style: const TextStyle(fontSize: 15, fontStyle: FontStyle.italic)),
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                examples[i].translation.trim().isNotEmpty
                    ? examples[i].translation
                    : (loading
                        ? 'Загружаем перевод…'
                        : 'Перевод пока недоступен — проверим при следующем открытии.'),
                style: const TextStyle(fontSize: 14, color: Colors.black54),
              ),
            ),
          ],
      ],
    );
  }

  String _verbTranslation(DictionaryEntry entry, String form) {
    final word = (entry.verbForms?[form] ?? '').toLowerCase();
    const translations = <String, String>{
      'be': 'быть', 'was/were': 'был, была, были', 'been': 'бывший',
      'become': 'становиться', 'became': 'стал, стала',
      'begin': 'начинать', 'began': 'начал, начала', 'begun': 'начатый',
      'break': 'ломать', 'broke': 'сломал', 'broken': 'сломанный',
      'bring': 'приносить', 'brought': 'принёс, принесённый',
      'buy': 'покупать', 'bought': 'купил, купленный',
      'come': 'приходить', 'came': 'пришёл, пришла',
      'do': 'делать', 'did': 'сделал, делал', 'done': 'сделанный',
      'drink': 'пить', 'drank': 'пил, выпил', 'drunk': 'выпитый',
      'drive': 'водить, ехать', 'drove': 'вёл, поехал', 'driven': 'управляемый',
      'eat': 'есть', 'ate': 'ел, съел', 'eaten': 'съеденный',
      'find': 'находить', 'found': 'нашёл, найденный',
      'get': 'получать', 'got': 'получил', 'got/gotten': 'полученный',
      'give': 'давать', 'gave': 'дал, дала', 'given': 'данный',
      'go': 'идти, ехать', 'went': 'шёл, поехал', 'gone': 'ушедший, уехавший',
      'have': 'иметь', 'had': 'имел, имелось',
      'know': 'знать', 'knew': 'знал, знала', 'known': 'известный',
      'make': 'делать, создавать', 'made': 'сделал, созданный',
      'read': 'читать', 'wrote': 'написал', 'written': 'написанный',
      'see': 'видеть', 'saw': 'видел, увидел', 'seen': 'увиденный',
      'take': 'брать', 'took': 'взял', 'taken': 'взятый',
      'write': 'писать', 'spoke': 'говорил', 'spoken': 'сказанный',
      'drew': 'рисовал', 'drawn': 'нарисованный', 'flew': 'летел', 'flown': 'пролетевший',
      'forgot': 'забыл', 'forgotten': 'забытый', 'grew': 'рос', 'grown': 'выросший',
      'heard': 'слышал', 'held': 'держал', 'kept': 'сохранял, держал', 'left': 'ушёл, оставил',
      'lost': 'потерял', 'meant': 'имел в виду', 'met': 'встретил', 'paid': 'заплатил',
      'put': 'положил', 'ridden': 'ехавший верхом', 'rang': 'звонил', 'rung': 'прозвеневший',
      'ran': 'бежал', 'said': 'сказал', 'sold': 'продал', 'sent': 'отправил',
      'sang': 'пел', 'sung': 'спетый', 'sat': 'сидел', 'slept': 'спал',
      'spent': 'потратил, провёл', 'stood': 'стоял', 'swam': 'плыл', 'swum': 'проплывший',
      'taught': 'обучал', 'told': 'рассказал', 'thought': 'думал', 'understood': 'понял',
      'wore': 'носил', 'worn': 'ношеный', 'won': 'выиграл', 'built': 'построил',
      'caught': 'поймал', 'chose': 'выбрал', 'chosen': 'выбранный', 'cost': 'стоил',
      'cut': 'резал',
    };
    if (word.contains('/')) {
      return word.split('/').map((part) => translations[part] ?? '').where((v) => v.isNotEmpty).join(' / ');
    }
    return translations[word] ?? (form == 'V1' ? entry.translation : '');
  }

}
