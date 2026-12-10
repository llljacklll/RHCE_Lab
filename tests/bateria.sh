#!/usr/bin/env bash
# =====================================================================
# BATERÍA COMPLETA — RHCE_Lab v2.0.1 (revisor pto. 2)
# CONTRATO: toda invocación va por el entrypoint documentado:
#   bash lab.sh exam --ex294 | --random [N] [dif] | --topic <tema> [N] [dif]
# core/exam.sh y core/exam_random.sh son LIBRERÍAS invocadas por lab.sh;
# ejecutarlas directamente es un no-op silencioso (hallazgo DIAG D-C).
# Los TEMAS no viven en current_exam.yml (cada tarea solo lleva
# id+description): se computan cruzando ids con task_pool.yml.
# B0 entorno · B2.5 contrato · B1 sintaxis · B2 YAML · B3 ex294
# B4 modos · B5 LVM · B6 atomicidad · B7 higiene · B8 cierre
# rev r2 (revisión externa): toda generación satisfactoria exige RC=0 —
# una generación fallida no puede validarse leyendo el examen anterior
# que la atomicidad conserva; B6 exige rc!=0 explícito; la higiene
# detecta los temporales reales .exam_new.*/.exam_pre.*; B2 parsea los
# YAML de directorios ocultos (os.walk, p.ej. .github/workflows).
# rev r3 (dictamen del revisor): resumen() reescrito — TOPICS y TEMAS salen
# del mismo cruce ids x banco (el contador ya no es independiente de la
# lista); B3 valida por cruce independiente (cruza()) la lista completa de
# 13 temas (ESPERA13) y deja los 17 ids en el log.
# rev r4 (dictamen final): fail-closed total — B3/B4 sin cruce verificable
# son ko (nunca ok+wn) y el cierre exige ademas WARN=0 para exit 0.
# =====================================================================
set -u
REPO=$(cd "$(dirname "$0")/.." && pwd)
cd "$REPO" || exit 1
OK=0; FALLOS=0; WARN=0
ok(){ OK=$((OK+1)); echo "[OK] $*"; }
ko(){ FALLOS=$((FALLOS+1)); echo "[FALLO] $*"; }
wn(){ WARN=$((WARN+1)); echo "[!] $*"; }
info(){ echo "[info] $*"; }

trap_exit(){
  if ! python3 -c "import yaml,sys; d=yaml.safe_load(open('state/current_exam.yml')); sys.exit(0 if isinstance(d,dict) and d.get('tasks') else 1)" >/dev/null 2>&1; then
    info "cierre: examen vigente inválido; se regenera un ex294"
    timeout 60 bash lab.sh exam --ex294 >/dev/null 2>&1 || true
  fi
}
trap trap_exit EXIT

fld(){ echo "$1" | grep -o "$2=[^ ]*" | head -1 | cut -d= -f2-; }
gen(){ OUT=$(timeout 60 bash lab.sh exam "$@" 2>&1); RC=$?; }

resumen(){
  # FASE D-D r3: REESCRITO. El antiguo imprimia TEMAS con un corte a 70
  # caracteres (','.join(sorted(temas))[:70]): TOPICS=13 (len(temas)) con
  # TEMAS de solo 9 items — el dictamen del revisor lo señalo en B3.
  # Ahora TODO sale del MISMO cruce ids(state/current_exam.yml) x topics
  # (scenarios/task_pool.yml): TOPICS es el tamano de la lista que se
  # muestra y no pueden volver a discrepar. Mismo contrato de campos.
  python3 - <<'PYRES'
import yaml
with open("state/current_exam.yml", encoding="utf-8") as f:
    d = yaml.safe_load(f)
with open("scenarios/task_pool.yml", encoding="utf-8") as f:
    docs = [x for x in yaml.safe_load_all(f) if isinstance(x, dict)]
pool = (docs[-1] if docs else {}).get("tasks", []) or []
mapa = {}
for t in pool:
    if isinstance(t, dict) and t.get("id"):
        mapa[t["id"]] = t.get("topic")
ids = [t.get("id") for t in d.get("tasks", []) if isinstance(t, dict)]
temas = sorted({str(mapa[i]) for i in ids if i in mapa})
malos = sum(1 for i in ids if i not in mapa)
lvm = sum(1 for i in ids if str(i or "").startswith("hard_lvm"))
print("TASKS=%d TOPICS=%d LVM=%d CHECKS=%d TIME=%s ID=%s POOL=%d MAPBAD=%d TEMAS=%s" % (
    len(ids), len(temas), lvm, len(d.get("checks", []) or []), d.get("time_limit"),
    d.get("id"), len(pool), malos, ",".join(temas)))
PYRES
}

poolinfo(){
python3 - <<'PYEOF'
import yaml
from collections import Counter
try:
    p = yaml.safe_load(open('scenarios/task_pool.yml'))
except Exception as e:
    print("POOL_INVALIDO (%s)" % str(e)[:60]); raise SystemExit(1)
if isinstance(p, list):
    pl = p
elif isinstance(p, dict):
    pl = next((v for v in p.values() if isinstance(v, list) and v and isinstance(v[0], dict)), [])
else:
    pl = []
if not pl:
    print("POOL_INVALIDO (sin lista de tareas)"); raise SystemExit(1)
tkey = next((k for k in ('tema', 'topic', 'categoria', 'category', 'tags') if k in pl[0]), None)
c = Counter(str(t.get(tkey)) for t in pl) if tkey else Counter()
print("tareas=%d clave_tema=%s temas=%s claves_tarea=%s" % (
    len(pl), tkey, dict(sorted(c.items())), ','.join(sorted(pl[0].keys()))))
PYEOF
}

tmp_higiene(){
  find state/ -maxdepth 1 -type f \( -name '.exam_new.*' -o -name '.exam_pre.*' -o -name '*tmp*' -o -name '*.swp' -o -name '*partial*' -o -name '*bak*' -o -name 'current_exam.yml.*' -o -name '*.new' -o -name '*nuevo*' \) 2>/dev/null
}

# FASE D-D r3 (dictamen del revisor: B3 decia TOPICS=13 y enumeraba 9 por
# el corte [:70] del resumen antiguo): cruce INDEPENDIENTE del resumen:
# ids(state/current_exam.yml) x topics(scenarios/task_pool.yml). B3 ya no
# valida un contador suelto: valida esta LISTA completa contra ESPERA13
# (los 13 temas con cuota del blueprint, ordenados) y deja los 17 ids
# en el log.
ESPERA13="control_flow,cron,files,firewall,galaxy,packages,repos,selinux,storage,timesync,users,vault,web_lb"
cruza(){
  python3 - <<'PYCRUZA'
import yaml
with open("state/current_exam.yml", encoding="utf-8") as f:
    d = yaml.safe_load(f)
with open("scenarios/task_pool.yml", encoding="utf-8") as f:
    docs = [x for x in yaml.safe_load_all(f) if isinstance(x, dict)]
pool = (docs[-1] if docs else {}).get("tasks", []) or []
mapa = {}
for t in pool:
    if isinstance(t, dict) and t.get("id"):
        mapa[t["id"]] = t.get("topic")
ids = [t.get("id") for t in d.get("tasks", []) if isinstance(t, dict)]
temas = sorted({str(mapa[i]) for i in ids if i in mapa})
malos = sum(1 for i in ids if i not in mapa)
print("CRUZ_TOPICS=%d CRUZ_MALOS=%d CRUZ_TEMAS=%s CRUZ_IDS=%s" % (
    len(temas), malos, ",".join(temas), ",".join(str(i) for i in ids)))
PYCRUZA
}

echo "== B0: entorno =="
info "batería ejecutada en: $REPO"
info "HEAD=$(git rev-parse --short HEAD 2>/dev/null) rama=$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
[ -f lab.sh ] && ok "B0: lab.sh presente en la raíz (entrypoint)" || ko "B0: falta lab.sh en la raíz"
for f in core/exam.sh core/exam_random.sh; do
  [ -x "$f" ] && ok "B0: ejecutable $f ($(stat -c%a "$f"))" || ko "B0: $f sin modo ejecutable"
done
python3 -c 'import yaml' >/dev/null 2>&1 && ok "B0: python3 + PyYAML" || ko "B0: falta PyYAML"
if [ ! -s state/current_exam.yml ]; then
  info "B0: sin examen vigente (clon fresco): se genera un ex294 de arranque"
  timeout 60 bash lab.sh exam --ex294 >/dev/null 2>&1 || true
fi
[ -s state/current_exam.yml ] && ok "B0: state/current_exam.yml existe y no vacío" || ko "B0: falta state/current_exam.yml"
PI=$(poolinfo 2>&1) && ok "B0: banco: $PI" || ko "B0: task_pool.yml: $PI"

echo "== B1: sintaxis (bash -n en todos los .sh) =="
B1F=0
while IFS= read -r f; do
  bash -n "$f" 2>/dev/null || { B1F=$((B1F+1)); ko "B1: sintaxis inválida: $f"; }
done < <(find . -type f -name '*.sh' -not -path './.git/*' | sort)
[ "$B1F" -eq 0 ] && ok "B1: todos los .sh pasan bash -n"

echo "== B2: YAML (todos los .yml/.yaml del repo parsean) =="
B2=$(python3 - <<'PYEOF'
import os, yaml
malos = []
fichs = []
for root, dirs, files in os.walk('.'):
    if '.git' in dirs:
        dirs.remove('.git')
    for f in files:
        if f.endswith(('.yml', '.yaml')):
            fichs.append(os.path.join(root, f))
fichs = sorted(set(fichs))
for f in fichs:
    try:
        list(yaml.safe_load_all(open(f, encoding='utf-8')))
    except Exception as e:
        malos.append('%s :: %s' % (f, str(e).replace('\n', ' ')))
print('YML_TOTAL=%d YML_MALOS=%d' % (len(fichs), len(malos)))
for m in malos:
    print('  MALO ' + m)
PYEOF
)
echo "$B2" | head -1 | grep -q 'YML_MALOS=0' && ok "B2: $(echo "$B2" | head -1) — todos parsean (os.walk incluye dir. ocultos, p.ej. .github/workflows)" || { ko "B2: hay YAML inválidos"; echo "$B2"; }

echo "== B2.5: contrato del entrypoint (lab.sh exam genera de verdad) =="
gen --random 2
R=$(resumen); T=$(fld "$R" TASKS)
if [ "$T" = 2 ] && [ "$RC" = 0 ]; then
  ok "B2.5: bash lab.sh exam --random 2 → $R (entrypoint válido)"
else
  ko "B2.5: 'bash lab.sh exam --random 2' rc=$RC no deja un examen de 2 tareas ($R)"
  echo "     receta de contraste para pegar en el chat:"
  echo "     cd /root/RHCE_Lab && bash lab.sh exam --random 2; echo rc=\$?"
  echo "     python3 -c 'import yaml; print(len(yaml.safe_load(open(\"state/current_exam.yml\"))[\"tasks\"]))'"
  echo "     grep -n 'exam' lab.sh | head -12"
fi

echo "== B3: examen EX294 (17 tareas / 13 temas / 240 min) x3 =="
for i in 1 2 3; do
  gen --ex294
  R=$(resumen)
  T=$(fld "$R" TASKS); L=$(fld "$R" LVM); TM=$(fld "$R" TIME); IDF=$(fld "$R" ID); CK=$(fld "$R" CHECKS)
  TP=$(fld "$R" TOPICS); PL=$(fld "$R" POOL); MB=$(fld "$R" MAPBAD)
  if [ "$RC" = 0 ] && [ "$T" = 17 ] && [ "${L:-9}" -le 1 ] && [ "$TM" = 240 ] && [ "$IDF" = ex294_blueprint ] && [ "${CK:-0}" -gt 0 ]; then
    if [ "${PL:-0}" -gt 0 ] && [ "${MB:-0}" -eq 0 ]; then
      RT=$(fld "$R" TEMAS)
      CR=$(cruza)
      CT=$(fld "$CR" CRUZ_TOPICS); CMB=$(fld "$CR" CRUZ_MALOS); CTT=$(fld "$CR" CRUZ_TEMAS)
      if [ "$TP" = 13 ] && [ "$CT" = 13 ] && [ "$CMB" = 0 ] && [ "$CTT" = "$ESPERA13" ] && [ "$RT" = "$CTT" ]; then
      ok "B3/$i: $R"
      echo "  [info] B3/$i cruce ids x banco: $CT temas, $CMB sin mapear · 17 ids: $(fld "$CR" CRUZ_IDS)"
      else
      ko "B3/$i: resumen TEMAS='$RT' != cruce '$CTT' (esperaba $ESPERA13) · $R"
      fi
    else
      ko "B3/$i: temas NO verificables (POOL=${PL:-0} MAPBAD=${MB:-0}): B3 exige demostrar el cruce 17 ids x 13 temas · $R"
    fi
  else
    ko "B3/$i: rc=$RC · $R · cola: $(echo "$OUT" | grep -v '^[[:space:]]*$' | tail -2 | tr '\n' '|')"
  fi
done

echo "== B4: modos --topic y --random =="
gen --topic cron 3
R=$(resumen); T=$(fld "$R" TASKS); TP=$(fld "$R" TOPICS); TMAS=$(fld "$R" TEMAS); PL=$(fld "$R" POOL); MB=$(fld "$R" MAPBAD)
if [ "$RC" = 0 ] && [ "$T" = 3 ]; then
  if [ "${PL:-0}" -gt 0 ] && [ "${MB:-0}" -eq 0 ] && [ "$TP" = 1 ] && [ "$TMAS" = cron ]; then
    ok "B4: --topic cron 3 → $R"
  else
    ko "B4: --topic cron 3 NO verificable (POOL=${PL:-0} MAPBAD=${MB:-0} TOPICS=${TP:-?} TEMAS=${TMAS:-?}): B4 exige demostrar que el tema es cron · $R"
  fi
else
  ko "B4: --topic cron 3 rc=$RC · $R · cola: $(echo "$OUT" | grep -v '^[[:space:]]*$' | tail -2 | tr '\n' '|')"
fi

gen --topic storage 3
R=$(resumen); T=$(fld "$R" TASKS)
AVISO=$(echo "$OUT" | grep -i 'subsumida' | head -1)
HONESTO=no; echo "$AVISO" | grep -Fq 'repuesta(s): 0/1' && HONESTO=si
if [ "$RC" = 0 ] && [ "$T" = 1 ] && [ "$HONESTO" = si ]; then
  ok "B4: --topic storage 3 → $R (guardián: $AVISO)"
else
  ko "B4: --topic storage 3 rc=$RC · $R · aviso: ${AVISO:-<ninguno>}"
fi
TMPS=$(tmp_higiene)
[ -z "$TMPS" ] && ok "B4: sin temporales tras el guardián de subsumidas" || ko "B4: temporales tras el guardián: $TMPS"

for n in 2 3 3; do
  gen --random $n
  R=$(resumen); T=$(fld "$R" TASKS); L=$(fld "$R" LVM)
  if [ "$RC" = 0 ] && [ "$T" = "$n" ] && [ "${L:-9}" -le 1 ]; then ok "B4: --random $n → $R"; else ko "B4: --random $n rc=$RC · $R"; fi
done
gen --random 3 mixed
R=$(resumen); T=$(fld "$R" TASKS); L=$(fld "$R" LVM)
if [ "$RC" = 0 ] && [ "$T" = 3 ] && [ "${L:-9}" -le 1 ]; then ok "B4: --random 3 mixed → $R"; else ko "B4: --random 3 mixed rc=$RC · $R"; fi

echo "== B5: LVM sin coexistencia (10 aleatorios + 3 storage) =="
for i in $(seq 1 10); do
  gen --random 3
  R=$(resumen); L=$(fld "$R" LVM); T=$(fld "$R" TASKS)
  if [ "$RC" = 0 ] && [ "${L:-9}" -le 1 ] && [ "$T" = 3 ]; then ok "B5/$i: $R"; else ko "B5/$i: rc=$RC · $R"; fi
  TMPS=$(tmp_higiene)
  [ -z "$TMPS" ] || ko "B5/$i: temporales: $TMPS"
done
for i in 1 2 3; do
  gen --topic storage 3
  R=$(resumen); L=$(fld "$R" LVM); T=$(fld "$R" TASKS)
  if [ "$RC" = 0 ] && [ "${L:-9}" -le 1 ] && [ "$T" = 1 ]; then ok "B5/storage-$i: $R"; else ko "B5/storage-$i: rc=$RC · $R"; fi
  TMPS=$(tmp_higiene)
  [ -z "$TMPS" ] || ko "B5/storage-$i: temporales: $TMPS"
done

echo "== B6: atomicidad (sorteo fallido no toca el examen) =="
gen --ex294
SHA_A=$(sha256sum state/current_exam.yml | cut -d' ' -f1)
gen --topic tema_inexistente_xyz_99 2
SHA_B=$(sha256sum state/current_exam.yml | cut -d' ' -f1)
ERRTXT=$(echo "$OUT" | grep -iE 'error|no existe|inexistente|inv[áa]lid|disponib' | head -1)
if [ "$SHA_A" = "$SHA_B" ] && [ "$RC" -ne 0 ]; then
  ok "B6: sorteo fallido rc=$RC y sha256 idéntico → examen anterior INTACTO"
elif [ "$SHA_A" = "$SHA_B" ]; then
  ko "B6: fallo SILENCIOSO: rc=0 con examen intacto (un fallo de generación debe señalar rc!=0)"
else
  ko "B6: sha CAMBIÓ · antes=${SHA_A:0:12} después=${SHA_B:0:12}"
fi
[ -n "$ERRTXT" ] && info "B6: mensaje del generador: $ERRTXT"
R=$(resumen); T=$(fld "$R" TASKS)
[ "$T" = 17 ] && ok "B6: examen vigente tras el fallo: $R" || ko "B6: examen tras el fallo: $R"
TMPS=$(tmp_higiene)
[ -z "$TMPS" ] && ok "B6: sin temporales tras el sorteo fallido" || ko "B6: temporales: $TMPS"

echo "== B7: higiene final =="
TMPS=$(tmp_higiene)
[ -z "$TMPS" ] && ok "B7: state/ sin temporales" || ko "B7: temporales: $TMPS"
PROCS=$(pgrep -f 'lab[.]sh exam|core/exam' 2>/dev/null | tr '\n' ' ')
[ -z "${PROCS// /}" ] && ok "B7: sin procesos residuales de examen" || ko "B7: procesos residuales: $PROCS"

echo "== B8: cierre (deja un examen ex294 válido) =="
gen --ex294
R=$(resumen); T=$(fld "$R" TASKS)
if [ "$RC" = 0 ] && [ "$T" = 17 ]; then ok "B8: examen final ex294 válido: $R"; else ko "B8: rc=$RC · $R"; fi

echo ""
echo "== BATERÍA COMPLETA: OK=$OK FALLOS=$FALLOS WARN=$WARN (HEAD $(git rev-parse --short HEAD 2>/dev/null)) =="
# rev r4 (dictamen final del revisor): cierre fail-closed total. Antes el
# exit dependia solo de FALLOS: un WARN>0 con FALLOS=0 devolvia exit 0 sin
# validar todo lo anunciado. Ahora exit 0 exige FALLOS=0 Y WARN=0: cualquier
# aviso invalida la bateria (salida != 0).
if [ "${FALLOS:-1}" -eq 0 ] && [ "${WARN:-1}" -eq 0 ]; then
  exit 0
fi
exit 1