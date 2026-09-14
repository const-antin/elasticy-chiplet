#!/usr/bin/env bash
# Sync all submodules (including nested ones) against remote GitHub.
#
# Default mode: for each submodule, fetch and check out the SHA recorded in
# its parent's current commit. If that SHA is unreachable on the remote,
# fall back to the tracking branch listed in BRANCH_MAP below and pull its
# tip. Submodules with local modifications or unpushed local commits are
# skipped with a warning — nothing is ever discarded, and nothing is ever
# committed; pointer bumps are left for you to review.
#
# Deliberately avoids `git submodule update --recursive`: hwsim's HEAD
# contains a stray gitlink (.worktrees/rustsim-codegen-sdd) with no
# .gitmodules entry, which makes all porcelain submodule commands fatal
# inside hwsim. Everything here is driven per-path with plumbing instead.
#
# Usage: scripts/sync_submodules.sh [--latest] [--dry-run]
#   --latest    check out each mapped tracking branch and pull its tip,
#               ignoring recorded SHAs (unmapped submodules stay SHA-pinned)
#   --dry-run   fetch and report what would happen, but change nothing

set -u

MODE=default
DRY=0
for arg in "$@"; do
    case "$arg" in
        --latest) MODE=latest ;;
        --dry-run) DRY=1 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "unknown argument: $arg (try --help)" >&2; exit 2 ;;
    esac
done

REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
if [ -d "$REPO_ROOT/elasticy/src" ] && [ ! -e "$REPO_ROOT/elasticy/.git" ]; then
    echo "This legacy updater requires separate component repositories." >&2
    echo "For monorepo dependencies, run $REPO_ROOT/scripts/bootstrap.sh." >&2
    exit 2
fi

# path|tracking-branch, parents listed before children.
# '-' means SHA-only: no branch fallback, error if the SHA is unreachable.
ENTRIES=(
    "elasticy|main"
    "elasticy/bsc-contrib|-"
    "hwsim|main"
    "hwsim/step_perf_ir|hwsim-integrated"
    "hwsim/bluespec|-"
    "step_tl|nonuniform-parallelization-factors"
    "step_tl/step_perf_ir|hwsim-integrated"
    "step_tl/step-perf|elasticy-integrated"
    "step_tl/step-perf/step_perf_ir|hwsim-integrated"
)

declare -A SKIPPED=()
SUMMARY=()

short() { printf '%.9s' "$1"; }
note() { printf '    %s\n' "$*"; }
record() { SUMMARY+=("$(printf '%-32s %-14s %s' "$1" "$2" "$3")"); }

# git wrapper that never recurses into submodules on checkout
g() { git -c submodule.recurse=false -C "$@"; }

for entry in "${ENTRIES[@]}"; do
    path=${entry%%|*}
    branch=${entry##*|}
    parent_rel=$(dirname "$path")
    rel=$(basename "$path")
    if [ "$parent_rel" = "." ]; then
        parent_dir=$REPO_ROOT
    else
        parent_dir=$REPO_ROOT/$parent_rel
    fi
    abs=$REPO_ROOT/$path
    echo "== $path =="

    if [ "$parent_rel" != "." ] && [ -n "${SKIPPED[$parent_rel]:-}" ]; then
        note "parent $parent_rel was skipped; skipping"
        SKIPPED[$path]=1
        record "$path" "skipped" "parent skipped"
        continue
    fi

    recorded=$(g "$parent_dir" ls-tree HEAD -- "$rel" | awk '$2 == "commit" { print $3 }')
    if [ -z "$recorded" ]; then
        note "ERROR: no gitlink for '$rel' in parent's HEAD"
        SKIPPED[$path]=1
        record "$path" "error" "no gitlink in parent HEAD"
        continue
    fi

    name=$(g "$parent_dir" config -f .gitmodules --get-regexp '^submodule\..*\.path$' 2>/dev/null \
        | awk -v p="$rel" '$2 == p { print $1 }' | sed 's/^submodule\.//; s/\.path$//')
    url=$(g "$parent_dir" config "submodule.$name.url" 2>/dev/null \
        || g "$parent_dir" config -f .gitmodules "submodule.$name.url" 2>/dev/null)
    if [ -z "$url" ]; then
        note "ERROR: no URL for '$rel' in $parent_rel/.gitmodules"
        SKIPPED[$path]=1
        record "$path" "error" "no URL in .gitmodules"
        continue
    fi

    if [ ! -e "$abs/.git" ]; then
        if [ "$DRY" = 1 ]; then
            note "would clone $url"
            SKIPPED[$path]=1
            record "$path" "would-clone" "$url"
            continue
        fi
        note "cloning $url"
        if ! git clone --quiet "$url" "$abs"; then
            note "ERROR: clone failed"
            SKIPPED[$path]=1
            record "$path" "error" "clone failed"
            continue
        fi
    fi

    old=$(g "$abs" rev-parse HEAD 2>/dev/null || echo "")

    # Local file modifications block this submodule (gitlink-only changes from
    # child submodules moving are expected and ignored).
    if [ -n "$(g "$abs" status --porcelain -uno --ignore-submodules=all)" ]; then
        note "SKIP: uncommitted local changes"
        SKIPPED[$path]=1
        record "$path" "skipped" "uncommitted local changes"
        continue
    fi

    g "$abs" fetch --quiet --prune origin 2>/dev/null || note "warning: fetch failed (offline?)"

    remote_tip=""
    if [ "$branch" != "-" ]; then
        remote_tip=$(g "$abs" rev-parse -q --verify "refs/remotes/origin/$branch" 2>/dev/null || true)
        [ -z "$remote_tip" ] && [ "$MODE" = latest ] && note "warning: origin/$branch not found"
    fi

    if ! g "$abs" cat-file -e "$recorded^{commit}" 2>/dev/null; then
        g "$abs" fetch --quiet origin "$recorded" 2>/dev/null || true
    fi
    have_recorded=0
    g "$abs" cat-file -e "$recorded^{commit}" 2>/dev/null && have_recorded=1

    # Decide the target commit
    action=""
    if [ "$MODE" = latest ] && [ -n "$remote_tip" ]; then
        target=$remote_tip; action="latest"
    elif [ "$have_recorded" = 1 ]; then
        target=$recorded; action="recorded"
    elif [ -n "$remote_tip" ]; then
        target=$remote_tip; action="fallback"
        note "recorded SHA $(short "$recorded") unreachable; falling back to origin/$branch"
    else
        note "ERROR: recorded SHA $(short "$recorded") unreachable and no branch fallback"
        SKIPPED[$path]=1
        record "$path" "error" "SHA $(short "$recorded") unreachable, no fallback"
        continue
    fi

    # Never abandon local-only commits: if HEAD isn't an ancestor of the
    # target and isn't on any remote branch, leave this submodule alone.
    if [ -n "$old" ] && [ "$old" != "$target" ]; then
        if ! g "$abs" merge-base --is-ancestor "$old" "$target" 2>/dev/null \
            && [ -z "$(g "$abs" branch -r --contains "$old" 2>/dev/null)" ]; then
            note "SKIP: HEAD $(short "$old") has commits not on any remote branch"
            SKIPPED[$path]=1
            record "$path" "skipped" "unpushed local commits at $(short "$old")"
            continue
        fi
    fi

    if [ "$DRY" = 1 ]; then
        if [ "$old" = "$target" ]; then
            record "$path" "up-to-date" "$(short "$target") ($action)"
        else
            record "$path" "would-move" "$(short "$old") -> $(short "$target") ($action)"
        fi
        continue
    fi

    # Attach to the tracking branch when the target sits on it; otherwise detach.
    attached=0
    if [ -n "$remote_tip" ] && g "$abs" merge-base --is-ancestor "$target" "$remote_tip" 2>/dev/null; then
        local_sha=$(g "$abs" rev-parse -q --verify "refs/heads/$branch" 2>/dev/null || true)
        if [ -z "$local_sha" ]; then
            g "$abs" checkout --quiet -b "$branch" "$target" && attached=1
        elif [ "$local_sha" = "$target" ]; then
            g "$abs" checkout --quiet "$branch" && attached=1
        elif g "$abs" merge-base --is-ancestor "$local_sha" "$target" 2>/dev/null \
            || [ -n "$(g "$abs" branch -r --contains "$local_sha" 2>/dev/null)" ]; then
            g "$abs" checkout --quiet -B "$branch" "$target" && attached=1
        else
            note "local branch '$branch' has unpushed commits; leaving HEAD detached"
        fi
        if [ "$attached" = 1 ]; then
            g "$abs" branch --quiet --set-upstream-to="origin/$branch" "$branch" 2>/dev/null || true
        fi
    fi
    if [ "$attached" = 0 ]; then
        if ! g "$abs" checkout --quiet --detach "$target"; then
            note "ERROR: checkout failed"
            SKIPPED[$path]=1
            record "$path" "error" "checkout of $(short "$target") failed"
            continue
        fi
    fi

    new=$(g "$abs" rev-parse HEAD)
    where="detached"
    [ "$attached" = 1 ] && where="on $branch"
    if [ "$old" = "$new" ]; then
        record "$path" "up-to-date" "$(short "$new") ($action, $where)"
    else
        record "$path" "moved" "$(short "$old") -> $(short "$new") ($action, $where)"
    fi
done

echo
echo "================ summary ================"
for line in "${SUMMARY[@]}"; do
    echo "$line"
done

if [ "$DRY" = 0 ]; then
    echo
    echo "Gitlink pointer changes (if any) are left uncommitted for review:"
    git -C "$REPO_ROOT" status --short -- elasticy hwsim step_tl 2>/dev/null || true
fi
