#!/usr/bin/env bash
# Looks for changes to microsoft/terminal's files that define the console
# driver's protocol since the commit in
# src/_os/windows/conserver/upstream.txt, which also lists the files.
#   bash tools/conserver-upstream.sh          report them
#   bash tools/conserver-upstream.sh --issue  and open an issue in $GH_REPO,
#                                             unless one is open already
# Exits 0 when upstream could be read, changed or not. Needs gh, with GH_TOKEN.
set -euo pipefail
cd "$(dirname "$0")/.."

repo=microsoft/terminal
list=src/_os/windows/conserver/upstream.txt
# in the issue's body, by which a later run finds it
marker='<!-- conserver-upstream -->'

mapfile -t lines < <(tr -d '\r' <"$list" | grep -v '^#')
base=
files=()
for l in "${lines[@]}"; do
  case $l in
    '') ;;
    'commit '*) base=${l#commit } ;;
    *) files+=("$l") ;;
  esac
done
[[ $base =~ ^[0-9a-f]{40}$ && ${#files[@]} -gt 0 ]] || { echo "$list: no commit or no files" >&2; exit 1; }

head=$(gh api "repos/$repo/commits/main" --jq .sha)
since=$(gh api "repos/$repo/commits/$base" --jq .commit.committer.date)

# blob FILE REV: the hash of the file's content there, or "gone"
blob() {
  local dir=${1%/*} name=${1##*/} out
  # the folder's listing, so that a missing file is told from a failed call
  out=$(gh api "repos/$repo/contents/$dir?ref=$2" --jq ".[]|select(.name==\"$name\")|.sha") || return 1
  echo "${out:-gone}"
}

report=
for f in "${files[@]}"; do
  was=$(blob "$f" "$base")
  now=$(blob "$f" "$head")
  [ "$was" != "$now" ] || continue
  if [ "$now" = gone ]; then note=' (no longer there)'; else note=; fi
  report+="- [\`$f\`](https://github.com/$repo/blob/$head/$f)$note"$'\n'
  # the message's #123 as a link to their repository, not a mention of an issue here
  report+=$(gh api --paginate "repos/$repo/commits?sha=$head&path=$f&since=$since&per_page=100" --jq \
    ".[]|select(.sha!=\"$base\")|\"  - [\`\(.sha[:8])\`](https://github.com/$repo/commit/\(.sha)) \(.commit.committer.date[:10]) \(.commit.message|split(\"\n\")[0]|gsub(\"[@#<>]\";\"\"))\"")$'\n'
done

if [ -z "$report" ]; then
  echo "$repo: no change to the ${#files[@]} files from ${base:0:8} to ${head:0:8}"
  exit 0
fi
echo "$repo: changed from ${base:0:8} to ${head:0:8}"
echo "$report"
[ "${1:-}" = --issue ] || exit 0

open=$(gh issue list -s open -L 1000 --json number,body --jq "[.[]|select(.body|contains(\"$marker\"))][0].number // empty")
if [ -n "$open" ]; then
  echo "issue #$open is open already"
  exit 0
fi
gh issue create --label ci --title "console server: the driver's protocol files changed upstream" --body "$marker
$repo changed files that define the console driver's protocol, which \`src/_os/windows/conserver\` follows, between [\`${base:0:8}\`](https://github.com/$repo/commit/$base) and [\`${head:0:8}\`](https://github.com/$repo/commit/$head) ([compare](https://github.com/$repo/compare/$base...$head)):

$report
Next: give this issue its ID, milestone and place on the Roadmap; read the changes; change the code where it must follow, in Zig of its own; then set the commit in \`$list\` to one that \`bash tools/conserver-upstream.sh\` reports nothing after.

Opened by \`.github/workflows/conserver-upstream.yml\`, which opens no other while this one is open."
