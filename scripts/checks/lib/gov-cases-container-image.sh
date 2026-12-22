# gov-cases-container-image.sh — حالاتُ طفرةٍ للفحصِ 19 (صورةُ الحاويةِ · M2-01).
#
# تُستدعى من `scripts/checks/test-governance.sh` وتعملُ في نسخةِ `/tmp` (المتغيّرُ
# `$T`) لا في المستودعِ الأصلي، وتعتمدُ على `t()` المُعرَّفةِ هناك.
#
# ── القاعدةُ التي تفرضُها هذهِ الحالاتُ ────────────────────────────────────
# حارسٌ لم تُثبَتْ **عضّتُهُ** ليسَ حارساً بل زينةٌ خضراءُ. فلكلِّ بابٍ من أبوابِ
# الفحصِ 19 التسعةِ طفرةٌ **يجبُ أن تُسقِطَهُ**، ويُعادُ الأصلُ بعدَ كلِّ واحدةٍ
# ويُثبَتُ أنَّهُ يمرُّ — وإلّا فقد يكونُ الحارسُ ساقطاً دائماً لا عاضّاً.
#
# وكلُّ طفرةٍ **تُثبِتُ أنَّها طفرَت** بمقارنةِ البايتاتِ قبلَها وبعدَها: طفرةٌ
# صامتةٌ تُقرأُ «عضّةً» وهيَ لا تُغيّرُ حرفاً (سابقةُ `gov-cases-authz-policy.sh`).
#
# المرجع: docs/08-infrastructure/CONTAINER_IMAGES.md · ADR-033 · docs/12-testing/M2-01_GATE.md

printf '\n\033[1m[ط] حارسُ صورةِ الحاويةِ وسلسلةِ توريدِها (M2-01 · الفحصُ 19)\033[0m\n'

CI_G=scripts/checks/validate-container-image.sh
CI_DF=Dockerfile
CI_DI=.dockerignore
CI_WF=.github/workflows/ci.yml
CI_DOC=docs/08-infrastructure/CONTAINER_IMAGES.md
CI_MB=docs/12-testing/MERGE_BLOCKING.json
CI_PINS=scripts/container/tool-pins.env
CI_SBOM=scripts/container/generate-sbom.sh

if [[ ! -f "$CI_G" ]]; then
  printf '  \033[31m✗\033[0m %s مفقودٌ — لا تُقاسُ عضّةُ حارسٍ غائبٍ\n' "$CI_G"
  ((FAIL++))
  return 0 2>/dev/null || exit 1
fi

CI_BK=/tmp/containerimage_backup
rm -rf "$CI_BK"; mkdir -p "$CI_BK"
cp "$CI_DF"   "$CI_BK/dockerfile"
cp "$CI_DI"   "$CI_BK/dockerignore"
cp "$CI_WF"   "$CI_BK/workflow"
cp "$CI_DOC"  "$CI_BK/doc"
cp "$CI_MB"   "$CI_BK/mergeblocking"
cp "$CI_PINS" "$CI_BK/pins"
cp "$CI_SBOM" "$CI_BK/sbom"

_ci_restore() {
  cp "$CI_BK/dockerfile"    "$CI_DF"
  cp "$CI_BK/dockerignore"  "$CI_DI"
  cp "$CI_BK/workflow"      "$CI_WF"
  cp "$CI_BK/doc"           "$CI_DOC"
  cp "$CI_BK/mergeblocking" "$CI_MB"
  cp "$CI_BK/pins"          "$CI_PINS"
  cp "$CI_BK/sbom"          "$CI_SBOM"
  chmod +x scripts/container/*.sh
}

# طفرةٌ لا تُغيّرُ بايتاً ليست طفرةً — فالعضّةُ المقيسةُ عليها كذبٌ.
_ci_mutated() { # _ci_mutated <ملفٌّ> <نسخةُ الأصلِ>
  if cmp -s "$1" "$2"; then
    printf '  \033[31m✗\033[0m طفرةٌ صامتةٌ: %s لم يتغيّرْ بايتٌ فيهِ\n' "$1"
    ((FAIL++))
    return 1
  fi
  return 0
}

# الأصلُ يمرُّ — وبلا هذا لا معنى لأيِّ إخفاقٍ بعدَه.
t "الحالةُ الأصليّةُ تمرُّ (خطُّ الأساسِ)" pass bash "$CI_G"

# ── البابُ 1: الأساسُ مُثبَّتٌ بالبصمةِ ────────────────────────────────────
# وسمٌ متحرّكٌ يجعلُ «نفسَ البناءِ» نواتَينِ مختلفتَينِ بينَ يومَينِ.
sed -i '0,/^FROM node:/s|^FROM node:[^ ]*|FROM node:26.15.0-alpine|' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "أساسٌ بوسمٍ بلا بصمةٍ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 2: نسخةُ العقدةِ = نسخةُ CI ────────────────────────────────────
# ما يُختبَرُ يجبُ أن يكونَ ما يُشحَنُ؛ وفرقُ نسخةٍ صامتٌ يُكتشَفُ في الإنتاجِ.
sed -i '0,/^FROM node:/s|^FROM node:[0-9.]*|FROM node:22.11.0|' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "نسخةُ عقدةٍ تخالفُ NODE_VERSION في ci.yml تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 1ب: الوثيقةُ تُعلِنُ بصمةً غيرَ المُستعمَلةِ ───────────────────
# الطفرةُ تُقلِبُ أوّلَ خانةٍ من البصمةِ المُعلَنةِ **أيّاً كانت** (CLM-0756): النسخةُ
# الأولى ثبّتتْ `b8833` حرفيّاً فصارتْ صامتةً حينَ رفعَ CLM-0754 الأساسَ إلى Node 26.
_ci_dg="$(grep -o 'sha256:[0-9a-f]\{64\}' "$CI_DOC" | head -1)"
_ci_c0="${_ci_dg:7:1}"; _ci_c1=0; [[ "$_ci_c0" == 0 ]] && _ci_c1=1
sed -i "s/${_ci_dg}/sha256:${_ci_c1}${_ci_dg:8}/" "$CI_DOC"
if _ci_mutated "$CI_DOC" "$CI_BK/doc"; then
  t "بصمةٌ في الوثيقةِ تخالفُ Dockerfile تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 3: الطبقةُ الأخيرةُ غيرُ جِذرٍ ────────────────────────────────
sed -i 's/^USER node$/USER root/' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "طبقةٌ أخيرةٌ تعملُ جِذراً تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 4: لا نسخةَ pnpm مكتوبةً في Dockerfile ────────────────────────
# مصدرانِ لنسخةِ مديرِ الحِزَمِ يفترقانِ بصمتٍ، فيُبنى بغيرِ ما يُختبَرُ بهِ.
#
# الطفرةُ **مُثبَّتةٌ على بادئةِ السطرِ لا على السطرِ كلِّهِ**: النسخةُ الأولى
# طابقتْ `^RUN corepack enable$` حرفاً بحرفٍ، ثمَّ صارَ السطرُ في Dockerfile
# `RUN corepack enable && mkdir -p /corepack` فلم تُطابِقْ الطفرةُ شيئاً —
# ومرَّتْ الحالةُ محلّياً لأنَّها لم تعُدْ تُطفِّرُ أصلاً، حتّى فضحَها حاجزُ
# «الطفرةِ الصامتةِ» في CI (الشوطُ 35145160740). العِبرةُ مُسجَّلةٌ لا مُلطَّفةٌ:
# حاجزُ `_ci_mutated` هوَ ما منعَ تحوُّلَ الحالةِ إلى نجاحٍ كاذبٍ.
sed -i 's|^RUN corepack enable|RUN corepack prepare pnpm@9.0.0 --activate \&\& corepack enable|' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "نسخةُ pnpm مكتوبةٌ في Dockerfile تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 5: المُدخَلاتُ الإلزاميّةُ في .dockerignore ───────────────────
sed -i '/^node_modules$/d' "$CI_DI"
if _ci_mutated "$CI_DI" "$CI_BK/dockerignore"; then
  t "حذفُ node_modules من .dockerignore يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 6أ: مَحوُ وظيفةِ CI ────────────────────────────────────────────
sed -i 's|^  image-supply-chain:$|  image-supply-chain-disabled:|' "$CI_WF"
if _ci_mutated "$CI_WF" "$CI_BK/workflow"; then
  t "مَحوُ وظيفةِ image-supply-chain من ci.yml يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 6ب: سكربتٌ غيرُ مُستدعىً من الوظيفةِ ─────────────────────────
sed -i '/scripts\/container\/scan-image.sh/d' "$CI_WF"
if _ci_mutated "$CI_WF" "$CI_BK/workflow"; then
  t "إسقاطُ خطوةِ فحصِ الثغراتِ من الوظيفةِ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 6ب2 (CLM-0779 · مراجعةُ #75): بوّابةُ الهجراتِ وضابطُها السلبيُّ في الوظيفة ──
# سكربتٌ موجودٌ لا يستدعيهِ CI قياسٌ يدويٌّ لا بوّابةٌ — وهذا عينُ ملاحظةِ المراجعة.
sed -i '/scripts\/container\/verify-image-migrations.sh wasla:ci-pass1/d' "$CI_WF"
if _ci_mutated "$CI_WF" "$CI_BK/workflow"; then
  t "إسقاطُ خطوةِ الهجراتِ من الصورةِ من الوظيفةِ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore
sed -i '/scripts\/container\/verify-image-migrations-mutation.sh/d' "$CI_WF"
if _ci_mutated "$CI_WF" "$CI_BK/workflow"; then
  t "إسقاطُ طفرتَي tsx من الوظيفةِ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 6ج: سكربتٌ غيرُ قابلٍ للتنفيذِ ────────────────────────────────
chmod -x scripts/container/build-image.sh
t "سكربتُ بناءٍ غيرُ قابلٍ للتنفيذِ يُسقِطُ الفحصَ" fail bash "$CI_G"
_ci_restore

# ── البابُ 7: السياقُ الحاجزُ مَمحوٌّ من اللقطةِ ──────────────────────────
python3 - "$CI_MB" <<'MUT'
import json, sys
path = sys.argv[1]
data = json.load(open(path, encoding="utf-8"))
checks = data["protection"]["required_status_checks"]
checks["contexts"] = [c for c in checks["contexts"] if c != "image-supply-chain"]
json.dump(data, open(path, "w", encoding="utf-8"), ensure_ascii=False, indent=2)
MUT
if _ci_mutated "$CI_MB" "$CI_BK/mergeblocking"; then
  t "مَحوُ السياقِ الحاجزِ من MERGE_BLOCKING يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 8أ: حزمةٌ قابلةٌ للتشغيلِ غيرُ مُعلَنةٍ ───────────────────────
sed -i '/`@wasla\/orders-service`/d' "$CI_DOC"
if _ci_mutated "$CI_DOC" "$CI_BK/doc"; then
  t "حزمةٌ قابلةٌ للتشغيلِ بلا صفٍّ في العقدِ تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 8ب: صفٌّ ميتٌ في العقدِ ───────────────────────────────────────
printf '| `@wasla/ghost-service` | `services/ghost` | `src/http/server.ts` |\n' >> "$CI_DOC"
if _ci_mutated "$CI_DOC" "$CI_BK/doc"; then
  t "صفٌّ ميتٌ لا يُطابقُ الشجرةَ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 8ج: رقمٌ منشورٌ يُكتَبُ ولا يُقاسُ ────────────────────────────
sed -i 's/RUNNABLE_PACKAGE_COUNT: [0-9]*/RUNNABLE_PACKAGE_COUNT: 99/' "$CI_DOC"
if _ci_mutated "$CI_DOC" "$CI_BK/doc"; then
  t "عددٌ منشورٌ يخالفُ القياسَ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 9أ: بصمةُ أداةٍ معطوبةٌ ───────────────────────────────────────
sed -i 's/^SYFT_SHA256=.*/SYFT_SHA256=deadbeef/' "$CI_PINS"
if _ci_mutated "$CI_PINS" "$CI_BK/pins"; then
  t "بصمةُ أداةٍ ليست sha256 تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 9ب: نسخةُ أداةٍ مكتوبةٌ في موضعٍ ثانٍ ─────────────────────────
printf 'TRIVY_FALLBACK_URL="https://example.invalid/trivy_0.74.0_Linux-64bit.tar.gz"\n' >> "$CI_SBOM"
if _ci_mutated "$CI_SBOM" "$CI_BK/sbom"; then
  t "نسخةُ أداةٍ مكتوبةٌ خارجَ tool-pins.env تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── البابُ 9ج: بديلٌ صامتٌ في توليدِ قائمةِ الموادِ ──────────────────────
# `|| true` يجعلُ فشلَ التوليدِ يُقرأُ نجاحاً — وهوَ عينُ عطبِ PR #205.
sed -i 's|^"$TOOLS/syft" scan.*|& \|\| true|' "$CI_SBOM"
if _ci_mutated "$CI_SBOM" "$CI_BK/sbom"; then
  t "بديلٌ صامتٌ في generate-sbom.sh يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore

# ── والأصلُ يمرُّ بعدَ كلِّ الاستعاداتِ — وإلّا فالحزمةُ لوّثت النسخةَ ───
t "الأصلُ يمرُّ بعدَ استعادةِ كلِّ الطفراتِ" pass bash "$CI_G"

# ── البابُ 10: استثناءاتُ الثغراتِ — الشروطُ الخمسةُ تعضُّ ────────────────
# أُضيفَ بعدَ حكمِ CI 35151578239: قُبِلَ استثناءٌ واحدٌ ضيّقٌ (RISK-0050)، وملفُّ
# استثناءاتٍ بلا حارسٍ يكبرُ سطراً سطراً حتّى تصيرَ البوّابةُ خضراءَ على لا شيءٍ.
CI_EXC=docs/07-security/IMAGE_VULN_EXCEPTIONS.yaml
CI_RISKS=docs/07-security/RISK_REGISTER.md
CI_SCAN=scripts/container/scan-image.sh
cp "$CI_EXC"   "$CI_BK/exceptions.orig"
cp "$CI_RISKS" "$CI_BK/risks"
cp "$CI_SCAN"  "$CI_BK/scan"
# M2-02 (CLM-0774): the real file is empty (`vulnerabilities: []`) since esbuild left
# the image, so a mutation of it would be silent (no entry to strip). The cases now
# mutate a **fixture**: one well-formed entry with the same shape the gate guards
# (CVE id · one path · expiry 30 days out · statement naming an open risk). The
# fixture must pass first — otherwise every "fail" below would bite on the fixture,
# not on the mutation. RISK-0049 is used because it is open and image-related.
CI_FIX_EXPIRY="$(python3 -c 'import datetime; print((datetime.date.today() + datetime.timedelta(days=30)).isoformat())')"
cat > "$CI_EXC" <<YAML
vulnerabilities:
  - id: CVE-2099-0001
    paths: &fixture_paths
      - "app/node_modules/.pnpm/fixture@0.0.0/node_modules/fixture/bin/fixture"
    statement: &fixture_statement >-
      RISK-0049 — governance fixture: one narrow, dated, owned exception.
    expired_at: ${CI_FIX_EXPIRY}
YAML
cp "$CI_EXC" "$CI_BK/exceptions"
t "مُدخَلُ التثبيتِ (fixture) سليمُ الشكلِ يمرُّ قبلَ الطفراتِ" pass bash "$CI_G"
_ci_restore_10() {
  cp "$CI_BK/exceptions" "$CI_EXC"
  cp "$CI_BK/risks"      "$CI_RISKS"
  cp "$CI_BK/scan"       "$CI_SCAN"
  chmod +x scripts/container/*.sh
}

# 10أ: استثناءٌ بلا مهلةٍ — أبديٌّ، أي تعطيلُ بوّابةٍ بثوبِ استثناءٍ.
python3 - <<'PY'
import pathlib, re
p = pathlib.Path("docs/07-security/IMAGE_VULN_EXCEPTIONS.yaml")
p.write_text(re.sub(r"\n *expired_at: \S+", "", p.read_text(encoding="utf-8"), count=1), encoding="utf-8")
PY
if _ci_mutated "$CI_EXC" "$CI_BK/exceptions"; then
  t "استثناءٌ بلا مهلةٍ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10ب: مهلةٌ أطولُ من 90 يوماً — استثناءٌ يُنسى قبلَ أن يُراجَعَ.
sed -i '0,/expired_at:/s/expired_at: .*/expired_at: 2099-01-01/' "$CI_EXC"
if _ci_mutated "$CI_EXC" "$CI_BK/exceptions"; then
  t "مهلةُ استثناءٍ > 90 يوماً تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10ج: استثناءٌ بلا مساراتٍ — يسري على الصورةِ كلِّها فيُسكِتُ ما لم يُقرأْ.
python3 - <<'PY'
import pathlib, re
p = pathlib.Path("docs/07-security/IMAGE_VULN_EXCEPTIONS.yaml")
text = p.read_text(encoding="utf-8")
# يُفرَّغُ المرسى نفسُهُ لا يُحذَفُ: حذفُهُ يكسرُ الإسنادَ فيُقاسُ خطأُ تحليلٍ
# لا العيبَ المقصودَ (استثناءٌ عامٌّ يسري على الصورةِ كلِّها).
text = re.sub(
    r"paths: &fixture_paths\n *- \"[^\"]+\"",
    "paths: &fixture_paths []",
    text,
    count=1,
)
p.write_text(text, encoding="utf-8")
PY
if _ci_mutated "$CI_EXC" "$CI_BK/exceptions"; then
  t "استثناءٌ بلا مساراتٍ (عامٌّ) يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10د: سببٌ بلا رقمِ خطرٍ — استثناءٌ بلا مالكٍ ولا دَينٍ مُسجَّلٍ.
# وتُنزَعُ **كلُّ** الإشاراتِ لا الأولى: نزعُ واحدةٍ يُبقي أخرى فتمرُّ الطفرةُ
# خضراءَ ولا تُقاسُ عضّةٌ (وهذا ما جرى في أوّلِ صياغةٍ لهذهِ الحالةِ).
sed -i 's/RISK-[0-9][0-9][0-9][0-9]/خطرٌ غيرُ مُرقَّمٍ/g' "$CI_EXC"
if _ci_mutated "$CI_EXC" "$CI_BK/exceptions"; then
  t "استثناءٌ بلا رقمِ خطرٍ في سببِهِ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10هـ: الخطرُ المُشارُ إليهِ يُمحى من السجلِّ — إشارةٌ إلى لا شيءٍ.
# ويُمحى سطرُ الإعلانِ للرقمِ الوحيدِ المذكورِ في سببِ المُدخَلِ (RISK-0049).
python3 - <<'PY'
import pathlib
p = pathlib.Path("docs/07-security/RISK_REGISTER.md")
lines = [line for line in p.read_text(encoding="utf-8").splitlines(keepends=True)
         if not line.startswith(("RISK-0049 |",))]
p.write_text("".join(lines), encoding="utf-8")
PY
if _ci_mutated "$CI_RISKS" "$CI_BK/risks"; then
  t "استثناءٌ يُشيرُ إلى خطرٍ غيرِ موجودٍ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10و: سكربتُ المسحِ يُسقِطُ `--ignorefile` — استثناءاتٌ مُعلَنةٌ لا تصلُ للبوّابةِ،
# وأخطرُ منها: تقريرُ الأرتفاكتِ يُقاسُ بها فيُخفي ما قُبِلَ.
sed -i 's|^  --ignorefile .*|  --scanners vuln \\|' "$CI_SCAN"
if _ci_mutated "$CI_SCAN" "$CI_BK/scan"; then
  t "سكربتُ المسحِ بلا --ignorefile يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

# 10ز: سكربتُ المسحِ يتخلّى عن التحقُّقِ من عقدِ الاستثناءاتِ قبلَ المسحِ.
sed -i '/image_vuln_exceptions.py --report/d' "$CI_SCAN"
if _ci_mutated "$CI_SCAN" "$CI_BK/scan"; then
  t "سكربتُ المسحِ بلا تحقُّقٍ من عقدِ الاستثناءاتِ يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_10

t "الأصلُ يمرُّ بعدَ استعادةِ طفراتِ البابِ 10" pass bash "$CI_G"
cp "$CI_BK/exceptions.orig" "$CI_EXC"
t "الملفُّ الحقيقيُّ (فارغٌ بعدَ M2-02) يمرُّ بعدَ إزالةِ مُدخَلِ التثبيتِ" pass bash "$CI_G"

# ── البابُ 11: التشغيلُ من مُخرَجٍ مُترجَمٍ (M2-02 · CLM-0774) ──────────────
# ثلاثُ طفراتٍ لثلاثةِ انحرافاتٍ تُعيدُ tsx إلى الصورةِ بصمتٍ.
CI_RT_PKG=services/search/package.json
CI_RT_EXP=packages/errors/package.json
CI_RT_FRZ=services/orders/package.json   # مُجمَّدٌ في سجلِّ الملكيّةِ
cp "$CI_RT_PKG" "$CI_BK/rt_pkg"
cp "$CI_RT_EXP" "$CI_BK/rt_exp"
cp "$CI_RT_FRZ" "$CI_BK/rt_frz"
_ci_restore_11() {
  cp "$CI_BK/rt_pkg" "$CI_RT_PKG"
  cp "$CI_BK/rt_exp" "$CI_RT_EXP"
  cp "$CI_BK/rt_frz" "$CI_RT_FRZ"
  _ci_restore
}

# 11أ: `start:runtime` يعودُ إلى tsx — الصورةُ تحتاجُ رسمَ التطويرِ من جديدٍ.
sed -i 's#"start:runtime": "node --conditions=wasla-runtime dist/http/server.js"#"start:runtime": "node --import tsx src/http/server.ts"#' "$CI_RT_PKG"
if _ci_mutated "$CI_RT_PKG" "$CI_BK/rt_pkg"; then
  t "start:runtime يُحمِّلُ tsx يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11ب: صادرٌ بلا شرطِ `wasla-runtime` — المدخلُ المُترجَمُ يسقطُ بـERR_MODULE_NOT_FOUND.
python3 - <<'PY'
import json, pathlib
p = pathlib.Path("packages/errors/package.json")
data = json.loads(p.read_text(encoding="utf-8"))
data["exports"]["."].pop("wasla-runtime")
p.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
PY
if _ci_mutated "$CI_RT_EXP" "$CI_BK/rt_exp"; then
  t "صادرُ src بلا شرطِ wasla-runtime يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11ج: طبقةُ التشغيلِ بلا `WASLA_START_SCRIPT=start:runtime` — المدخلُ يُقلِعُ بـstart (tsx).
sed -i 's/WASLA_START_SCRIPT=start:runtime/WASLA_START_SCRIPT=start/' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "طبقةُ التشغيلِ بلا WASLA_START_SCRIPT=start:runtime تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11هـ: `db:migrate:runtime` يعودُ إلى tsx — لا هجرةَ من الصورةِ المنشورة (مراجعةُ #71).
sed -i 's#"db:migrate:runtime": "node --conditions=wasla-runtime dist/db/migrate-cli.js"#"db:migrate:runtime": "tsx src/db/migrate-cli.ts"#' "$CI_RT_PKG"
if _ci_mutated "$CI_RT_PKG" "$CI_BK/rt_pkg"; then
  t "db:migrate:runtime يُحمِّلُ tsx يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11و: حزمةٌ لها `db:migrate` بلا `db:migrate:runtime` — الصورةُ لا تملكُ طريقَ هجرة.
sed -i '/"db:migrate:runtime":/d' "$CI_RT_PKG"
if _ci_mutated "$CI_RT_PKG" "$CI_BK/rt_pkg"; then
  t "db:migrate بلا db:migrate:runtime يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11ز: مكوّنٌ مُجمَّدٌ (orders) يُهاجِرُ من الصورةِ بلا بوّابةِ الملكيّة.
sed -i 's#"db:migrate:runtime": "node --conditions=wasla-runtime --import @wasla/ownership/gate dist/db/migrate-cli.js"#"db:migrate:runtime": "node --conditions=wasla-runtime dist/db/migrate-cli.js"#' "$CI_RT_FRZ"
if _ci_mutated "$CI_RT_FRZ" "$CI_BK/rt_frz"; then
  t "مُجمَّدٌ بلا بوّابةِ الملكيّةِ في db:migrate:runtime يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11ح: مُجمَّدٌ يُسقِطُ اعتمادَهُ على @wasla/ownership ليتخلّصَ من البوّابةِ معاً.
python3 - "$CI_RT_FRZ" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p, encoding="utf-8"))
d["dependencies"].pop("@wasla/ownership", None)
d["scripts"]["db:migrate:runtime"] = "node --conditions=wasla-runtime dist/db/migrate-cli.js"
open(p, "w", encoding="utf-8").write(json.dumps(d, indent=2, ensure_ascii=False) + "\n")
PY
if _ci_mutated "$CI_RT_FRZ" "$CI_BK/rt_frz"; then
  t "مُجمَّدٌ بلا اعتمادٍ على @wasla/ownership يُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11ط: البوّابةُ مفروضةٌ على نشطٍ لا يعتمدُ عليها — قِيسَ في الصورةِ ERR_MODULE_NOT_FOUND.
sed -i 's#"db:migrate:runtime": "node --conditions=wasla-runtime dist/db/migrate-cli.js"#"db:migrate:runtime": "node --conditions=wasla-runtime --import @wasla/ownership/gate dist/db/migrate-cli.js"#' "$CI_RT_PKG"
if _ci_mutated "$CI_RT_PKG" "$CI_BK/rt_pkg"; then
  t "بوّابةٌ على نشطٍ بلا اعتمادٍ عليها تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

# 11د: طبقةُ البناءِ بلا إعادةِ تثبيتٍ إنتاجيٍّ — يبقى esbuild في .pnpm.
sed -i 's/pnpm install --prod --frozen-lockfile --offline/pnpm install --frozen-lockfile --offline/' "$CI_DF"
if _ci_mutated "$CI_DF" "$CI_BK/dockerfile"; then
  t "طبقةُ البناءِ بلا pnpm install --prod تُسقِطُ الفحصَ" fail bash "$CI_G"
fi
_ci_restore_11

t "الأصلُ يمرُّ بعدَ استعادةِ طفراتِ البابِ 11" pass bash "$CI_G"
