#!/usr/bin/env bash
# Moving the listed repos to a new JDK version during an update, and putting back what the move wrote when it fails.
#
# The move writes three kinds of file and backs up only those: each listed repo's daemon file, each service's dockerBaseImageParam line, and .trivyignore when
# the run edits it. Each backup is one entry, $jdk_move_dir/<repo>/<file>.entry, holding the original and the SHA-256 of what the run is about to write. It is
# written under a temporary name and renamed into place before the file changes, so an entry is complete or absent. A restore puts the original back only
# where the file still holds what the run wrote, and leaves anything changed since alone, so it never overwrites someone else's edit.
#
# Sourced by workspace.sh after jdk-version.sh; uses its property_value and set_property_value.

# The daemon file Gradle wrote for the candidate, copied into each repo as it moves.
jdk_candidate_daemon_file="$jdk_move_dir/candidate-daemon-jvm.properties"
# Written, with the candidate, as an entry's hash while Gradle writes the file: a restore after a kill then counts the file as written by the run only if it
# names the candidate.
readonly written_by_gradle="written-by-gradle"
# Where a restore keeps the original of each file it leaves alone, so nothing the move backed up is lost.
jdk_move_originals_dir="$workspace_root/.workspace-run-state/jdk-move-originals"
readonly absent_hash="absent"

sha256_of_file() {
    if [ -f "$1" ]; then shasum -a 256 "$1" | awk '{ print $1 }'; else printf '%s\n' "$absent_hash"; fi
}

sha256_of_text() {
    printf '%s' "$1" | shasum -a 256 | awk '{ print $1 }'
}

# A property's line as the hash compares it, or nothing when the file has no such line.
property_line() {
    local file="$1"
    local key="$2"

    [ -f "$file" ] && grep -q "^$key=" "$file" || return 0
    printf '%s=%s' "$key" "$(property_value "$file" "$key")"
}

sha256_of_property() {
    local line

    line=$(property_line "$1" "$2")
    if [ -n "$line" ]; then sha256_of_text "$line"; else printf '%s\n' "$absent_hash"; fi
}

# The entry backing up a file in a repo, or one property of it. Its name never starts with a dot, as a temporary entry's does (.trivyignore's is _trivyignore).
jdk_move_entry() {
    local repo="$1"
    local target="$2"
    local key="${3:-}"

    printf '%s/%s/%s%s.entry\n' "$jdk_move_dir" "$repo" "$(printf '%s' "$target" | tr '/.' '__')" "${key:+_$key}"
}

# Writes an entry atomically: a five-line header (target, key, written hash, whether the original exists, a separator), then the original as it was. An entry
# already there keeps its original, so a second write in the same move still restores what the repo held before the move.
write_jdk_move_entry() {
    local repo="$1"
    local target="$2"
    local key="$3"
    local written_hash="$4"
    local original_file="$5"
    local entry staging presence=absent

    entry=$(jdk_move_entry "$repo" "$target" "$key")
    mkdir -p "$(dirname "$entry")"
    staging=$(mktemp "$(dirname "$entry")/.entry.XXXXXX")
    if [ -f "$entry" ]; then
        presence=$(sed -n '4s/^original=//p' "$entry")
        tail -n +6 "$entry" > "$staging.original"
        original_file="$staging.original"
    elif [ -f "$original_file" ]; then
        presence=present
    fi
    {
        printf 'target=%s\nkey=%s\nwritten-sha256=%s\noriginal=%s\n--- original\n' "$target" "$key" "$written_hash" "$presence"
        [ "$presence" != present ] || cat "$original_file"
    } > "$staging"
    rm -f "$staging.original"
    mv "$staging" "$entry"
}

# Backs up a repo's file before the run replaces it with the content of new_content_file.
back_up_file_before_write() {
    local repo="$1"
    local target="$2"
    local new_content_file="$3"

    write_jdk_move_entry "$repo" "$target" "" "$(sha256_of_file "$new_content_file")" "$workspace_root/$repo/$target"
}

# Backs up one property line of a repo's file before the run sets it to new_value.
back_up_property_before_write() {
    local repo="$1"
    local target="$2"
    local key="$3"
    local new_value="$4"
    local original

    original=$(mktemp)
    if [ -n "$(property_line "$workspace_root/$repo/$target" "$key")" ]; then
        property_value "$workspace_root/$repo/$target" "$key" > "$original"
    else
        rm -f "$original"
    fi
    write_jdk_move_entry "$repo" "$target" "$key" "$(sha256_of_text "$key=$new_value")" "$original"
    rm -f "$original"
}

# Puts back what the move wrote, entry by entry, reporting each file restored or left alone, then deletes the entries. A temporary file left without its
# rename is ignored.
restore_jdk_move_entries() {
    local entry

    for entry in "$jdk_move_dir"/*/*.entry; do
        [ -f "$entry" ] || continue
        restore_jdk_move_entry "$entry"
        rm -f "$entry"
    done
    rm -rf "$jdk_move_dir"
}

restore_jdk_move_entry() {
    local entry="$1"
    local repo target key written presence file current original_hash original

    repo=$(basename "$(dirname "$entry")")
    target=$(sed -n '1s/^target=//p' "$entry")
    key=$(sed -n '2s/^key=//p' "$entry")
    written=$(sed -n '3s/^written-sha256=//p' "$entry")
    presence=$(sed -n '4s/^original=//p' "$entry")
    file="$workspace_root/$repo/$target"
    original=$(mktemp)
    tail -n +6 "$entry" > "$original"
    if [ -n "$key" ]; then
        current=$(sha256_of_property "$file" "$key")
        if [ "$presence" = present ]; then original_hash=$(sha256_of_text "$key=$(cat "$original")"); else original_hash="$absent_hash"; fi
    else
        current=$(sha256_of_file "$file")
        if [ "$presence" = present ]; then original_hash=$(sha256_of_file "$original"); else original_hash="$absent_hash"; fi
    fi

    if [ "$current" = "$original_hash" ]; then
        :
    elif [ "$current" = "$written" ] || written_by_gradle_for_the_candidate "$written" "$key" "$file"; then
        put_back_original "$file" "$key" "$presence" "$original"
        echo "Put back ${key:+$key in }$target in $repo, as it was before the JDK move"
    else
        keep_original_left_alone "$repo" "$target" "$key" "$presence" "$original"
    fi
    rm -f "$original"
}

# Whether an entry made while Gradle wrote the candidate's daemon file finds the file naming the candidate, which only Gradle's write can have put there.
written_by_gradle_for_the_candidate() {
    local written="$1"
    local key="$2"
    local file="$3"

    [ -z "$key" ] && [[ "$written" == "$written_by_gradle:"* ]] && [ -f "$file" ] && [ "$(sed -n 's/^toolchainVersion=//p' "$file")" = "${written#"$written_by_gradle:"}" ]
}

put_back_original() {
    local file="$1"
    local key="$2"
    local presence="$3"
    local original="$4"

    if [ -n "$key" ] && [ "$presence" = present ]; then
        set_property_value "$file" "$key" "$(cat "$original")"
    elif [ -n "$key" ]; then
        sed -i '' "/^$key=/d" "$file"
    elif [ "$presence" = present ]; then
        cp "$original" "$file.jdk-move" && mv "$file.jdk-move" "$file"
    else
        rm -f "$file"
    fi
}

# Keeps the original of a file the restore leaves alone, and reports both. An original an earlier run kept for the same file stays as it is: this one goes
# beside it, under a name of its own.
keep_original_left_alone() {
    local repo="$1"
    local target="$2"
    local key="$3"
    local presence="$4"
    local original="$5"
    local kept

    kept="$jdk_move_originals_dir/$repo/$(printf '%s' "$target" | tr '/.' '__')${key:+_$key}"
    if [ -e "$kept.original" ]; then kept="$kept.$(date -u +%Y%m%dT%H%M%SZ).$$.original"; else kept="$kept.original"; fi
    mkdir -p "$(dirname "$kept")"
    if [ "$presence" = present ]; then cp "$original" "$kept"; else printf '(the file had no %s before the move)\n' "${key:-content}" > "$kept"; fi
    if [ "$target" = "$daemon_jvm_properties_path" ]; then
        echo "$target in $repo changed since the update wrote it; left as is. Its original is kept in $kept. Fix $workspace_root/$repo/$target by hand, so it names the same JDK version as the other listed repos" >&2
    else
        echo "${key:+$key in }$target in $repo changed since the update wrote it; left as is. Its original ${key:+$key }is kept in $kept" >&2
    fi
}

# Has Gradle write the candidate's daemon file once, in the first repo on its current daemon, keeps it for the move, and puts that repo's own file back. The
# repo's file is backed up first, so even a kill while Gradle runs leaves an entry that puts it back.
write_jdk_candidate_daemon_file() {
    local repo="$1"
    local candidate="$2"
    local daemon_file="$workspace_root/$repo/$daemon_jvm_properties_path"

    write_jdk_move_entry "$repo" "$daemon_jvm_properties_path" "" "$written_by_gradle:$candidate" "$daemon_file"
    (cd "$workspace_root/$repo" && with_workspace_jdk "$workspace_root/$repo" ./gradlew --quiet updateDaemonJvm "--jvm-version=$candidate" --jvm-vendor=adoptium) || return 1
    if [ "$(daemon_jdk_version "$workspace_root/$repo")" != "$candidate" ]; then
        echo "updateDaemonJvm in $repo didn't write JDK $candidate to $daemon_jvm_properties_path" >&2
        return 1
    fi
    cp "$daemon_file" "$jdk_candidate_daemon_file" || return 1
    restore_jdk_move_entry "$(jdk_move_entry "$repo" "$daemon_jvm_properties_path")" >/dev/null
    rm -f "$(jdk_move_entry "$repo" "$daemon_jvm_properties_path")"
}

# Whether a repo's daemon file has changes git hasn't committed, which a move would mix with its own.
daemon_file_uncommitted() {
    ! git -C "$workspace_root/$1" diff --quiet HEAD -- "$daemon_jvm_properties_path" 2>/dev/null
}

# Moves a repo to the candidate: backs up its daemon file, then copies the candidate's in. Refuses a daemon file with uncommitted changes.
move_repo_to_jdk_candidate() {
    local repo="$1"
    local daemon_file="$workspace_root/$repo/$daemon_jvm_properties_path"

    if daemon_file_uncommitted "$repo"; then
        echo "$daemon_file has uncommitted changes, so the JDK move leaves $repo alone" >&2
        return 1
    fi

    back_up_file_before_write "$repo" "$daemon_jvm_properties_path" "$jdk_candidate_daemon_file"
    cp "$jdk_candidate_daemon_file" "$daemon_file.jdk-move"
    mv "$daemon_file.jdk-move" "$daemon_file"
}

# The move succeeded everywhere: the backups go.
commit_jdk_move() {
    rm -rf "$jdk_move_dir"
}
