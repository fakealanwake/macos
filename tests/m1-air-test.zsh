#!/bin/zsh
# Системный тест MacBook Air M1.
# Запуск на самом Mac:  zsh m1-air-test.zsh

emulate -R zsh
setopt NO_NOMATCH PIPE_FAIL

typeset -g SCRIPT_DIR="${0:A:h}"
typeset -g MINUTES=10
typeset -g ASSUME_YES=0
typeset -g INTERACTIVE=0
typeset -g REPORT=""
typeset -g CLEANED=0
typeset -g PM_PID=""
typeset -g SPEED_FILE=""
typeset -g MEM_CHECKED=0
typeset -g MEM_SWAP_BEFORE=""
typeset -g B_OK=0
typeset -g ON_AC=0
typeset -g MODEL="" CHIP="" NCPU=0 MEM_GB="" OSVER="" SERIAL="" GPU_CORES=""
typeset -g BAT_BLOB=""
typeset -g B_CYCLES="" B_DESIGN="" B_FULL="" B_NOM="" B_NOW="" B_PCT=""
typeset -g B_MV="" B_AMP="" B_TEMP_C="" B_WATTS="" B_HEALTH="" B_HEALTH_SRC=""
typeset -g B_COND_RAW="" B_COND_RU="" B_MODE=""
typeset -ga STRESS_PIDS
typeset -ga T_AT T_TEMP T_GPU T_P T_E T_WATT T_PRESS
typeset -gA VERDICT DETAIL
STRESS_PIDS=()

[[ -t 1 ]] && INTERACTIVE=1

typeset -g C_RESET="" C_BOLD="" C_DIM="" C_RED="" C_GREEN="" C_YELLOW="" C_CYAN=""
if (( INTERACTIVE )); then
  C_RESET=$'\e[0m'
  C_BOLD=$'\e[1m'
  C_DIM=$'\e[2m'
  C_RED=$'\e[31m'
  C_GREEN=$'\e[32m'
  C_YELLOW=$'\e[33m'
  C_CYAN=$'\e[36m'
fi

typeset -g RULE
RULE=$(printf '%.0s─' {1..60})

die() {
  print -r -- "$1" >&2
  exit 1
}

comma() {
  print -r -- "${1//./,}"
}

fmt_mmss() {
  local t=${1:-0}
  printf '%02d:%02d' $((t / 60)) $((t % 60))
}

worse() {
  local a="$1" b="$2"
  if [[ "$a" == "проблема" || "$b" == "проблема" ]]; then
    print -r -- "проблема"
  elif [[ "$a" == "внимание" || "$b" == "внимание" ]]; then
    print -r -- "внимание"
  elif [[ "$a" == "норма" || "$b" == "норма" ]]; then
    print -r -- "норма"
  else
    print -r -- "не было"
  fi
}

emit() {
  local plain="$1" colored="${2:-$1}"
  if (( INTERACTIVE )); then
    printf '%s\n' "$colored"
  else
    printf '%s\n' "$plain"
  fi
  if [[ -n "${REPORT:-}" ]]; then
    print -r -- "$plain" >> "$REPORT"
  fi
}

row() {
  local label="$1" value="$2" tag="${3:-}"
  local plain colored c
  if [[ -n "$tag" ]]; then
    plain=$(printf '  %-20s %-18s %s' "$label" "$value" "$tag")
    c="$C_DIM"
    case "$tag" in
      норма) c="$C_GREEN" ;;
      внимание) c="$C_YELLOW" ;;
      проблема) c="$C_RED" ;;
    esac
    colored=$(printf '  %-20s %-18s %s%s%s' "$label" "$value" "$c" "$tag" "$C_RESET")
  else
    plain=$(printf '  %-20s %s' "$label" "$value")
    colored="$plain"
  fi
  emit "$plain" "$colored"
}

note() {
  emit "  $1" "  ${C_DIM}$1${C_RESET}"
}

heading() {
  emit ""
  emit "$1" "${C_BOLD}$1${C_RESET}"
  emit "$RULE" "${C_DIM}${RULE}${C_RESET}"
}

spin() {
  (( INTERACTIVE )) && printf '\r  %s%s%s\033[K' "$C_DIM" "$1" "$C_RESET"
}

spin_clear() {
  (( INTERACTIVE )) && printf '\r\033[K'
}

confirm() {
  (( ASSUME_YES )) && return 0
  if [[ ! -t 0 ]]; then
    print -r -- "  Нет терминала, чтобы спросить подтверждение. Добавьте --yes."
    return 1
  fi
  local answer
  printf '\n  %s\n  Продолжить? [д/н] ' "$1"
  read -r answer || return 1
  [[ "$answer" == [дДyY] ]]
}

reset_results() {
  local k
  for k in model battery cpu memory disk sleep manual; do
    VERDICT[$k]="не было"
    DETAIL[$k]="—"
  done
  MEM_CHECKED=0
  MEM_SWAP_BEFORE=""
  B_OK=0
}

begin_report() {
  [[ -n "$REPORT" ]] && return 0
  local dir stamp
  dir="${SCRIPT_DIR}/reports"
  mkdir -p "$dir" 2>/dev/null || dir="${HOME}/macOS_test/reports"
  mkdir -p "$dir" || die "Не удалось создать папку для отчёта."
  stamp=$(date +%Y%m%d-%H%M%S)
  REPORT="${dir}/m1-air-${stamp}.txt"
  : > "$REPORT"
}

bnum() {
  perl -ne 'if (/"'"$1"'" = (-?\d+)/) { print $1; exit }' <<< "$BAT_BLOB"
}

bword() {
  perl -ne 'if (/"'"$1"'" = ([A-Za-z]+)/) { print $1; exit }' <<< "$BAT_BLOB"
}

read_ioreg_battery() {
  B_OK=0
  ON_AC=0
  B_MODE=""
  B_WATTS=""
  B_TEMP_C=""
  B_PCT=""
  BAT_BLOB=$(ioreg -rn AppleSmartBattery 2>/dev/null || true)
  [[ -n "$BAT_BLOB" ]] || return 1

  B_CYCLES=$(bnum CycleCount)
  B_DESIGN=$(bnum DesignCapacity)
  B_FULL=$(bnum AppleRawMaxCapacity)
  B_NOM=$(bnum NominalChargeCapacity)
  B_NOW=$(bnum AppleRawCurrentCapacity)
  B_MV=$(bnum Voltage)
  B_AMP=$(bnum Amperage)
  local raw_t
  raw_t=$(bnum Temperature)
  [[ "$(bword ExternalConnected)" == "Yes" ]] && ON_AC=1
  local charging=0
  [[ "$(bword IsCharging)" == "Yes" ]] && charging=1

  local base="$B_NOM"
  [[ -z "$base" ]] && base="$B_FULL"
  if [[ -n "$B_NOW" && -n "$base" && "$base" != "0" ]]; then
    B_PCT=$(awk -v c="$B_NOW" -v m="$base" 'BEGIN {
      p = c / m * 100
      if (p > 100 && p < 110) p = 100
      if (p < 0) p = 0
      printf "%.0f", p
    }')
  fi
  if [[ -n "$raw_t" ]]; then
    B_TEMP_C=$(awk -v t="$raw_t" 'BEGIN {
      c = t + 0
      if (c > 200) c = t / 10 - 273.15
      if (c < 0 || c > 120) exit
      printf "%.1f", c
    }')
  fi
  if [[ -n "$B_AMP" && -n "$B_MV" ]]; then
    B_WATTS=$(awk -v a="$B_AMP" -v v="$B_MV" 'BEGIN {
      if (a < 0) a = -a
      printf "%.1f", a * v / 1000000
    }')
    if (( charging )); then
      B_MODE="заряд"
    elif [[ -n "$B_AMP" ]] && (( B_AMP < -50 )); then
      B_MODE="разряд"
    elif [[ "$B_WATTS" == "0.0" || "$B_WATTS" == "0" ]]; then
      B_MODE="покой"
    elif (( ON_AC )); then
      B_MODE="от сети"
    else
      B_MODE="разряд"
    fi
  fi
  B_OK=1
  return 0
}

read_profiler_health() {
  spin "читаю состояние батареи…"
  local xml cap cond calc base
  xml=$(system_profiler -xml SPPowerDataType 2>/dev/null || true)
  spin_clear
  cap=$(print -r -- "$xml" | perl -ne 'if (/maximum_capacity<\/key>\s*<(?:string|integer)>([^<%]+)/) { print $1; exit }')
  cap="${cap//%/}"
  cap="${cap// /}"
  cond=$(print -r -- "$xml" | perl -ne 'if (/sppower_battery_health<\/key>\s*<string>([^<]+)/) { print $1; exit }')
  B_COND_RAW="${cond//$'\n'/}"
  if [[ "$cap" == <-> ]]; then
    B_HEALTH="$cap"
    B_HEALTH_SRC="macOS"
  fi
  base="$B_NOM"
  [[ -z "$base" ]] && base="$B_FULL"
  calc=""
  if [[ -n "$base" && -n "$B_DESIGN" && "$B_DESIGN" != "0" ]]; then
    calc=$(awk -v m="$base" -v d="$B_DESIGN" 'BEGIN { printf "%.0f", (m / d) * 100 }')
  fi
  if [[ -z "$B_HEALTH" && -n "$calc" ]]; then
    B_HEALTH="$calc"
    B_HEALTH_SRC="расчёт по мА·ч"
  elif [[ -n "$B_HEALTH" && -n "$calc" ]]; then
    local diff=$(( B_HEALTH - calc ))
    (( diff < 0 )) && diff=$(( -diff ))
    if (( diff > 5 )); then
      note "macOS пишет ${B_HEALTH}%, по миллиампер-часам выходит ${calc}%. В оценке беру цифру macOS."
    fi
  fi
  case "$B_COND_RAW" in
    Good|Normal) B_COND_RU="нормальное" ;;
    Fair) B_COND_RU="среднее" ;;
    "Check Battery"|"Service Battery"|Poor) B_COND_RU="нужно обслуживание" ;;
    "") B_COND_RU="" ;;
    *) B_COND_RU="$B_COND_RAW" ;;
  esac
}

load_machine() {
  MODEL=$(sysctl -n hw.model 2>/dev/null || true)
  [[ -z "$MODEL" ]] && MODEL="неизвестно"
  CHIP=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || true)
  [[ -z "$CHIP" ]] && CHIP="процессор не прочитан"
  NCPU=$(sysctl -n hw.ncpu 2>/dev/null || print "0")
  local bytes
  bytes=$(sysctl -n hw.memsize 2>/dev/null || print "0")
  MEM_GB=$(awk -v b="$bytes" 'BEGIN { printf "%.0f", b / 1024 / 1024 / 1024 }')
  OSVER=$(sw_vers -productVersion 2>/dev/null || print "?")
  SERIAL=$(ioreg -rd1 -c IOPlatformExpertDevice 2>/dev/null | perl -ne 'if (/"IOPlatformSerialNumber" = "([^"]+)"/) { print $1; exit }')
  GPU_CORES=$(ioreg -rc AGXAccelerator 2>/dev/null | perl -ne 'if (/"gpu-core-count" = (\d+)/) { print $1; exit }')
  if [[ "$MODEL" == "MacBookAir10,1" ]]; then
    VERDICT[model]="норма"
    DETAIL[model]="MacBook Air M1"
  else
    VERDICT[model]="внимание"
    DETAIL[model]="$MODEL"
  fi
  return 0
}

show_header() {
  local gpu=""
  [[ -n "$GPU_CORES" ]] && gpu=", графика ${GPU_CORES} ядер"
  emit ""
  emit "MacBook Air M1 · системный тест" "${C_BOLD}MacBook Air M1 · системный тест${C_RESET}"
  emit "$RULE" "${C_CYAN}${RULE}${C_RESET}"
  note "${CHIP} · ${NCPU} ядер${gpu} · ${MEM_GB} ГБ · macOS ${OSVER}"
  row "Модель" "${DETAIL[model]}" "${VERDICT[model]}"
  [[ -n "$SERIAL" ]] && row "Серийный номер" "$SERIAL"
  read_ioreg_battery || true
  if (( ! B_OK )); then
    row "Питание" "батарея не читается" "внимание"
  elif (( ON_AC )); then
    row "Питание" "от сети"
  else
    row "Питание" "от батареи"
  fi
  if [[ "$MODEL" != "MacBookAir10,1" ]]; then
    note "Ожидался MacBook Air M1 (MacBookAir10,1). Паспорт 49,9 Вт·ч к этой модели не применяю."
  fi
}

swap_used_mb() {
  LC_ALL=C sysctl -n vm.swapusage 2>/dev/null | perl -ne 'if (/used = ([0-9.]+)M/) { print $1; exit }'
}

test_battery() {
  heading "Батарея"
  read_ioreg_battery || {
    row "Оценка" "контроллер не ответил" "проблема"
    VERDICT[battery]="проблема"
    DETAIL[battery]="нет данных"
    return
  }
  read_profiler_health

  local now_line=""
  if [[ -n "$B_PCT" ]]; then
    now_line="${B_PCT}%"
  fi
  if [[ -n "$B_MV" ]]; then
    local volts
    volts=$(awk -v v="$B_MV" 'BEGIN { printf "%.2f", v / 1000 }')
    now_line="${now_line:+$now_line · }$(comma "$volts") В"
  fi
  if [[ -n "$B_WATTS" && -n "$B_MODE" ]]; then
    now_line="${now_line:+$now_line · }${B_MODE} $(comma "$B_WATTS") Вт"
  fi
  if [[ -n "$B_TEMP_C" ]]; then
    now_line="${now_line:+$now_line · }$(comma "$B_TEMP_C")°C"
  fi
  [[ -n "$now_line" ]] && row "Сейчас" "$now_line"

  if [[ -n "$B_COND_RU" ]]; then
    row "Состояние" "$B_COND_RU"
  fi

  local base="$B_NOM"
  [[ -z "$base" ]] && base="$B_FULL"
  if [[ -n "$base" && -n "$B_DESIGN" ]]; then
    row "Ёмкость" "${base} / ${B_DESIGN} мА·ч"
  fi

  local tag="норма"
  if [[ -z "$B_HEALTH" ]]; then
    tag="внимание"
    row "Здоровье" "нет цифры"
  else
    row "Здоровье" "${B_HEALTH}%"
    if [[ "$MODEL" == "MacBookAir10,1" ]]; then
      local wh
      wh=$(awk -v h="$B_HEALTH" 'BEGIN { printf "%.1f", h / 100 * 49.9 }')
      row "Полный заряд" "≈ $(comma "$wh") Вт·ч"
      row "Паспорт" "49,9 Вт·ч"
    fi
    if (( B_HEALTH < 80 )); then
      tag="проблема"
    elif (( B_HEALTH < 85 )); then
      tag="внимание"
    fi
  fi

  if [[ -n "$B_CYCLES" ]]; then
    row "Циклы" "$B_CYCLES"
    if (( B_CYCLES > 1000 )); then
      tag=$(worse "$tag" "проблема")
    elif (( B_CYCLES >= 800 )); then
      tag=$(worse "$tag" "внимание")
    fi
  else
    tag=$(worse "$tag" "внимание")
  fi

  case "$B_COND_RAW" in
    Fair) tag=$(worse "$tag" "внимание") ;;
    "Check Battery"|"Service Battery"|Poor) tag=$(worse "$tag" "проблема") ;;
  esac

  if [[ -n "$B_TEMP_C" ]]; then
    local hot
    hot=$(awk -v t="$B_TEMP_C" 'BEGIN { print (t >= 50) ? 1 : 0 }')
    if [[ "$hot" == "1" ]]; then
      tag=$(worse "$tag" "внимание")
      note "Батарея теплее 50°C. Имеет смысл дать корпусу остыть и снять замер ещё раз."
    fi
  fi

  note "Норма для этого теста: здоровье от 85% и меньше 800 циклов. Ниже 80% или больше 1000 циклов — уже плохо."
  row "Оценка" "${B_HEALTH:-—}% · ${B_CYCLES:-—} циклов" "$tag"
  VERDICT[battery]="$tag"
  DETAIL[battery]="${B_HEALTH:-—}%, ${B_CYCLES:-—} циклов"
}

test_memory() {
  heading "Память"
  spin "читаю память…"
  local mp free_pct swap tag="норма"
  mp=$(memory_pressure 2>/dev/null || true)
  spin_clear
  free_pct=$(print -r -- "$mp" | perl -ne 'if (/free percentage:\s*(\d+)\s*%/) { print $1; exit }')
  swap=$(swap_used_mb)
  row "Объём" "${MEM_GB} ГБ"
  if [[ -n "$free_pct" ]]; then
    row "Свободно" "${free_pct}%"
    if (( free_pct < 5 )); then
      tag="проблема"
    elif (( free_pct < 10 )); then
      tag="внимание"
    fi
  else
    row "Свободно" "нет цифры"
    tag="внимание"
  fi
  if [[ -n "$swap" ]]; then
    row "Swap занят" "$(comma "$swap") МБ"
    local swap_big
    swap_big=$(awk -v s="$swap" 'BEGIN { print (s > 1024) ? 1 : 0 }')
    if [[ "$swap_big" == "1" ]]; then
      tag=$(worse "$tag" "внимание")
      note "В простое swap больше 1 ГБ. На 8 ГБ так бывает из‑за уже открытых программ."
    fi
  fi
  note "Сам тест память почти не занимает. Мало свободного места здесь значит, что систему уже что‑то держит."
  row "Оценка" "${MEM_GB} ГБ, свободно ${free_pct:-—}%" "$tag"
  VERDICT[memory]="$tag"
  DETAIL[memory]="${MEM_GB} ГБ, свободно ${free_pct:-—}%"
  MEM_CHECKED=1
  MEM_SWAP_BEFORE="${swap:-}"
}

start_stress() {
  local i
  STRESS_PIDS=()
  for ((i = 0; i < NCPU; i++)); do
    yes >/dev/null &
    STRESS_PIDS+=($!)
  done
}

stop_stress() {
  (( ${#STRESS_PIDS} == 0 )) && return 0
  kill ${STRESS_PIDS} 2>/dev/null || true
  sleep 0.2
  kill -9 ${STRESS_PIDS} 2>/dev/null || true
  wait ${STRESS_PIDS} 2>/dev/null || true
  STRESS_PIDS=()
}

take_sample() {
  local tmp pid i
  tmp=$(mktemp)
  LC_ALL=C sudo -n powermetrics --samplers cpu_power,thermal -i 1000 -n 1 >"$tmp" 2>/dev/null &
  pid=$!
  PM_PID=$pid
  for ((i = 0; i < 8; i++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
      break
    fi
    sleep 1
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    PM_PID=""
    rm -f "$tmp"
    return 1
  fi
  wait "$pid" 2>/dev/null || true
  PM_PID=""
  SAMPLE_TEXT=$(<"$tmp")
  rm -f "$tmp"
  [[ -n "$SAMPLE_TEXT" ]]
}

powermetrics_works() {
  local tmp
  tmp=$(mktemp)
  spin "проверяю доступ к температуре…"
  if LC_ALL=C sudo -n true >/dev/null 2>&1; then
    :
  else
    spin_clear
    note "Сейчас macOS спросит пароль администратора. Он нужен для температуры и частоты."
    sudo -v || { spin_clear; return 1 }
  fi
  LC_ALL=C sudo -n powermetrics --samplers cpu_power,thermal -i 1000 -n 1 >"$tmp" 2>/dev/null || {
    rm -f "$tmp"
    spin_clear
    return 1
  }
  spin_clear
  [[ -s "$tmp" ]] || { rm -f "$tmp"; return 1 }
  rm -f "$tmp"
  return 0
}

parse_sample() {
  print -r -- "$1" | perl -ne '
    BEGIN { ($t, $g, $p, $e, $w, $pr) = ("") x 6 }
    s/\r//g;
    if (/CPU die temperature:\s*([0-9.]+)/) { $t = $1 }
    if (/GPU die temperature:\s*([0-9.]+)/) { $g = $1 }
    if (/P-Cluster(?:\s+HW)? active frequency:\s*([0-9]+)/) { $p = $1 }
    if (/E-Cluster(?:\s+HW)? active frequency:\s*([0-9]+)/) { $e = $1 }
    if (/CPU Power:\s*([0-9.]+)\s*mW/) { $w = $1 }
    if (/Thermal pressure:\s*(\S+)/) { $pr = $1 }
    END { print join("\t", $t, $g, $p, $e, $w, $pr), "\n" }
  '
}

first_nonempty() {
  local x
  for x in "$@"; do
    if [[ -n "$x" ]]; then
      print -r -- "$x"
      return
    fi
  done
}

last_nonempty() {
  local x last=""
  for x in "$@"; do
    [[ -n "$x" ]] && last="$x"
  done
  print -r -- "$last"
}

snap_at() {
  local i="$1"
  local -a bits
  [[ -n "${T_TEMP[i]:-}" ]] && bits+=("$(comma "${T_TEMP[i]}")°C")
  [[ -n "${T_P[i]:-}" ]] && bits+=("P ${T_P[i]} МГц")
  [[ -n "${T_WATT[i]:-}" ]] && bits+=("$(comma "${T_WATT[i]}") Вт")
  if (( ${#bits} == 0 )); then
    print -r -- "нет данных"
  else
    print -r -- "${(j: · :)bits}"
  fi
}

test_cpu() {
  heading "Процессор и нагрев"
  note "У Air M1 нет вентилятора. Корпус должен теплеть, частота к концу может стать ниже. Резкий обрыв в первую минуту — отдельный плохой признак."
  if (( NCPU <= 0 )); then
    row "Оценка" "число ядер не прочитано" "проблема"
    VERDICT[cpu]="проблема"
    DETAIL[cpu]="нет числа ядер"
    return
  fi
  if ! powermetrics_works; then
    row "Оценка" "нет температуры" "внимание"
    note "Без powermetrics нагрузку на ${MINUTES} мин не запускаю: греть машину вслепую незачем."
    VERDICT[cpu]="внимание"
    DETAIL[cpu]="нет замера температуры"
    return
  fi

  local started_on_ac=$ON_AC pct_start="$B_PCT"
  read_ioreg_battery || true
  started_on_ac=$ON_AC
  pct_start="$B_PCT"
  if (( started_on_ac )); then
    note "Питание от сети. Так нагрев не смешивается с просадкой батареи."
  else
    note "Сейчас питание от батареи. За ${MINUTES} мин заряд заметно снизится, замер всё равно годный."
  fi

  T_AT=() T_TEMP=() T_GPU=() T_P=() T_E=() T_WATT=() T_PRESS=()
  note "Нагрузка на все ${NCPU} ядер, ${MINUTES} мин. Остановить: Control-C."
  start_stress
  local started=$SECONDS deadline=$((SECONDS + MINUTES * 60))
  local fails=0 last_bucket=-1 refreshed=0
  local temp gpu pf ef mw press line watts now clock total live

  while (( SECONDS < deadline )); do
    if take_sample; then
      line=$(parse_sample "$SAMPLE_TEXT")
      IFS=$'\t' read -r temp gpu pf ef mw press <<< "$line"
      if [[ -n "$temp" || -n "$pf" || -n "$mw" ]]; then
        fails=0
        watts=""
        [[ -n "$mw" ]] && watts=$(awk -v m="$mw" 'BEGIN { printf "%.2f", m / 1000 }')
        now=$((SECONDS - started))
        T_AT+=("$now")
        T_TEMP+=("$temp")
        T_GPU+=("$gpu")
        T_P+=("$pf")
        T_E+=("$ef")
        T_WATT+=("$watts")
        T_PRESS+=("$press")
        clock=$(fmt_mmss "$now")
        total=$(fmt_mmss $((MINUTES * 60)))
        live=$(printf '%s / %s    %s    P %s    CPU %s' \
          "$clock" "$total" \
          "${temp:+$(comma "$temp")°C}" \
          "${pf:-—}" \
          "${watts:+$(comma "$watts") Вт}")
        if (( INTERACTIVE )); then
          printf '\r  %s\033[K' "$live"
        fi
        if (( now / 30 > last_bucket )); then
          last_bucket=$((now / 30))
          if (( ! INTERACTIVE )); then
            print -r -- "  $live"
          fi
          [[ -n "$REPORT" ]] && print -r -- "  $live" >> "$REPORT"
        fi
      else
        fails=$((fails + 1))
      fi
    else
      fails=$((fails + 1))
    fi
    if (( fails >= 5 )); then
      printf '\n'
      note "Температура перестала читаться, снимаю нагрузку."
      break
    fi
    if (( ! refreshed && SECONDS - started >= 240 )); then
      refreshed=1
      sudo -n -v >/dev/null 2>&1 || true
    fi
  done
  printf '\n'
  stop_stress

  local n=${#T_TEMP}
  if (( n == 0 )); then
    row "Оценка" "замеров нет" "внимание"
    VERDICT[cpu]="внимание"
    DETAIL[cpu]="нет замеров"
    return
  fi

  local mid=$(((n + 1) / 2))
  row "Старт" "$(snap_at 1)"
  row "Середина" "$(snap_at $mid)"
  row "Конец" "$(snap_at $n)"

  local peak avgw p_first p_last plast
  peak=$(print -l -- "${T_TEMP[@]}" | awk 'length($0) { if (!seen || $1 > m) { m = $1; seen = 1 } } END { if (seen) printf "%.1f", m }')
  avgw=$(print -l -- "${T_WATT[@]}" | awk 'length($0) { s += $1; n++ } END { if (n) printf "%.1f", s / n }')
  p_first=$(first_nonempty "${T_P[@]}")
  p_last=$(last_nonempty "${T_P[@]}")
  plast=$(last_nonempty "${T_PRESS[@]}")
  [[ -n "$peak" ]] && row "Пик" "$(comma "$peak")°C"
  if [[ -n "$p_first" && -n "$p_last" ]]; then
    row "P-ядра" "${p_first} → ${p_last} МГц"
  fi
  [[ -n "$avgw" ]] && row "Средняя мощность" "$(comma "$avgw") Вт"

  case "$plast" in
    Nominal) row "Тепловое давление" "обычное" ;;
    Moderate) row "Тепловое давление" "умеренное" ;;
    Heavy) row "Тепловое давление" "высокое" ;;
    "") ;;
    *) row "Тепловое давление" "$plast" ;;
  esac

  local tag="норма" cliff=0 i prev=""
  for ((i = 1; i <= n; i++)); do
    [[ -z "${T_P[i]:-}" ]] && continue
    if (( ${T_AT[i]:-999} <= 60 )) && [[ -n "$prev" ]]; then
      if awk -v a="$prev" -v b="${T_P[i]}" 'BEGIN { exit !(a > 2000 && b < a * 0.6) }'; then
        cliff=1
        break
      fi
    fi
    prev="${T_P[i]}"
  done

  local hot_band=0
  if [[ -n "$peak" ]]; then
    hot_band=$(awk -v t="$peak" 'BEGIN { if (t >= 103) print 2; else if (t >= 98) print 1; else print 0 }')
  fi
  if [[ "$hot_band" == "2" ]]; then
    tag="проблема"
    note "Пик выше 103°C. Для этого чипа это уже за рабочим пределом."
  elif [[ "$hot_band" == "1" ]]; then
    tag="внимание"
    note "Пик выше 98°C. Корпус был очень горячим."
  fi
  if (( cliff )); then
    tag=$(worse "$tag" "внимание")
    note "В первую минуту частота P-ядер просела больше чем на 40% между соседними замерами."
  elif [[ -n "$p_first" && -n "$p_last" ]]; then
    local dropped
    dropped=$(awk -v a="$p_first" -v b="$p_last" 'BEGIN { print (a > 0 && b < a * 0.85) ? 1 : 0 }')
    if [[ "$dropped" == "1" ]]; then
      note "Частота к концу ниже, чем в начале. Для Air без вентилятора это обычный плавный нагрев."
    else
      note "Частота держалась ровно, без резкого обрыва в начале."
    fi
  fi
  if [[ -n "$plast" ]] && print -r -- "$plast" | grep -Eqi 'trap|sleep|critical|shutdown'; then
    tag=$(worse "$tag" "проблема")
    note "Тепловое давление в аварийной зоне."
  elif [[ "$plast" == "Heavy" ]]; then
    note "К концу давление высокое. После долгой нагрузки на Air так бывает."
  fi

  read_ioreg_battery || true
  if (( ! started_on_ac )) && [[ -n "$pct_start" && -n "$B_PCT" ]]; then
    note "Заряд за этот прогон: ${pct_start}% → ${B_PCT}%."
  fi

  if (( MEM_CHECKED )) && [[ -n "$MEM_SWAP_BEFORE" ]]; then
    local after grew
    after=$(swap_used_mb)
    if [[ -n "$after" ]]; then
      grew=$(awk -v a="$MEM_SWAP_BEFORE" -v b="$after" 'BEGIN { printf "%.0f", b - a }')
      row "Swap за нагрузку" "$(comma "$MEM_SWAP_BEFORE") → $(comma "$after") МБ"
      if (( grew > 512 )); then
        VERDICT[memory]=$(worse "${VERDICT[memory]}" "внимание")
        DETAIL[memory]="swap +${grew} МБ"
        note "На чистой нагрузке процессора swap вырос больше чем на 512 МБ."
      fi
    fi
  fi

  local detail="пик ${peak:-—}°C"
  [[ -n "$p_last" ]] && detail="${detail}, P ${p_last} МГц"
  row "Оценка" "$detail" "$tag"
  VERDICT[cpu]="$tag"
  DETAIL[cpu]="$detail"
}

test_disk() {
  heading "Диск"
  local disk info smart media size_line tag="норма" free_kb mb err elapsed mbps
  disk=$(LC_ALL=C diskutil list 2>/dev/null | perl -ne 'if (/^(\/dev\/disk\d+) \(internal, physical\)/) { print $1; exit }')
  [[ -z "$disk" ]] && disk="/dev/disk0"
  spin "читаю сведения о диске…"
  info=$(LC_ALL=C diskutil info "$disk" 2>/dev/null || true)
  spin_clear
  if [[ -z "$info" ]]; then
    row "Оценка" "диск не прочитан" "проблема"
    VERDICT[disk]="проблема"
    DETAIL[disk]="нет сведений"
    return
  fi
  media=$(print -r -- "$info" | perl -ne 'if (/Device \/ Media Name:\s*(.*?)\s*$/) { print $1; exit }')
  size_line=$(print -r -- "$info" | perl -ne 'if (/Disk Size:\s*([^(]+)/) { $s=$1; $s=~s/\s+$//; print $s; exit }')
  smart=$(print -r -- "$info" | perl -ne 'if (/SMART Status:\s*(.*?)\s*$/) { print $1; exit }')
  [[ -n "$media" ]] && row "Носитель" "$media"
  [[ -n "$size_line" ]] && row "Объём" "$size_line"
  row "Раздел" "$disk"

  case "$smart" in
    Verified) row "SMART" "исправен" ;;
    Failing) tag="проблема"; row "SMART" "ошибка" ;;
    "Not Supported") tag="внимание"; row "SMART" "не поддерживается" ;;
    "") tag="внимание"; row "SMART" "нет статуса" ;;
    *) tag="внимание"; row "SMART" "$smart" ;;
  esac

  free_kb=$(LC_ALL=C df -k / | awk 'NR==2 { print $4 }')
  mb=1024
  if [[ -n "$free_kb" ]] && (( free_kb < 3 * 1024 * 1024 )); then
    mb=256
  fi
  if [[ -z "$free_kb" ]] || (( free_kb < (mb + 512) * 1024 )); then
    note "Свободного места мало, скорость не измеряю."
    tag=$(worse "$tag" "внимание")
  else
    SPEED_FILE="/private/tmp/m1-air-speed.bin"
    rm -f "$SPEED_FILE"
    note "Пишу ${mb} МБ на системный диск и дожидаюсь сброса на накопитель."
    local start end
    start=$EPOCHREALTIME
    err=$(mktemp)
    if ! LC_ALL=C dd if=/dev/zero of="$SPEED_FILE" bs=1048576 count="$mb" 2>"$err"; then
      note "Запись тестового файла не удалась."
      tag=$(worse "$tag" "проблема")
    fi
    sync
    end=$EPOCHREALTIME
    elapsed=$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.3f", b - a }')
    mbps=$(awk -v m="$mb" -v s="$elapsed" 'BEGIN { if (s > 0) printf "%.0f", m / s; else print 0 }')
    row "Запись" "${mbps} МБ/с"
    local slow
    slow=$(awk -v s="$mbps" 'BEGIN { print (s > 0 && s < 200) ? 1 : 0 }')
    if [[ "$slow" == "1" ]]; then
      tag=$(worse "$tag" "внимание")
      note "Запись медленнее 200 МБ/с. Для внутреннего SSD Air это мало."
    fi

    if sudo -n true >/dev/null 2>&1 || sudo -v; then
      spin "сбрасываю дисковый кэш перед чтением…"
      if sudo -n purge >/dev/null 2>&1; then
        spin_clear
        start=$EPOCHREALTIME
        LC_ALL=C dd if="$SPEED_FILE" of=/dev/null bs=1048576 2>"$err" || true
        end=$EPOCHREALTIME
        elapsed=$(awk -v a="$start" -v b="$end" 'BEGIN { printf "%.3f", b - a }')
        mbps=$(awk -v m="$mb" -v s="$elapsed" 'BEGIN { if (s > 0) printf "%.0f", m / s; else print 0 }')
        row "Чтение" "${mbps} МБ/с"
        slow=$(awk -v s="$mbps" 'BEGIN { print (s > 0 && s < 300) ? 1 : 0 }')
        if [[ "$slow" == "1" ]]; then
          tag=$(worse "$tag" "внимание")
          note "Чтение после сброса кэша медленнее 300 МБ/с."
        fi
      else
        spin_clear
        note "Кэш не сбросился, отдельную цифру чтения не показываю: она была бы из памяти, а не с диска."
      fi
    fi
    rm -f "$err" "$SPEED_FILE"
    SPEED_FILE=""
    note "Короткий файл не показывает потолок SSD. У версии на 256 ГБ скорость ниже, чем у 512 ГБ и 1 ТБ. Оценка держится на SMART."
  fi

  local detail="SMART ${smart:-нет}"
  row "Оценка" "$detail" "$tag"
  VERDICT[disk]="$tag"
  DETAIL[disk]="$detail"
}

sleep_mark_path() {
  if [[ -w "$SCRIPT_DIR" ]]; then
    print -r -- "${SCRIPT_DIR}/.sleep-mark"
  else
    print -r -- "${HOME}/.m1-air-sleep-mark"
  fi
}

test_sleep_start() {
  heading "Сон · старт"
  read_ioreg_battery || {
    row "Оценка" "батарея не читается" "проблема"
    VERDICT[sleep]="проблема"
    DETAIL[sleep]="нет заряда"
    return
  }
  if (( ON_AC )); then
    note "Сейчас ноутбук на зарядке. Отключите кабель, иначе за несколько часов заряд не упадёт и расход сна не посчитать."
  else
    note "Кабель отключён. Закройте крышку хотя бы на 2 часа, лучше на ночь, затем откройте пункт «Сон: сравнить»."
  fi
  local path epoch stamp
  path=$(sleep_mark_path)
  epoch=$(date +%s)
  stamp=$(date "+%Y-%m-%d %H:%M")
  cat > "$path" <<EOF
epoch=$epoch
stamp=$stamp
percent=${B_PCT:-}
cycles=${B_CYCLES:-}
mah=${B_NOW:-}
ac=$ON_AC
EOF
  row "Заряд" "${B_PCT:-—}%"
  row "Время" "$stamp"
  row "Метка" "$path"
  row "Оценка" "метка сохранена" "записано"
  VERDICT[sleep]="записано"
  DETAIL[sleep]="старт ${B_PCT:-—}% · ${stamp}"
  note "Закройте крышку минимум на 2 часа, лучше на ночь, затем откройте пункт 7. Оценку сна ставлю только там."
}

test_sleep_finish() {
  heading "Сон · сравнение"
  local path
  path=$(sleep_mark_path)
  if [[ ! -f "$path" ]]; then
    row "Оценка" "нет метки" "внимание"
    note "Сначала пункт «Сон: запомнить заряд», потом сон, потом этот пункт."
    VERDICT[sleep]="внимание"
    DETAIL[sleep]="нет метки"
    return
  fi
  local epoch="" stamp="" percent="" cycles="" mah="" ac=""
  local line key value
  while IFS= read -r line; do
    key="${line%%=*}"
    value="${line#*=}"
    value="${value%$'\r'}"
    case "$key" in
      epoch) epoch="$value" ;;
      stamp) stamp="$value" ;;
      percent) percent="$value" ;;
      cycles) cycles="$value" ;;
      mah) mah="$value" ;;
      ac) ac="$value" ;;
    esac
  done < "$path"

  read_ioreg_battery || {
    row "Оценка" "батарея не читается" "проблема"
    VERDICT[sleep]="проблема"
    DETAIL[sleep]="нет заряда"
    return
  }
  local now_epoch now_stamp hours="" drop per tag="норма" detail="" keep_mark=0
  now_epoch=$(date +%s)
  now_stamp=$(date "+%Y-%m-%d %H:%M")
  if [[ "$epoch" == <-> ]]; then
    hours=$(awk -v a="$epoch" -v b="$now_epoch" 'BEGIN { printf "%.2f", (b - a) / 3600 }')
  fi
  row "Было" "${percent:-—}% · ${stamp:-—}"
  row "Стало" "${B_PCT:-—}% · ${now_stamp}"
  [[ -n "$hours" ]] && row "Прошло" "$(comma "$hours") ч"

  if [[ -z "$percent" || -z "$B_PCT" || "$percent" != <-> || -z "$hours" ]]; then
    tag="внимание"
    detail="не хватает данных"
    keep_mark=1
    note "В метке или в текущем замере не хватает процентов. Метку не стираю."
  else
    drop=$((percent - B_PCT))
    per=$(awk -v d="$drop" -v h="$hours" 'BEGIN { if (h > 0) printf "%.2f", d / h; else print "" }')
    if (( drop < 0 )) || { (( ac == 1 )) && (( drop == 0 )); }; then
      tag="внимание"
      detail="был на зарядке"
      note "Заряд не упал. Для замера сна кабель должен быть отключён всё время, пока крышка закрыта."
      row "Расход" "заряд не падал"
    elif awk -v h="$hours" 'BEGIN { exit !(h < 2) }'; then
      tag="внимание"
      detail="мало времени"
      keep_mark=1
      row "Расход" "$(comma "${per:-0}")% в час"
      note "Прошло меньше 2 часов. Метку оставляю: закройте крышку ещё и снова откройте этот пункт."
    else
      detail="$(comma "$per")% в час за $(comma "$hours") ч"
      row "Расход" "$(comma "$per")% в час"
      local band
      band=$(awk -v p="$per" 'BEGIN { if (p <= 1) print 0; else if (p <= 2.5) print 1; else print 2 }')
      if [[ "$band" == "2" ]]; then
        tag="проблема"
        note "Больше 2,5% в час во сне. Для Air M1 в простое это много."
      elif [[ "$band" == "1" ]]; then
        tag="внимание"
        note "Между 1% и 2,5% в час. Имеет смысл повторить ночью без открытых тяжёлых программ."
      else
        note "До 1% в час во сне для этого Mac нормально."
      fi
    fi
  fi
  if [[ -n "$cycles" && -n "$B_CYCLES" && "$B_CYCLES" != "$cycles" ]]; then
    note "Счётчик циклов изменился: было ${cycles}, стало ${B_CYCLES}."
  fi
  row "Оценка" "$detail" "$tag"
  VERDICT[sleep]="$tag"
  DETAIL[sleep]="$detail"
  (( keep_mark )) || rm -f "$path"
}

test_manual() {
  heading "Экран, порты, звук"
  note "Скрипт это не измеряет. Ответьте по тому, что видите и слышите. Enter — пропустить вопрос."
  local -a questions keys
  questions=(
    "На экране нет пятен, полос и битых пикселей?"
    "Оба порта USB-C заряжают ноутбук?"
    "Камера показывает изображение?"
    "Микрофон записывает голос? Можно проверить Диктофоном."
    "Динамики играют без хрипа и треска?"
  )
  keys=(Экран Порты Камера Микрофон Динамики)
  local i answer tag="норма" any=0 bad=0 skip=0 bits=""
  for ((i = 1; i <= ${#questions}; i++)); do
    if [[ ! -t 0 ]]; then
      note "Нет терминала для ответов."
      VERDICT[manual]="не было"
      DETAIL[manual]="нет терминала"
      return
    fi
    printf '  %s [д/н] ' "${questions[i]}"
    read -r answer || answer=""
    case "$answer" in
      [дДyY])
        row "${keys[i]}" "да" "норма"
        bits="${bits:+$bits, }${keys[i]} да"
        any=1
        ;;
      [нНnN])
        row "${keys[i]}" "нет" "проблема"
        bits="${bits:+$bits, }${keys[i]} нет"
        any=1
        bad=1
        ;;
      *)
        row "${keys[i]}" "пропуск"
        bits="${bits:+$bits, }${keys[i]} пропуск"
        skip=1
        ;;
    esac
  done
  if (( bad )); then
    tag="проблема"
  elif (( ! any )); then
    tag="не было"
  elif (( skip )); then
    tag="внимание"
  else
    tag="норма"
  fi
  row "Оценка" "ответы вручную" "$tag"
  VERDICT[manual]="$tag"
  DETAIL[manual]="${bits:-без ответов}"
  note "Диагностика Apple сюда не входит: выключите Mac, удерживайте кнопку питания, пока не появится окно параметров запуска, затем нажмите Command-D."
}

summary() {
  heading "Итог"
  local -a keys labels
  local i any_bad=0 any_warn=0 all_core=1
  keys=(model battery cpu memory disk sleep manual)
  labels=(Модель Батарея Процессор Память Диск Сон Вручную)
  for ((i = 1; i <= ${#keys}; i++)); do
    row "${labels[i]}" "${DETAIL[${keys[i]}]:-—}" "${VERDICT[${keys[i]}]:-не было}"
    case "${VERDICT[${keys[i]}]}" in
      проблема) any_bad=1 ;;
      внимание) any_warn=1 ;;
    esac
  done
  for k in battery cpu memory disk; do
    [[ "${VERDICT[$k]}" == "норма" ]] || all_core=0
  done
  emit ""
  if (( any_bad )); then
    note "Есть пункт «проблема». Его и стоит смотреть в первую очередь."
  elif (( any_warn )); then
    note "Есть пункт «внимание». Это ещё не приговор, но цифры ниже спокойных."
  elif (( all_core )); then
    note "Батарея, нагрев, память и диск в этом прогоне в норме."
  fi
  note "Сон считается только после пунктов 6 и 7. Экран и порты — пункт 8."
  note "Диагностика Apple: выключить Mac, удерживать питание до окна запуска, затем Command-D."
  emit ""
  emit "Отчёт" "${C_BOLD}Отчёт${C_RESET}"
  emit "  ${REPORT}"
}

run_all() {
  reset_results
  load_machine
  confirm "Полный тест займёт около $((MINUTES + 2)) мин и прогреет корпус. Держите Mac на твёрдой поверхности с открытой крышкой." || {
    print -r -- "  Отменено."
    return
  }
  begin_report
  show_header
  heading "План"
  row "Батарея" "сразу"
  row "Память" "сразу"
  row "Нагрев" "${MINUTES} мин"
  row "Диск" "около минуты"
  note "Сон и ручная проверка экрана с портами в полный тест не входят."
  test_battery
  test_memory
  test_cpu
  test_disk
  summary
}

run_named() {
  local name="$1"
  reset_results
  load_machine
  case "$name" in
    cpu)
      confirm "Нагрузка на все ядра, ${MINUTES} мин. Корпус нагреется." || {
        print -r -- "  Отменено."
        return
      }
      ;;
  esac
  begin_report
  show_header
  case "$name" in
    battery) test_battery ;;
    cpu) test_cpu ;;
    memory) test_memory ;;
    disk) test_disk ;;
    sleep-start) test_sleep_start ;;
    sleep-finish) test_sleep_finish ;;
    manual) test_manual ;;
  esac
  summary
}

draw_menu() {
  printf '\n%s  MacBook Air M1 · системный тест%s\n' "$C_BOLD" "$C_RESET"
  printf '%s  %s%s\n\n' "$C_DIM" "$RULE" "$C_RESET"
  printf '  %s1%s  Полный тест            батарея, память, нагрев, диск\n' "$C_BOLD" "$C_RESET"
  printf '  %s2%s  Батарея\n' "$C_BOLD" "$C_RESET"
  printf '  %s3%s  Процессор и нагрев     %s мин, корпус нагреется\n' "$C_BOLD" "$C_RESET" "$MINUTES"
  printf '  %s4%s  Память\n' "$C_BOLD" "$C_RESET"
  printf '  %s5%s  Диск\n' "$C_BOLD" "$C_RESET"
  printf '  %s6%s  Сон: запомнить заряд   потом закройте крышку минимум на 2 часа\n' "$C_BOLD" "$C_RESET"
  printf '  %s7%s  Сон: сравнить\n' "$C_BOLD" "$C_RESET"
  printf '  %s8%s  Экран, порты, звук     ответите да или нет\n' "$C_BOLD" "$C_RESET"
  printf '  %s0%s  Выход\n' "$C_BOLD" "$C_RESET"
  printf '%s  Пароль администратора нужен для температуры и скорости диска.%s\n\n' "$C_DIM" "$C_RESET"
}

menu() {
  local choice
  while true; do
    clear 2>/dev/null || true
    draw_menu
    printf '  Выбор: '
    read -r choice || exit 0
    case "$choice" in
      1) clear 2>/dev/null || true; run_all ;;
      2) clear 2>/dev/null || true; run_named battery ;;
      3) clear 2>/dev/null || true; run_named cpu ;;
      4) clear 2>/dev/null || true; run_named memory ;;
      5) clear 2>/dev/null || true; run_named disk ;;
      6) clear 2>/dev/null || true; run_named sleep-start ;;
      7) clear 2>/dev/null || true; run_named sleep-finish ;;
      8) clear 2>/dev/null || true; run_named manual ;;
      0|q|Q) break ;;
      "") continue ;;
      *)
        print -r -- "  Нет такого пункта."
        continue
        ;;
    esac
    printf '\n  Enter — вернуться в меню '
    read -r _ || exit 0
    REPORT=""
  done
}

usage() {
  cat <<'EOF'
Системный тест MacBook Air M1

  zsh m1-air-test.zsh
  zsh m1-air-test.zsh all
  zsh m1-air-test.zsh battery
  zsh m1-air-test.zsh cpu --minutes 10
  zsh m1-air-test.zsh memory
  zsh m1-air-test.zsh disk
  zsh m1-air-test.zsh sleep-start
  zsh m1-air-test.zsh sleep-finish
  zsh m1-air-test.zsh manual

--yes        не спрашивать подтверждение перед нагревом
--minutes N  длительность нагрузки, от 1 до 30, по умолчанию 10
EOF
}

typeset -a POS
POS=()
while (( $# )); do
  case "$1" in
    --minutes)
      shift
      [[ -n "${1:-}" ]] || die "После --minutes нужно число от 1 до 30."
      MINUTES="$1"
      ;;
    --yes|-y) ASSUME_YES=1 ;;
    -h|--help) usage; exit 0 ;;
    --) shift; POS+=("$@"); break ;;
    -*) die "Неизвестный параметр: $1" ;;
    *) POS+=("$1") ;;
  esac
  shift
done

if [[ ! "$MINUTES" == <-> ]] || (( MINUTES < 1 || MINUTES > 30 )); then
  die "Параметр --minutes: число от 1 до 30."
fi

[[ "$(uname -s 2>/dev/null || true)" == "Darwin" ]] || die "Этот тест запускается на Mac, не здесь ($(uname -s 2>/dev/null || print unknown)). Скопируйте папку на MacBook Air M1 и выполните: zsh m1-air-test.zsh"

command -v perl >/dev/null || die "На этом Mac нет perl, скрипт не сможет разобрать показания."

cleanup() {
  (( CLEANED )) && return 0
  CLEANED=1
  stop_stress
  if [[ -n "${PM_PID:-}" ]]; then
    kill "$PM_PID" 2>/dev/null || true
    PM_PID=""
  fi
  if [[ -n "${SPEED_FILE:-}" ]]; then
    rm -f "$SPEED_FILE"
    SPEED_FILE=""
  fi
}
trap cleanup EXIT
trap 'printf "\n  Тест прерван.\n"; exit 130' INT TERM

case "${POS[1]:-}" in
  "") menu ;;
  all) run_all ;;
  battery) run_named battery ;;
  cpu|heat) run_named cpu ;;
  memory|ram) run_named memory ;;
  disk|ssd) run_named disk ;;
  sleep-start) run_named sleep-start ;;
  sleep-finish) run_named sleep-finish ;;
  manual) run_named manual ;;
  *) die "Неизвестная команда. Список: zsh m1-air-test.zsh --help" ;;
esac
