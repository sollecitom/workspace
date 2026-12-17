#!/usr/bin/env bash
# Publishes the current repo to Maven Local, but only when its published artifacts actually differ from the
# state recorded in publication-state.properties. Run from the root of the repo being published.
#
# Usage: publish-if-changed.sh [--with-configuration-cache]
#
#   --with-configuration-cache  keep Gradle's configuration cache enabled for publishToMavenLocal.
#                               Off by default: most repos here have publication tasks that are not
#                               configuration-cache compatible. gradle-plugins opts in.
set -euo pipefail

use_configuration_cache=false
case "${1:-}" in
    --with-configuration-cache) use_configuration_cache=true ;;
    "") ;;
    *) echo "Unknown option '$1' (supported: --with-configuration-cache)" >&2; exit 2 ;;
esac

props_file="gradle.properties"
state_file="build/publication-state/publication-state.properties"
tracked_state_file="publication-state.properties"
original_version=$(grep '^currentVersion=' "$props_file" | cut -d= -f2-)

restore_original_version() {
    if [ -n "${original_version:-}" ] && grep -q '^currentVersion=' "$props_file"; then
        sed -i '' "s/^currentVersion=.*/currentVersion=${original_version}/" "$props_file"
    fi
}

write_tracked_state() {
    # Gradle owns the publication inventory. Hash the actual files at the final version,
    # including metadata regenerated after a version bump.
    perl - "$state_file" "$tracked_state_file" "$target_version" <<'PERL'
use strict;
use warnings;
use Digest::SHA;
use File::Temp qw(tempfile);

my ($state, $tracked, $version) = @ARGV;
open my $input, '<', $state or die "$state: $!";
my ($count, %identities);
while (<$input>) {
    chomp;
    $count = $1 if /^trackedArtifactCount=(\d+)$/;
    if (/^trackedArtifact\.(\d+)\.identity=(.*)$/) {
        my ($index, $identity) = ($1, $2);
        $identity =~ s/\\:/:/g;
        $identities{$index} = $identity;
    }
}
die "Incomplete Gradle publication inventory\n" unless $count && keys(%identities) == $count;
my @lines = ("publishedVersion=$version", "artifactCount=$count");
for my $index (1 .. $count) {
    my $identity = $identities{$index};
    my ($group, $name, $classifier, $ext) = $identity =~ /^([\w.-]+):([\w.-]+)(?::([\w.-]+))?\@(jar|pom|module)$/;
    die "Invalid artifact identity: $identity\n" unless defined $ext;
    $group =~ tr{.}{/};
    my $suffix = defined $classifier ? "-$classifier" : "";
    my $path = "$ENV{HOME}/.m2/repository/$group/$name/$version/$name-$version$suffix.$ext";
    open my $file, '<:raw', $path or die "Missing published artifact $path: $!";
    my $hash = Digest::SHA->new(256)->addfile($file)->hexdigest;
    push @lines, "artifact.$index.identity=$identity", "artifact.$index.sha256=$hash";
}
my ($output, $temp) = tempfile("$tracked.tmp.XXXXXX", UNLINK => 0);
print {$output} join("\n", @lines), "\n" or die "$temp: $!";
close $output or die "$temp: $!";
rename $temp, $tracked or die "$tracked: $!";
PERL
}

./gradlew writePublicationState

status=$(grep '^status=' "$state_file" | cut -d= -f2-)
target_version=$(grep '^targetVersion=' "$state_file" | cut -d= -f2-)

if [ "$status" = "UNCHANGED" ]; then
    echo "Artifacts match the tracked published state. Skipping publish."
    exit 0
fi

if [ "$target_version" != "$original_version" ]; then
    sed -i '' "s/^currentVersion=.*/currentVersion=${target_version}/" "$props_file"
fi

cleanup() {
    local exit_code=$?
    if [ "$exit_code" -ne 0 ]; then
        restore_original_version
    fi
    exit "$exit_code"
}
trap cleanup EXIT

if [ "$use_configuration_cache" = true ]; then
    ./gradlew publishToMavenLocal
else
    ./gradlew --no-configuration-cache publishToMavenLocal
fi

write_tracked_state
trap - EXIT
echo "Published version ${target_version}"
