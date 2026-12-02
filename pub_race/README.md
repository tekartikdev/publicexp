# pub_race: concurrent pub processes sharing a cache

Runs N `pub get` / `pub upgrade` at the same time, sharing one `PUB_CACHE`,
on git dependencies from one local repository (two packages: the root and
`b/`):

- A, cold cache: N `pub get` at once, each round with a new cache (clone
  races);
- B, warm cache: a new commit, then N `pub upgrade` at once (two
  `git fetch` in the same canonical clone, two processes creating the same
  revision cache).

Stock pub fails some runs with exit 69: `git fetch` "incorrect old value
provided" or "cannot lock ref", `git checkout` "index.lock: File exists",
`git config` "could not lock config file .git/config".

It compares pub variants, each built from a checkout of
[tekartikdev/pub](https://github.com/tekartikdev/pub) (a git worktree,
`dart pub get`, `dart compile kernel`): by default `stock` (the pub of the
SDK running the script), `base=fe190660` (upstream) and `final=d49a3835`
(branch `git_parallel_fetch`: a file lock per cached repository, revision
caches checked out before their rename, fetches skipped when another
process just fetched).

## Run

Linux, macOS:

```sh
git clone https://github.com/tekartikdev/pub          # or git fetch in an existing checkout
git -C pub fetch origin git_parallel_fetch
git clone -b pub_get_git https://github.com/tekartikdev/publicexp pub_get_git
cd pub_get_git/pub_race
dart pub get
dart run pub_race --pub-repo ../../pub
```

Windows (PowerShell):

```powershell
git clone https://github.com/tekartikdev/pub
git -C pub fetch origin git_parallel_fetch
git clone -b pub_get_git https://github.com/tekartikdev/publicexp pub_get_git
cd pub_get_git\pub_race
dart pub get
dart run pub_race --pub-repo ..\..\pub
```

Options: `-n 8` processes, `--rounds 30`, `--work <dir>` (default
`<temp>/pub_race`, deleted first), variants as `<label>=<rev>` or `stock`.

Output, one line per variant then its failures by kind:

```text
stock: 51 failed / 240 runs, 0 incomplete checkouts, cold get 1.5 s, upgrade 1.9 s
  42 x upgrade, exit 69, git fetch race (ref lock)
base: 6 failed / 240 runs, ...
final: 0 failed / 240 runs, ...
```

`stock` runs the SDK's precompiled pub, the others run from a kernel file:
compare times between `base` and `final` only.
