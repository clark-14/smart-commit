#!/bin/zsh
# smart-commit - conventional commits generated from the staged diff by a local Ollama model
# https://github.com/clark-14/smart-commit

setopt pipefail

# === CONFIGURATION ===
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
PROMPT_DIR_USER="${XDG_CONFIG_HOME:-$HOME/.config}/smart-commit/prompts"
PROMPT_DIR_REPO="${SCRIPT_DIR}/prompts"
MODEL="${SMART_COMMIT_MODEL:-}"                  # empty: first installed model of PREFERRED_MODELS
PREFERRED_MODELS=(qwen2.5-coder:7b llama3.1:8b mistral:latest)
TIMEOUT="${SMART_COMMIT_TIMEOUT:-120}"
SUBJECT_MAX_LENGTH="${SMART_COMMIT_SUBJECT_MAX_LENGTH:-72}"
BODY_MAX_LENGTH="${SMART_COMMIT_BODY_MAX_LENGTH:-500}"
BODY_WRAP="${SMART_COMMIT_BODY_WRAP:-72}"
MAX_DIFF_CHARS="${SMART_COMMIT_MAX_DIFF_CHARS:-6000}"
COMMIT_TYPES=(feat fix docs style refactor perf test chore ci build)

# === DEFAULT PROMPT TEMPLATES ===
# Used only when no external file exists in the user or repo prompt directories.
# Keep these in sync with prompts/*.txt.

DEFAULT_FILE_PROMPT='Describe one file change from a git diff.

File: ${FILE_NAME}
Change: ${FILE_STATUS}
<diff>
${FILE_DIFF}
</diff>

Task:
- Write exactly ONE sentence describing what the change does, concretely: name the function, feature, rule or value affected.
- Max 140 characters.
- Impersonal and factual. Lowercase imperative mood, for example "validate token expiry before issuing a session".
- Do not mention the diff, the file, tooling, or AI.

Output only the sentence.'

DEFAULT_TYPE_PROMPT='Analyze these staged changes and choose the conventional commit type and scope.

Changed files and summaries (${FILE_COUNT} total):
${ACCUMULATED_CHANGES}

Types:
- feat: adds a new function, method, endpoint, option or capability that users or callers can use
- fix: corrects wrong behavior, a crash or a wrong result
- docs: documentation only
- style: formatting or whitespace only, no logic change
- refactor: restructures code (moves, renames, extracts) with the same behavior; never use it for new functions
- perf: makes something measurably faster or leaner
- test: adds or changes tests only
- chore: maintenance, dependencies, configuration, tooling
- ci: CI/CD pipeline files
- build: build system or packaging

When unsure between feat and refactor: if the change adds behavior, it is feat.

Scope: the single module or area the change belongs to (for example auth, api, parser, cli). Use lowercase, one word or kebab-case. Leave it empty if the changes span many unrelated areas.
Files marked importance="minor" are dependency, lock or generated files: ignore them unless they are the only changes.

Output exactly these two lines and nothing else:
TYPE: <type>
SCOPE: <scope or empty>'

DEFAULT_FINAL_PROMPT_NONVERBOSE='You write conventional commit subjects.

Staged changes (${FILE_COUNT} files):
${ACCUMULATED_CHANGES}

Task:
- Find the single most important change above and name it concretely: what changed and where.
- Files marked importance="minor" are dependency, lock or generated files: ignore them unless they are the only changes.
- You do NOT need to mention every file.

Constraints:
- Use exactly this prefix: ${TYPE}${SCOPE}:
- Subject: lowercase, imperative mood, no trailing period
- Max ${SUBJECT_MAX_LENGTH} characters in total, as short as possible while staying specific
- Never use vague words such as update, changes, misc, improve, various, stuff
- Never name file paths or file names in the subject

Good subject examples (after the prefix): "validate input length in the signup form", "cache user lookups for five minutes", "remove deprecated v1 export endpoint".

Output only one line:
${TYPE}${SCOPE}: <subject>'

DEFAULT_FINAL_PROMPT_VERBOSE='You write conventional commit messages.

Staged changes (${FILE_COUNT} files):
${ACCUMULATED_CHANGES}

Task:
- Find the single most important change above and name it concretely: what changed and where.
- Files marked importance="minor" are dependency, lock or generated files: ignore them unless they are the only changes.
- You do NOT need to mention every file.

Constraints:
- Use exactly this prefix: ${TYPE}${SCOPE}:
- Subject: lowercase, imperative mood, no trailing period
- Max ${SUBJECT_MAX_LENGTH} characters in total, as short as possible while staying specific
- Never use vague words such as update, changes, misc, improve, various, stuff
- Never name file paths or file names in the subject
- Good subject examples (after the prefix): "validate input length in the signup form", "cache user lookups for five minutes"

Output format:
Line 1: ${TYPE}${SCOPE}: <subject>
Line 2: (empty)
Line 3+: body, 2 to 4 plain sentences explaining what changed and why, max ${BODY_MAX_LENGTH} characters, no bullets, no markdown, no file names or paths, and do not start with "This commit"

No preamble.'

# === PROMPT LOADING ===
get_prompt_content() {
    local prompt_file="$1"
    local default_content="$2"

    if [[ -f "${PROMPT_DIR_USER}/${prompt_file}" ]]; then
        cat "${PROMPT_DIR_USER}/${prompt_file}"
    elif [[ -f "${PROMPT_DIR_REPO}/${prompt_file}" ]]; then
        cat "${PROMPT_DIR_REPO}/${prompt_file}"
    else
        printf '%s\n' "$default_content"
    fi
}

get_prompt_source() {
    local prompt_file="$1"

    if [[ -f "${PROMPT_DIR_USER}/${prompt_file}" ]]; then
        printf '%s\n' "user (${PROMPT_DIR_USER}/${prompt_file})"
    elif [[ -f "${PROMPT_DIR_REPO}/${prompt_file}" ]]; then
        printf '%s\n' "repo (${PROMPT_DIR_REPO}/${prompt_file})"
    else
        printf '%s\n' "embedded default"
    fi
}

get_file_prompt()           { get_prompt_content "file_prompt.txt" "$DEFAULT_FILE_PROMPT"; }
get_type_prompt()           { get_prompt_content "type_prompt.txt" "$DEFAULT_TYPE_PROMPT"; }
get_final_prompt_verbose()  { get_prompt_content "final_prompt_verbose.txt" "$DEFAULT_FINAL_PROMPT_VERBOSE"; }
get_final_prompt_nonverbose() { get_prompt_content "final_prompt_nonverbose.txt" "$DEFAULT_FINAL_PROMPT_NONVERBOSE"; }

# === COLORS (real escape bytes, so they survive printf and print -r) ===
RED=$'\033[0;31m'
GREEN=$'\033[0;32m'
YELLOW=$'\033[1;33m'
CYAN=$'\033[0;36m'
GRAY=$'\033[0;90m'
BOLD=$'\033[1m'
NC=$'\033[0m'

# === FLAGS ===
NO_AI=false
VERBOSE=false
FAST=false
NO_TEST=false
SHOW_CONFIG=false

usage() {
    cat <<EOF
Usage: smart-commit.sh [options]

  --verbose   subject plus body explaining what changed and why
  --fast      no prompts: AI picks type and scope, commits right away
  --no-ai     manual mode, no model calls
  --no-test   leave test files out of the analysis
  --config    show resolved model, limits and prompt sources
  --help      show this help

Environment:
  SMART_COMMIT_MODEL, SMART_COMMIT_TIMEOUT, SMART_COMMIT_SUBJECT_MAX_LENGTH,
  SMART_COMMIT_BODY_MAX_LENGTH, SMART_COMMIT_BODY_WRAP, SMART_COMMIT_MAX_DIFF_CHARS
EOF
}

for arg in "$@"; do
    case "$arg" in
        --no-ai) NO_AI=true ;;
        --verbose) VERBOSE=true ;;
        --fast) FAST=true ;;
        --no-test) NO_TEST=true ;;
        --config) SHOW_CONFIG=true ;;
        --help|-h) usage; exit 0 ;;
        *) printf '%s\n' "${RED}[err]${NC} unknown option: $arg" >&2; usage >&2; exit 1 ;;
    esac
done

# === UTILITIES ===
log_info()       { printf '%s\n' "${CYAN}[i]${NC} $*"; }
log_generating() { printf '%s\n' "${CYAN}[ai]${NC} $*"; }
log_ok()         { printf '%s\n' "${GREEN}[ok]${NC} $*"; }
log_warn()       { printf '%s\n' "${YELLOW}[warn]${NC} $*" >&2; }
log_err()        { printf '%s\n' "${RED}[err]${NC} $*" >&2; }

divider() { print -P "%F{green}----------------------------------------%f"; }

# Timeout helper, chosen once. Empty array expands to nothing.
TIMEOUT_CMD=()
if command -v timeout >/dev/null 2>&1; then
    TIMEOUT_CMD=(timeout "$TIMEOUT")
elif command -v gtimeout >/dev/null 2>&1; then
    TIMEOUT_CMD=(gtimeout "$TIMEOUT")
fi

# === AI SETUP ===
AI_READY=false
AI_STATUS="not checked"
INSTALLED_MODELS=""

model_is_installed() {
    printf '%s\n' "$INSTALLED_MODELS" | grep -Fxq -e "$1" -e "$1:latest"
}

# Resolve the model and check that ollama is reachable and the model is pulled.
setup_ai() {
    AI_READY=false

    if ! command -v ollama >/dev/null 2>&1; then
        AI_STATUS="ollama is not installed"
        return 1
    fi

    if ! ollama list >/dev/null 2>&1; then
        AI_STATUS="ollama server is not reachable (try: ollama serve)"
        return 1
    fi

    INSTALLED_MODELS="$(ollama list 2>/dev/null | awk 'NR>1 && NF {print $1}')"

    if [[ -z "$MODEL" ]]; then
        local candidate
        for candidate in "${PREFERRED_MODELS[@]}"; do
            if model_is_installed "$candidate"; then
                MODEL="$candidate"
                break
            fi
        done
        [[ -z "$MODEL" ]] && MODEL="mistral"
    fi

    if ! model_is_installed "$MODEL"; then
        AI_STATUS="model '$MODEL' is not installed (run: ollama pull $MODEL)"
        return 1
    fi

    AI_READY=true
    AI_STATUS="$MODEL"
    return 0
}

# Call the model once with timeout; prints the raw answer.
call_ollama() {
    local text="$1"
    local attempt output rc

    for attempt in 1 2; do
        # </dev/null: ollama would otherwise read the rest of our stdin as extra prompt text.
        output="$("${TIMEOUT_CMD[@]}" ollama run "$MODEL" "$text" </dev/null 2>/dev/null)"
        rc=$?

        if [[ $rc -eq 0 && -n "$output" ]]; then
            printf '%s\n' "$output"
            return 0
        fi

        if [[ $attempt -lt 2 ]]; then
            log_warn "model call failed (attempt $attempt), retrying"
        fi
    done

    return 1
}

# === CONFIG VIEW ===
if $SHOW_CONFIG; then
    if ! $NO_AI; then setup_ai >/dev/null 2>&1; fi

    echo "${BOLD}Smart Commit Configuration${NC}"
    echo "Model: ${AI_STATUS}"
    echo "Subject max length: ${SUBJECT_MAX_LENGTH} chars"
    echo "Body max length (verbose): ${BODY_MAX_LENGTH} chars, wrapped at ${BODY_WRAP}"
    echo "Max diff chars per file: ${MAX_DIFF_CHARS}"
    echo "Timeout: ${TIMEOUT}s per model call"
    echo "User prompt directory: $PROMPT_DIR_USER"
    echo "Repository prompt directory: $PROMPT_DIR_REPO"
    echo ""
    echo "Prompt sources:"

    custom_found=false
    for prompt_file in "file_prompt.txt" "type_prompt.txt" "final_prompt_verbose.txt" "final_prompt_nonverbose.txt"; do
        source_desc="$(get_prompt_source "$prompt_file")"
        if [[ "$source_desc" == user* || "$source_desc" == repo* ]]; then
            echo "  ${GREEN}*${NC} $prompt_file -> $source_desc"
            custom_found=true
        else
            echo "  ${GRAY}-${NC} $prompt_file -> $source_desc"
        fi
    done

    echo ""
    if ! $custom_found; then
        echo "${CYAN}To customize prompts:${NC}"
        echo "  mkdir -p $PROMPT_DIR_USER"
        echo "  cp $PROMPT_DIR_REPO/*.txt $PROMPT_DIR_USER/   # then edit only what you need"
    else
        echo "${CYAN}To reset user prompts:${NC}"
        echo "  rm -rf $PROMPT_DIR_USER"
    fi
    exit 0
fi

# === TEMPLATES ===
# Expand known placeholders without eval.
expand_template() {
    local template="$1"
    template="${template//'${ACCUMULATED_CHANGES}'/$ACCUMULATED_CHANGES}"
    template="${template//'${FILE_NAME}'/$FILE_NAME}"
    template="${template//'${FILE_STATUS}'/$FILE_STATUS}"
    template="${template//'${FILE_DIFF}'/$FILE_DIFF}"
    template="${template//'${FILE_COUNT}'/$FILE_COUNT}"
    template="${template//'${TYPE}'/$TYPE}"
    template="${template//'${SCOPE}'/$SCOPE}"
    template="${template//'${SUBJECT_MAX_LENGTH}'/$SUBJECT_MAX_LENGTH}"
    template="${template//'${BODY_MAX_LENGTH}'/$BODY_MAX_LENGTH}"
    printf '%s\n' "$template"
}

# Truncate oversized diffs so prompts stay small and focused.
truncate_diff() {
    local diff_text="$1"

    if (( ${#diff_text} > MAX_DIFF_CHARS )); then
        printf '%s\n' "${diff_text[1,$MAX_DIFF_CHARS]}"$'\n... (diff truncated for brevity)'
    else
        printf '%s\n' "$diff_text"
    fi
}

# === FILE CLASSIFICATION ===
# Lock and generated files rarely matter for the message; skip the AI call for them.
is_trivial_file() {
    case "$1" in
        *package-lock.json|*npm-shrinkwrap.json|*yarn.lock|*pnpm-lock.yaml|*Gemfile.lock|*poetry.lock|*Cargo.lock|*go.sum|*composer.lock|*.min.js|*.min.css|*.map)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

trivial_file_summary() {
    case "$1" in
        *.min.js|*.min.css|*.map) printf '%s\n' "update generated asset" ;;
        *) printf '%s\n' "update dependency lock file" ;;
    esac
}

is_test_file() {
    case "$1" in
        test/*|tests/*|*/test/*|*/tests/*|*_test.*|*.test.*) return 0 ;;
    esac
    return 1
}

is_doc_file() {
    case "$1" in
        *.md|*.rst|*.txt|docs/*|*/docs/*|LICENSE|*/LICENSE) return 0 ;;
    esac
    return 1
}

is_ci_file() {
    case "$1" in
        .github/*|*/.github/*|.gitlab-ci.yml|.circleci/*|.travis.yml|azure-pipelines.yml|Jenkinsfile|*/Jenkinsfile) return 0 ;;
    esac
    return 1
}

# Unambiguous cases decided from file paths alone: tests, docs, CI, lock/generated files.
# Prints a type, or nothing when the AI has to decide.
suggest_type_from_paths() {
    local f all_tests=true all_docs=true all_ci=true all_trivial=true

    for f in "${STAGED_FILES[@]}"; do
        is_test_file "$f" || all_tests=false
        is_doc_file "$f" || all_docs=false
        is_ci_file "$f" || all_ci=false
        is_trivial_file "$f" || all_trivial=false
    done

    if $all_tests; then printf '%s\n' "test"
    elif $all_docs; then printf '%s\n' "docs"
    elif $all_ci; then printf '%s\n' "ci"
    elif $all_trivial; then printf '%s\n' "chore"
    fi
}

# Files that usually should not end up in a commit. Warn (and abort in fast mode).
warn_sensitive_files() {
    local f
    local hits=()

    for f in "$@"; do
        case "$f" in
            *.example|*.sample|*.template|*.dist) continue ;;
            .env|*/.env|.env.*|*/.env.*|*.pem|*.key|*.p12|*.pfx|id_rsa|*/id_rsa|id_ed25519|*/id_ed25519|*credentials.json|*secrets.*)
                hits+=("$f") ;;
        esac
    done

    if (( ${#hits[@]} > 0 )); then
        log_warn "possibly sensitive files are staged: ${hits[*]}"
        if $FAST; then
            log_err "aborting fast commit; unstage them with: git restore --staged <file>"
            exit 1
        fi
    fi
}

# === TEXT NORMALIZATION ===
normalize_scope() {
    local s="$1"

    s="${s:l}"
    s="${s//[\"\'()]/}"
    s="$(printf '%s' "$s" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]_]+/-/g; s/[^a-z0-9./-]+/-/g; s/-+/-/g; s/^[-./]+//; s/[-./]+$//')"

    case "$s" in
        none|null|na|n/a|empty|-) s="" ;;
    esac

    printf '%s\n' "$s"
}

is_valid_type() {
    local t
    for t in "${COMMIT_TYPES[@]}"; do
        [[ "$t" == "$1" ]] && return 0
    done
    return 1
}

# Strip labels the model may add ("Line 1:", "Subject:", ...) and markdown fences.
clean_model_output() {
    printf '%s\n' "$1" | sed -E '/^[[:space:]]*```/d'
}

strip_labels() {
    printf '%s\n' "$1" | sed -E 's/^[[:space:]]*([Ll]ine 1|[Ss]ubject|[Cc]ommit message|[Oo]utput)[[:space:]]*:[[:space:]]*//'
}

# Build "<type>(<scope>): <desc>", lowercase, no trailing period, within SUBJECT_MAX_LENGTH.
# Cuts only at word boundaries.
normalize_subject_line() {
    local raw="$1"
    local prefix="${TYPE}${SCOPE}: "
    local desc cut max last

    desc="$(printf '%s' "$raw" | tr '\n' ' ' | sed -E 's/`//g; s/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g')"
    desc="${desc//\"/}"
    desc="$(printf '%s' "$desc" | sed -E 's/^[A-Za-z]+(\([^)]*\))?!?:[[:space:]]*//; s/^[Ss]ubject:[[:space:]]*//; s/[[:space:].]+$//')"

    [[ -z "$desc" ]] && desc="update staged changes"

    if [[ "${desc[2]}" != [A-Z] ]]; then
        desc="${desc[1]:l}${desc[2,-1]}"
    fi

    # Conventional subjects are imperative: "adds x" becomes "add x".
    desc="$(printf '%s' "$desc" | sed -E 's/^adds /add /; s/^removes /remove /; s/^fixes /fix /; s/^updates /update /; s/^refactors /refactor /; s/^introduces /introduce /; s/^implements /implement /; s/^replaces /replace /; s/^returns /return /; s/^handles /handle /; s/^improves /improve /; s/^creates /create /; s/^enables /enable /; s/^disables /disable /; s/^moves /move /; s/^renames /rename /; s/^validates /validate /; s/^ensures /ensure /; s/^prevents /prevent /; s/^extracts /extract /; s/^switches /switch /; s/^drops /drop /; s/^sets /set /; s/^uses /use /; s/^makes /make /; s/^allows /allow /; s/^stops /stop /; s/^adjusts /adjust /; s/^deletes /delete /; s/^removes /remove /')"

    max=$(( SUBJECT_MAX_LENGTH - ${#prefix} ))
    (( max < 20 )) && max=20

    if (( ${#desc} > max )); then
        cut="${desc[1,$max]}"
        if [[ "${desc[$((max+1))]}" != " " && "$cut" == *" "* ]]; then
            cut="${cut% *}"
        fi
        desc="$cut"
        # Drop dangling filler words at the end.
        while [[ "$desc" == *" "* ]]; do
            last="${desc##* }"
            case "$last" in
                and|or|the|a|an|of|for|with|to|in|on|from|by|via|into) desc="${desc% *}" ;;
                *) break ;;
            esac
        done
    fi

    printf '%s%s\n' "$prefix" "$desc"
}

# Everything after the first non-empty line, trimmed of blank edges and labels.
extract_body() {
    clean_model_output "$1" | awk '
        !started { if ($0 ~ /[^[:space:]]/) started = 1; next }
        { lines[++n] = $0 }
        END {
            s = 1; while (s <= n && lines[s] ~ /^[[:space:]]*$/) s++
            e = n; while (e >= s && lines[e] ~ /^[[:space:]]*$/) e--
            for (i = s; i <= e; i++) print lines[i]
        }' | sed -E 's/^[[:space:]]*([Bb]ody|[Ll]ine [0-9]+\+?)[[:space:]]*:[[:space:]]*//'
}

format_body() {
    local body="$1"

    body="${body//\`/}"
    body="$(printf '%s\n' "$body" | fold -s -w "$BODY_WRAP")"
    if (( ${#body} > BODY_MAX_LENGTH )); then
        body="${body[1,$BODY_MAX_LENGTH]}"
        body="${body%$'\n'*}"
    fi
    printf '%s\n' "$body"
}

normalize_ai_commit_message() {
    local ai_output="$1"
    local subject body

    subject="$(clean_model_output "$ai_output" | awk 'NF {print; exit}')"
    subject="$(strip_labels "$subject")"
    subject="$(normalize_subject_line "$subject")"

    if $VERBOSE; then
        body="$(format_body "$(extract_body "$ai_output")")"
        if [[ -n "$body" ]]; then
            printf '%s\n\n%s\n' "$subject" "$body"
            return 0
        fi
    fi

    printf '%s\n' "$subject"
}

# Subject checks used to decide whether to ask the model again.
subject_is_too_generic() {
    local lowered="${1:l}"
    [[ "$lowered" =~ ':[[:space:]]*(update|changes|misc|various|improve|fixes?)$' ]]
}

subject_appears_incomplete() {
    local prefix="${TYPE}${SCOPE}: "
    local desc="${1#"$prefix"}"
    (( ${#desc} < 8 ))
}

# Subjects naming a path ("src/utils/cache.js") are noise; the message should name the behavior.
subject_mentions_path() {
    local prefix="${TYPE}${SCOPE}: "
    local desc="${1#"$prefix"}"
    [[ "$desc" == */* || "$desc" =~ '\.[a-z]{1,5}([^a-z]|$)' ]]
}

# === AI STEPS ===

# Per-file one-sentence summaries. Sets ACCUMULATED_CHANGES and FILE_COUNT.
analyze_changes() {
    local file_name change_desc importance
    local -a files=("${CHANGED_FILES[@]}")

    ACCUMULATED_CHANGES=""
    FILE_COUNT="${#files[@]}"
    ANALYSIS_OK=false

    ! $FAST && log_info "analyzing ${FILE_COUNT} file(s) with model ${MODEL}" && echo

    for file_name in "${files[@]}"; do
        FILE_NAME="$file_name"
        FILE_STATUS="${FILE_STATUS_MAP[$file_name]:-modified}"
        importance="normal"

        if is_trivial_file "$file_name"; then
            importance="minor"
            change_desc="$(trivial_file_summary "$file_name")"
            ! $FAST && printf '%s\n' "${GREEN}FILE${NC} $file_name ${GRAY}(skipped AI, trivial file)${NC}"
        else
            FILE_DIFF="$(truncate_diff "$(git diff --cached --no-renames --no-color --no-ext-diff -U3 -- "$file_name")")"
            ! $FAST && printf '%s\n' "${GREEN}FILE${NC} $file_name"
            change_desc="$(call_ollama "$(expand_template "$(get_file_prompt)")")"
        fi

        change_desc="$(printf '%s' "$change_desc" | tr '\n' ' ' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
        change_desc="${change_desc[1,200]}"

        if [[ -n "$change_desc" ]]; then
            ANALYSIS_OK=true
            ! $FAST && printf '%s\n' "${GRAY}  -> ${change_desc}${NC}" && echo
            ACCUMULATED_CHANGES+="<file name=\"${file_name}\" status=\"${FILE_STATUS}\" importance=\"${importance}\">"$'\n'
            ACCUMULATED_CHANGES+="${change_desc}"$'\n'
            ACCUMULATED_CHANGES+="</file>"$'\n'
        else
            ! $FAST && log_warn "no AI summary for $file_name"
        fi
    done
}

# One call that proposes type and scope; sets SUGGESTED_TYPE and SUGGESTED_SCOPE (may stay empty).
# A path-based type, when one applies, wins over the model.
suggest_type_scope() {
    local out t s det

    det="$(suggest_type_from_paths)"
    SUGGESTED_TYPE="$det"
    SUGGESTED_SCOPE=""

    out="$(call_ollama "$(expand_template "$(get_type_prompt)")")" || return 1
    out="$(clean_model_output "$out" | tr '[:upper:]' '[:lower:]')"

    t="$(printf '%s\n' "$out" | sed -nE 's/^[^a-z]*type[^a-z]*:[^a-z]*([a-z]+).*$/\1/p' | head -n 1)"
    s="$(printf '%s\n' "$out" | sed -nE 's/^[^a-z]*scope[^a-z]*:[[:space:]]*(.*)$/\1/p' | head -n 1)"

    if [[ -z "$det" ]] && is_valid_type "$t"; then
        SUGGESTED_TYPE="$t"
    fi
    SUGGESTED_SCOPE="$(normalize_scope "$s")"
    # A suggested scope must be a short slug; drop paths and sentences the model sometimes produces.
    if [[ ! "$SUGGESTED_SCOPE" =~ ^[a-z0-9][a-z0-9-]{0,23}$ ]]; then
        SUGGESTED_SCOPE=""
    fi
}

# Generate the final message. Retries once with a note if the subject is too generic.
generate_commit_message() {
    local base_prompt="$1"
    local attempts=2
    local attempt ai_output candidate subject last=""

    for attempt in 1 2; do
        ai_output="$(call_ollama "$base_prompt")" || continue
        [[ -z "$ai_output" ]] && continue

        candidate="$(normalize_ai_commit_message "$ai_output")"
        subject="${candidate%%$'\n'*}"
        last="$candidate"

        if ! subject_is_too_generic "$subject" && ! subject_appears_incomplete "$subject" && ! subject_mentions_path "$subject"; then
            printf '%s\n' "$candidate"
            return 0
        fi

        if [[ $attempt -lt $attempts ]]; then
            ! $FAST && log_warn "subject too generic or names a file path, asking again"
            base_prompt="${base_prompt}

Your previous subject was too generic or named a file path: \"${subject}\"
Rewrite it naming the concrete behavior that changed, without file paths. Keep the same output format."
        fi
    done

    if [[ -n "$last" ]]; then
        ! $FAST && log_warn "subject is still generic; review it or edit with [e]"
        printf '%s\n' "$last"
        return 0
    fi

    return 1
}

# === INTERACTIVE PROMPTS ===
ask_type() {
    local choice i=1 t

    print -P "%F{yellow}Commit type:%f"
    for t in "${COMMIT_TYPES[@]}"; do
        printf '  %2d) %-9s' "$i" "$t"
        (( i % 5 == 0 )) && echo
        (( i++ ))
    done
    echo
    echo

    while true; do
        if [[ -n "$SUGGESTED_TYPE" ]]; then
            read "choice?Type [${SUGGESTED_TYPE}]: " || exit 1
        else
            read "choice?Type: " || exit 1
        fi
        choice="${choice:l}"
        choice="${choice// /}"

        if [[ -z "$choice" && -n "$SUGGESTED_TYPE" ]]; then
            TYPE="$SUGGESTED_TYPE"
            return 0
        fi
        if [[ "$choice" == <-> ]] && (( choice >= 1 && choice <= ${#COMMIT_TYPES[@]} )); then
            TYPE="${COMMIT_TYPES[$choice]}"
            return 0
        fi
        if is_valid_type "$choice"; then
            TYPE="$choice"
            return 0
        fi
        log_warn "invalid type: ${choice:-(empty)}"
    done
}

ask_scope() {
    local input hint="${SUGGESTED_SCOPE:-none}"

    read "input?Scope [${hint}] (- for none): " || exit 1
    case "$input" in
        "") SCOPE_CHOSEN="$SUGGESTED_SCOPE" ;;
        -|none) SCOPE_CHOSEN="" ;;
        *) SCOPE_CHOSEN="$(normalize_scope "$input")" ;;
    esac
}

# === VALIDATION ===
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    log_err "not a git repository"
    exit 1
fi

# === STAGING ===
STAGED_FILES=(${(f)"$(git diff --cached --no-renames --name-only 2>/dev/null)"})
UNSTAGED_FILES=(${(f)"$(git diff --no-renames --name-only 2>/dev/null)"})
UNTRACKED_FILES=(${(f)"$(git ls-files --others --exclude-standard 2>/dev/null)"})

ALL_UNSTAGED=("${UNSTAGED_FILES[@]}" "${UNTRACKED_FILES[@]}")

if [[ ${#STAGED_FILES[@]} -eq 0 ]]; then
    if [[ ${#ALL_UNSTAGED[@]} -eq 0 ]]; then
        log_err "no changes to commit"
        exit 1
    fi

    if ! $FAST; then
        log_warn "no files staged for commit"
        echo
        print -P "%F{yellow}Modified/Untracked files:%f"

        i=1
        typeset -A file_map
        for file in "${UNSTAGED_FILES[@]}"; do
            print -P "%F{cyan}$i)%f %F{yellow}M%f $file"
            file_map[$i]="$file"
            ((i++))
        done
        for file in "${UNTRACKED_FILES[@]}"; do
            print -P "%F{cyan}$i)%f %F{green}?%f $file"
            file_map[$i]="$file"
            ((i++))
        done

        echo
        print -P "%F{yellow}Add files to commit:%f"
        print "  a) Add all"
        print "  1,2,3) Add specific files (comma-separated)"
        print "  q) Quit"
        echo

        read "add_choice?Your choice: " || exit 1

        case "$add_choice" in
            a|A)
                git add -A
                log_ok "all files staged"
                ;;
            q|Q)
                log_warn "cancelled"
                exit 0
                ;;
            *)
                IFS=',' read -rA selected <<< "$add_choice"
                added=0
                for num in "${selected[@]}"; do
                    num="$(echo "$num" | xargs)"
                    if [[ -n "${file_map[$num]}" ]]; then
                        git add -- "${file_map[$num]}"
                        log_ok "staged: ${file_map[$num]}"
                        ((added++))
                    fi
                done

                if [[ $added -eq 0 ]]; then
                    log_err "no valid files selected"
                    exit 1
                fi
                ;;
        esac
        echo
    else
        git add -A
        log_ok "all files staged (fast mode)"
    fi
elif [[ ${#ALL_UNSTAGED[@]} -gt 0 ]] && ! $FAST; then
    log_info "found ${#STAGED_FILES[@]} staged and ${#ALL_UNSTAGED[@]} unstaged files"
    echo

    print -P "%F{green}Staged:%f"
    for file in "${STAGED_FILES[@]}"; do
        print -P "  %F{green}*%f $file"
    done
    echo

    print -P "%F{yellow}Unstaged:%f"
    i=1
    typeset -A file_map
    for file in "${UNSTAGED_FILES[@]}"; do
        print -P "%F{cyan}$i)%f %F{yellow}M%f $file"
        file_map[$i]="$file"
        ((i++))
    done
    for file in "${UNTRACKED_FILES[@]}"; do
        print -P "%F{cyan}$i)%f %F{green}?%f $file"
        file_map[$i]="$file"
        ((i++))
    done
    echo

    read "add_more?Add more files? (a)ll / (1,2,3) specific / (n)o: " || exit 1

    case "$add_more" in
        a|A)
            git add -A
            log_ok "all remaining files staged"
            echo
            ;;
        n|N|"")
            ;;
        *)
            IFS=',' read -rA selected <<< "$add_more"
            for num in "${selected[@]}"; do
                num="$(echo "$num" | xargs)"
                if [[ -n "${file_map[$num]}" ]]; then
                    git add -- "${file_map[$num]}"
                    log_ok "staged: ${file_map[$num]}"
                fi
            done
            echo
            ;;
    esac
fi

if git diff --cached --quiet; then
    log_err "no staged changes to commit"
    exit 1
fi

# === STAGED FILES SUMMARY ===
if ! $FAST; then
    print -P "%F{cyan}Files to commit:%f"
    git diff --cached --no-renames --name-status
    echo
fi

STAGED_FILES=(${(f)"$(git diff --cached --no-renames --name-only)"})
warn_sensitive_files "${STAGED_FILES[@]}"

typeset -gA FILE_STATUS_MAP
for line in "${(@f)$(git diff --cached --no-renames --name-status)}"; do
    st="${line%%$'\t'*}"
    file_rel="${line#*$'\t'}"
    case "$st" in
        A) FILE_STATUS_MAP[$file_rel]="added" ;;
        D) FILE_STATUS_MAP[$file_rel]="deleted" ;;
        *) FILE_STATUS_MAP[$file_rel]="modified" ;;
    esac
done

# === AI SETUP AND ANALYSIS ===
AI_READY=false
ANALYSIS_OK=false
SUGGESTED_TYPE=""
SUGGESTED_SCOPE=""

if ! $NO_AI; then
    setup_ai
    if ! $AI_READY; then
        log_warn "AI unavailable: ${AI_STATUS}"
    fi
fi

if $AI_READY; then
    CHANGED_FILES=("${STAGED_FILES[@]}")
    if $NO_TEST; then
        kept=()
        for file_name in "${STAGED_FILES[@]}"; do
            is_test_file "$file_name" || kept+=("$file_name")
        done
        if (( ${#kept[@]} > 0 )); then
            CHANGED_FILES=("${kept[@]}")
        else
            ! $FAST && log_warn "--no-test excluded all files, using all staged files"
        fi
    fi

    analyze_changes

    if $ANALYSIS_OK; then
        ! $FAST && log_generating "suggesting type and scope"
        suggest_type_scope
    fi
fi

if $FAST && ! $ANALYSIS_OK; then
    log_err "--fast needs a working model (${AI_STATUS}); run without --fast"
    exit 1
fi

# === TYPE AND SCOPE ===
if $FAST; then
    TYPE="${SUGGESTED_TYPE:-chore}"
    [[ -z "$SUGGESTED_TYPE" ]] && log_warn "no type suggestion, using chore"
    SCOPE_CHOSEN="$SUGGESTED_SCOPE"
else
    ask_type
    ask_scope
fi

SCOPE=""
if [[ -n "$SCOPE_CHOSEN" ]]; then
    SCOPE="(${SCOPE_CHOSEN})"
fi

# === FINAL MESSAGE ===
COMMIT_MSG=""
BASE_PROMPT=""

if $ANALYSIS_OK; then
    ! $FAST && log_generating "generating commit message"

    if $VERBOSE; then
        FINAL_PROMPT_TEMPLATE="$(get_final_prompt_verbose)"
    else
        FINAL_PROMPT_TEMPLATE="$(get_final_prompt_nonverbose)"
    fi

    BASE_PROMPT="$(expand_template "$FINAL_PROMPT_TEMPLATE")"
    COMMIT_MSG="$(generate_commit_message "$BASE_PROMPT")"
fi

if [[ -z "$COMMIT_MSG" ]]; then
    if $FAST; then
        log_err "AI could not produce a commit message; run without --fast"
        exit 1
    fi

    log_warn "no AI message available, enter one manually"
    read "description?Description: " || exit 1
    if [[ -z "$description" ]]; then
        log_err "description cannot be empty"
        exit 1
    fi
    COMMIT_MSG="$(normalize_subject_line "$description")"
fi

# === FAST MODE: COMMIT DIRECTLY ===
if $FAST; then
    if git commit -m "$COMMIT_MSG"; then
        log_ok "commit successful"
        exit 0
    fi
    log_err "commit failed"
    exit 1
fi

# === INTERACTIVE MENU ===
while true; do
    echo
    divider
    print -P "%F{green}%BProposed commit message:%b%f"
    echo
    printf '%s\n' "$COMMIT_MSG"
    echo
    divider
    echo

    print -P "%F{green}[c]%f commit   %F{cyan}[e]%f edit   %F{yellow}[r]%f regenerate   %F{red}[d]%f discard : "
    read choice || exit 1

    case "$choice" in
        c|C)
            if git commit -m "$COMMIT_MSG"; then
                log_ok "commit successful"
                exit 0
            fi
            log_err "commit failed"
            ;;
        e|E)
            TEMP_FILE="$(mktemp)"
            printf '%s\n' "$COMMIT_MSG" > "$TEMP_FILE"
            ${=EDITOR:-vim} "$TEMP_FILE"
            if git commit -F "$TEMP_FILE"; then
                rm -f "$TEMP_FILE"
                log_ok "commit successful"
                exit 0
            fi
            rm -f "$TEMP_FILE"
            log_err "commit failed"
            ;;
        r|R)
            if [[ -z "$BASE_PROMPT" ]]; then
                log_warn "cannot regenerate: no AI prompt available"
                continue
            fi

            log_info "regenerating"
            echo
            regenerated_msg="$(generate_commit_message "$BASE_PROMPT")"
            if [[ -n "$regenerated_msg" ]]; then
                COMMIT_MSG="$regenerated_msg"
            else
                log_warn "regeneration failed, keeping previous message"
            fi
            ;;
        d|D|q|Q)
            log_warn "commit cancelled"
            exit 0
            ;;
        *)
            log_warn "invalid choice"
            ;;
    esac
done
