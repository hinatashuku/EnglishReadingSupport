/**
 * DeepL API 中継スクリプト（Google Apps Script 用）
 *
 * DeepL API はブラウザから直接呼べない（APIキー保護のため CORS で拒否される）ので、
 * このスクリプトを Google Apps Script の「ウェブアプリ」として公開し、
 * English Reader → このスクリプト → DeepL API の順に中継する。
 *
 * - DeepL の APIキーはこのスクリプトの「スクリプト プロパティ」に保存し、ブラウザには渡さない。
 * - 他人に URL を知られても使われないよう、合言葉（ACCESS_TOKEN）が一致したときだけ中継する。
 *
 * スクリプト プロパティに設定するもの:
 *   DEEPL_API_KEY : DeepL のアカウントページで発行した認証キー（末尾が :fx なら Free プラン）
 *   ACCESS_TOKEN  : 自分で決めた合言葉（English Reader 側にも同じものを入力する）
 */

function doPost(e) {
  try {
    var req = JSON.parse(e.postData.contents);
    var props = PropertiesService.getScriptProperties();
    var key = props.getProperty('DEEPL_API_KEY');
    var token = props.getProperty('ACCESS_TOKEN');
    if (!key) return json_({ error: 'DEEPL_API_KEY が未設定です' });
    if (!token || req.token !== token) return json_({ error: '合言葉（ACCESS_TOKEN）が一致しません' });

    // Free プランのキー（末尾 :fx）は api-free、それ以外は api のエンドポイントを使う
    var base = /:fx$/.test(key) ? 'https://api-free.deepl.com' : 'https://api.deepl.com';
    var headers = { Authorization: 'DeepL-Auth-Key ' + key };

    if (req.action === 'usage') {
      // 今月の使用文字数と上限
      var u = UrlFetchApp.fetch(base + '/v2/usage', { headers: headers, muteHttpExceptions: true });
      return json_({ status: u.getResponseCode(), body: JSON.parse(u.getContentText() || '{}') });
    }

    // 翻訳。text（配列）は1文ずつ、context（課金されない）に前後の文脈を入れて送る
    var body = {
      text: req.text,
      source_lang: 'EN',
      target_lang: req.target_lang || 'JA',
      split_sentences: '0',           // 送った1文を勝手に分割しない
      context: req.context || undefined
    };
    var r = UrlFetchApp.fetch(base + '/v2/translate', {
      method: 'post',
      contentType: 'application/json',
      headers: headers,
      payload: JSON.stringify(body),
      muteHttpExceptions: true
    });
    return json_({ status: r.getResponseCode(), body: JSON.parse(r.getContentText() || '{}') });
  } catch (err) {
    return json_({ error: String(err) });
  }
}

function json_(obj) {
  return ContentService.createTextOutput(JSON.stringify(obj)).setMimeType(ContentService.MimeType.JSON);
}
