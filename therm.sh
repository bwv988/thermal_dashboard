#!/usr/bin/env bash
# therm.sh — ASCII thermal sensor dashboard
# Reads Linux kernel sysfs — no external packages required

# ══════════════════════════════════════════════════════════════════════════════
#  Sanity checks
# ══════════════════════════════════════════════════════════════════════════════
_os=$(uname -s 2>/dev/null || echo "Unknown")
if [[ "$_os" != "Linux" ]]; then
    printf 'therm.sh: Linux only (detected: %s)\n' "$_os" >&2
    exit 1
fi

if [[ ! -d /sys/class/hwmon && ! -d /sys/class/thermal ]]; then
    printf 'therm.sh: kernel sysfs not available (/sys/class not found)\n' >&2
    exit 1
fi

# ══════════════════════════════════════════════════════════════════════════════
#  Terminal dimensions
# ══════════════════════════════════════════════════════════════════════════════
COLS=${COLUMNS:-0}
(( COLS < 1 )) && COLS=$(tput cols 2>/dev/null || echo 80)
(( COLS < 60 )) && COLS=60
INNER=$(( COLS - 2 ))

# ══════════════════════════════════════════════════════════════════════════════
#  Colour support
# ══════════════════════════════════════════════════════════════════════════════
_can_color() {
    [[ -t 1 ]] && command -v tput &>/dev/null || return 1
    local n; n=$(tput colors 2>/dev/null || echo 0)
    (( n >= 8 ))
}
if _can_color; then
    GRN=$(tput setaf 2); YLW=$(tput setaf 3); RED=$(tput setaf 1)
    CYN=$(tput setaf 6); BLU=$(tput setaf 4); MGN=$(tput setaf 5)
    WHT=$(tput setaf 7)
    DIM=$(tput dim    2>/dev/null || tput setaf 8 2>/dev/null || echo '')
    BLD=$(tput bold);  RST=$(tput sgr0)
else
    GRN='' YLW='' RED='' CYN='' BLU='' MGN='' WHT='' DIM='' BLD='' RST=''
fi

# ══════════════════════════════════════════════════════════════════════════════
#  Box-drawing helpers
# ══════════════════════════════════════════════════════════════════════════════
_rep() {
    local char="$1" n="$2" i out=''
    for (( i = 0; i < n; i++ )); do out+="${char}"; done
    printf '%s' "$out"
}
_hbar() { _rep '═' "$INNER"; }

p_top()   { printf "${BLD}╔%s╗${RST}\n" "$(_hbar)"; }
p_sep()   { printf "${BLD}╠%s╣${RST}\n" "$(_hbar)"; }
p_bot()   { printf "${BLD}╚%s╝${RST}\n" "$(_hbar)"; }
p_blank() { printf "${BLD}║${RST}%${INNER}s${BLD}║${RST}\n" ''; }

# p_row <visible_len> <content_possibly_with_ansi>
p_row() {
    local vis=$1; shift
    local pad=$(( INNER - vis ))
    (( pad < 0 )) && pad=0
    printf "${BLD}║${RST}%s%${pad}s${BLD}║${RST}\n" "$*" ''
}

# p_center <plain_text> [color_code]
p_center() {
    local text="$1" color="${2:-}"
    local tlen=${#text}
    local lp=$(( (INNER - tlen) / 2 ))
    local rp=$(( INNER - lp - tlen ))
    (( lp < 0 )) && lp=0; (( rp < 0 )) && rp=0
    printf "${BLD}║${RST}%${lp}s${color}${BLD}%s${RST}%${rp}s${BLD}║${RST}\n" '' "$text" ''
}

# p_sechdr <title>  — print a section divider row
p_sechdr() {
    local title=" ▸ $1 "
    local tlen=${#title}
    local dashes=$(( INNER - tlen ))
    (( dashes < 0 )) && dashes=0
    local bar; bar=$(_rep '─' "$dashes")
    printf "${BLD}║${RST}${BLU}${BLD}%s${RST}${BLD}%s${RST}${BLD}║${RST}\n" "$title" "$bar"
}

# ══════════════════════════════════════════════════════════════════════════════
#  sysfs + arithmetic helpers
# ══════════════════════════════════════════════════════════════════════════════
# rdf: read a sysfs file safely; print $2 on failure
rdf() {
    if [[ -r "$1" ]]; then
        tr -cd '[:print:][:space:]' < "$1" | tr -d '\n'
    else
        printf '%s' "${2:-}"
    fi
}

# mc_to_c: millicelsius integer → "XX.X" string
mc_to_c() { awk "BEGIN{printf \"%.1f\", $1/1000}"; }

# pct: integer percentage of val/ref, clamped 0–100
pct() { awk "BEGIN{v=int($1/$2*100); print (v>100?100:(v<0?0:v))}"; }

# ══════════════════════════════════════════════════════════════════════════════
#  Sensor bar layout (computed once at startup)
# ══════════════════════════════════════════════════════════════════════════════
# Row anatomy (all counts are visible columns):
#   2  indent
#   LABEL_W  label field
#   1  space before [
#   1  [
#   BAR_W  bar body
#   1  ]
#   2  gap
#   TEMP_W  e.g. " 44.0C / 105.0C"  (15)
#   1  space
#   STAT_W  e.g. "[NORMAL]"         (8)
# total non-bar overhead = 2+LABEL_W+1+1+1+2+TEMP_W+1+STAT_W
LABEL_W=22
TEMP_W=15       # printf '%5.1fC / %5.1fC'  →  5+1+3+5+1 = 15
STAT_W=8        # "[NORMAL]" / "[  WARN ]" / "[DANGER]"
ROW_OVERHEAD=$(( 2 + LABEL_W + 1 + 1 + 1 + 2 + TEMP_W + 1 + STAT_W ))
BAR_W=$(( INNER - ROW_OVERHEAD ))
(( BAR_W < 6 )) && BAR_W=6

# ══════════════════════════════════════════════════════════════════════════════
#  Temperature sensor row
# ══════════════════════════════════════════════════════════════════════════════
# print_sensor_row <label> <temp_mc> <ref_mc> [ref_label]
print_sensor_row() {
    local label="$1" temp_mc="$2" ref_mc="$3" ref_lbl="${4:-crit}"

    # Guard: skip nonsensical readings
    [[ "$temp_mc" =~ ^-?[0-9]+$ ]] || return 0
    [[ "$ref_mc"  =~ ^[0-9]+$   ]] || ref_mc=100000
    (( ref_mc <= 0 )) && ref_mc=100000

    # Float conversions via awk
    local temp_c ref_c p
    temp_c=$(mc_to_c "$temp_mc")
    ref_c=$(mc_to_c  "$ref_mc")
    p=$(pct "$temp_mc" "$ref_mc")

    # Pick status colour + label
    local sc sl
    if   (( p >= 90 )); then sc=$RED; sl="DANGER"
    elif (( p >= 70 )); then sc=$YLW; sl="  WARN"
    else                     sc=$GRN; sl="    OK"
    fi

    # Build bar
    local filled=$(( p * BAR_W / 100 ))
    local empty=$(( BAR_W - filled ))
    (( filled < 0 )) && filled=0; (( empty < 0 )) && empty=0
    local bar_fill bar_gap
    bar_fill=$(_rep '█' "$filled")
    bar_gap=$(_rep  '░' "$empty")

    # Fixed-width fields
    local lbl;      lbl=$(printf '%-*.*s' "$LABEL_W" "$LABEL_W" "$label")
    local temp_str; temp_str=$(awk "BEGIN{printf \"%5.1fC / %5.1fC\", $temp_mc/1000, $ref_mc/1000}")
    local stat;     stat=$(printf '[%-6s]' "$sl")   # [%-6s] → 8 chars total

    local vis=$(( ROW_OVERHEAD + BAR_W ))
    local content
    content="  ${WHT}${lbl}${RST} [${sc}${BLD}${bar_fill}${RST}${DIM}${bar_gap}${RST}]  ${WHT}${temp_str}${RST} ${sc}${BLD}${stat}${RST}"
    p_row "$vis" "$content"
}

# ══════════════════════════════════════════════════════════════════════════════
#  Fan sensor row
# ══════════════════════════════════════════════════════════════════════════════
# print_fan_row <label> <rpm> [max_rpm]
print_fan_row() {
    local label="$1" rpm="$2" max_rpm="${3:-0}"
    [[ "$rpm" =~ ^[0-9]+$ ]] || return 0

    local lbl; lbl=$(printf '%-*.*s' "$LABEL_W" "$LABEL_W" "$label")

    if [[ "$max_rpm" =~ ^[0-9]+$ ]] && (( max_rpm > 0 )); then
        local p; p=$(pct "$rpm" "$max_rpm")
        local filled=$(( p * BAR_W / 100 ))
        local empty=$(( BAR_W - filled ))
        (( filled < 0 )) && filled=0; (( empty < 0 )) && empty=0

        local sc; (( p >= 90 )) && sc=$RED || sc=$CYN
        local bar_fill bar_gap
        bar_fill=$(_rep '▪' "$filled")
        bar_gap=$(_rep  '·' "$empty")

        local temp_str; temp_str=$(printf '%5d RPM      ' "$rpm")  # 15 chars
        local stat;     stat=$(printf '[%6s]' 'FAN')

        local vis=$(( ROW_OVERHEAD + BAR_W ))
        local content
        content="  ${WHT}${lbl}${RST} [${sc}${BLD}${bar_fill}${RST}${DIM}${bar_gap}${RST}]  ${WHT}${temp_str}${RST} ${sc}${BLD}${stat}${RST}"
        p_row "$vis" "$content"
    else
        # No max known — plain display
        local info; info=$(printf '  %-*.*s  %d RPM' "$LABEL_W" "$LABEL_W" "$label" "$rpm")
        p_row "$(( 4 + LABEL_W + 2 + ${#rpm} + 4 ))" "${CYN}${info}${RST}"
    fi
}

# ══════════════════════════════════════════════════════════════════════════════
#  hwmon section
# ══════════════════════════════════════════════════════════════════════════════
show_hwmon() {
    local base=/sys/class/hwmon
    [[ -d "$base" ]] || return 0

    local any_printed=0

    for hwdir in "$base"/hwmon*/; do
        [[ -d "$hwdir" ]] || continue

        local name; name=$(rdf "${hwdir}name" "unknown")

        # Gather temperature and fan files
        local temp_files=() fan_files=()
        for tf in "${hwdir}"temp*_input; do [[ -r "$tf" ]] && temp_files+=("$tf"); done
        for ff in "${hwdir}"fan*_input;  do [[ -r "$ff" ]] && fan_files+=("$ff");  done

        (( ${#temp_files[@]} + ${#fan_files[@]} == 0 )) && continue

        # Print section header once
        if (( any_printed == 0 )); then
            p_sep
            p_sechdr "HARDWARE MONITORS"
            any_printed=1
        fi

        # Device sub-header
        p_blank
        local dev_label="  ┌─ ${name^^}"
        p_row "${#dev_label}" "${MGN}${BLD}${dev_label}${RST}"

        # Temperature sensors
        for tf in "${temp_files[@]}"; do
            local idx; idx=$(basename "$tf"); idx=${idx//[^0-9]/}
            local pfx="${hwdir}temp${idx}"

            local tval; tval=$(rdf "${pfx}_input" "")
            [[ "$tval" =~ ^-?[0-9]+$ ]] || continue
            (( tval <= 0 ))             && continue

            local lbl; lbl=$(rdf "${pfx}_label" "${name} T${idx}")

            # Best reference threshold: crit > max > 100 C fallback
            local ref=100000 rtype="ref"
            local cand
            if [[ -r "${pfx}_crit" ]]; then
                cand=$(rdf "${pfx}_crit" "0")
                [[ "$cand" =~ ^[0-9]+$ ]] && (( cand > 0 )) && ref=$cand && rtype="crit"
            fi
            if [[ $rtype != "crit" && -r "${pfx}_max" ]]; then
                cand=$(rdf "${pfx}_max" "0")
                [[ "$cand" =~ ^[0-9]+$ ]] && (( cand > 0 )) && ref=$cand && rtype="max"
            fi

            print_sensor_row "$lbl" "$tval" "$ref" "$rtype"
        done

        # Fan sensors
        for ff in "${fan_files[@]}"; do
            local idx; idx=$(basename "$ff"); idx=${idx//[^0-9]/}
            local pfx="${hwdir}fan${idx}"

            local rpm; rpm=$(rdf "${pfx}_input" "")
            [[ "$rpm" =~ ^[0-9]+$ ]] || continue

            local fan_lbl; fan_lbl=$(rdf "${pfx}_label" "${name} Fan ${idx}")
            local fan_max; fan_max=$(rdf "${pfx}_max"   "0")
            [[ "$fan_max" =~ ^[0-9]+$ ]] || fan_max=0

            print_fan_row "$fan_lbl" "$rpm" "$fan_max"
        done
    done

    (( any_printed )) && p_blank
}

# ══════════════════════════════════════════════════════════════════════════════
#  Thermal zones section
# ══════════════════════════════════════════════════════════════════════════════
show_thermal_zones() {
    local base=/sys/class/thermal
    [[ -d "$base" ]] || return 0

    # Collect zones
    local zones=()
    for z in "$base"/thermal_zone*/; do
        [[ -r "${z}temp" && -r "${z}type" ]] && zones+=("$z")
    done
    (( ${#zones[@]} == 0 )) && return 0

    p_sep
    p_sechdr "THERMAL ZONES"
    p_blank

    for z in "${zones[@]}"; do
        local ztype; ztype=$(rdf "${z}type" "unknown")
        local ztemp; ztemp=$(rdf "${z}temp" "")
        [[ "$ztemp" =~ ^-?[0-9]+$ ]] || continue
        (( ztemp < -40000 )) && continue   # skip bogus readings (e.g. -274°C hysteresis)

        # Find the lowest critical trip point value for this zone
        local crit_mc=0
        for tp_type in "${z}"trip_point_*_type; do
            [[ -r "$tp_type" ]] || continue
            local tp_kind; tp_kind=$(rdf "$tp_type" "")
            if [[ "$tp_kind" == "critical" ]]; then
                local tp_temp_file="${tp_type/_type/_temp}"
                if [[ -r "$tp_temp_file" ]]; then
                    local tp_val; tp_val=$(rdf "$tp_temp_file" "0")
                    [[ "$tp_val" =~ ^[0-9]+$ ]] && (( tp_val > 0 )) && \
                    (( crit_mc == 0 || tp_val < crit_mc )) && crit_mc=$tp_val
                fi
            fi
        done

        local ref=$crit_mc rtype="crit"
        (( ref <= 0 )) && ref=100000 && rtype="ref"

        print_sensor_row "$ztype" "$ztemp" "$ref" "$rtype"
    done

    p_blank
}

# ══════════════════════════════════════════════════════════════════════════════
#  Cooling devices section
# ══════════════════════════════════════════════════════════════════════════════
show_cooling() {
    local base=/sys/class/thermal
    [[ -d "$base" ]] || return 0

    # Collect cooling devices that are actually doing something
    local active_cdevs=()
    for c in "$base"/cooling_device*/; do
        [[ -r "${c}type" && -r "${c}cur_state" && -r "${c}max_state" ]] || continue
        local cur; cur=$(rdf "${c}cur_state" "0")
        local max; max=$(rdf "${c}max_state" "0")
        [[ "$max" =~ ^[0-9]+$ ]] && (( max > 0 )) && active_cdevs+=("$c")
    done
    (( ${#active_cdevs[@]} == 0 )) && return 0

    p_sep
    p_sechdr "COOLING DEVICES"
    p_blank

    for c in "${active_cdevs[@]}"; do
        local ctype; ctype=$(rdf "${c}type" "unknown")
        local cur;   cur=$(rdf  "${c}cur_state" "0")
        local max;   max=$(rdf  "${c}max_state" "1")
        [[ "$cur" =~ ^[0-9]+$ && "$max" =~ ^[0-9]+$ ]] || continue
        (( max <= 0 )) && max=1

        local p; p=$(pct "$cur" "$max")
        local lbl; lbl=$(printf '%-*.*s' "$LABEL_W" "$LABEL_W" "$ctype")

        # Bar
        local filled=$(( p * BAR_W / 100 ))
        local empty=$(( BAR_W - filled ))
        (( filled < 0 )) && filled=0; (( empty < 0 )) && empty=0

        local sc; (( p >= 90 )) && sc=$RED || (( p >= 50 )) && sc=$YLW || sc=$GRN
        local bar_fill bar_gap
        bar_fill=$(_rep '▪' "$filled")
        bar_gap=$(_rep  '·' "$empty")

        local state_str; state_str=$(printf ' st %3d / %3d  ' "$cur" "$max")   # 15 chars
        local stat; stat=$(printf '[%6s]' 'COOL')

        local vis=$(( ROW_OVERHEAD + BAR_W ))
        local content
        content="  ${WHT}${lbl}${RST} [${sc}${BLD}${bar_fill}${RST}${DIM}${bar_gap}${RST}]  ${WHT}${state_str}${RST} ${sc}${BLD}${stat}${RST}"
        p_row "$vis" "$content"
    done

    p_blank
}

# ══════════════════════════════════════════════════════════════════════════════
#  Key/value summary row helper
# ══════════════════════════════════════════════════════════════════════════════
p_kv() {
    local key="$1" val="$2" kc="${3:-$WHT}" vc="${4:-$CYN}"
    local indent=4
    local klen=${#key} vlen=${#val}
    local dotw=$(( INNER - indent - klen - vlen - 2 ))
    (( dotw < 1 )) && dotw=1
    local dots; dots=$(_rep '·' "$dotw")
    local vis=$(( indent + klen + dotw + vlen + 2 ))
    p_row "$vis" "$(printf '%*s%s%s%s %s%s%s %s%s%s' \
        "$indent" '' \
        "$kc"  "$key" "$RST" \
        "$DIM" "$dots" "$RST" \
        "$vc"  "$val" "$RST")"
}

# ══════════════════════════════════════════════════════════════════════════════
#  Overall system health quick summary
# ══════════════════════════════════════════════════════════════════════════════
show_summary() {
    p_sep
    p_sechdr "SYSTEM OVERVIEW"
    p_blank

    local hostname; hostname=$(hostname 2>/dev/null || echo "unknown")
    local kernel;   kernel=$(uname -r   2>/dev/null || echo "unknown")
    local now;      now=$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "unknown")

    p_kv "Hostname"   "$hostname" "$WHT" "$CYN"
    p_kv "Kernel"     "$kernel"   "$WHT" "$CYN"
    p_kv "Timestamp"  "$now"      "$WHT" "$CYN"

    # Count available sensors
    local sensor_count=0
    [[ -d /sys/class/hwmon   ]] && for tf in /sys/class/hwmon/hwmon*/temp*_input;  do [[ -r "$tf" ]] && (( sensor_count++ )); done
    [[ -d /sys/class/thermal ]] && for zf in /sys/class/thermal/thermal_zone*/temp; do [[ -r "$zf" ]] && (( sensor_count++ )); done
    p_kv "Sensors found" "$sensor_count" "$WHT" "$CYN"

    p_blank
}

# ══════════════════════════════════════════════════════════════════════════════
#  MAIN
# ══════════════════════════════════════════════════════════════════════════════
main() {
    p_top
    p_blank
    p_center "  T H E R M A L   D A S H B O A R D  " "${CYN}"
    p_center "Linux Kernel Sensor Monitor" "$WHT"
    p_blank

    show_summary
    show_hwmon
    show_thermal_zones
    show_cooling

    p_sep
    p_center "Data sourced from /sys/class/hwmon  &  /sys/class/thermal" "$DIM"
    p_blank
    p_bot
}

main
