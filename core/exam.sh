#!/bin/bash
# ------------------------------------------------------------------
# FASE D (v2.0.1): instalacion ATOMICA de current_exam.yml.
# Recibe un temporal YA escrito en el MISMO directorio que
# current_exam.yml, lo valida (existe, no vacio, YAML con tasks y
# checks) y solo entonces lo instala con mv: mismo directorio =>
# mismo filesystem => rename(2) atomico. O entra el examen nuevo
# COMPLETO, o el anterior queda INTACTO; en cualquier fallo se
# borra el temporal y se devuelve 1 sin tocar el examen vigente.
# ------------------------------------------------------------------
_atomic_install_tmp() {
    local _tmp="$1" _modo
    if [ ! -s "$_tmp" ]; then
        rm -f "$_tmp"
        echo -e "${RED}[-] Error: la generacion produjo un fichero vacio; examen anterior intacto.${NC}"
        return 1
    fi
    if ! python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); sys.exit(0 if isinstance(d,dict) and d.get('tasks') and d.get('checks') else 1)" "$_tmp" >/dev/null 2>&1; then
        rm -f "$_tmp"
        echo -e "${RED}[-] Error: el YAML generado no es valido; examen anterior intacto.${NC}"
        return 1
    fi
    _modo="$(stat -c %a "$CURRENT_EXAM_FILE" 2>/dev/null || echo 644)"
    chmod "$_modo" "$_tmp" 2>/dev/null || true
    if ! mv -f "$_tmp" "$CURRENT_EXAM_FILE"; then
        rm -f "$_tmp"
        echo -e "${RED}[-] Error: fallo el rename atomico; examen anterior intacto.${NC}"
        return 1
    fi
    return 0
}

# ============================================================
#  core/exam.sh — flujo de exámenes y cronómetro anti-trampas
# ============================================================
#  RESPONSABILIDAD:
#    Orquestar el flujo COMPLETO del examen de cara al alumno:
#    listar lo que hay, cargarlo en state/, mostrarlo en
#    pantalla y arrancar el cronómetro que lo limita.
#
#  FLUJO DE lab_exam (según el primer argumento):
#    (vacío)             → lista los exámenes disponibles
#    --random [N] [dif]  → genera examen aleatorio y lo GUARDA,
#                          pero NO arranca nada: el reloj no
#                          corre hasta --start. POR QUÉ en dos
#                          pasos: "generar" no es "empezar";
#                          puedes regenerar hasta que te guste
#                          la mezcla sin gastar tiempo de reloj.
#    --start             → reanuda el examen generado: lo
#                          muestra y arranca el cronómetro.
#    easy/exam_001.yml   → estático: lo copia de scenarios/
#                          y lo arranca directamente.
#
#  ESTADO DE UN EXAMEN (todo bajo state/, regenerable):
#    current_exam.yml . el examen ACTIVO (grade.sh lo lee
#                      para saber qué corregir)
#    exam_status.yml .. status: running|expired + start_time
#                      + time_limit. Es LA fuente de verdad
#                      anti-trampas: aunque el cronómetro muera
#                      (reboot, kill), grade.sh re-computa el
#                      tiempo transcurrido desde estos sellos.
#    timer.pid ........ PID del cronómetro en background;
#                      reset_exam_state (utils.sh) lo usa para
#                      matarlo en 'down' y en 'grade'.
#
#  DOBLE BARRERA ANTI-TRAMPAS (defensa en profundidad):
#    1. El cronómetro (_start_timer): subshell en background
#       que, al expirar, invierte status: running → expired.
#    2. grade.sh: re-computa el transcurrido desde los sellos
#       de exam_status.yml y bloquea si se pasó.
#    Ninguna depende de la otra: matar el cronómetro no
#    regala ni un minuto extra.
# ============================================================

function lab_exam() {
    # state/ es prerrequisito de todo lo que sigue (allí viven
    # current_exam.yml y exam_status.yml).
    ensure_state_dir
    local mode="$1"

    # ---------- Sin argumentos: listar exámenes ----------
    if [ -z "$mode" ]; then
        _list_available_exams
        return
    fi

    # ---------- --random [N] [dif]: generar y guardar ----------
    # Dos fases a propósito: generar NO toca el estado de
    # cronómetro (solo escribe current_exam.yml).
    if [ "$mode" = "--random" ]; then
        shift
        # Tras el shift, $1/$2 son los argumentos de --random
        # (número y/o dificultad, en cualquier orden: el swap
        # lo hace generate_random_exam).
        if generate_random_exam "$1" "${2:-mixed}"; then
            # FIX B2 (bug webui #2): un examen nuevo nace SIN cronómetro.
            # Antes 'generate' no tocaba exam_status.yml y un timer viejo
            # (running o expired) sobrevivía al examen nuevo: el reloj
            # seguía "por donde iba" y un expired viejo bloqueaba el
            # grade del examen nuevo indefinidamente. Ahora se mata el
            # cronómetro anterior y se limpia el estado; sin fichero de
            # estado, grade.sh corrige en modo práctica libre hasta un
            # --start explícito (semántica ya documentada en grade.sh).
            _stop_timer
            rm -f "$EXAM_STATUS_FILE"
            echo ""
            echo -e "${YELLOW}=========================================${NC}"
            echo -e "${CYAN}[!] Examen guardado en: state/current_exam.yml${NC}"
            echo -e "${CYAN}[!] Cronómetro anterior detenido y estado limpiado.${NC}"
            echo -e "${CYAN}[!] Para comenzar el examen y el cronómetro:${NC}"
            echo -e "${GREEN}    ./lab.sh exam --start${NC}"
            echo -e "${YELLOW}=========================================${NC}"
        fi
        return
    fi

    # ---------- --topic <tema> [N] [dif]: práctica por tema ----------
    # FASE B v2.0.1: como --random pero filtrando el banco por el
    # campo topic (FASE A). Genera y limpia el estado SIN cronómetro:
    # grade corrige en modo práctica libre (sin exam_status.yml).
    # Con tema vacío lista el catálogo; ./lab.sh exam --start convierte
    # la práctica en cronometrada (usa el time_limit del examen).
    if [ "$mode" = "--topic" ]; then
        shift || true
        local tp="${1:-}"
        if [ -z "$tp" ]; then
            _list_practice_topics
            return
        fi
        # Saneado estricto: el tema viaja dentro de un heredoc SIN
        # comillas en exam_random.sh ($topic expande dentro del python).
        if ! [[ "$tp" =~ ^[a-z][a-z_0-9]*$ ]] || [ ${#tp} -gt 40 ]; then
            echo -e "${RED}[-] Tema invalido: $tp (usa: ./lab.sh exam --topic para ver el catalogo)${NC}"
            exit 1
        fi
        shift || true
        local n="${1:-3}"
        local d="${2:-mixed}"
        # swap propio (con orden fijo [N] [dif]; el del --random
        # tiene la verruga documentada del default mixed)
        case "$n" in
            easy|medium|hard|mixed) d="$n"; n=3 ;;
        esac
        if ! [[ "$n" =~ ^[0-9]+$ ]] || [ "$n" -lt 1 ]; then
            echo -e "${RED}[-] Numero de tareas invalido: $n${NC}"
            exit 1
        fi
        if generate_random_exam "$n" "$d" "$tp"; then
            _stop_timer
            rm -f "$EXAM_STATUS_FILE"
            echo ""
            echo -e "${YELLOW}=========================================${NC}"
            echo -e "${CYAN}[!] Práctica de '$tp' guardada en state/current_exam.yml${NC}"
            echo -e "${CYAN}[!] Sin cronómetro: resuelve en ansible/playbooks/ y corrige con:${NC}"
            echo -e "${GREEN}    ./lab.sh grade${NC}"
            echo -e "${CYAN}[!] ¿La quieres cronometrada? ./lab.sh exam --start${NC}"
            echo -e "${YELLOW}=========================================${NC}"
        fi
        return
    fi

    # ---------- --ex294: simulacro completo (blueprint FASE C) ----------
    # FASE C v2.0.1: genera el blueprint EX294 (17 tareas / 240 min
    # con cuotas por tema) en state/current_exam.yml SIN cronómetro
    # (mismas semánticas B2: un examen nuevo nace sin reloj).
    # ./lab.sh exam --start arranca el cronómetro de 240 min y
    # grade bloqueará si expira (anti-trampas, como un examen real).
    if [ "$mode" = "--ex294" ]; then
        require_file_exists "$TASK_POOL_FILE" "No existe task_pool.yml"
        require_pyyaml "exam --ex294"
        if ! python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); sys.exit(0 if isinstance(d,dict) and d else 1)" "$TASK_POOL_FILE" >/dev/null 2>&1; then
            echo -e "${RED}[-] task_pool.yml no es YAML valido; no se genera el simulacro.${NC}"
            echo -e "${YELLOW}    Diagnostico completo: core/valida_banco.sh${NC}"
            exit 1
        fi
        echo -e "${CYAN}[+] Generando simulacro EX294 (blueprint: 17 tareas / 240 min)...${NC}"
        _build_ex294_exam
        if [ ! -s "$CURRENT_EXAM_FILE" ]; then echo -e "${RED}[-] Error: Python no genero el simulacro.${NC}"; exit 1; fi
        _stop_timer
        rm -f "$EXAM_STATUS_FILE"
        echo ""
        echo -e "${YELLOW}=========================================${NC}"
        echo -e "${CYAN}[!] Simulacro EX294 guardado en state/current_exam.yml ($(grep -c '^- id:' "$CURRENT_EXAM_FILE") tareas / $(grep -c 'task_id:' "$CURRENT_EXAM_FILE") checks)${NC}"
        echo -e "${CYAN}[!] Sin cronómetro todavía. Para el simulacro cronometrado:${NC}"
        echo -e "${GREEN}    ./lab.sh exam --start${NC}"
        echo -e "${YELLOW}=========================================${NC}"
        return
    fi

    # ---------- --start: reanudar el examen generado ----------
    # Reutiliza current_exam.yml; si no existe es que no se
    # hizo --random antes (o el estado lo limpió un down/grade).
    if [ "$mode" = "--start" ]; then
        if [ ! -f "$CURRENT_EXAM_FILE" ]; then
            echo -e "${RED}Error: No hay examen activo.${NC}"
            exit 1
        fi
    else
        # ---------- estático: copiar desde scenarios/ ----------
        # $mode trae la ruta RELATIVA a scenarios/
        # ("easy/exam_001.yml"). Se COPIA (no se referencia):
        # a partir de aquí state/current_exam.yml es el punto
        # único de verdad aunque el original cambie después.
        local exam_path="$SCENARIOS_DIR/$mode"
        require_file_exists "$exam_path" "No se encontró el examen"
        # FASE D: instalacion atomica del examen predefinido: copia a un
        # temporal del MISMO directorio, validacion y rename. Nunca queda
        # un examen a medias ni un cp sin comprobar sobre el vigente.
        _PRE_TMP="$(mktemp "$(dirname "$CURRENT_EXAM_FILE")/.exam_pre.XXXXXX")" || { echo -e "${RED}[-] Error: mktemp fallo; examen anterior intacto.${NC}"; exit 1; }
        if ! cp -f "$exam_path" "$_PRE_TMP" || ! _atomic_install_tmp "$_PRE_TMP"; then
            rm -f "$_PRE_TMP" 2>/dev/null
            echo -e "${RED}[-] Error: no se pudo instalar el examen predefinido; examen anterior intacto.${NC}"
            exit 1
        fi
    fi

    # Empezar un examen implica ejecutar playbooks contra los
    # nodos: sin el lab levantado no tiene sentido seguir.
    require_control_running

    # ---------- V-2 (14C-b): guardianes antes del parseo ----------
    # Si el parseo de abajo muere (PyYAML ausente o YAML corrupto),
    # py_out llega vacio y el 'read' reparte tres cadenas vacias:
    # el heredoc de exam_status.yml (unas lineas mas abajo) escribiria
    # un status "running" medio arrancado y sin cronometro. Dos
    # cortes LIMPIOS antes de tocar estado:
    #   1. require_pyyaml: python3 + PyYAML presentes, con mensaje
    #      accionable en vez de traceback.
    #   2. pre-flight: YAML parseable, NO vacio y raiz mapping
    #      (dictamen #8: una lista/escalar pasaria safe_load y romperia
    #      d.get mas abajo -> half-start). Cubre
    #      el caso --start y el residuo vacio que deja un --random
    #      fallido (el [ -f ] de --start acepta ficheros vacios).
    require_pyyaml "exam"
    if ! python3 -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); sys.exit(0 if isinstance(d,dict) and d else 1)" "$CURRENT_EXAM_FILE" >/dev/null 2>&1; then
        echo -e "${RED}Error: $CURRENT_EXAM_FILE no es YAML valido (o vacio); no se inicia el examen.${NC}"
        echo -e "${YELLOW}       Vuelve a generarlo: ./lab.sh exam --random${NC}"
        exit 1
    fi

    # ---------- Parsear metadatos (difficulty|title|tiempo) ----------
    # Python (PyYAML) extrae los tres campos y los devuelve
    # SEPARADOS POR | en una sola línea: una sola llamada
    # en vez de tres greps (el YAML tiene estructura anidada
    # y safe_load es más fiable que parsearlo a mano).
    # El heredoc va SIN comillas → $CURRENT_EXAM_FILE expande
    # en bash antes de entrar en Python.
    local py_out
    py_out=$(python3 << PYEOF
import yaml
with open("$CURRENT_EXAM_FILE") as f: d = yaml.safe_load(f)
print(f"{d.get('difficulty','unknown')}|{d.get('title','Sin título')}|{d.get('time_limit',0)}")
PYEOF
)
    # IFS='|' + read: reparte la línea en las tres variables.
    # El here-string <<< evita consumir el stdin del script
    # (un pipe lo cerraría para futuros comandos).
    local difficulty title time_limit
    IFS='|' read -r difficulty title time_limit <<< "$py_out"

    # ---------- FIX B3: no reiniciar un cronómetro en marcha ----------
    # 'exam --start' era reiniciable en silencio: un segundo arranque
    # sobreescribía start_time y el reloj volvía a cero sin aviso (era
    # el doble clic accidental de la web). Se rechaza mientras exista
    # un examen corriendo; 'expired' SÍ permite reiniciar (vía de
    # recuperación natural, verificada en el repro del propietario).
    if [ -f "$EXAM_STATUS_FILE" ]; then
        local st s_start s_limit elapsed
        st=$(grep "^status:" "$EXAM_STATUS_FILE" | awk '{print $2}')
        if [ "$st" = "running" ]; then
            s_start=$(grep "^start_time:" "$EXAM_STATUS_FILE" | awk '{print $2}')
            s_limit=$(grep "^time_limit:" "$EXAM_STATUS_FILE" | awk '{print $2}')
            elapsed=0
            if [[ "$s_start" =~ ^[0-9]+$ ]]; then
                elapsed=$(( ($(date +%s) - s_start) / 60 ))
            fi
            echo -e "${RED}Error: ya hay un examen en marcha (lleva ${elapsed} min de ${s_limit:-?}).${NC}"
            echo -e "${YELLOW}       Corrígelo con ./lab.sh grade o espera a que expire antes de iniciar otro.${NC}"
            exit 1
        fi
    fi

    # ---------- Escribir el estado (arranca el reloj lógico) ----------
    # date +%s = epoch en segundos: robusto ante reboots y
    # cambios de hora. Este fichero es en quien confía grade.
    local start_time
    start_time=$(date +%s)
    cat > "$EXAM_STATUS_FILE" << STATUSEOF
status: running
start_time: $start_time
time_limit: $time_limit
STATUSEOF

    # ---------- Mostrar el examen por pantalla ----------
    # clear -x limpia SIN borrar el scrollback (la salida
    # previa de la sesión sigue accesible hacia arriba).
    clear -x
    print_banner
    _print_exam_header "$difficulty" "$time_limit" "$title"
    _print_exam_tasks "$CURRENT_EXAM_FILE"
    _print_exam_instructions "$mode"

    # ---------- Lanzar cronómetro en segundo plano ----------
    # Solo si time_limit es numérico > 0: un examen sin
    # tiempo es práctica libre (sin reloj, y grade tampoco
    # bloqueará porque elapsed nunca supera a 0).
    if [[ "$time_limit" =~ ^[0-9]+$ ]] && [ "$time_limit" -gt 0 ]; then
        _start_timer "$time_limit"
    fi
}

# ------------------------------------------------------------
# _list_available_exams → menú de exámenes y comandos
# El find excluye task_pool.yml: el BANCO de tareas no es un
# examen (es la materia prima de los aleatorios). El sed
# recorta el prefijo para mostrar "easy/exam_001.yml", el
# formato exacto que lab_exam acepta como argumento.
# ------------------------------------------------------------
function _list_available_exams() {
    echo -e "${CYAN}[+] Exámenes disponibles:${NC}"
    find "$SCENARIOS_DIR" -name "*.yml" -type f ! -name "task_pool.yml" \
        | sed "s|$SCENARIOS_DIR/||"
    echo ""
    echo -e "${CYAN}[+] Comandos de examen:${NC}"
    echo "  ./lab.sh exam --random [N] [easy|medium|hard|mixed]  (Genera y guarda)"
    echo "  ./lab.sh exam --topic <tema> [N] [dif]  (Práctica por tema; sin tema lista el catálogo)"
    echo "  ./lab.sh exam --ex294                  (Simulacro completo: 17 tareas / 240 min)"
    echo "  ./lab.sh exam --start                   (Muestra y arranca cronómetro)"
    echo "  ./lab.sh exam easy/exam_001.yml          (Carga estática directamente)"
}

# ------------------------------------------------------------
# _list_practice_topics → catálogo de temas del banco (FASE B)
# ./lab.sh exam --topic (sin tema): lista los temas con conteos.
# Solo lectura del pool; PyYAML exigido (V-2: corte accionable).
# ------------------------------------------------------------
# ------------------------------------------------------------
# _build_ex294_exam → blueprint EX294 (FASE C v2.0.1)
# Simulacro completo con cuotas fijas por tema sobre el banco
# (FASE A): 17 tareas / 240 min, ordenadas easy→hard. Escribe
# DIRECTAMENTE state/current_exam.yml (scenarios/ queda
# intocable, mismo patrón que generate_random_exam). Sin
# entrada del usuario → no hay superficie de inyección.
# Si un tema no llega a cuota: avisa y cubre con lo que hay.
# ------------------------------------------------------------
function _build_ex294_exam() {
    # FASE D (v2.0.1): generacion ATOMICA. El heredoc de abajo NO
    # toca current_exam.yml: escribe en un temporal DEL MISMO
    # DIRECTORIO (mismo filesystem => el mv final es un rename
    # atomico). Antes limpia temporales huerfanos (p.ej. de un
    # SIGKILL). El examen vigente jamas se trunca.
    # NOTA (revision r2, condicion del revisor): sin serializacion (flock
    # diferido a v2.0.2) la limpieza de temporales de arriba puede borrar el
    # temporal de una generacion CONCURRENTE: la instalacion atomica del
    # examen vigente se mantiene, pero la generacion concurrente NO esta
    # garantizada.
    _EXAM_DIR="$(dirname "$CURRENT_EXAM_FILE")"
    rm -f "${_EXAM_DIR}"/.exam_new.* "${_EXAM_DIR}"/.exam_pre.* 2>/dev/null || true
    _EXAM_TMP="$(mktemp "${_EXAM_DIR}/.exam_new.XXXXXX")" || { echo -e "${RED}[-] Error: mktemp fallo en ${_EXAM_DIR}; examen anterior intacto.${NC}"; exit 1; }
    python3 << PYEOF3 > "$_EXAM_TMP"
import yaml, random, sys
try:
    with open("$TASK_POOL_FILE", encoding="utf-8") as f:
        docs = [d for d in yaml.safe_load_all(f) if isinstance(d, dict)]
    pool = docs[-1] if docs else {}
except Exception as e:
    print(f"ERROR: {e}", file=sys.stderr); sys.exit(1)
tasks = pool.get("tasks", [])
if not tasks: print("ERROR: No hay tareas", file=sys.stderr); sys.exit(1)
if not any(t.get("topic") for t in tasks):
    print("ERROR: banco sin campo topic (aplica la FASE A de v2.0.1)", file=sys.stderr); sys.exit(1)
# FASE D-B (revisor pto.3): hard_lvm_vg y hard_lvm_full persiguen el
# MISMO objetivo (vg_<nodo>); coexistir en un examen seria puntuar dos
# veces un mismo VG. Cuota storage 2->1 (nunca coexisten) y cron 1->2
# para conservar el total de 17 tareas del blueprint.
CUOTAS = {"packages": 2, "users": 2, "vault": 2, "storage": 1, "cron": 2,
          "selinux": 1, "files": 1, "repos": 1, "galaxy": 1, "timesync": 1,
          "firewall": 1, "web_lb": 1, "control_flow": 1}  # total 17
por_topic = {}
for t in tasks:
    por_topic.setdefault(str(t.get("topic") or ""), []).append(t)
sin = por_topic.get("", [])
if sin:
    print(f"[!] Aviso: {len(sin)} tareas sin topic en el banco", file=sys.stderr)
seleccion = []
for tema, cuota in CUOTAS.items():
    disp = por_topic.get(tema, [])
    if not disp:
        print(f"[!] Aviso: el banco no tiene tareas del tema '{tema}' (cuota {cuota} sin cubrir)", file=sys.stderr)
        continue
    if len(disp) < cuota:
        print(f"[!] Aviso: solo hay {len(disp)} de '{tema}' (cuota {cuota}); se cubre con las que hay", file=sys.stderr)
        seleccion.extend(disp)
    else:
        seleccion.extend(random.sample(disp, cuota))
if not seleccion: print("ERROR: no se pudo cubrir ninguna cuota", file=sys.stderr); sys.exit(1)
# FASE D-B: guardián defensivo — por si el banco creciera y una cuota
# futura volviera a juntarlas: la subsumida se descarta SIEMPRE con
# aviso (nunca ambas en el mismo examen). El blueprint NO repone: el aviso
# (r2, pto. 4) lo declara y da la cifra de tareas que quedan.
subsumidas = {"hard_lvm_vg": "hard_lvm_full"}
ids_sel = {t["id"] for t in seleccion}
redundantes = [t["id"] for t in seleccion if subsumidas.get(t["id"]) in ids_sel]
if redundantes:
    seleccion = [t for t in seleccion if subsumidas.get(t["id"]) not in ids_sel]
    print("[!] Aviso: descartada(s) tarea(s) subsumida(s): " + ", ".join(redundantes) +
          "; sin reposicion en el blueprint: quedan " + str(len(seleccion)) + " tareas", file=sys.stderr)
orden = {"easy": 0, "medium": 1, "hard": 2}
seleccion.sort(key=lambda t: (orden.get(str(t.get("difficulty", "easy")).lower(), 1), t["id"]))
exam = {"id": "ex294_blueprint", "difficulty": "ex294", "title": "Simulacro EX294 (blueprint v2.0.1)", "time_limit": 240, "tasks": [], "checks": []}
for t in seleccion:
    exam["tasks"].append({"id": t["id"], "description": t["description"]})
    for c in t.get("checks", []):
        item = {"task_id": t["id"]}; item.update(c); exam["checks"].append(item)
print(yaml.dump(exam, default_flow_style=False, sort_keys=False, width=1000, allow_unicode=True))
PYEOF3
    # FASE D: el temporal ya esta completo: validar (existe, no vacio,
    # YAML con tasks y checks) e instalar con rename atomico. Si algo
    # falla, se borra el temporal y el examen anterior ni se ha tocado.
    _atomic_install_tmp "$_EXAM_TMP" || exit 1
}

function _list_practice_topics() {
    require_pyyaml "exam --topic"
    echo -e "${CYAN}[+] Temas del banco (uso: ./lab.sh exam --topic <tema> [N] [dif]):${NC}"
    python3 - "$TASK_POOL_FILE" <<'PYTOPICS'
import sys
from collections import Counter
import yaml
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        docs = [d for d in yaml.safe_load_all(f) if isinstance(d, dict)]
    tasks = docs[-1].get("tasks") if docs else None
except Exception:
    tasks = None
if not isinstance(tasks, list) or not tasks:
    print("[-] banco ilegible (diagnostico: core/valida_banco.sh)")
    sys.exit(0)
cnt = Counter(str(t.get("topic")) for t in tasks if isinstance(t, dict) and t.get("topic"))
sin = sum(1 for t in tasks if isinstance(t, dict) and not t.get("topic"))
if not cnt:
    print("[-] el banco no tiene campo topic (aplica la FASE A de v2.0.1)")
    sys.exit(0)
for k, v in sorted(cnt.items()):
    print("    %-14s %d tarea(s)" % (k, v))
if sin:
    print("    (%d tarea(s) sin topic)" % sin)
PYTOPICS
    echo ""
}

# ------------------------------------------------------------
# _print_exam_header <dificultad> <minutos> <título>
# Puramente cosmético: la "portada" del examen. $1/$2/$3
# respetan el orden de la llamada de lab_exam.
# ------------------------------------------------------------
function _print_exam_header() {
    echo -e "${YELLOW}=========================================${NC}"
    echo -e "${RED}   RHCE PRACTICE EXAM${NC}"
    echo -e "${YELLOW}=========================================${NC}"
    echo -e " Dificultad : $1"
    echo -e " Tiempo     : $2 minutos"
    echo -e " Título     : $3"
    echo -e "${YELLOW}=========================================${NC}"
}

# ------------------------------------------------------------
# _print_exam_tasks <fichero_yaml> → lista las tareas
# Lee el examen con PyYAML e imprime cada descripción.
# `or ""` blinda contra una description ausente; rstrip()
# quita blancos finales para que la lista salga pareja.
# Heredoc sin comillas → $1 expande en bash (la ruta).
# ------------------------------------------------------------
function _print_exam_tasks() {
    echo -e "${CYAN}TAREAS:${NC}"
    python3 << PYEOF2
import yaml
with open("$1") as f: d = yaml.safe_load(f)
for t in d.get("tasks", []):
    print("  *", str(t.get("description") or "").rstrip())
PYEOF2
}

# ------------------------------------------------------------
# _print_exam_instructions <modo> → cómo trabajar el examen
# La línea "Atascado?" apunta a soluciones/<task_id>.yml:
# la solución de referencia existe para cada tarea, pero
# consultarla es ya autoevaluación, no práctica. El $1 (el
# modo) no se usa dentro: es un gancho para futuras
# variantes (p.ej. más instrucciones en los aleatorios).
# ------------------------------------------------------------
function _print_exam_instructions() {
    echo -e "${CYAN}INSTRUCCIONES:${NC}"
    echo "  1. Escribe tu playbook en ansible/playbooks/ (ej: mi_solucion.yml)"
    echo "  2. Ejecútalo:   ./lab.sh run mi_solucion.yml"
    echo "     Con vault:   ./lab.sh run --vault mi_solucion.yml"
    echo "  3. Corrige con: ./lab.sh grade"
    echo "  Atascado? Solución de referencia: soluciones/<task_id>.yml"
    echo ""
    echo "  El cronómetro corre en segundo plano. Si el tiempo"
    echo "  expira, la corrección queda BLOQUEADA (anti-trampas)."
    echo -e "${YELLOW}=========================================${NC}"
    echo ""
}

# ------------------------------------------------------------
# _stop_timer → mata el cronómetro en background si sigue vivo
#   Única fuente de verdad de la limpieza del timer. La usa
#   _start_timer (solo puede haber un cronómetro) y, desde el
#   FIX B2, también el --random: un examen nuevo nace sin reloj.
# ------------------------------------------------------------
function _stop_timer() {
    if [ -f "$TIMER_PID_FILE" ]; then
        # hijos primero (sleep del timer anterior), luego el padre:
        # el kill del padre deja el sleep como huerfano
        pkill -P "$(cat "$TIMER_PID_FILE")" 2>/dev/null || true
        kill "$(cat "$TIMER_PID_FILE")" 2>/dev/null || true
        rm -f "$TIMER_PID_FILE"
    fi
}

# ------------------------------------------------------------
# _start_timer <minutos>
#   Cronómetro en background: al expirar marca el examen como
#   'expired' en exam_status.yml (grade.sh lo bloqueará).
#   Guarda su PID en timer.pid para que reset_exam_state
#   (invocado por 'down' y 'grade') pueda matarlo.
#
#   HISTORIA (bug corregido): una versión anterior llamaba aquí
#   a reset_exam_state, que BORRABA el examen y el estado
#   recién escritos (grade moriría con "No hay examen
#   activo"). Ahora solo se mata el cronómetro ANTERIOR, si
#   existiera, sin tocar el estado.
#
#   POR QUÉ una subshell & y no cron/at: no necesita root ni
#   persistencia — su única misión es voltear un flag tras N
#   minutos. Sobrevive al exit de lab.sh (bash no manda
#   SIGHUP a los hijos de un script), pero NO a un reboot de
#   la máquina: por eso grade re-verifica con los sellos.
# ------------------------------------------------------------
function _start_timer() {
    local minutes="$1"

    # Mata un cronómetro anterior si sigue vivo: solo puede
    # haber uno; ocurre si se arranca un segundo examen sin
    # pasar por down/grade entre medias.
    _stop_timer

    # Subshell en background: duerme todo el examen y, al
    # despertar, invierte status: running → expired. Si el
    # fichero ya no existe (examen limpiado), no hace nada y
    # muere en silencio.
    (
        sleep $((minutes * 60))
        if [ -f "$EXAM_STATUS_FILE" ]; then
            sed -i 's/status: running/status: expired/' "$EXAM_STATUS_FILE"
        fi
    ) &
    # $! = PID del último proceso lanzado en background (la
    # subshell). Se guarda para poder matarlo sin rastrear ps.
    echo $! > "$TIMER_PID_FILE"

    echo -e "${GREEN}[+] Cronómetro iniciado: ${minutes} minutos.${NC}"
    echo -e "${GREEN}[+] Examen iniciado. ¡A trabajar!${NC}"
}
