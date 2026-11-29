# shellcheck shell=bash

actions_yq=yq

# Set by actions_yq_available: 1 when this yq reports physical file lines,
# 0 when it reports lines relative to the document. Unset until the probe
# runs; read_actions_references detects lazily when a caller skipped it.
actions_yq_lines_physical=

actions_yq_available() {
  local answer
  answer=$(printf 'uses: value\n' | "$actions_yq" -N -r \
    'explode(.) | .uses | [line, column, style, .] | join("\t")' 2>/dev/null) ||
    return 1
  [[ "$answer" == $'1\t7\t\tvalue' ]] || return 1
  # yq 4.54.2 changed `line` from document-relative to physical. Probe a
  # document with leading lines and record which numbering this yq uses, so
  # the offset below is applied only when the numbers need it. Anything else
  # fails closed: an unknown numbering must never be guessed at.
  answer=$(printf '# c\n---\nuses: value\n' | "$actions_yq" -N -r \
    'explode(.) | .uses | line' 2>/dev/null) || return 1
  case "$answer" in
    1) actions_yq_lines_physical=0 ;;
    3) actions_yq_lines_physical=1 ;;
    *) return 1 ;;
  esac
  return 0
}

# yq 4.53.3 reports a node's line relative to its document: leading blank
# lines, comments, directives and the `---` marker do not count, while every
# line after the document starts does. yq 4.54.2+ reports physical lines
# instead; actions_yq_lines_physical records which numbering the installed
# yq uses, and the offset is applied only for the document-relative one.
# The document starts at the first `%TAG` directive when one is present:
# yq counts from there, so the marker and everything after it already name
# physical lines. Otherwise it starts at the first content line.
# Print the offset, the physical line the content starts on, and the column
# adjustment for content on a `---` line, as three space-separated numbers.
# Content on the same line as `---` is reported with columns relative to the
# content start on both yq generations, so that adjustment is unconditional
# (zero unless the document starts on such a line).
# A trailing comment on the `---` marker is rejected for document-relative
# yq: that parser swallows the next line into the comment, so the document
# it reports is not the document in the file. Newer yq parses it, so the
# rejection applies only while the installed yq numbers lines relatively.
# A BOM counts as content on both sides, so it needs no special case.
yaml_document_offset() {
  local LC_ALL=C
  local file=$1 label=${2:-$1} line_number=0 line tag_line=0 doc_line=0 adjust=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    line_number=$((line_number + 1))
    # Blank lines and full-line comments precede the document.
    if [[ "$line" =~ ^[[:blank:]]*$ ||
      "$line" =~ ^[[:blank:]]*# ]]; then
      continue
    fi
    # Directives precede the document. The first `%TAG` starts it: yq
    # counts from there, so nothing after it needs translating.
    if [[ "$line" =~ ^[[:blank:]]*% ]]; then
      if [[ "$tag_line" -eq 0 &&
        "$line" =~ ^[[:blank:]]*%TAG([[:blank:]]|$) ]]; then
        tag_line=$line_number
      fi
      continue
    fi
    # A trailing comment on the `---` marker swallows the next line under
    # document-relative yq. Refuse the file rather than report positions
    # for a document yq misread. After a `%TAG` the marker is inside the
    # document already, so the comment is harmless there; newer yq parses
    # it either way.
    if [[ "$line" =~ ^[[:blank:]]*---[[:blank:]]+[#] ]]; then
      if [[ "$tag_line" -eq 0 && "${actions_yq_lines_physical:-0}" -eq 0 ]]; then
        printf 'unsupported comment after --- in %s: move the comment to its own line\n' \
          "$label" >&2
        return 1
      fi
      continue
    fi
    # A bare `---` marker precedes the document.
    if [[ "$line" =~ ^[[:blank:]]*---$ ||
      "$line" =~ ^[[:blank:]]*---[[:blank:]]+$ ]]; then
      continue
    fi
    # First content line. Content on the same line as `---` is reported
    # with columns relative to the content start, so record how far past
    # the marker the content sits. With a `%TAG` the columns are physical
    # already, so there is nothing to adjust.
    doc_line=$line_number
    if [[ "$tag_line" -eq 0 &&
      "$line" =~ ^[[:blank:]]*---[[:blank:]]+([^[:blank:]#].*)$ ]]; then
      adjust=$((${#line} - ${#BASH_REMATCH[1]}))
    fi
    break
  done <"$file"
  if [[ "$tag_line" -ne 0 ]]; then
    printf '%d %d %d\n' "$((tag_line - 1))" "$doc_line" 0
  elif [[ "$doc_line" -ne 0 ]]; then
    printf '%d %d %d\n' "$((doc_line - 1))" "$doc_line" "$adjust"
  else
    printf '0 0 0\n'
  fi
}

# Use the parser's scalar values for policy and its source positions to change
# only the bytes of a use site. Comments, shell strings and unrelated YAML
# fields can contain dependency examples but cannot select Actions code.
# Translate yq's document-relative rows to physical file lines first, so the
# rewrite and the verifier both name the line the use site is really on.
# Newer yq reports physical lines already; the translation is skipped there.
# Columns for content on a `---` line need the same treatment on both
# generations, since yq reports them relative to the content start.
read_actions_references() {
  local file=$1 label=$2
  local offset offset_line doc_line adjust records row column style controls value
  if [[ -z "${actions_yq_lines_physical:-}" ]]; then
    actions_yq_available || {
      printf 'cannot determine yq line numbering for %s\n' "$label" >&2
      return 1
    }
  fi
  offset_line=$(yaml_document_offset "$file" "$label") || return 1
  read -r offset doc_line adjust <<<"$offset_line"
  records=$("$actions_yq" -N -r -p yaml -o yaml '
    explode(.) | (.jobs[].uses, .jobs[].steps[].uses, .runs.steps[].uses)
    | select(tag == "!!str")
    | select(test("(?i)^cgraf78/actions/"))
    | [line, column, ((style | select(. != "")) // "plain"),
       test("[[:cntrl:]]"), sub("[[:cntrl:]]"; "?")]
    | join("\t")
  ' "$file") || {
    printf 'cannot parse Actions references in %s\n' "$label" >&2
    return 1
  }
  [[ -n "$records" ]] || return 0
  while IFS=$'\t' read -r row column style controls value || [[ -n "$row" ]]; do
    if [[ "$actions_yq_lines_physical" -eq 0 ]]; then
      row=$((row + offset))
    fi
    if [[ "$adjust" -gt 0 && "$row" -eq "$doc_line" ]]; then
      column=$((column + adjust))
    fi
    printf '%s\t%s\t%s\t%s\t%s\n' \
      "$row" "$column" "$style" "$controls" "$value"
  done <<<"$records"
}

valid_actions_ref() {
  local value=$1 controls=$2 style=$3 label=$4 row=$5
  if [[ "$controls" == true || "$value" != ?*@?* ||
    ("$style" == plain && "${value#*@}" == *,*) ]]; then
    printf 'invalid Actions reference spelling in %s:%s\n' "$label" "$row" >&2
    return 1
  fi
}

# The parser reports one-based Unicode columns. Translate to a byte offset
# independently of the maintainer or runner's locale.
yaml_byte_offset() {
  local LC_ALL=C
  local line=$1 column=$2 offset=0
  while [[ "$column" -gt 1 && "$offset" -lt "${#line}" ]]; do
    offset=$((offset + 1))
    while [[ "${line:offset:1}" == [$'\200'-$'\277'] ]]; do
      offset=$((offset + 1))
    done
    column=$((column - 1))
  done
  printf '%d\n' "$offset"
}

# Consume reference records sorted by original source position. Block scalar
# values for a literal use occupy the next line. Require an exact span for
# rewrites, so a stale alias or escape cannot change unrelated YAML.
render_actions_references() {
  local LC_ALL=C
  local label=$2 target=$3
  local row column style controls value raw wanted offset
  local line newline line_number=0 cursor rendered

  IFS=$'\t' read -r row column style controls value <&3 || return 1
  while :; do
    if IFS= read -r line; then
      newline=$'\n'
    elif [[ -n "$line" ]]; then
      newline=
    else
      break
    fi
    line_number=$((line_number + 1))
    cursor=0
    rendered=
    while [[ -n "$row" ]]; do
      case "$style" in
        folded | literal) [[ $((row + 1)) -eq "$line_number" ]] || break ;;
        *) [[ "$row" -eq "$line_number" ]] || break ;;
      esac
      valid_actions_ref "$value" "$controls" "$style" "$label" "$row" || return 1
      if [[ "${value#*@}" != "$target" ]]; then
        wanted="${value%%@*}@$target"
        case "$style" in
          single)
            raw="'$value'"
            wanted="'$wanted'"
            ;;
          double)
            raw="\"$value\""
            wanted="\"$wanted\""
            ;;
          *) raw=$value ;;
        esac
        case "$style" in
          folded | literal)
            offset=${line%%[![:blank:]]*}
            offset=${#offset}
            ;;
          *) offset=$(yaml_byte_offset "$line" "$column") || return ;;
        esac
        if [[ "$offset" -lt "$cursor" || "${line:offset:${#raw}}" != "$raw" ]]; then
          printf 'cannot rewrite Actions reference in %s:%s; use a literal ref\n' \
            "$label" "$row" >&2
          return 1
        fi
        rendered+="${line:cursor:offset-cursor}$wanted"
        cursor=$((offset + ${#raw}))
      fi
      IFS=$'\t' read -r row column style controls value <&3 || row=
    done
    printf '%s%s%s' "$rendered" "${line:cursor}" "$newline" || return 1
  done
  if [[ -n "$row" ]]; then
    printf 'cannot locate Actions reference in %s:%s\n' "$label" "$row" >&2
    return 1
  fi
} 3<<<"$4" <"$1"
