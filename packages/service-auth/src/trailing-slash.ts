/**
 * CLM-0898 · CLM-0922: حذفُ الشرطاتِ الأخيرةِ بحلقةٍ من النهايةِ — خطّيٌّ بلا تراجع.
 *
 * كان `replace(/\/+$/, "")` تربيعيًّا على شرطاتٍ يتبعُها حرف (80k ≈ 5 ث): المحرّكُ
 * يبدأُ المطابقةَ من كلِّ شرطةٍ فيمسحُ بقيّةَ السلسلةِ ثمّ يفشلُ عندَ الحرف.
 * CLM-0898 أصلحَهُ في ربطِ التوقيعِ (`token.ts`)، وCLM-0922 يُعمِّمُهُ على كلِّ
 * `baseUrl` يُطبَّعُ عندَ بناءِ عميلِ HTTP (CodeQL `js/polynomial-redos`).
 * المدخلُ هناكَ إعدادُ المشغِّل لا طلبُ مهاجم، فالإصلاحُ تحصينٌ لا سدُّ ثغرةٍ مستغلّة.
 * والحارسُ `scripts/checks/validate-no-quadratic-trailing-slash.sh` يمنعُ عودةَ النمط.
 */
export function stripTrailingSlashes(value: string): string {
  let end = value.length;
  while (end > 0 && value.charCodeAt(end - 1) === 0x2f) end--;
  return value.slice(0, end);
}
