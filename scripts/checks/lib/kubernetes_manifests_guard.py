"""kubernetes_manifests_guard.py — حارسُ بياناتِ Kubernetes (CLM-0911 · ADR-083).

يقرأُ مُخرَجَ `kubectl kustomize` لكلِّ طبقةٍ (لا الملفّاتِ الخام: ما يُطبَّقُ هو المُخرَج) ويفرض:
  K1 كلُّ حاوية: allowPrivilegeEscalation=false · readOnlyRootFilesystem=true · drop ALL؛ والحاضنة
     runAsNonRoot=true وseccomp RuntimeDefault، ولا hostNetwork/hostPID/hostIPC/hostPath/hostPort/privileged.
  K2 كلُّ صورة: العنصرُ النائبُ WASLA_MARKET_IMAGE أو بصمةٌ @sha256؛ والصورُ الخارجيّةُ ببصمةِ compose.yaml نفسِها.
  K3 لا كائنَ Secret ولا قيمةَ حرفيّةً لمتغيّرٍ سرّيِّ الاسم (PASSWORD/TOKEN/SECRET/KEY/DATABASE_URL).
  K4 خدماتُ التشغيلِ تقرأُ wasla-market-runtime وحدَه؛ wasla-market-migrate لوظيفةِ migrate وحدَها.
  K5 لكلِّ Deployment: PodDisruptionBudget يختارُه، وفحصا readiness وliveness.
  K6 في طبقاتِ app: NetworkPolicy منعٌ افتراضيٌّ (podSelector {} · Ingress+Egress).
  K7 كلُّ Service من نوعِ ClusterIP، والـIngress لا يصلُ إلّا الحافّة (edge).
  K8 المساحةُ wasla-market بسياسةِ restricted.
  K9 طبقاتُ migrate فيها Job migrate، وطبقاتُ app بلا Job.
  K10 لا ipBlock أوسعُ من /8 (ولا 0.0.0.0/0)؛ وخروجُ 5432 في طبقاتِ cloud على العنصرِ النائبِ WASLA_DB_CIDR
      الذي يملؤه k8s-render.sh من شبكةِ المشغِّل (R12-176-01).
"""
from __future__ import annotations

import copy
import ipaddress
import json
import re
import sys
from pathlib import Path

import yaml

PLACEHOLDER = "WASLA_MARKET_IMAGE"
DB_CIDR_PLACEHOLDER = "WASLA_DB_CIDR"
DIGEST = re.compile(r"@sha256:[0-9a-f]{64}$")
SECRET_NAME = re.compile(r"(PASSWORD|TOKEN|SECRET|_KEY|KEYS$|DATABASE_URL)")
SPECIAL_SECRETLESS = {"WASLA_SERVICE_AUTH_ACTIVE_KID", "POSTGRES_PASSWORD_FILE", "WASLA_MIGRATOR_PASSWORD_FILE",
                      "WASLA_RUNTIME_PASSWORD_FILE", "WASLA_BACKUP_PASSWORD_FILE"}


def compose_pins(root: Path) -> set[str]:
    text = (root / "infra/compose/compose.yaml").read_text(encoding="utf-8")
    return set(re.findall(r"image:\s*(\S+@sha256:[0-9a-f]{64})", text))


def pod_spec(d: dict) -> dict | None:
    k = d.get("kind")
    if k in ("Deployment", "StatefulSet", "Job", "DaemonSet"):
        return d["spec"]["template"]["spec"]
    if k == "Pod":
        return d["spec"]
    return None


def check(layers: dict[str, list[dict]], pins: set[str]) -> list[str]:
    errs: list[str] = []
    for layer, docs in layers.items():
        kinds = [d.get("kind") for d in docs]
        name = lambda d: f"{layer}:{d.get('kind')}/{d.get('metadata', {}).get('name')}"
        for d in docs:
            if d.get("kind") == "Secret":
                errs.append(f"K3 {name(d)}: Secret في البيانات")
            if d.get("kind") == "Service" and d.get("spec", {}).get("type", "ClusterIP") != "ClusterIP":
                errs.append(f"K7 {name(d)}: نوعُ Service {d['spec']['type']}")
            if d.get("kind") == "Ingress":
                for r in d["spec"].get("rules", []):
                    for p in r.get("http", {}).get("paths", []):
                        if p["backend"]["service"]["name"] != "edge":
                            errs.append(f"K7 {name(d)}: الـIngress يصلُ {p['backend']['service']['name']} لا الحافّة")
            if d.get("kind") == "Namespace" and d["metadata"].get("labels", {}).get("pod-security.kubernetes.io/enforce") != "restricted":
                errs.append(f"K8 {name(d)}: المساحةُ بلا restricted")
            ps = pod_spec(d)
            if ps is None:
                continue
            sc = ps.get("securityContext", {})
            if sc.get("runAsNonRoot") is not True:
                errs.append(f"K1 {name(d)}: runAsNonRoot ليس true")
            if sc.get("seccompProfile", {}).get("type") != "RuntimeDefault":
                errs.append(f"K1 {name(d)}: seccomp ليس RuntimeDefault")
            for f in ("hostNetwork", "hostPID", "hostIPC"):
                if ps.get(f):
                    errs.append(f"K1 {name(d)}: {f}")
            for v in ps.get("volumes", []):
                if "hostPath" in v:
                    errs.append(f"K1 {name(d)}: hostPath {v.get('name')}")
            for c in ps.get("initContainers", []) + ps.get("containers", []):
                cs = c.get("securityContext", {})
                if cs.get("allowPrivilegeEscalation") is not False or cs.get("readOnlyRootFilesystem") is not True \
                        or "ALL" not in cs.get("capabilities", {}).get("drop", []) or cs.get("privileged"):
                    errs.append(f"K1 {name(d)}/{c['name']}: سياقُ أمانِ الحاويةِ ناقص")
                extra = set(cs.get("capabilities", {}).get("add", [])) - {"NET_BIND_SERVICE"}
                if extra:
                    errs.append(f"K1 {name(d)}/{c['name']}: قدرةٌ مُضافةٌ غيرُ NET_BIND_SERVICE {sorted(extra)}")
                if any("hostPort" in p for p in c.get("ports", [])):
                    errs.append(f"K1 {name(d)}/{c['name']}: hostPort")
                img = c.get("image", "")
                if img != PLACEHOLDER:
                    if not DIGEST.search(img):
                        errs.append(f"K2 {name(d)}/{c['name']}: صورةٌ بلا بصمة {img}")
                    elif img not in pins:
                        errs.append(f"K2 {name(d)}/{c['name']}: بصمةٌ تخالفُ infra/compose/compose.yaml {img}")
                for e in c.get("env", []):
                    if SECRET_NAME.search(e["name"]) and e["name"] not in SPECIAL_SECRETLESS and "value" in e:
                        errs.append(f"K3 {name(d)}/{c['name']}: قيمةٌ حرفيّةٌ لمتغيّرٍ سرّيّ {e['name']}")
                refs = {r.get("secretRef", {}).get("name") for r in c.get("envFrom", []) if "secretRef" in r}
                is_migrate = d.get("kind") == "Job" and d["metadata"]["name"] == "migrate"
                if is_migrate and refs != {"wasla-market-migrate"}:
                    errs.append(f"K4 {name(d)}: وظيفةُ migrate تقرأُ {sorted(refs)}")
                if not is_migrate and "wasla-market-migrate" in refs:
                    errs.append(f"K4 {name(d)}: خدمةُ تشغيلٍ تقرأُ سرَّ المهاجِر")
                if d.get("kind") == "Deployment" and refs - {"wasla-market-runtime"}:
                    errs.append(f"K4 {name(d)}: سرٌّ غيرُ wasla-market-runtime {sorted(refs)}")
                if d.get("kind") in ("Deployment", "StatefulSet") and not (c.get("readinessProbe") and c.get("livenessProbe")):
                    errs.append(f"K5 {name(d)}/{c['name']}: فحصُ readiness أو liveness غائب")
            if d.get("kind") == "Deployment":
                labels = d["spec"]["template"]["metadata"].get("labels", {})
                pdbs = [p for p in docs if p.get("kind") == "PodDisruptionBudget"
                        and all(labels.get(k) == v for k, v in p["spec"]["selector"].get("matchLabels", {}).items())]
                if not pdbs:
                    errs.append(f"K5 {name(d)}: بلا PodDisruptionBudget")
        if layer.endswith("/app"):
            if not any(d.get("kind") == "NetworkPolicy" and d["spec"].get("podSelector") == {}
                       and set(d["spec"].get("policyTypes", [])) == {"Ingress", "Egress"} for d in docs):
                errs.append(f"K6 {layer}: بلا NetworkPolicy منعٍ افتراضيّ")
            if "Job" in kinds:
                errs.append(f"K9 {layer}: Job في طبقةِ app")
            if "Namespace" not in kinds:
                errs.append(f"K8 {layer}: بلا Namespace")
        # K10 (R12-176-01): لا خروجَ إلى أيِّ عنوان. ipBlock إمّا العنصرُ النائبُ WASLA_DB_CIDR (يملؤه k8s-render.sh)
        # أو شبكةٌ صالحةٌ ببادئةٍ ≥ /8؛ وفي طبقاتِ cloud يجبُ أن يبقى خروجُ 5432 على العنصرِ النائب.
        for d in docs:
            if d.get("kind") != "NetworkPolicy":
                continue
            for rule in d.get("spec", {}).get("egress", []) or []:
                for peer in rule.get("to", []) or []:
                    cidr = str((peer.get("ipBlock") or {}).get("cidr", ""))
                    if not cidr:
                        continue
                    if cidr != DB_CIDR_PLACEHOLDER:
                        try:
                            net = ipaddress.ip_network(cidr, strict=True)
                            bad = net.prefixlen < 8
                        except ValueError:
                            bad = True
                        if bad:
                            errs.append(f"K10 {name(d)}: خروجٌ إلى {cidr} (أوسعُ من /8 أو غيرُ صالح)")
                    ports = {p.get("port") for p in rule.get("ports", []) or []}
                    if "cloud/" in layer and 5432 in ports and cidr != DB_CIDR_PLACEHOLDER:
                        errs.append(f"K10 {name(d)}: خروجُ 5432 في cloud ليس العنصرَ النائبَ {DB_CIDR_PLACEHOLDER}")
        if "cloud/" in layer and not any(d.get("kind") == "NetworkPolicy" and DB_CIDR_PLACEHOLDER in json.dumps(d) for d in docs):
            errs.append(f"K10 {layer}: بلا خروجٍ إلى القاعدةِ عبرَ {DB_CIDR_PLACEHOLDER}")
        if layer.endswith("/migrate") and not any(d.get("kind") == "Job" and d["metadata"]["name"] == "migrate" for d in docs):
            errs.append(f"K9 {layer}: بلا Job migrate")
    return errs


MUTATIONS = [
    ("K1 جذر", lambda L: _pod(L, "home/app", "Deployment", "marketplace")["securityContext"].__setitem__("runAsNonRoot", False)),
    ("K1 تصعيد", lambda L: _ctr(L, "cloud/app", "Deployment", "edge")["securityContext"].__setitem__("allowPrivilegeEscalation", True)),
    ("K1 قدرةٌ مُضافة", lambda L: _ctr(L, "home/app", "Deployment", "edge")["securityContext"]["capabilities"].__setitem__("add", ["NET_BIND_SERVICE", "SYS_ADMIN"])),
    ("K1 hostPath", lambda L: _pod(L, "home/db", "StatefulSet", "postgres")["volumes"].append({"name": "h", "hostPath": {"path": "/"}})),
    ("K2 وسمٌ متحرّك", lambda L: _ctr(L, "home/app", "Deployment", "edge").__setitem__("image", "caddy:latest")),
    ("K2 بصمةٌ أخرى", lambda L: _ctr(L, "home/db", "StatefulSet", "postgres").__setitem__("image", "postgres:17@sha256:" + "0" * 64)),
    ("K3 Secret", lambda L: L["home/app"].append({"kind": "Secret", "metadata": {"name": "x"}})),
    ("K3 قيمةٌ سرّيّة", lambda L: _ctr(L, "home/app", "Deployment", "search")["env"].append({"name": "DATABASE_URL", "value": "postgres://u:p@h/d"})),
    ("K4 تشغيلٌ يقرأُ سرَّ المهاجر", lambda L: _ctr(L, "home/app", "Deployment", "delivery")["envFrom"].append({"secretRef": {"name": "wasla-market-migrate"}})),
    ("K4 migrate يقرأُ سرَّ التشغيل", lambda L: _ctr(L, "home/migrate", "Job", "migrate")["envFrom"].append({"secretRef": {"name": "wasla-market-runtime"}})),
    ("K5 بلا PDB", lambda L: L.__setitem__("cloud/app", [d for d in L["cloud/app"] if not (d.get("kind") == "PodDisruptionBudget" and d["metadata"]["name"] == "search")])),
    ("K5 بلا readiness", lambda L: _ctr(L, "home/app", "Deployment", "marketplace").pop("readinessProbe")),
    ("K6 بلا منعٍ افتراضيّ", lambda L: L.__setitem__("home/app", [d for d in L["home/app"] if d["metadata"].get("name") != "default-deny"])),
    ("K7 NodePort", lambda L: _obj(L, "home/app", "Service", "edge")["spec"].__setitem__("type", "NodePort")),
    ("K7 Ingress إلى خدمة", lambda L: _obj(L, "cloud/app", "Ingress", "wasla-market")["spec"]["rules"][0]["http"]["paths"][0]["backend"]["service"].__setitem__("name", "marketplace")),
    ("K8 بلا restricted", lambda L: _obj(L, "home/app", "Namespace", "wasla-market")["metadata"]["labels"].pop("pod-security.kubernetes.io/enforce")),
    ("K10 خروجٌ إلى 0.0.0.0/0 في cloud/app", lambda L: _db_peer(L, "cloud/app", "app-egress").__setitem__("cidr", "0.0.0.0/0")),
    ("K10 خروجٌ إلى 0.0.0.0/0 في cloud/migrate", lambda L: _db_peer(L, "cloud/migrate", "migrate").__setitem__("cidr", "0.0.0.0/0")),
    ("K10 شبكةٌ حرفيّةٌ تتجاوزُ العنصرَ النائب", lambda L: _db_peer(L, "cloud/app", "app-egress").__setitem__("cidr", "10.0.0.0/24")),
    ("K10 خروجٌ واسعٌ في home", lambda L: _obj(L, "home/app", "NetworkPolicy", "app-egress")["spec"]["egress"].append({"to": [{"ipBlock": {"cidr": "0.0.0.0/0"}}]})),
    ("K9 Job في app", lambda L: L["home/app"].append(copy.deepcopy(_obj(L, "home/migrate", "Job", "migrate")))),
]


def _obj(L, layer, kind, nm):
    key = next(k for k in L if k.endswith(layer))
    return next(d for d in L[key] if d.get("kind") == kind and d["metadata"]["name"] == nm)


def _db_peer(L, layer, nm):
    np = _obj(L, layer, "NetworkPolicy", nm)
    return next(p["ipBlock"] for r in np["spec"]["egress"] for p in r.get("to", []) if (p.get("ipBlock") or {}).get("cidr") == DB_CIDR_PLACEHOLDER)


def _pod(L, layer, kind, nm):
    return pod_spec(_obj(L, layer, kind, nm))


def _ctr(L, layer, kind, nm):
    return _pod(L, layer, kind, nm)["containers"][0]


def main(argv: list[str]) -> int:
    root = Path(argv[1])
    layers = {}
    for arg in argv[2:]:
        layer, path = arg.split("=", 1)
        layers[layer] = [d for d in yaml.safe_load_all(Path(path).read_text(encoding="utf-8")) if d]
    pins = compose_pins(root)
    errs = check(layers, pins)
    for e in errs:
        print(f"  ✗ {e}")
    caught = 0
    for label, mut in MUTATIONS:
        L = copy.deepcopy(layers)
        L = {k.split("overlays/")[-1]: v for k, v in L.items()}
        mut(L)
        if check(L, pins):
            caught += 1
        else:
            print(f"  ✗ طفرةٌ لم تُلتقط: {label}")
    n = sum(len(v) for v in layers.values())
    if not errs:
        print(f"  ✓ kubernetes: {len(layers)} طبقات · {n} كائنًا · K1–K10 سليمة")
    print(f"  {'✓' if caught == len(MUTATIONS) else '✗'} self-test: {caught}/{len(MUTATIONS)} طفراتٍ مُلتقَطة")
    return 0 if not errs and caught == len(MUTATIONS) else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
