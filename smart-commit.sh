#!/bin/zsh
# clark conventional commit helper - Enhanced version
# https://github.com/clark-14/smart-commit

setopt pipefail

# === CONFIGURATION ===
SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
PROMPT_DIR_USER="${XDG_CONFIG_HOME:-$HOME/.config}/smart-commit/prompts"
PROMPT_DIR_REPO="${SCRIPT_DIR}/prompts"
MODEL="${SMART_COMMIT_MODEL:-mistral}"
TIMEOUT="${SMART_COMMIT_TIMEOUT:-60}"
SUBJECT_MAX_LENGTH="${SMART_COMMIT_SUBJECT_MAX_LENGTH:-144}"
BODY_MAX_LENGTH="${SMART_COMMIT_BODY_MAX_LENGTH:-500}"
MAX_DIFF_CHARS="${SMART_COMMIT_MAX_DIFF_CHARS:-6000}"

# === DEFAULT PROMPT TEMPLATES ===
# These are used if external files are not found in user/repo prompt directories.

DEFAULT_FILE_PROMPT='Analyze this git diff for a single file.

File: ${FILE_NAME}
<diff>
${FILE_DIFF}
</diff>

Task:
- Return exactly ONE sentence describing the actual change.
- Max 140 characters.
- Impersonal and factual.
- Start with a lowercase verb in imperative mood.
- Do not mention "diff", "file", or tooling.

Output only the sentence.'

DEFAULT_FINAL_PROMPT_VERBOSE='You are a conventional commits expert.

Changed files and summaries (${FILE_COUNT} total):
${ACCUMULATED_CHANGES}

Task:
- Identify the most important and impactful change(s) above.
- Files marked importance="minor" are dependency/lock/generated files: ignore them unless they are the only changes.
- You do NOT need to mention every file, only what matters.

Constraints:
- Commit type is fixed: ${TYPE}
- Commit scope is fixed: ${SCOPE}
- Subject must start exactly with: ${TYPE}${SCOPE}:
- Subject max length: ${SUBJECT_MAX_LENGTH} chars, as short as possible while staying specific
- Subject must be lowercase and in imperative mood
- Body: 2-4 factual sentences about the key changes, max ${BODY_MAX_LENGTH} chars total

Output format:
Line 1: ${TYPE}${SCOPE}: <subject>
Line 2: (empty)
Line 3+: body

Do not use markdown. Do not add any preamble.'

DEFAULT_FINAL_PROMPT_NONVERBOSE='You are a conventional commits expert.

Changed files and summaries (${FILE_COUNT} total):
${ACCUMULATED_CHANGES}

Task:
- Identify the most important and impactful change(s) above.
- Files marked importance="minor" are dependency/lock/generated files: ignore them unless they are the only changes.
- You do NOT need to mention every file, only what matters.

Constraints:
- Commit type is fixed: ${TYPE}
- Commit scope is fixed: ${SCOPE}
- Output must start exactly with: ${TYPE}${SCOPE}:
- Hard limit: ${SUBJECT_MAX_LENGTH} chars total. Prefer the shortest subject that stays specific.
- Lowercase imperative mood
- Specific, never generic words like "update" or "changes"

Output only one line:
${TYPE}${SCOPE}: <subject>'

# === PROMPT LOADING FUNCTIONS ===
get_prompt_content() {
    local prompt_file="$1"
    local default_content="$2"

    if [[ -f "${PROMPT_DIR_USER}/${prompt_file}" ]]; then
        cat "${PROMPT_DIR_USER}/${prompt_file}"
        return
    fi

    if [[ -f "${PROMPT_DIR_REPO}/${prompt_file}" ]]; then
        cat "${PROMPT_DIR_REPO}/${prompt_file}"
        return
    fi

    printf '%s\n' "$default_content"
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

get_file_prompt() {
    get_prompt_content "file_prompt.txt" "$DEFAULT_FILE_PROMPT"
}

get_final_prompt_verbose() {
    get_prompt_content "final_prompt_verbose.txt" "$DEFAULT_FINAL_PROMPT_VERBOSE"
}

get_final_prompt_nonverbose() {
    get_prompt_content "final_prompt_nonverbose.txt" "$DEFAULT_FINAL_PROMPT_NONVERBOSE"
}

# === COLORS ===
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
GRAY='\033[0;90m'
BOLD='\033[1m'
NC='\033[0m'

# === FLAGS ===
NO_AI=false
VERBOSE=false
FAST=false
NO_TEST=false
SHOW_CONFIG=false

for arg in "$@"; do
    case "$arg" in
        --no-ai) NO_AI=true ;;
        --verbose) VERBOSE=true ;;
        --fast) FAST=true ;;
        --no-test) NO_TEST=true ;;
        --config) SHOW_CONFIG=true ;;
    esac
done

# === UTILITIES ===
log_info() { echo "${CYAN}[i]${NC} $1"; }
log_generating() { echo "${CYAN}[ai]${NC} $1"; }
log_ok() { echo "${GREEN}[ok]${NC} $1"; }
log_warn() { echo "${YELLOW}[warn]${NC} $1"; }
log_err() { echo "${RED}[err]${NC} $1"; }

divider() { print -P "%F{green}----------------------------------------%f"; }

# Show configuration
if $SHOW_CONFIG; then
    custom_found=false

    echo "${BOLD}Smart Commit Configuration${NC}"
    echo "Model: $MODEL"
    echo "Timeout: ${TIMEOUT}s"
    echo "Subject max length: ${SUBJECT_MAX_LENGTH} chars"
    echo "Body max length (verbose): ${BODY_MAX_LENGTH} chars"
    echo "Max diff chars per file: ${MAX_DIFF_CHARS}"
    echo "User prompt directory: $PROMPT_DIR_USER"
    echo "Repository prompt directory: $PROMPT_DIR_REPO"
    echo ""
    echo "Prompt sources:"

    for prompt_file in "file_prompt.txt" "final_prompt_verbose.txt" "final_prompt_nonverbose.txt"; do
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
        echo "  cp -R $PROMPT_DIR_REPO/* $PROMPT_DIR_USER/"
    else
        echo "${CYAN}To reset user prompts:${NC}"
        echo "  rm -rf $PROMPT_DIR_USER"
    fi
    exit 0
fi

# Expand known template variables without eval for safety.
expand_template() {
    local template="$1"
    template="${template//'${ACCUMULATED_CHANGES}'/$ACCUMULATED_CHANGES}"
    template="${template//'${FILE_NAME}'/$FILE_NAME}"
    template="${template//'${FILE_DIFF}'/$FILE_DIFF}"
    template="${template//'${FILE_COUNT}'/$FILE_COUNT}"
    template="${template//'${TYPE}'/$TYPE}"
    template="${template//'${SCOPE}'/$SCOPE}"
    template="${template//'${SUBJECT_MAX_LENGTH}'/$SUBJECT_MAX_LENGTH}"
    template="${template//'${BODY_MAX_LENGTH}'/$BODY_MAX_LENGTH}"
    printf '%s\n' "$template"
}

# Truncate oversized diffs so prompts stay fast and focused on the actual change.
truncate_diff() {
    local diff_text="$1"

    if (( ${#diff_text} > MAX_DIFF_CHARS )); then
        printf '%s\n' "${diff_text[1,$MAX_DIFF_CHARS]}"$'\n... (diff truncated for brevity)'
    else
        printf '%s\n' "$diff_text"
    fi
}

# Lock/generated files rarely matter for the commit narrative; skip the AI call for them.
is_trivial_file() {
    local f="$1"
    case "$f" in
        *package-lock.json|*npm-shrinkwrap.json|*yarn.lock|*pnpm-lock.yaml|*Gemfile.lock|*poetry.lock|*Cargo.lock|*go.sum|*composer.lock|*.min.js|*.min.css|*.map)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

trivial_file_summary() {
    local f="$1"
    case "$f" in
        *.min.js|*.min.css|*.map) printf '%s\n' "update generated asset" ;;
        *) printf '%s\n' "update dependency lock file" ;;
    esac
}

normalize_scope() {
    local raw_scope="$1"
    local normalized

    normalized="$(echo "$raw_scope" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')"
    normalized="${normalized:l}"
    normalized="$(echo "$normalized" | sed -E 's/[[:space:]]+/-/g; s/[^a-z0-9._\/-]+/-/g; s/^-+//; s/-+$//; s/-+/-/g')"

    printf '%s\n' "$normalized"
}

normalize_subject_line() {
    local raw_line="$1"
    local prefix="${TYPE}${SCOPE}: "
    local line desc first_char rest available

    line="$(echo "$raw_line" | tr '\n' ' ' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/[[:space:]]+/ /g')"
    line="$(echo "$line" | sed -E 's/^"|"$//g; s/^'"'"'|'"'"'$//g')"

    if [[ "$line" != ${TYPE}${SCOPE}:* ]]; then
        line="$(echo "$line" | sed -E 's/^[a-z]+(\([^)]+\))?!?:[[:space:]]*//')"
        line="${prefix}${line}"
    fi

    desc="${line#${prefix}}"
    desc="$(echo "$desc" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//; s/\.+$//')"

    if [[ -z "$desc" ]]; then
        desc="update commit content"
    fi

    first_char="${desc[1,1]}"
    rest="${desc[2,-1]}"
    if [[ -n "$first_char" ]]; then
        desc="${first_char:l}${rest}"
    fi

    line="${prefix}${desc}"
    if (( ${#line} > SUBJECT_MAX_LENGTH )); then
        available=$((SUBJECT_MAX_LENGTH - ${#prefix}))
        if (( available < 12 )); then
            available=12
        fi
        desc="${desc[1,$available]}"
        # Remove trailing spaces first
        desc="$(echo "$desc" | sed -E 's/[[:space:]]+$//')"
        # Remove last word if it looks incomplete (2 chars or less, or ends preposition)
        local last_word
        while [[ -n "$desc" && "$desc" == *' '* ]]; do
            last_word="${desc##* }"
            if (( ${#last_word} <= 3 )); then
                desc="${desc% *}"
            else
                break
            fi
        done
        line="${prefix}${desc}"
    fi

    printf '%s\n' "$line"
}

normalize_ai_commit_message() {
    local ai_output="$1"
    local subject body result

    subject="$(echo "$ai_output" | sed '/^[[:space:]]*$/d' | head -n 1)"
    subject="$(normalize_subject_line "$subject")"

    if $VERBOSE; then
        body="$(echo "$ai_output" | sed '1,/^[[:space:]]*$/d' | sed '/^[[:space:]]*$/d')"
        if [[ -n "$body" ]]; then
            if (( ${#body} > BODY_MAX_LENGTH )); then
                body="${body[1,$BODY_MAX_LENGTH]}..."
            fi
            result="$subject

$body"
            printf '%s\n' "$result"
            return
        fi
    fi

    printf '%s\n' "$subject"
}

subject_is_too_generic() {
    local subject_line="$1"
    local lowered="${subject_line:l}"

    [[ "$lowered" =~ ':[[:space:]]*(update|changes|misc|various|improve|fixes?)$' ]]
}

# A short subject is desirable; only flag it when it is so short it can't be meaningful.
subject_appears_incomplete() {
    local subject_line="$1"
    local prefix="${TYPE}${SCOPE}: "
    local desc="${subject_line#${prefix}}"

    (( ${#desc} < 8 ))
}

needs_subject_retry() {
    local subject_line="$1"

    if subject_is_too_generic "$subject_line"; then
        return 0
    fi

    if subject_appears_incomplete "$subject_line"; then
        return 0
    fi

    return 1
}

build_retry_prompt() {
    local previous_subject="$1"

    cat <<EOF
Your previous conventional commit subject was too generic or unclear.

Changed files and summaries:
${ACCUMULATED_CHANGES}

Previous subject:
${previous_subject}

Constraints:
- Focus on the single most important change. Ignore files marked importance="minor".
- Commit type is fixed: ${TYPE}
- Commit scope is fixed: ${SCOPE}
- Output must start exactly with: ${TYPE}${SCOPE}:
- Max length: ${SUBJECT_MAX_LENGTH} chars, as short as possible
- Lowercase imperative mood
- Be specific and non-generic

Output exactly one line:
${TYPE}${SCOPE}: <subject>
EOF
}

generate_commit_message_with_retry() {
    local base_prompt="$1"
    local attempts=2
    local attempt ai_output candidate subject retry_prompt

    for attempt in {1..$attempts}; do
        ai_output="$(call_ollama "$base_prompt")"
        [[ -z "$ai_output" ]] && continue

        candidate="$(normalize_ai_commit_message "$ai_output")"
        subject="$(echo "$candidate" | head -n 1)"

        if ! needs_subject_retry "$subject"; then
            printf '%s\n' "$candidate"
            return 0
        fi

        if [[ $attempt -lt $attempts ]]; then
            ! $FAST && log_warn "subject too generic, retrying"
            retry_prompt="$(build_retry_prompt "$subject")"
            base_prompt="$retry_prompt"
        fi
    done

    return 1
}

# Call Ollama with timeout and retry
call_ollama() {
    local prompt="$1"
    local max_attempts=3
    local output

    for attempt in {1..$max_attempts}; do
        output=""

        if command -v timeout >/dev/null 2>&1; then
            output="$(timeout "$TIMEOUT" ollama run "$MODEL" "$prompt" 2>/dev/null)"
        elif command -v gtimeout >/dev/null 2>&1; then
            output="$(gtimeout "$TIMEOUT" ollama run "$MODEL" "$prompt" 2>/dev/null)"
        else
            output="$(ollama run "$MODEL" "$prompt" 2>/dev/null)"
        fi

        if [[ $? -eq 0 && -n "$output" ]]; then
            printf '%s\n' "$output"
            return 0
        fi

        if [[ $attempt -lt $max_attempts ]]; then
            log_warn "attempt $attempt failed, retrying"
        fi
    done

    return 1
}

# === VALIDATION ===
if ! git rev-parse --git-dir >/dev/null 2>&1; then
    log_err "not a git repository"
    exit 1
fi

# === SMART GIT ADD ===
STAGED_FILES=(${(f)"$(git diff --cached --name-only 2>/dev/null)"})
UNSTAGED_FILES=(${(f)"$(git diff --name-only 2>/dev/null)"})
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

        read "add_choice?Your choice: "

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
                        git add "${file_map[$num]}"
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

    read "add_more?Add more files? (a)ll / (1,2,3) specific / (n)o: "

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
                    git add "${file_map[$num]}"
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
    git diff --cached --name-status
    echo
fi

# === SELECT COMMIT TYPE ===
if ! $FAST; then
    print -P "%F{yellow}Select commit type:%f"
    print "1) feat      2) fix"
    print "3) docs      4) style"
    print "5) refactor  6) perf"
    print "7) test      8) chore"
    print "9) ci        10) build"
    echo
    read "type_choice?Enter choice (1-10): "
else
    type_choice=1
fi

case $type_choice in
    1) TYPE="feat" ;;
    2) TYPE="fix" ;;
    3) TYPE="docs" ;;
    4) TYPE="style" ;;
    5) TYPE="refactor" ;;
    6) TYPE="perf" ;;
    7) TYPE="test" ;;
    8) TYPE="chore" ;;
    9) TYPE="ci" ;;
    10) TYPE="build" ;;
    *) log_err "invalid choice"; exit 1 ;;
esac

# === SCOPE ===
if ! $FAST; then
    read "scope_input?Enter scope (optional): "
else
    scope_input=""
fi

scope="$(normalize_scope "$scope_input")"
SCOPE=""
if [[ -n "$scope" ]]; then
    SCOPE="($scope)"
fi

# === AI GENERATION ===
COMMIT_MSG=""
FINAL_PROMPT=""

if ! $NO_AI && command -v ollama >/dev/null 2>&1; then
    if $NO_TEST; then
        CHANGED_FILES=(${(f)"$(git diff --cached --name-only | grep -Eiv '(^|/)(test|tests)/|(_test\.|\.test\.)' )"})
    else
        CHANGED_FILES=(${(f)"$(git diff --cached --name-only)"})
    fi

    if [[ ${#CHANGED_FILES[@]} -eq 0 ]]; then
        CHANGED_FILES=(${(f)"$(git diff --cached --name-only)"})
        ! $FAST && log_warn "--no-test excluded all files, using all staged files"
    fi

    total_files=${#CHANGED_FILES[@]}
    if [[ $total_files -gt 0 ]]; then
        ! $FAST && log_info "analyzing $total_files file(s) with model $MODEL" && echo

        ACCUMULATED_CHANGES=""
        FILE_COUNT="$total_files"

        for file_name in "${CHANGED_FILES[@]}"; do
            FILE_NAME="$file_name"
            importance="normal"

            if is_trivial_file "$file_name"; then
                importance="minor"
                change_desc="$(trivial_file_summary "$file_name")"
                ! $FAST && print -P "%F{green}FILE $file_name%f %F{240}(skipped AI, trivial file)%f"
            else
                FILE_DIFF="$(truncate_diff "$(git diff --cached -U3 -- "$file_name")")"

                ! $FAST && print -P "%F{green}FILE $file_name%f"

                FILE_PROMPT_TEMPLATE="$(get_file_prompt)"
                FILE_PROMPT="$(expand_template "$FILE_PROMPT_TEMPLATE")"
                change_desc="$(call_ollama "$FILE_PROMPT")"
            fi

            if [[ -n "$change_desc" ]]; then
                change_desc="$(echo "$change_desc" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')"
                ! $FAST && print -P "%F{240}  -> $change_desc%f" && echo
                ACCUMULATED_CHANGES+=$'<file name="'
                ACCUMULATED_CHANGES+="$file_name"
                ACCUMULATED_CHANGES+=$'" importance="'
                ACCUMULATED_CHANGES+="$importance"
                ACCUMULATED_CHANGES+=$'">\n'
                ACCUMULATED_CHANGES+="$change_desc"
                ACCUMULATED_CHANGES+=$'\n</file>\n'
            else
                ! $FAST && log_warn "no AI summary for $file_name"
            fi
        done

        ! $FAST && log_generating "generating final commit message"

        if $VERBOSE; then
            FINAL_PROMPT_TEMPLATE="$(get_final_prompt_verbose)"
        else
            FINAL_PROMPT_TEMPLATE="$(get_final_prompt_nonverbose)"
        fi

        FINAL_PROMPT="$(expand_template "$FINAL_PROMPT_TEMPLATE")"
        COMMIT_MSG="$(generate_commit_message_with_retry "$FINAL_PROMPT")"
        if [[ -z "$COMMIT_MSG" ]]; then
            log_warn "AI message generation did not pass quality checks"
        fi
    fi
fi

# === FALLBACK ===
if [[ -z "$COMMIT_MSG" ]]; then
    if $NO_AI; then
        log_warn "AI disabled (--no-ai)"
    else
        log_warn "AI generation failed"
    fi

    if $FAST; then
        COMMIT_MSG="$(normalize_subject_line "${TYPE}${SCOPE}: update staged changes")"
    else
        read "description?Enter description: "
        if [[ -z "$description" ]]; then
            log_err "description cannot be empty"
            exit 1
        fi
        COMMIT_MSG="$(normalize_subject_line "$description")"
    fi
fi

# === FAST MODE: COMMIT DIRECTLY ===
if $FAST; then
    git commit -m "$COMMIT_MSG"
    if [[ $? -eq 0 ]]; then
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
    echo "$COMMIT_MSG"
    echo
    divider
    echo

    print -P "%F{green}[c]%f commit   %F{cyan}[e]%f edit   %F{yellow}[r]%f regenerate   %F{red}[d]%f discard : "
    read choice

    case "$choice" in
        c|C)
            git commit -m "$COMMIT_MSG"
            if [[ $? -eq 0 ]]; then
                log_ok "commit successful"
                exit 0
            fi
            log_err "commit failed"
            ;;
        e|E)
            TEMP_FILE="$(mktemp)"
            echo "$COMMIT_MSG" > "$TEMP_FILE"
            ${EDITOR:-vim} "$TEMP_FILE"
            git commit -F "$TEMP_FILE"
            commit_status=$?
            rm -f "$TEMP_FILE"
            if [[ $commit_status -eq 0 ]]; then
                log_ok "commit successful"
                exit 0
            fi
            log_err "commit failed"
            ;;
        r|R)
            if [[ -z "$FINAL_PROMPT" ]]; then
                log_warn "cannot regenerate: no final prompt available"
                continue
            fi

            log_info "regenerating"
            echo
            regenerated_msg="$(generate_commit_message_with_retry "$FINAL_PROMPT")"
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