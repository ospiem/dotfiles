# bic [--cask] <name>... installs and records packages in the managed Brewfile.
function bic() {
    local target="$HOME/.config/homebrew/Brewfile" source
    source=$(command chezmoi source-path "$target") || return 1
    command brew bundle add --install --file="$source" "$@" || return 1
    command chezmoi apply "$target"
}

# Show progress on stderr without affecting redirected reports.
function _baudit_step() {
    [[ -t 2 ]] || return 0
    print -Pnu2 "\r\e[2K%F{242}… $1%f"
}

function _baudit_step_done() {
    [[ -t 2 ]] || return 0
    print -nu2 "\r\e[2K"
}

# baudit compares installed packages with the managed Brewfile.
#
# Every check runs first and the report is printed in one go at the end: that is
# what lets the progress line stay on its own line and be erased cleanly.
#
# The two directions need different tools. `brew bundle check` understands
# dependencies and aliases, so it is authoritative for "in the manifest but not
# installed". For the opposite direction it is useless, so that half compares
# against `brew leaves --installed-on-request` — which lists only deliberate
# installs, not packages pulled in as dependencies — plus `brew list --cask` and
# `mas list`.
function baudit() {
    local tmp manifest="$HOME/.config/homebrew/Brewfile"

    [[ -f $manifest ]] || { print -u2 "baudit: no $manifest — run chezmoi apply"; return 1 }

    tmp=$(mktemp -d "${TMPDIR:-/tmp}/baudit.XXXXXX") || return 1
    chmod 700 "$tmp"

    _baudit_step 'listing installed formulae and casks'
    grep -hE '^brew ' "$manifest" | sed -E 's/^brew "([^"]+)".*/\1/' | sort -u > "$tmp/want_brew"
    grep -hE '^cask ' "$manifest" | sed -E 's/^cask "([^"]+)".*/\1/' | sort -u > "$tmp/want_cask"
    command brew leaves --installed-on-request | sort > "$tmp/have_brew"
    command brew list --cask --full-name 2>/dev/null | sort > "$tmp/have_cask"

    # App Store names can change or collide. Compare numeric IDs.
    : > "$tmp/extra_mas"
    if (( $+commands[mas] )); then
        _baudit_step 'listing App Store apps'
        grep -hE '^mas ' "$manifest" | sed -E 's/.*id: *([0-9]+).*/\1/' | sort -u > "$tmp/want_mas"
        # The tracked ids go in as one comma-delimited string, not as a second awk
        # input file: with an empty want list `NR == FNR` holds for every line of
        # `mas list` as well, and the comparison silently prints nothing at all.
        command mas list | awk -v tracked=",$(paste -sd, "$tmp/want_mas")," '
            $1 !~ /^[0-9]+$/           { next }
            index(tracked, "," $1 ",") { next }
            seen[$1]++                 { next }
            { id = $1
              sub(/[[:space:]]*\([^)]*\)[[:space:]]*$/, "")
              sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")
              print "  mas " $0 " (" id ")" }
        ' > "$tmp/extra_mas"
    fi

    # --no-upgrade keeps this a presence check instead of a version check. The
    # version check re-resolves every cask and calls `mas outdated`, both
    # network-bound: that is what made this take minutes instead of a second.
    local -x HOMEBREW_NO_AUTO_UPDATE=1
    _baudit_step "checking ${manifest:t} against what is installed"
    command brew bundle check --no-upgrade --verbose --file="$manifest" 2>&1 | grep '^→' > "$tmp/missing"
    _baudit_step_done

    print -P '%F{yellow}installed but absent from the Brewfile%f'
    comm -23 "$tmp/have_brew" "$tmp/want_brew" | sed 's/^/  /'
    comm -23 "$tmp/have_cask" "$tmp/want_cask" | sed 's/^/  cask /'
    cat "$tmp/extra_mas"

    print -P '%F{yellow}listed in the Brewfile but not installed%f'
    sed 's/^/  /' "$tmp/missing"

    rm -rf "$tmp"
}
