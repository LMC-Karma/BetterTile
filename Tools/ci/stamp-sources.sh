#!/bin/bash
# Give every tracked file a modification time that depends only on its content.
# A fresh checkout stamps all files with the current time. The compiler then
# treats every file as changed and a restored build cache saves nothing.
# With these times it compiles only files whose content differs from the cache.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
# The time comes from the committed content. An edited file would get the time
# of its old content, and the compiler would skip it.
git update-index -q --refresh || true
if ! git diff-files --quiet; then
    echo "Commit or restore your changes first. This script is for clean checkouts, such as CI." >&2
    exit 1
fi
git ls-files -s -z | perl -0ne '
    chomp;
    my ($mode, $blob, $path) = /^(\d+) ([0-9a-f]{40,}) \d\t(.*)$/s or die "Unexpected entry: $_\n";
    next if $mode eq "120000" || $mode eq "160000" || !-f $path;
    # 28 bits of the content hash, in two-second steps from 2000 to 2017.
    my $time = 946684800 + 2 * hex(substr($blob, 0, 7));
    utime($time, $time, $path) or die "Cannot stamp $path: $!\n";
    $count++;
    END { print "Stamped $count files by content.\n" }
'
