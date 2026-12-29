# Development, gate and release toolkit for this repository.
#
#   nix develop              → shell with node, the pinned ESLint stack, gh, jq, shellcheck
#   nix flake check          → every gate CI enforces, run hermetically
#   nix run .#toolkit        → list every command
#   nix run .#write-files    → regenerate LICENSE, .envrc, devcontainer.json (repo-kit)
#
# WHY A FLAKE AT ALL, in a repository whose whole point is that there is no build.
# Nothing here compiles a userscript and nothing ever will — a manager copies the
# .user.js into extension storage verbatim, and a build step would change what a
# reviewer reads relative to what a user executes. What this flake pins is the
# MAINTENANCE side: the linters that decide whether a script is publishable and the
# Node that runs them, so the gate runs locally and offline on a supported runtime
# (before it, the local shell had no eslint and CI ran end-of-life Node 20).
# Node 22 (Active LTS): `nodejs_20` throws in nixpkgs, and eslint 10.10 needs
# `^20.19 || ^22.13 || >=24`. CI moved to Node 22 in cadb218.
#
# WHY ESLINT COMES FROM package-lock.json AND NOT FROM nixpkgs.
# eslint.config.mjs imports `eslint-plugin-userscripts`, which validates the
# metadata block itself. That plugin is not packaged in nixpkgs, so `pkgs.eslint`
# alone cannot run this repository's config — it would fail at the import. The
# lockfile is therefore the source of truth and `importNpmLock` turns it into a
# derivation: same 80 packages, same integrity hashes, no network at build time,
# no `npm ci` step. The lockfile stays the thing dependabot bumps.
#
# WHAT THIS FLAKE DELIBERATELY DOES NOT DO.
# It does not vendor, concatenate, transpile or minify a userscript, and it must
# not start. `packages` here are OPERATIONS (lint, bump, preflight), never build
# artefacts. If a future change adds a derivation that emits a .user.js, the
# repository has silently acquired a build step — stop and open an issue first,
# for the same reason .gitignore refuses a `dist/` entry.
{
  description = "Userscripts — pinned dev shell, publish gates and release toolkit";

  inputs = {
    # The fleet's shared repo shape (kattakath/nix-config ADR-016): devShell from one
    # package list, treefmt, and the generated LICENSE/.envrc/devcontainer with drift checks.
    repo-kit.url = "github:ismailkattakath/repo-kit";
    nixpkgs.follows = "repo-kit/nixpkgs";
    flake-parts.follows = "repo-kit/flake-parts";
  };

  outputs =
    inputs@{ flake-parts, repo-kit, ... }:
    let
      inherit (inputs.nixpkgs) lib;

      owner = "ismailkattakath";
      repo = "userscripts";
      homepage = "https://github.com/${owner}/${repo}";

      # Every @version that must never be reused, because a build carrying it was
      # pushed into a Violentmonkey database somewhere. Violentmonkey NEVER
      # downgrades: re-using one of these numbers produces a silent no-op install —
      # right code, wrong browser, nothing says so. THIS is the one list: CLAUDE.md
      # points here, and `nix run .#bump` refuses every entry mechanically.
      burnedVersions = {
        "google-photos-icon-nav" = [
          "2.3.2" # stranded in Violentmonkey by a test build (see 15e9ec6)
          "3.0.0" # installed during the v4 session; the build with a dead search
          "4.10.0" # local test build of the grid zoom; dropped the zoom under the viewer (2026-12-22)
          "4.10.4" # local test build, grid zoom 1.4, for the operator's by-eye comparison (2026-12-23)
          "4.10.5" # local test build, grid zoom 1.5, same comparison (2026-12-23)
          "4.11.1" # local test build of the collection zoom; a hard-loaded album overflowed (2026-12-29)
          "4.11.2" # local test build, collection gate taken off the shell; the album still overflowed, so albums were dropped (2026-12-29)
        ];
      };
      # One line PER entry, each newline-terminated: `read` returns false on a final line
      # with no newline, so `concatStringsSep` silently un-burned the last entry (measured
      # 2026-12-28: `bump google-photos-icon-nav 4.10.5`, then last, rewrote the file;
      # 4.10.4 was refused).
      burnedTsv = lib.concatMapStrings (line: line + "\n") (
        lib.concatLists (lib.mapAttrsToList (script: vers: map (v: "${script}\t${v}") vers) burnedVersions)
      );

      # Source for the hermetic checks. `lib.cleanSourceWith` rather than a fileset
      # union because node_modules/ genuinely exists in a working checkout (npm put
      # it there) and copying it would make the check both enormous and dependent
      # on whatever npm last resolved — the exact non-determinism this flake exists
      # to remove.
      cleanSrc = lib.cleanSourceWith {
        name = "userscripts-source";
        src = ./.;
        filter =
          path: _type:
          let
            base = baseNameOf (toString path);
          in
          !(builtins.elem base [
            "node_modules"
            ".git"
            ".direnv"
            ".nix-stack"
            ".eslintcache"
            ".DS_Store"
            "result"
          ]);
      };

      # Only the two files npm actually reads, so a userscript edit does not
      # invalidate the node_modules derivation and re-fetch 80 tarballs.
      npmRoot = lib.cleanSourceWith {
        name = "userscripts-npm-root";
        src = ./.;
        filter =
          path: _type:
          let
            base = baseNameOf (toString path);
          in
          builtins.elem base [
            "package.json"
            "package-lock.json"
          ];
      };

      # The OPERATIONS (lint, bump, preflight): packages, apps and checks all read this set.
      mkCmds =
        pkgs:
        let
          # Node 22, not 20: see reason 2 in the header. Not 24 either — 22 is the
          # conservative Active LTS and the repository's package.json says >=20.
          nodejs = pkgs.nodejs_22;

          nodeModules = pkgs.importNpmLock.buildNodeModules {
            inherit nodejs;
            inherit npmRoot;
          };

          burnedFile = pkgs.writeText "burned-versions.tsv" burnedTsv;

          # Shared by every command. `export`, not plain assignment: each command
          # uses only part of this, and shellcheck flags an unexported unused name.
          #
          # The node_modules link is the one piece of state a command writes into
          # the working tree. ESM `import` does not honour NODE_PATH, so ESLint's
          # flat config — which does `import userscripts from
          # 'eslint-plugin-userscripts'` — can only resolve the plugin through a
          # real node_modules NEXT TO eslint.config.mjs. Linking the pinned store
          # path there is what makes `nix run .#lint` equal to the CI gate without
          # an `npm ci`. It never clobbers a real directory; sync-deps does that,
          # and only when asked.
          prelude = ''
            export PRJ="''${PROJECT_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
            export NODE_MODULES="${nodeModules}/node_modules"

            _link_node_modules() {
              local target="$PRJ/node_modules"
              if [ -L "$target" ]; then
                [ "$(readlink "$target")" = "$NODE_MODULES" ] || ln -sfn "$NODE_MODULES" "$target"
              elif [ -e "$target" ]; then
                echo "note: $target is a real directory (npm install). Using it as-is." >&2
                echo "      'nix run .#sync-deps' replaces it with the flake-pinned tree." >&2
              else
                ln -sfn "$NODE_MODULES" "$target"
              fi
            }

            # Every .user.js at the repository root, sorted, NUL-safe. One
            # definition so a command can never disagree with the gate about what
            # the set of scripts is.
            _scripts() { find "$PRJ" -maxdepth 1 -name '*.user.js' -print0 | sort -z; }

            # First @version only, inside sed (print, then quit): no `| head`, which
            # under writeShellApplication's pipefail can turn a match into a failure.
            _version_of() {
              sed -n '/^\/\/ @version/{s|^// @version[[:space:]]*\([^[:space:]]*\).*|\1|p;q;}' "$1"
            }

            # Resolve "civitai-declutter", "civitai-declutter.user.js" or a path to
            # the file, so no command cares which spelling the operator typed.
            _resolve_script() {
              local n="$1"
              case "$n" in
                */*) [ -f "$n" ] && { printf '%s\n' "$n"; return 0; } ;;
              esac
              [ -f "$PRJ/$n" ] && { printf '%s\n' "$PRJ/$n"; return 0; }
              [ -f "$PRJ/$n.user.js" ] && { printf '%s\n' "$PRJ/$n.user.js"; return 0; }
              echo "no such script: $n" >&2
              return 1
            }
          '';

          mk =
            {
              name,
              description,
              deps ? [ ],
              text,
            }:
            pkgs.writeShellApplication {
              inherit name;
              meta.description = description;
              runtimeInputs = [ pkgs.coreutils ] ++ deps;
              text = prelude + text;
            };
        in
        rec {
          # ── The two gates, exactly as CI runs them ──────────────────────────────

          lint = mk {
            name = "lint";
            description = "ESLint over the tree, pinned from package-lock.json";
            deps = [ nodejs ];
            text = ''
              cd "$PRJ"
              _link_node_modules
              exec "$NODE_MODULES/.bin/eslint" "''${@:-.}"
            '';
          };

          lint-fix = mk {
            name = "lint-fix";
            description = "ESLint --fix, including the enforced metadata alignment";
            deps = [ nodejs ];
            text = ''
              # The metadata block has an ENFORCED alignment
              # (userscripts/align-attributes) and an enforced blank line before the
              # code (userscripts/metadata-spacing). Both auto-fix, so hand-aligning
              # a header is wasted effort and arguing about it in review is worse.
              cd "$PRJ"
              _link_node_modules
              exec "$NODE_MODULES/.bin/eslint" --fix "''${@:-.}"
            '';
          };

          meta = mk {
            name = "meta";
            description = "Greasy Fork publish-readiness lint of the metadata blocks";
            deps = [ nodejs ];
            text = ''
              cd "$PRJ"
              exec node scripts/meta-lint.mjs "$@"
            '';
          };

          parse = mk {
            name = "parse";
            description = "node --check every .user.js";
            deps = [ nodejs ];
            text = ''
              # Independent of ESLint on purpose: a userscript is copied verbatim
              # into the browser, so a syntax error is a script that silently never
              # runs, and ESLint could in principle be misconfigured into skipping a
              # file. `node --check` cannot be.
              cd "$PRJ"
              n=0
              while IFS= read -r -d "" f; do
                echo "parsing $(basename "$f")"
                node --check "$f"
                n=$((n + 1))
              done < <(_scripts)
              [ "$n" -gt 0 ] || { echo "no .user.js files found — the checkout is wrong" >&2; exit 1; }
              echo "parse passed — $n file(s)"
            '';
          };

          versions = mk {
            name = "versions";
            description = "@version monotonicity against a ref (default origin/main)";
            deps = [
              nodejs
              pkgs.git
            ];
            text = ''
              # @version monotonicity against a ref. Needs git history, so it is an
              # app and a CI step rather than a sandboxed check — a Nix build has no
              # .git to diff against.
              cd "$PRJ"
              exec node scripts/meta-lint.mjs --versions-against "''${1:-origin/main}"
            '';
          };

          gates = mk {
            name = "gates";
            description = "The CI gates in order: eslint, meta, parse";
            deps = [ nodejs ];
            text = ''
              # The three code gates, in the order that fails cheapest first. CI
              # runs the same three as flake checks (checks.gate-*) inside
              # flake-check, behind the ruleset's one required context, `gate`.
              echo "── eslint"; ${lint}/bin/lint
              echo "── meta";   ${meta}/bin/meta
              echo "── parse";  ${parse}/bin/parse
              echo "all gates passed"
            '';
          };

          # ── Release operations ──────────────────────────────────────────────────

          bump = mk {
            name = "bump";
            description = "Bump a script's @version, refusing burned numbers";
            deps = [
              nodejs
              pkgs.gnused
            ];
            text = ''
              # usage: bump <script> <major|minor|patch|X.Y.Z>
              #
              # A same-version re-install is a SILENT no-op and Violentmonkey never
              # downgrades, so the version bump is the only signal that a change
              # reached the browser. This refuses any number recorded as burned.
              [ $# -ge 1 ] || { echo "usage: bump <script> [major|minor|patch|X.Y.Z]" >&2; exit 1; }
              file=$(_resolve_script "$1")
              name=$(basename "$file" .user.js)
              level="''${2:-patch}"

              cur=$(_version_of "$file")
              [ -n "$cur" ] || { echo "$name: no @version in the metadata block" >&2; exit 1; }

              case "$level" in
                major|minor|patch)
                  IFS=. read -r a b c _ <<< "$cur.0.0"
                  case "$level" in
                    major) next="$((a + 1)).0.0" ;;
                    minor) next="$a.$((b + 1)).0" ;;
                    patch) next="$a.$b.$((c + 1))" ;;
                  esac
                  ;;
                *)
                  grep -qE '^[0-9]+(\.[0-9]+)*$' <<<"$level" \
                    || { echo "'$level' is not dotted-numeric and not major/minor/patch" >&2; exit 1; }
                  next="$level"
                  ;;
              esac

              while IFS=$'\t' read -r bscript bver; do
                [ -n "$bscript" ] || continue
                if [ "$bscript" = "$name" ] && [ "$bver" = "$next" ]; then
                  echo "REFUSING $name $next — that version is BURNED." >&2
                  echo "A build carrying it reached a Violentmonkey database, which never" >&2
                  echo "downgrades, so installing it again is a silent no-op. Jump past it." >&2
                  exit 1
                fi
              done < ${burnedFile}

              tmp=$(mktemp)
              sed "s|^\(// @version[[:space:]]*\)$cur\([[:space:]]*\)$|\1$next\2|" "$file" > "$tmp"
              [ "$(_version_of "$tmp")" = "$next" ] \
                || { rm -f "$tmp"; echo "rewrite did not take — is the @version line unusual?" >&2; exit 1; }
              cat "$tmp" > "$file"
              rm -f "$tmp"
              echo "$name: $cur → $next"
              echo "next: record it under '## $name' in CHANGELOG.md, then 'nix run .#preflight'"
            '';
          };

          listing = mk {
            name = "listing";
            description = "Assert every script has a Greasy Fork listing, or print one";
            text = ''
              # Greasy Fork requires a script to be properly described, and the
              # listing body is pasted into a form by hand — so it lives in git and
              # is reviewed like code. With no argument this asserts the pairing;
              # with one it prints the body ready to paste.
              cd "$PRJ"
              if [ $# -ge 1 ]; then
                file=$(_resolve_script "$1")
                name=$(basename "$file" .user.js)
                [ -f "listings/$name.md" ] || { echo "listings/$name.md does not exist" >&2; exit 1; }
                exec cat "listings/$name.md"
              fi
              rc=0
              while IFS= read -r -d "" f; do
                name=$(basename "$f" .user.js)
                if [ -f "listings/$name.md" ]; then
                  printf '  ok   %s\n' "$name"
                else
                  printf '  MISSING listings/%s.md\n' "$name" >&2
                  rc=1
                fi
              done < <(_scripts)
              [ "$rc" = 0 ] || { echo "every script needs a listing body" >&2; exit 1; }
              echo "every script has a listing"
            '';
          };

          preflight = mk {
            name = "preflight";
            description = "The whole ship checklist against a ref";
            deps = [
              nodejs
              pkgs.git
            ];
            text = ''
              # The whole ship checklist, so "is this ready to push?" is a command
              # rather than a memory exercise. Ship flow for this repository is:
              # commit on a branch, push, and the ismailkattakath-ci app opens and
              # merges the pull request. So being ON main is itself a finding.
              cd "$PRJ"
              base="''${1:-origin/main}"
              rc=0
              note() { printf '  %-4s %s\n' "$1" "$2"; [ "$1" = "FAIL" ] && rc=1; return 0; }

              branch=$(git rev-parse --abbrev-ref HEAD)
              if [ "$branch" = "main" ]; then
                note WARN "on main — the ship flow is: branch, push, the CI app opens the PR"
              else
                note ok "on branch $branch"
              fi

              if [ -n "$(git status --porcelain)" ]; then
                note WARN "working tree is dirty — commit before pushing"
              else
                note ok "working tree clean"
              fi

              echo "── gates"
              ${gates}/bin/gates || rc=1

              echo "── listings"
              ${listing}/bin/listing || rc=1

              echo "── versions vs $base"
              if git rev-parse --verify --quiet "$base" >/dev/null; then
                node scripts/meta-lint.mjs --versions-against "$base" || rc=1
                while IFS= read -r changed; do
                  [ -n "$changed" ] || continue
                  [ -f "$changed" ] || continue
                  name=$(basename "$changed" .user.js)
                  v=$(_version_of "$changed")
                  if grep -q "\[$v\]" CHANGELOG.md; then
                    note ok "CHANGELOG.md records $name $v"
                  else
                    note FAIL "CHANGELOG.md has no [$v] entry for $name"
                  fi
                done < <(git diff --name-only "$base...HEAD" -- '*.user.js')
              else
                note WARN "$base is not fetched — skipping version and changelog checks"
              fi

              echo
              [ "$rc" = 0 ] || { echo "preflight FAILED" >&2; exit 1; }
              echo "preflight passed — push the branch; the CI app opens and merges the PR"
            '';
          };

          new-script = mk {
            name = "new-script";
            description = "Scaffold a gate-passing script and its listing";
            deps = [ nodejs ];
            text = ''
              # Scaffolds a metadata block that already passes both gates, so the
              # first lint run is about the code rather than about eight missing
              # keys. It does NOT guess a selector: measure the live page first.
              [ $# -ge 1 ] || { echo "usage: new-script <name> [match-url]" >&2; exit 1; }
              name="''${1%.user.js}"
              match="''${2:-https://example.com/*}"
              file="$PRJ/$name.user.js"
              [ -e "$file" ] && { echo "$file already exists" >&2; exit 1; }

              cat > "$file" <<EOF
              // ==UserScript==
              // @name         $name
              // @namespace    kattakath.com
              // @version      1.0.0
              // @description  TODO — what it does, what it deliberately does not do.
              // @author       Ismail Kattakath
              // @license      MIT
              // @homepageURL  ${homepage}
              // @supportURL   ${homepage}/issues
              // @match        $match
              // @run-at       document-start
              // @grant        none
              // @noframes
              // ==/UserScript==

              (() => {
                'use strict';
                // Teardown contract: register a global and call any previous one at
                // entry. Never early-return on an "already init" flag — that makes a
                // re-run a silent no-op, and re-injection is the two-copy livelock test.
                window.__nix${"$"}{name}Teardown?.();
              })();
              EOF
              sed -i.bak 's|^              ||' "$file" && rm -f "$file.bak"

              mkdir -p "$PRJ/listings"
              cat > "$PRJ/listings/$name.md" <<EOF
              # $name

              TODO — what it does, what it deliberately does **not** do, how it differs
              from what is already on the shelf, and its known limits.
              EOF
              sed -i.bak 's|^              ||' "$PRJ/listings/$name.md" && rm -f "$PRJ/listings/$name.md.bak"

              echo "created $name.user.js and listings/$name.md"
              echo "next: add a row to README.md, measure the live page, then 'nix run .#gates'"
            '';
          };

          sync-deps = mk {
            name = "sync-deps";
            description = "Replace node_modules/ with the flake-pinned tree";
            text = ''
              # Replaces a real node_modules/ (whatever npm last resolved) with the
              # tree this flake pins from package-lock.json. Destructive by request
              # only — the other commands never do this on their own.
              target="$PRJ/node_modules"
              [ -e "$target" ] && [ ! -L "$target" ] && rm -rf "$target"
              ln -sfn "$NODE_MODULES" "$target"
              echo "node_modules → $NODE_MODULES"
            '';
          };

          # ── Headless browser harness ────────────────────────────────────────────
          # Deliberately thin: Playwright and its Chrome for Testing are resolved by
          # scripts/harness/run.sh on first use, so `nix flake check` (which builds
          # every command here) does not pull a browser into CI's closure.
          harness = mk {
            name = "harness";
            description = "Headless Chrome for Testing probe with the script injected at document-start";
            deps = [
              nodejs
              pkgs.git
            ];
            text = ''
              cd "$PRJ"
              exec scripts/harness/run.sh "$@"
            '';
          };

          # The list RENDERS each command's meta.description, so a description has
          # one home: its `mk` call. The list itself holds only what lives nowhere
          # else, the grouping and the argument synopsis. A row names the
          # derivation, so a renamed command fails evaluation, and the
          # `toolkit-complete` check fails when a command is missing from the list.
          toolkit =
            let
              description = "List every command";
              row = c: args: {
                inherit (c) name;
                inherit args;
                inherit (c.meta) description;
              };
              groups = [
                {
                  title = "GATES (what the branch ruleset requires)";
                  rows = [
                    (row gates "")
                    (row lint "[paths]")
                    (row lint-fix "")
                    (row meta "[files]")
                    (row parse "")
                    (row versions "[ref]")
                  ];
                }
                {
                  title = "RELEASE";
                  rows = [
                    (row bump "<script> [major|minor|patch|X.Y.Z]")
                    (row listing "[script]")
                    (row preflight "[ref]")
                    (row new-script "<name> [match]")
                  ];
                }
                {
                  title = "VERIFY";
                  rows = [ (row harness "<probe> [stock|script|both] [url]") ];
                }
                {
                  title = "MAINTENANCE";
                  rows = [
                    (row sync-deps "")
                    # Itself: a self-reference through `rec` would recurse.
                    {
                      name = "toolkit";
                      args = "";
                      inherit description;
                    }
                  ];
                }
              ];
              usage =
                r:
                lib.concatStringsSep " " (
                  lib.filter (x: x != "") [
                    r.name
                    r.args
                  ]
                );
              pad = w: s: s + lib.concatStrings (lib.genList (_: " ") (w - lib.stringLength s));
              renderGroup =
                g:
                let
                  w = 3 + lib.foldl' lib.max 0 (map (r: lib.stringLength (usage r)) g.rows);
                in
                "  ${g.title}\n" + lib.concatMapStrings (r: "    ${pad w (usage r)}${r.description}\n") g.rows;
              listFile = pkgs.writeText "toolkit.txt" (
                "userscripts toolkit — nix run .#<command>\n\n"
                + lib.concatMapStringsSep "\n" renderGroup groups
                + "\n  nix develop          shell with all of the above on PATH\n"
                + "  nix flake check      every gate, hermetically\n"
              );
            in
            mk {
              name = "toolkit";
              inherit description;
              text = ''
                cat ${listFile}
              '';
            }
            // {
              listed = lib.concatMap (g: map (r: r.name) g.rows) groups;
            };
        };
    in
    flake-parts.lib.mkFlake { inherit inputs; } {
      # systems: the kit's list (repo-kit lib/systems.nix). It has no x86_64-darwin, which
      # nixpkgs-unstable throws on at evaluation since the 26.11 cycle (measured 2026-10-02).
      imports = [ repo-kit.flakeModules.default ];

      repoKit = {
        name = "userscripts";
        license = {
          spdx = "MIT";
          year = "2026";
          holder = "Ismail Kattakath";
        };
        # Userscripts are read in a diff and in Greasy Fork's code viewer, neither of
        # which wraps: keep lines short (the hard cap, 500 characters, is CI's gate).
        editorconfig.settings."*.user.js".max_line_length = 100;
        # .claude/settings.json: no AI attribution on commits or PRs (fleet audit A1).
        claude.enable = true;
        # The `repo-shape` flake check (repo-kit v1.0.0, opt-in): CLAUDE.md within budget,
        # the attribution block, LICENSE, the five shared CI jobs, current kattakath/.github pins.
        shape.enable = true;
        # .github/dependabot.yml comes from repo-kit's one generator: the fleet's
        # github-actions entry (weekly, one group, 7-day cooldown) plus npm. Both keep
        # a prefix because this repo's subjects are `<area>: …` (ci:, deps:, docs:).
        dependabot = {
          enable = true;
          githubActions.settings.commit-message.prefix = "ci";
          # devDependencies only — this repo ships no runtime dependency. Grouped
          # monthly so a two-line lint bump does not cost a review each time; the
          # generator adds the 7-day cooldown.
          updates = [
            {
              package-ecosystem = "npm";
              directory = "/";
              schedule.interval = "monthly";
              open-pull-requests-limit = 3;
              groups.lint-tooling.patterns = [
                "eslint"
                "eslint-*"
              ];
              commit-message.prefix = "deps";
            }
          ];
        };
      };

      perSystem =
        { pkgs, ... }:
        let
          cmds = mkCmds pkgs;
          nodejs = pkgs.nodejs_22;
          nodeModules = pkgs.importNpmLock.buildNodeModules {
            inherit nodejs;
            inherit npmRoot;
          };
        in
        {
          packages = cmds;

          apps = lib.mapAttrs (name: drv: {
            type = "app";
            program = "${drv}/bin/${name}";
            meta.description = drv.meta.description;
          }) cmds;

          repoKit = {
            devPackages = [
              nodejs
              pkgs.git
              pkgs.gh
              pkgs.jq
              pkgs.shellcheck
              pkgs.nixfmt
            ]
            ++ lib.attrValues cmds;
            requiredBins = [
              "node"
              "npm"
              "git"
              "gh"
              "jq"
              "shellcheck"
              "nixfmt"
            ];
            shellHook = ''
              # Link the pinned dependency tree next to eslint.config.mjs. ESM
              # import does not honour NODE_PATH, so the plugin the config imports
              # can only be found through a real node_modules here.
              if [ -L node_modules ] || [ ! -e node_modules ]; then
                ln -sfn "${nodeModules}/node_modules" node_modules
              else
                echo "note: node_modules is a real directory; 'sync-deps' pins it to the flake." >&2
              fi
              echo "userscripts — node $(node --version), eslint $("./node_modules/.bin/eslint" --version 2>/dev/null || echo '?')"
              echo "commands: nix run .#toolkit   (or just run them: gates, lint-fix, bump, preflight)"
            '';
          };

          # `nix flake check` = the CI gates, hermetically, PLUS every command built
          # (writeShellApplication runs shellcheck at build time, so a broken command
          # fails the flake check rather than the operator's afternoon), PLUS the kit's
          # treefmt, toolchain-complete and generated-file drift checks.
          checks = cmds // {
            gate-eslint = pkgs.runCommand "gate-eslint" { nativeBuildInputs = [ nodejs ]; } ''
              cp -r ${cleanSrc}/. work
              chmod -R u+w work
              cd work
              ln -sfn ${nodeModules}/node_modules node_modules
              ./node_modules/.bin/eslint .
              touch $out
            '';

            gate-meta = pkgs.runCommand "gate-meta" { nativeBuildInputs = [ nodejs ]; } ''
              cp -r ${cleanSrc}/. work
              chmod -R u+w work
              cd work
              node scripts/meta-lint.mjs
              touch $out
            '';

            gate-parse = pkgs.runCommand "gate-parse" { nativeBuildInputs = [ nodejs ]; } ''
              cd ${cleanSrc}
              n=0
              for f in *.user.js; do
                echo "parsing $f"
                node --check "$f"
                n=$((n + 1))
              done
              [ "$n" -gt 0 ] || { echo "no .user.js files — the source filter is wrong" >&2; exit 1; }
              touch $out
            '';

            gate-nixfmt = pkgs.runCommand "gate-nixfmt" { nativeBuildInputs = [ pkgs.nixfmt ]; } ''
              nixfmt --check ${./flake.nix}
              touch $out
            '';

            # The toolkit list renders descriptions from each command, but its rows
            # are hand-grouped: this fails when a command is added without a row.
            toolkit-complete =
              let
                missing = lib.subtractLists cmds.toolkit.listed (lib.attrNames cmds);
              in
              pkgs.runCommand "toolkit-complete" { } (
                if missing == [ ] then
                  "touch $out"
                else
                  ''
                    echo "toolkit lists no row for: ${lib.concatStringsSep " " missing}" >&2
                    exit 1
                  ''
              );
          };
        };
    };
}
