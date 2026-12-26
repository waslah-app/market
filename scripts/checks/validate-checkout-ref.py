#!/usr/bin/env python3
"""validate-checkout-ref.py — لا `actions/checkout` باسمِ فرعٍ متحرّك (CLM-0854 · R3-S1).

كلُّ خطوةِ `actions/checkout` في `.github/workflows/*.yml` يجبُ ألّا يحملَ `ref:` فيها اسمَ فرعٍ
يتحرّك (`github.head_ref` · `github.ref_name` · `head.ref` · `GITHUB_HEAD_REF` · `merge_group.head_ref`):
الاسمُ قد يتقدّمُ بعدَ إطلاقِ الحدث فيُفحَصُ التزامٌ غيرُ الذي أُطلقَ عليه. يُسحَبُ بـSHA الحدث
(`github.event.pull_request.head.sha || github.sha`) ثمّ يُسمّى الفرعُ بـ`scripts/ci/checkout-branch-identity.sh`.

الاستعمال: validate-checkout-ref.py [جذر المستودع] — خروج 1 عندَ أوّلِ مخالفة (مع سردِ كلِّ المخالفات).
"""
import pathlib
import re
import sys

MUTABLE = re.compile(r"\b(github\.head_ref|github\.ref_name|head\.ref|head_ref|GITHUB_HEAD_REF|GITHUB_REF_NAME)\b")
USES_CHECKOUT = re.compile(r"^(\s*)-?\s*uses:\s*actions/checkout@")
STEP_START = re.compile(r"^(\s*)-\s")


def _indent(line):
    return len(line) - len(line.lstrip())


def violations(text):
    """يعيدُ (رقمَ السطر، نصَّه) لكلِّ `ref:` باسمِ فرعٍ متحرّك داخلَ خطوةِ `actions/checkout`."""
    out = []
    lines = text.splitlines()
    i = 0
    while i < len(lines):
        if not USES_CHECKOUT.match(lines[i]):
            i += 1
            continue
        base = _indent(lines[i])  # مسافةُ `- uses:` أو `uses:`
        j = i + 1
        while j < len(lines):
            ln = lines[j]
            code = ln.split("#", 1)[0]
            if code.strip():
                # خطوةٌ تالية (`- `) بالمسافةِ نفسِها أو أقلّ، أو مفتاحٌ أقلُّ مسافةً: انتهت الخطوة.
                if _indent(ln) < base or (_indent(ln) <= base and STEP_START.match(ln)):
                    break
                if re.match(r"^\s*ref:", code) and MUTABLE.search(code):
                    out.append((j + 1, ln.strip()))
            j += 1
        i = j
    return out


def main(argv):
    root = pathlib.Path(argv[1] if len(argv) > 1 else ".")
    wf = sorted((root / ".github" / "workflows").glob("*.y*ml"))
    if not wf:
        print("✗ validate-checkout-ref: لا سيرَ عملٍ تحت .github/workflows — لا يُقرأُ الغيابُ نجاحًا.")
        return 1
    bad = []
    for p in wf:
        for line, txt in violations(p.read_text(encoding="utf-8")):
            bad.append(f"{p.relative_to(root)}:{line}: {txt}")
    if bad:
        print("✗ validate-checkout-ref: actions/checkout باسمِ فرعٍ متحرّك (اسحب بـSHA الحدث):")
        for b in bad:
            print("  " + b)
        return 1
    print(f"✓ validate-checkout-ref: {len(wf)} سيرَ عمل — لا checkout باسمِ فرعٍ متحرّك.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
