#!/usr/bin/env bash
# Medición de offset/deriva A–V con ffprobe; fallback combinando VPL+APL
set -euo pipefail
export LC_ALL=C LANG=C

URL_RAW="${1:?Falta URL}"
TOTAL="${2:-60}"
WIN="${3:-10}"

UA="${UA:-AppleCoreMedia/1.0 (iOS; like Mac OS X)}"
CK="${CK:-}"

# normaliza URL pegada con backslashes o http
URL="${URL_RAW//\\/}"
[[ "$URL" == http://\* ]] && URL="https://${URL#http://}"

echo "[INFO] URL normalizada: $URL"
echo "[INFO] User-Agent: $UA"
[[ -n "$CK" ]] && echo "[INFO] Cookie habilitada" || echo "[INFO] Sin Cookie"

echo "ts,ini_s,fin_s,drift_s,win_s" > av_drift.csv
iters=$(( (TOTAL + WIN - 1) / WIN ))
hdr=(-user_agent "$UA"); [[ -n "$CK" ]] && hdr+=( -headers "Cookie: $CK\r\n" )

measure_master() { # $1=WIN
  : > pts_a.txt; : > pts_v.txt
  ffprobe -v error "${hdr[@]}" -read_intervals %+#"$1" \
    -show_frames -show_entries frame=media_type,best_effort_timestamp_time \
    -of csv=p=0 "$URL" 2>/dev/null \
  | cut -d',' -f1-2 \
  | awk -F',' '$1=="audio" && $2 ~ /^-?[0-9.]+$/ {print $2 >> "pts_a.txt"}
               $1=="video" && $2 ~ /^-?[0-9.]+$/ {print $2 >> "pts_v.txt"}'
  [[ -s pts_a.txt && -s pts_v.txt ]]
}

discover_variants() {
  echo "[INFO] Descubriendo media playlists…"
  local LOG; LOG="$(ffprobe -loglevel debug "${hdr[@]}" -i "$URL" 2>&1 || true)"
  VPL="$(grep -Eo 'https://[^ ]+/var[0-9]+/vid/playlist\.m3u8[^ ]*' <<<"$LOG" | sed "s/'$//" | head -1 || true)"
  APL="$(grep -Eo 'https://[^ ]+/var[0-9]+/aud[0-9]+/playlist\.m3u8[^ ]*' <<<"$LOG" | sed "s/'$//" | head -1 || true)"
  echo "[INFO] VPL=${VPL:-<none>}"
  echo "[INFO] APL=${APL:-<none>}"
  [[ -n "${VPL:-}" && -n "${APL:-}" ]]
}

measure_fallback() { # $1=WIN usando VPL/APL
  : > pts_a.txt; : > pts_v.txt
  ffmpeg -loglevel warning -nostdin \
    -user_agent "$UA" ${CK:+-headers "Cookie: $CK\r\n"} -i "$VPL" \
    -user_agent "$UA" ${CK:+-headers "Cookie: $CK\r\n"} -i "$APL" \
    -map 0:v:0 -map 1:a:0 -c copy \
    -t "$1" -shortest -muxpreload 0 -muxdelay 0 \
    -f mpegts - 2>/dev/null \
  | ffprobe -v error -read_intervals %+#"$1" \
      -show_frames -show_entries frame=media_type,best_effort_timestamp_time \
      -of csv=p=0 - 2>/dev/null \
  | cut -d',' -f1-2 \
  | awk -F',' '$1=="audio"{print $2 >> "pts_a.txt"} $1=="video"{print $2 >> "pts_v.txt"}'
  [[ -s pts_a.txt && -s pts_v.txt ]]
}

for ((i=1;i<=iters;i++)); do
  echo "[FASE] Ventana $i/$iters → $WIN s"
  if ! measure_master "$WIN"; then
    if discover_variants; then
      measure_fallback "$WIN" || true
    fi
  fi

  if ! [[ -s pts_a.txt && -s pts_v.txt ]]; then
    echo "[WARN] Sin muestras válidas en ventana $i"
    printf "%s,,,NA,%s\n" "$(date +'%F %T')" "$WIN" >> av_drift.csv
    sleep "$WIN"; continue
  fi

  A0=$(head -1 pts_a.txt); A1=$(tail -1 pts_a.txt)
  V0=$(head -1 pts_v.txt); V1=$(tail -1 pts_v.txt)

  python3 - <<PY >> av_drift.csv
from time import strftime
def f(x):
    try: return float(x)
    except: return None
A0=f("$A0"); A1=f("$A1"); V0=f("$V0"); V1=f("$V1")
ts=strftime('%Y-%m-%d %H:%M:%S')
if None in (A0,A1,V0,V1):
    print(f"{ts},,,NA,$WIN")
else:
    ini=A0-V0; fin=A1-V1; print(f"{ts},{ini:.6f},{fin:.6f},{(fin-ini):.6f},$WIN")
PY

  echo "[OK] Ventana $i procesada"
  sleep "$WIN"
done

echo "[INFO] Resumen final:"
python3 - <<'PY'
import csv, math
n=0; s=0.0; wtot=0.0; mx=0.0
with open('av_drift.csv', newline='') as f:
    r=csv.DictReader(f)
    for row in r:
        if row['drift_s']=='NA': continue
        d=float(row['drift_s']); w=float(row['win_s'])
        s+=d; wtot+=w; n+=1; mx=max(mx, abs(d))
if n:
    print(f"  Ventanas={n}  Drift_total={s:.6f}s  Drift_prom={s/(wtot/60):.6f}s/min  max|drift|={mx:.6f}s")
else:
    print("  Sin muestras válidas")
PY
