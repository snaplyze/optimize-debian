#!/usr/bin/env bash
# Shared by tests/test_docs_links.sh and tests/test_repository_hygiene.sh.
# shellcheck shell=bash

# The files of the tree under root, relative to it, one per line. In a git work tree these are
# the files git tracks or does not ignore (a local .idea/ or an ignored draft must not fail the
# test; a deleted but still tracked file is skipped); without .git (a `git archive`) every file.
list_repository_files() {
    local root="$1" file

    if git -C "$root" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
        while IFS= read -r -d '' file; do
            if [ -f "$root/$file" ]; then
                printf '%s\n' "$file"
            fi
        done < <(git -C "$root" ls-files -z --cached --others --exclude-standard)
    else
        (cd "$root" && find . -path './.git' -prune -o -type f -printf '%P\n')
    fi | sort
}
