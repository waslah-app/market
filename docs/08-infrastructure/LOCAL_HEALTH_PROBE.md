# فحصُ صحّةِ الخادمِ المحلّيّ (#108)

الاستعمال (قراءةٌ فقط، بلا أسرار):

    python3 scripts/ops/health/check-local-health.py [--report FILE] [--timeout S] NAME=BASE_URL ...

يطلبُ `<BASE_URL>/health` و`<BASE_URL>/ready`. النجاحُ يتطلّبُ 200 على كليهما وجسمًا لا يقولُ `schema_missing` أو `unavailable` أو `error` أو `down` أو `failed` في الحقلين `database`/`status` (RISK-0056). رمزُ الخروج: 0 سليم، 1 إخفاق، 2 استعمالٌ خاطئ. الأهدافُ تُمرَّرُ صراحةً؛ تعريفُها للاستضافةِ المحلّيّةِ ينتظرُ #85.
