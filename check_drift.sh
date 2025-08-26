#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C LANG=C

URL_RAW="${1:?Falta URL}"; DUR="${2:-60}"
UA="${UA:-AppleCoreMedia/1.0 (iOS; like Mac OS X)}"; CK="${CK:-}"

URL="${URL_RAW//\\/}"; [[ "$URL" == http://\* ]] && URL="https://${URL#http://}"
hdr=(-user_agent "$UA"); [[ -n "$CK" ]] && hdr+=(-headers "Cookie: $CK\r\n")

: > pts_a.txt; : > pts_v.txt
ffprobe -v error "${hdr[@]}" -read_intervals %+#"$DUR" \
  -show_frames -show_entries frame=media_type,best_effort_timestamp_time \
  -of csv=p=0 "$URL" \
| cut -d',' -f1-2 \
| awk -F',' '$1=="audio"{print $2>"pts_a.txt"} $1=="video"{print $2>"pts_v.txt"}' || true

if ! [[ -s pts_a.txt && -s pts_v.txt ]]; then
  echo "Sin muestras válidas."; exit 1
fi

A0=$(head -1 pts_a.txt); A1=$(tail -1 pts_a.txt)
V0=$(head -1 pts_v.txt); V1=$(tail -1 pts_v.txt)

python3 - <<PY
A0=float("$A0"); A1=float("$A1"); V0=float("$V0"); V1=float("$V1")
ini=A0-V0; fin=A1-V1; drift=fin-ini
print(f"Inicio A-V: {ini:+.3f}s")
print(f"Fin A-V: {fin:+.3f}s")
print(f"Drift neto: {drift:+.3f}s en $DUR s")
PY
