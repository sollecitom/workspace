#!/usr/bin/env bash
# The warnings a workspace pipeline's Gradle invocations produced (Kotlin and Java compiler warnings, Gradle deprecations
# and every other kind Gradle reports), read from each invocation's problems report and summarised once each.
#
# Gradle writes a repo's problems report only when an invocation reports problems, overwriting the previous one, so the
# pipeline keeps a copy of each report written while it runs, in WORKSPACE_PROBLEMS_REPORTS_DIR:
#   start    Run before a recipe: reports already on disk are not this recipe's.
#   keep     Run from a repo's root after each Gradle invocation: copies its report if written since the last start or keep.
#   summary  Prints the kept reports' warnings, deduplicated, grouped by kind; nothing when there are none.
# Outside a pipeline (WORKSPACE_PROBLEMS_REPORTS_DIR unset) every command does nothing. None fails the caller: a report
# that can't be kept or read only shortens the summary, which names the repos whose reports it couldn't read.
set -uo pipefail

command_name="${1:-}"
reports_dir="${WORKSPACE_PROBLEMS_REPORTS_DIR:-}"
readonly problems_report=build/reports/problems/problems-report.html
# Compiler warnings listed per repo before the rest are only counted, so a repo with many keeps the summary short.
readonly max_compiler_warnings_listed_per_repo=20

case "$command_name" in
    start|keep|summary) ;;
    *) echo "Usage: build-warnings.sh start|keep|summary" >&2; exit 2 ;;
esac
[ -n "$reports_dir" ] && [ -d "$reports_dir" ] || exit 0
counted_since="$reports_dir/.counted-since"
kept_reports="$reports_dir/kept-reports.tsv"

# Whether Gradle wrote the report after the last start or keep. find compares to the nanosecond; the shell's -nt compares
# whole seconds in macOS's /bin/bash 3.2, which runs the recipes' scripts, and would skip a report written in the same second.
report_written_since_counted() {
    [ ! -e "$counted_since" ] || [ -n "$(find "$problems_report" -newer "$counted_since" 2>/dev/null)" ]
}

keep_problems_report() {
    local copy

    if [ -f "$problems_report" ] && report_written_since_counted; then
        copy=$(mktemp "$reports_dir/problems-report.XXXXXX") \
            && cp "$problems_report" "$copy" \
            && printf '%s\t%s\t%s\n' "$(basename "$PWD")" "$PWD" "$copy" >> "$kept_reports" \
            || echo "Could not keep $PWD/$problems_report for the warnings summary." >&2
    fi
    touch "$counted_since"
}

print_warnings() {
    [ -s "$kept_reports" ] || return 0
    perl - "$max_compiler_warnings_listed_per_repo" "$kept_reports" <<'PERL'
use strict;
use warnings;
use utf8;
use JSON::PP;

my ($max_listed_per_repo, $kept_reports) = @ARGV;
my @kinds = ('KOTLIN', 'JAVA', 'GRADLE DEPRECATIONS', 'OTHER');
my %listed_per_repo = (KOTLIN => 1, JAVA => 1);
my (%warnings_by_kind, %warning_by_key, @unreadable_repos, %unreadable);

sub diagnostics_of {
    my ($report) = @_;
    open my $input, '<:raw', $report or return undef;
    my $html = do { local $/; <$input> };
    my ($json) = $html =~ m{<script type="application/json" id="diagnostics">(.*?)</script>}s or return undef;
    my $diagnostics = eval { decode_json($json) };
    return ref $diagnostics eq 'ARRAY' ? $diagnostics : undef;
}

sub one_line {
    my ($text) = @_;
    $text = '' unless defined $text;
    $text =~ s/[[:cntrl:]\s]+/ /g;
    $text =~ s/^ | $//g;
    return $text;
}

sub kind_of {
    my (@ids) = map { lc } @_;
    return 'KOTLIN' if ($ids[0] // '') eq 'kotlin' || (($ids[0] // '') eq 'compilation' && ($ids[1] // '') eq 'kotlin');
    return 'JAVA' if ($ids[0] // '') eq 'compilation' && ($ids[1] // '') eq 'java';
    return 'GRADLE DEPRECATIONS' if ($ids[0] // '') eq 'gradle' && ($ids[1] // '') eq 'deprecation';
    return 'OTHER';
}

sub add_warning {
    my ($repo, $repo_dir, $problem) = @_;
    return unless ref $problem eq 'HASH' && ($problem->{severity} // '') eq 'WARNING';
    my @id = grep { ref eq 'HASH' } @{ ref $problem->{problemId} eq 'ARRAY' ? $problem->{problemId} : [] };
    my $kind = kind_of(map { $_->{name} // '' } @id);
    my $diagnostic = one_line(@id ? ($id[-1]{name} // $id[-1]{displayName}) : 'unknown');
    my @locations = grep { ref eq 'HASH' } @{ ref $problem->{locations} eq 'ARRAY' ? $problem->{locations} : [] };
    my ($file) = grep { defined $_->{path} } @locations;
    my @tasks = map { $_->{taskPath} } grep { defined $_->{taskPath} } @locations;
    my ($key, $warning);
    if ($listed_per_repo{$kind}) {
        # Kotlin puts its own words in the details, its label only naming the compiler; javac puts them in the label.
        my @texts = ($problem->{contextualLabel}, $problem->{problemDetails});
        my $message = one_line($kind eq q{KOTLIN} ? $texts[1] // $texts[0] : $texts[0] // $texts[1]);
        my $where = $file ? one_line($file->{path}) . (defined $file->{line} ? ":$file->{line}" : '') : one_line($tasks[0] // '');
        $key = join "\0", $kind, $diagnostic, $where, $message;
        $where =~ s/^\Q$repo_dir\E\///;
        $warning = { repo => $repo, diagnostic => $diagnostic, line => "$diagnostic $where: $message", file => $where, at => ($file ? $file->{line} : undef) // 0 };
    } else {
        my $message = one_line($problem->{contextualLabel} // $problem->{problemDetails} // ($id[-1] && $id[-1]{displayName}));
        my $group = $kind eq 'OTHER' && @id > 1 ? one_line($id[1]{displayName} // $id[1]{name}) . ': ' : '';
        $key = join "\0", $kind, $group, $message;
        $warning = { line => "$group$message", repos => [], tasks => [] };
    }
    my $known = $warning_by_key{$key};
    unless ($known) {
        $known = $warning_by_key{$key} = $warning;
        push @{ $warnings_by_kind{$kind} }, $known;
    }
    return if $listed_per_repo{$kind};
    push @{ $known->{repos} }, $repo unless grep { $_ eq $repo } @{ $known->{repos} };
    for my $task (map { (split /:/)[-1] } @tasks) {
        push @{ $known->{tasks} }, $task unless grep { $_ eq $task } @{ $known->{tasks} };
    }
}

sub print_compiler_warnings {
    my (@warnings) = @_;
    my (@repos, %of_repo);
    for my $warning (@warnings) {
        push @repos, $warning->{repo} unless $of_repo{ $warning->{repo} };
        push @{ $of_repo{ $warning->{repo} } }, $warning;
    }
    for my $repo (@repos) {
        my @sorted = sort { $a->{diagnostic} cmp $b->{diagnostic} || $a->{file} cmp $b->{file} || $a->{at} <=> $b->{at} } @{ $of_repo{$repo} };
        my @listed = splice @sorted, 0, $max_listed_per_repo;
        print "▸ $repo\n";
        print "   $_->{line}\n" for @listed;
        next unless @sorted;
        my (@diagnostics, %count);
        for (@sorted) { push @diagnostics, $_->{diagnostic} unless $count{ $_->{diagnostic} }++ }
        print '   … and ', scalar @sorted, ' more (', join(', ', map { "$_ $count{$_}" } @diagnostics), ")\n";
    }
}

sub print_build_warnings {
    for my $warning (@_) {
        my $tasks = @{ $warning->{tasks} } ? (@{ $warning->{tasks} } > 1 ? q{; tasks } : q{; task }) . join(', ', @{ $warning->{tasks} }) : '';
        print "   $warning->{line} (", join(', ', @{ $warning->{repos} }), "$tasks)\n";
    }
}

binmode STDOUT, ':encoding(UTF-8)';
open my $kept, q{<}, $kept_reports or die "$kept_reports: $!\n";
while (my $line = <$kept>) {
    chomp $line;
    my ($repo, $repo_dir, $report) = split /\t/, $line, 3;
    next unless defined $report;
    my $diagnostics = diagnostics_of($report);
    unless ($diagnostics) {
        push @unreadable_repos, $repo unless $unreadable{$repo}++;
        next;
    }
    add_warning($repo, $repo_dir, $_) for @$diagnostics;
}

my $printed = 0;
for my $kind (grep { $warnings_by_kind{$_} } @kinds) {
    my @warnings = @{ $warnings_by_kind{$kind} };
    print $printed++ ? "\n" : " Up-to-date tasks report nothing: these are the warnings of the tasks this run executed.\n\n";
    print "$kind (", scalar @warnings, ")\n";
    $listed_per_repo{$kind} ? print_compiler_warnings(@warnings) : print_build_warnings(@warnings);
}
if (@unreadable_repos) {
    print "\n" if $printed++;
    print "UNREADABLE PROBLEMS REPORTS\n";
    print "▸ $_\n" for @unreadable_repos;
}
PERL
}

case "$command_name" in
    start) touch "$counted_since" ;;
    keep) keep_problems_report ;;
    # On stdout, so the summary says the warnings are unknown rather than that there are none.
    summary) print_warnings || echo " Could not read the kept problems reports (see the error above), so this run's warnings are unknown." ;;
esac
exit 0
