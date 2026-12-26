"""Unit tests of dot-offline: everything that decides, without a host or a network."""

from __future__ import annotations

import hashlib
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest import mock

sys.dont_write_bytecode = True
# Neither settings nor hooks of whoever runs this.
os.environ.update(GIT_CONFIG_GLOBAL="/dev/null", GIT_CONFIG_NOSYSTEM="1")
# A fetch can leave Git tidying up in the background, in a folder that is deleted.
os.environ.update(
    GIT_CONFIG_COUNT="1", GIT_CONFIG_KEY_0="maintenance.auto", GIT_CONFIG_VALUE_0="false"
)
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "dot-offline"))

from dot_offline import (  # noqa: E402
    cli,
    declared,
    git,
    hosts,
    look,
    plan,
    proposal,
    releases,
    remote,
    report,
)

COMMIT = "a" * 40
LOOK = f"""Welcome to this machine!
home\t/home/me\tme\tbox
system\tLinux\tx86_64\t5.1\t2.43.0
space\t5000000
tmp_noexec\tno
kills_on_logout\tfalse
dirs\t/home/me/.local/share\t/home/me/.local/bin
missing_tools\t-
dot\t1.0
active\tnvim
repo\tbase\t{COMMIT}\tmain\torigin/main\tno\thttps://github.com/me/dotfiles\tnone
gate\tok
init\tnone\t-\t-\t-\t-\t-
adopt\t-\t-\t-\t-
transaction\tnone\t-\t-
snapshot\tx
legacy\tok
last\t100\tdegraded\ttools
failure\titem\ttools\tjq\tneeds a package manager
shdeps\t1.0
dep\tme/tool\tgithub:release\tinstalled\t1.2.3
server\ttmux\t10\t99
job\t10\t12\troot\t90000\tmake all
end
"""


def seen(**changes: Any) -> look.Look:
    """Return a healthy host with some values changed."""
    found = look.parse(LOOK)
    for name, value in changes.items():
        setattr(found, name, value)
    return found


class HostList(unittest.TestCase):
    def test_reads_names_and_notes(self) -> None:
        text = "# comment\n\nalpha\n  beta   tell  them first  \nme@gamma\tx\n[::1]\n"
        self.assertEqual(
            hosts.parse(text),
            [
                hosts.Host("alpha"),
                hosts.Host("beta", "tell  them first"),
                hosts.Host("me@gamma", "x"),
                hosts.Host("[::1]"),
            ],
        )

    def test_refuses_what_ssh_or_a_shell_could_misread(self) -> None:
        for name in ("-oProxyCommand=x", "a;b", "a$(b)", "a'b", "", "a b", "a\nb", "a/b"):
            self.assertFalse(hosts.valid(name), name)

    def test_names_the_line_of_a_mistake(self) -> None:
        with self.assertRaisesRegex(hosts.ListError, "list:2: not a host name"):
            hosts.parse("alpha\n-x\n", "list")
        with self.assertRaisesRegex(hosts.ListError, "list:3: alpha is listed twice"):
            hosts.parse("alpha\n\nalpha note\n", "list")

    def test_a_missing_list_is_empty_and_an_unreadable_one_is_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            self.assertEqual(hosts.load(Path(folder) / "none"), [])
            with self.assertRaises(hosts.ListError):
                hosts.load(Path(folder))

    def test_only_an_absolute_config_home_counts(self) -> None:
        for value, expected in (
            ("/c", "/c/dot-offline/hosts"),
            ("c", "/h/.config/dot-offline/hosts"),
        ):
            path = hosts.list_path({"HOME": "/h", "XDG_CONFIG_HOME": value})
            self.assertEqual(path, Path(expected))

    def test_a_note_is_found_under_another_name_of_the_host(self) -> None:
        listed = [hosts.Host("alpha", "careful"), hosts.Host("beta")]
        address = {"alpha": "10.0.0.1:22", "10.0.0.1": "10.0.0.1:22", "beta": "b:22", "c": "c:22"}
        chosen = hosts.select(["10.0.0.1", "c", "beta", "c"], listed, address.__getitem__)
        self.assertEqual(
            chosen, [hosts.Host("10.0.0.1", "careful"), hosts.Host("c"), hosts.Host("beta")]
        )
        self.assertEqual(hosts.select([], listed, address.__getitem__), listed)


class HostAnswer(unittest.TestCase):
    def test_reads_facts_behind_a_greeting(self) -> None:
        found = look.parse(LOOK)
        self.assertEqual((found.user, found.name, found.active), ("me", "box", ["nvim"]))
        self.assertEqual(
            found.deps["me/tool"], look.Dependency("github:release", "installed", "1.2.3")
        )
        self.assertEqual(found.jobs, [look.Job("10", "12", "root", 90000, "make all")])

    def test_refuses_an_answer_that_was_cut_off(self) -> None:
        for text in ("", LOOK[: LOOK.index("server")], LOOK.replace("end\n", "")):
            with self.assertRaises(look.LookError):
                look.parse(text)

    def test_refuses_a_line_with_too_few_fields(self) -> None:
        with self.assertRaises(look.LookError):
            look.parse("repo\tbase\nend\n")

    def test_refuses_another_way_to_name_a_commit(self) -> None:
        # Git would resolve it here, in a repository that the host may not know.
        for name in ("main~2", "HEAD", "a" * 39, "--all"):
            with self.assertRaisesRegex(look.LookError, "cannot read"):
                look.parse(LOOK.replace(COMMIT, name))
            with self.assertRaisesRegex(look.LookError, "cannot read"):
                look.parse(f"checkout\tme/x\t{name}\tmain\torigin/main\turl\nend\n")


class Limits(unittest.TestCase):
    def test_a_healthy_host_can_be_updated(self) -> None:
        self.assertEqual(plan.cannot_run(seen()), [])

    def test_names_what_a_host_lacks(self) -> None:
        cases = {
            "only Linux": {"system": "Darwin"},
            "on riscv64": {"machine": "riscv64"},
            "Bash 4.3": {"bash": "4.3"},
            "Git 2.30.9": {"git": "2.30.9"},
            "no Git": {"git": "-"},
            "flock": {"missing_tools": ["flock"]},
            "not installed": {"dot": "-"},
            "shdeps": {"shdeps": "-"},
            "shdeps list": {"shdeps_silent": True},
        }
        for words, change in cases.items():
            self.assertIn(words, " ".join(plan.cannot_run(seen(**change))), words)

    def test_compares_versions_as_numbers(self) -> None:
        for change in ({"bash": "10.0"}, {"git": "2.100.1"}, {"git": "3.0"}, {"bash": "4.4"}):
            self.assertEqual(plan.cannot_run(seen(**change)), [], change)


class InitRecords(unittest.TestCase):
    GIT_DIR = "/home/me/.dotfiles"

    def judge(self, **changes: Any) -> plan.Records:
        values: dict[str, Any] = {
            "gate": "replaced",
            "init": ["completed", "complete", self.GIT_DIR, "1:2", "1:3", "-"],
            "adopt": ["url", "main", "url", "main"],
        }
        values.update(changes)
        return plan.judge_records(seen(**values))

    def test_an_accepted_client_needs_nothing(self) -> None:
        self.assertEqual(self.judge(gate="ok"), plan.Records())

    def test_a_replaced_client_is_adopted_or_initialized_again(self) -> None:
        self.assertEqual(self.judge(), plan.Records("adopt"))
        init = ["transaction", "converging", self.GIT_DIR, "1:2", "1:3", "-"]
        self.assertEqual(self.judge(init=init), plan.Records("reinit"))
        for leftover in (["record", "converging", self.GIT_DIR], ["empty", "-", "-"]):
            self.assertEqual(self.judge(transaction=leftover), plan.Records("adopt"))

    def test_everything_else_is_left_alone(self) -> None:
        completed, transaction = "completed", "transaction"
        cases: list[dict[str, Any]] = [
            {"gate": "refused"},
            {"gate": "error"},
            {"init": ["none", "-", "-", "-", "-", "-"]},
            {"init": [completed, "complete", "/other", "1:2", "1:3", "-"]},
            {"init": [completed, "complete", self.GIT_DIR, "1:2", "missing", "-"]},
            {"init": [completed, "checkout", self.GIT_DIR, "1:2", "1:3", "-"]},
            {"init": [transaction, "clone", self.GIT_DIR, "1:2", "1:3", "-"]},
            {"legacy": "has 2 origin URLs"},
            {"adopt": ["-", "main", "url", "main"]},
            {"adopt": ["url", "main", "fork", "main"]},
            {"adopt": ["url", "main", "url", "work"]},
            {"transaction": ["other", "-", "-"]},
            {"transaction": ["record", "clone", self.GIT_DIR]},
            {"transaction": ["record", "converging", "/other"]},
        ]
        for change in cases:
            self.assertTrue(self.judge(**change).blocked, change)


class Versions(unittest.TestCase):
    def test_recognizes_a_release_in_the_version_text(self) -> None:
        for details, tag in (
            ("1.2.3", "v1.2.3"),
            ("v0.23.5 [+git]", "v0.23.5"),
            ("tmux 3.8-2+build", "3.8-2+build"),
            ("0.9+x", "0.9"),
            ("0.133.0", "rust-v0.133.0"),
            ("2.1", "my_tool-2.1"),
        ):
            self.assertTrue(plan.shows(details, tag), details)
        for details, tag in (
            ("1.2.30", "1.2.3"),
            ("11.2.3", "1.2.3"),
            ("", "1"),
            ("0.1.0", "2026"),
        ):
            self.assertFalse(plan.shows(details, tag), details)

    def test_uses_the_note_when_the_text_does_not_resemble_the_release(self) -> None:
        self.assertEqual(plan.standing("5", "rel-9", None), "behind")
        self.assertEqual(plan.standing("5", "rel-9", look.Noted("rel-9", "4", "5")), "current")
        self.assertEqual(plan.standing("5", "rel-9", look.Noted("rel-9", "5", "5", 2)), "held")
        self.assertEqual(plan.standing("6", "rel-9", look.Noted("rel-9", "5", "5", 2)), "behind")
        self.assertEqual(plan.standing("5", "rel-9", look.Noted("rel-8", "5", "5", 2)), "behind")

    def test_one_bad_moment_does_not_hold_a_release_back(self) -> None:
        self.assertEqual(plan.standing("5", "rel-9", look.Noted("rel-9", "5", "5", 1)), "behind")

    def test_a_newer_program_is_left_as_it_is(self) -> None:
        own = "20261225-151624-30fb0f7e"
        for details, tag in (
            ("1.10.0", "v1.9.9"),
            ("1.10.0", "tool-v1.9.9"),
            ("tool 2.0 (lib 0.1)", "1.99"),
            ("20261226-000000-abc", own),
        ):
            self.assertEqual(plan.standing(details, tag, None), "current", details)
        for details, tag in (
            ("1.9.9", "v1.10.0"),
            ("tool 1.0 (lib 9.9)", "1.1"),
            ("1.2", "1.2.1"),
            ("20261224-000000-abc", own),
            ("3.8", "v3.8a-1"),
            ("", "1.0"),
        ):
            self.assertEqual(plan.standing(details, tag, None), "behind", details)
        self.assertFalse(plan.newer("1.2.0", "1.2"))

    def test_a_named_version_counts_its_tries_by_the_tag(self) -> None:
        noted = look.Noted("v3-1", "3-0+me", "3-0+me", 2)
        self.assertEqual(plan.standing("3-0+me", "v3-1", noted, "3-1+me"), "held")
        self.assertEqual(plan.standing("3-1+me", "v3-1", noted, "3-1+me"), "current")

    def test_only_the_version_that_the_dotfiles_name_will_do(self) -> None:
        for details, expected in (
            ("v0.13.0", "current"),
            ("v0.12.6", "behind"),
            ("v0.13.1", "behind"),
            ("v0.13.0-dev", "behind"),
            ("", "behind"),
        ):
            found = plan.standing(details, "v0.13.0", None, "v0.13.0")
            self.assertEqual(found, expected, details)
        noted = look.Noted("v0.13.0", "v0.13.1", "v0.13.1", 2)
        self.assertEqual(plan.standing("v0.13.1", "v0.13.0", noted, "v0.13.0"), "held")


class Failures(unittest.TestCase):
    def test_a_missing_package_waits_but_nothing_else_does(self) -> None:
        failures = [
            look.Failure("tools", "jq", "no package manager"),
            look.Failure("tools", "me/tool", "checksum"),
            look.Failure("configs", "ssh", "bad"),
            look.Failure("repos", "base", ""),
        ]
        waiting, real = plan.expected_failures(
            seen(failures=failures, deps=self.rows("jq", "me/tool")), {"me/tool"}
        )
        self.assertEqual(waiting, ["jq: no package manager"])
        self.assertEqual(real, ["tools: me/tool: checksum", "configs: ssh: bad", "repos: base"])

    @staticmethod
    def rows(*names: str) -> dict[str, look.Dependency]:
        return {name: look.Dependency("pkg", "missing", "") for name in names}

    def test_shdeps_itself_and_a_cleanup_are_no_missing_programs(self) -> None:
        failures = [
            look.Failure("tools", "shdeps", "exit 1"),
            look.Failure("prune", "jq", "busy"),
        ]
        waiting, real = plan.expected_failures(seen(failures=failures, deps=self.rows("jq")), set())
        self.assertEqual((waiting, len(real)), ([], 2))

    def test_failures_that_dot_only_counts(self) -> None:
        failures = [look.Failure("tools", "p1", "x")]
        deps = self.rows("p1", "p2", "p3")
        for more, expected in (
            ({"tools": 2}, (["p1: x", "p2: is missing", "p3: is missing"], [])),
            ({"tools": 3}, (["p1: x"], ["tools: 3 more, which dot does not name"])),
            ({"configs": 1}, (["p1: x"], ["configs: 1 more, which dot does not name"])),
        ):
            found = seen(failures=failures, deps=deps, more_failures=more)
            self.assertEqual(plan.expected_failures(found, set()), expected)


class Needs(unittest.TestCase):
    def needs(self, config: str, rows: dict[str, look.Dependency], **more: Any) -> plan.Needs:
        found = declared.Declared(**more)
        found._add_config(config)
        return plan.needs(seen(deps=rows), found, "box")

    def test_follows_what_the_host_has(self) -> None:
        config = "a/rel github\na/repo github\na/pin github:release\na/tree github:repo\njq pkg\n"
        row = look.Dependency
        found = self.needs(
            config,
            {
                "a/rel": row("github:release", "installed", "1"),
                "a/repo": row("github:repo", "installed", "commit x"),
                "a/pin": row("github:release", "installed", "2"),
                "a/tree": row("github:repo", "installed", "commit y"),
                "jq": row("pkg", "installed", "1.6"),
            },
        )
        self.assertEqual([want.name for want in found.releases], ["a/pin", "a/rel"])
        self.assertEqual(found.checkouts, ["a/repo", "a/tree"])

    def test_adds_what_is_missing_or_new_if_the_host_may_have_it(self) -> None:
        config = (
            "a/missing github\na/skipped github\na/new github x - os:!macos,os:!android\n"
            "a/mac github x - os:macos\na/other github x - hosts=pie\na/mine github x - hosts=box\n"
        )
        rows = {
            "a/missing": look.Dependency("github:repo", "missing", ""),
            "a/skipped": look.Dependency("github", "skipped", "(host)"),
        }
        found = self.needs(config, rows)
        self.assertEqual([want.name for want in found.releases], ["a/mine", "a/missing", "a/new"])
        self.assertTrue(all(want.either and want.missing for want in found.releases))

    def test_takes_the_line_that_the_host_uses(self) -> None:
        config = "eza pkg eza - mgr:!dnf\neza custom eza - mgr:dnf\n"
        for method, sent in (("pkg", []), ("custom", ["eza"])):
            rows = {"eza": look.Dependency(method, "missing", "")}
            found = self.needs(config, rows, hook_repos={"eza": "eza-community/eza"})
            self.assertEqual([want.name for want in found.releases], sent, method)

    def test_finds_releases_that_hooks_install(self) -> None:
        found = self.needs("eza custom\n", {}, hook_repos={"eza": "eza-community/eza"})
        self.assertEqual([want.repo for want in found.releases], ["eza-community/eza"])

    def test_leaves_an_installed_program_with_its_own_hook_alone(self) -> None:
        repos = {"neovim/neovim": "neovim/neovim"}
        for status, sent in (("installed", []), ("missing", ["neovim/neovim"]), ("skipped", [])):
            rows = {"neovim/neovim": look.Dependency("custom", status, "v0.12.6")}
            found = self.needs("neovim/neovim custom nvim\n", rows, hook_repos=repos)
            self.assertEqual([want.name for want in found.releases], sent, status)

    def test_a_named_version_goes_before_what_the_hook_would_get(self) -> None:
        # The host may still know the program by another method.
        config = "neovim/neovim custom nvim - os:macos\nneovim/neovim custom nvim - os:!macos\n"
        pin = declared.Pinned("neovim/neovim", "neovim/neovim", "v2", "nvim.tar.gz", "c" * 64, "v2")
        for method, status in (
            ("custom", "installed"),
            ("github:release", "installed"),
            ("custom", "missing"),
        ):
            found = self.needs(
                config,
                {"neovim/neovim": look.Dependency(method, status, "v1")},
                hook_repos={"neovim/neovim": "neovim/neovim"},
                pinned={"neovim/neovim": pin},
            )
            self.assertEqual((found.pinned, found.releases), (["neovim/neovim"], []), method)

    def test_a_program_that_changes_to_its_own_hook_is_sent(self) -> None:
        rows = {"neovim/neovim": look.Dependency("github:release", "installed", "v0.12.6")}
        repos = {"neovim/neovim": "neovim/neovim"}
        found = self.needs("neovim/neovim custom nvim\n", rows, hook_repos=repos)
        self.assertEqual([want.installed for want in found.releases], ["v0.12.6"])


class Locks(unittest.TestCase):
    SUM = "c" * 64

    def test_reads_both_build_locks(self) -> None:
        text = f"v1+x o/builds v1-2\nlinux-x86_64 {self.SUM}\nlinux-aarch64 {self.SUM}\n"
        pinned = declared.herdr_lock(text, "aarch64")
        self.assertEqual(
            pinned,
            declared.Pinned("herdr", "o/builds", "v1-2", "herdr-linux-aarch64", self.SUM, "v1-2"),
        )
        text = (
            "TMUX_BUILD_VERSION=3.8\nTMUX_BUILD_RELEASE=v${TMUX_BUILD_VERSION}-1\n"
            f"TMUX_BUILD_LINUX_ARM64={self.SUM}\n"
        )
        pinned = declared.tmux_lock(text, "aarch64")
        self.assertEqual(
            pinned,
            declared.Pinned(
                "tmux",
                "cgraf78/tmux-builds",
                "v3.8-1",
                "tmux-3.8-linux-arm64.tar.gz",
                self.SUM,
                "3.8",
            ),
        )

    def test_reads_the_lock_of_neovim(self) -> None:
        text = (
            f"v0.13.0 neovim/neovim v0.13.0\n\nlinux-x86_64 {self.SUM}\n"
            f"linux-arm64 {'d' * 64}\nmacos-arm64 {'e' * 64}\n"
        )
        for machine, label, checksum in (
            ("x86_64", "linux-x86_64", self.SUM),
            ("aarch64", "linux-arm64", "d" * 64),
        ):
            self.assertEqual(
                declared.neovim_lock(text, machine),
                declared.Pinned(
                    "neovim/neovim",
                    "neovim/neovim",
                    "v0.13.0",
                    f"nvim-{label}.tar.gz",
                    checksum,
                    "v0.13.0",
                ),
            )

    def test_a_lock_without_this_system_pins_nothing(self) -> None:
        self.assertIsNone(declared.herdr_lock("v1 o/builds v1\n", "x86_64"))
        self.assertIsNone(declared.neovim_lock("v1 o/builds v1\n", "x86_64"))
        self.assertIsNone(
            declared.tmux_lock("TMUX_BUILD_VERSION=1\nTMUX_BUILD_RELEASE=2\n", "x86_64")
        )
        self.assertIsNone(declared.tmux_lock("", "riscv64"))

    def test_an_unreadable_lock_is_an_error(self) -> None:
        # Otherwise the program would be left out without a word.
        broken = "TMUX_BUILD_VERSION=1\nTMUX_BUILD_RELEASE=2\nTMUX_BUILD_LINUX_X86_64=zz\n"
        for read, text in (
            (declared.herdr_lock, ""),
            (declared.herdr_lock, "v1 o/builds v1\nlinux-x86_64 zz\n"),
            (declared.neovim_lock, "v1 o/builds\n"),
            (declared.neovim_lock, "v1 o/builds v1\nlinux-x86_64 zz\n"),
            (declared.neovim_lock, "v1 o/builds v1\nlinux-x86_64\n"),
            (declared.neovim_lock, f"v1 o/builds v1\nlinux-x86_64 {'c' * 32} {'c' * 32}\n"),
            (declared.neovim_lock, "v1 o/builds v1\n" + f"linux-x86_64 {self.SUM}\n" * 2),
            (declared.tmux_lock, ""),
            (declared.tmux_lock, broken),
        ):
            with self.assertRaisesRegex(declared.CommandError, "not readable"):
                read(text, "x86_64")


def listing(
    *names: str, repo: str = "o/r", tag: str = "v1", content: bytes = b"x"
) -> dict[str, Any]:
    """Return GitHub's description of a release whose files all have one content."""
    digest = hashlib.sha256(content).hexdigest()
    base = f"https://api.github.com/repos/{repo}/releases/assets"
    return {
        "tag_name": tag,
        "draft": False,
        "prerelease": False,
        "assets": [
            {"name": name, "url": f"{base}/{n}", "size": len(content), "digest": f"sha256:{digest}"}
            for n, name in enumerate(names)
        ],
    }


class Assets(unittest.TestCase):
    def chosen(self, *names: str, machine: str = "x86_64") -> list[str]:
        release = releases._release("o/r", listing(*names))
        return [asset.name for asset in releases.for_machine(release.assets, machine)]

    def test_takes_all_that_can_run_and_nothing_else(self) -> None:
        good = (
            "t_1_Linux_x86_64.tar.gz",
            "t-x86_64-unknown-linux-musl.tar.gz",
            "t-linux-amd64",
            "t-linux64.zip",
            "t-manylinux2014_x86_64.tar.xz",
        )
        bad = (
            "t-x86_64-apple-darwin.tar.gz",
            "t-x86_64-linux-android.tar.gz",
            "t-aarch64-unknown-linux-gnu.tar.gz",
            "t-linux-amd64.deb",
            "t-linux-amd64.sbom",
            "t-linux-amd64.tar.gz.sha256",
            "t-linux-amd64.sha256sums",
            "t-x86_64-pc-windows-msvc.zip",
            "sha256.sum",
            "checksums.txt",
            "source.tar.gz",
        )
        self.assertEqual(self.chosen(*good, *bad), list(good))
        self.assertEqual(
            self.chosen(*bad, machine="aarch64"), ["t-aarch64-unknown-linux-gnu.tar.gz"]
        )

    def test_adds_the_checksum_files_of_the_chosen_ones(self) -> None:
        names = (
            "a-linux-x64",
            "a-linux-x64.sha256",
            "b-darwin-x64.sha256",
            "a_checksums.txt",
            "SHA256SUMS",
        )
        release = releases._release("o/r", listing(*names))
        chosen = releases.for_machine(release.assets, "x86_64")
        found = [asset.name for asset in releases.checksums_for(release.assets, chosen)]
        self.assertEqual(found, ["a-linux-x64.sha256", "a_checksums.txt", "SHA256SUMS"])

    def test_refuses_names_that_leave_the_folder(self) -> None:
        for raw in (
            listing("../x"),
            listing("a/b"),
            listing(".hidden"),
            listing("x", tag="../v1"),
            {},
        ):
            with self.assertRaises(releases.Unusable):
                releases._release("o/r", raw)


class Downloads(unittest.TestCase):
    """The checks between GitHub and the cache, with a stand-in for `gh`."""

    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.github = releases.GitHub(self.root / "files")
        self.answers: dict[str, bytes] = {}
        self.calls: list[list[str]] = []
        self.verified = True
        patches = (
            mock.patch.object(releases, "capture", self.capture),
            mock.patch.object(releases, "text", self.text),
        )
        for patch in patches:
            patch.start()
            self.addCleanup(patch.stop)

    def capture(self, argv: list[str], *_: object) -> bytes:
        self.calls.append(argv)
        for word, answer in self.answers.items():
            if word in argv[-1]:
                return answer
        raise releases.CommandError("HTTP 404")

    def text(self, argv: list[str], *_: object) -> str:
        self.calls.append(argv)
        if not self.verified:
            raise releases.CommandError("no attestation")
        return ""

    def fetch(self, repo: str = "o/r", sent: bytes = b"x", expected: str = "") -> Path:
        release = releases._release(repo, listing("t-linux-x64", repo=repo))
        self.answers = {"assets/0": sent}
        return self.github.fetch(release, release.assets[0], expected)

    def test_a_file_is_downloaded_once(self) -> None:
        self.assertEqual(self.fetch().read_bytes(), b"x")
        self.fetch()
        self.assertEqual(len(self.calls), 1)

    def test_a_damaged_copy_in_the_cache_is_replaced(self) -> None:
        path = self.fetch()
        path.write_bytes(b"y")
        self.assertEqual(self.fetch().read_bytes(), b"x")

    def test_a_wrong_download_is_refused_and_not_kept(self) -> None:
        with self.assertRaisesRegex(releases.Unusable, "does not match"):
            self.fetch(sent=b"evil")
        self.assertEqual([p for p in self.root.rglob("*") if p.is_file()], [])

    def test_a_file_without_a_checksum_of_github_is_refused(self) -> None:
        raw = listing("t-linux-x64")
        for value in (None, "", "md5:1", "sha256:xyz"):
            raw["assets"][0]["digest"] = value
            release = releases._release("o/r", raw)
            with self.assertRaisesRegex(releases.Unusable, "no checksum"):
                self.github.fetch(release, release.assets[0])
        self.assertEqual(self.calls, [])

    def test_an_own_release_needs_a_statement_of_its_build(self) -> None:
        self.verified = False
        with self.assertRaisesRegex(releases.Unusable, "no valid build statement"):
            self.fetch(repo="cgraf78/tool")
        # The file is in the cache now, but it still does not pass.
        with self.assertRaisesRegex(releases.Unusable, "no valid build statement"):
            self.fetch(repo="cgraf78/tool")
        self.verified = True
        self.fetch(repo="cgraf78/tool")
        verify = [call for call in self.calls if "verify" in call]
        self.assertEqual(
            verify[-1][-4:], ["--repo", "cgraf78/tool", "--signer-repo", "cgraf78/actions"]
        )

    def test_no_file_of_a_release_can_stand_for_a_statement(self) -> None:
        self.verified = False
        release = releases._release(
            "cgraf78/tool", listing("t-linux-x64", "t-linux-x64.verified", repo="cgraf78/tool")
        )
        self.answers = {"assets/": b"x"}
        for asset in reversed(release.assets):
            with self.assertRaisesRegex(releases.Unusable, "no valid build statement"):
                self.github.fetch(release, asset)

    def test_a_file_that_changed_in_the_cache_is_not_sent(self) -> None:
        release = releases._release("o/r", listing("t-linux-x64"))
        self.answers = {"assets/": b"x"}
        files = releases.collect(self.github, release, "x86_64")
        files.paths[0].write_bytes(b"evil")
        with self.assertRaisesRegex(releases.Unusable, "changed in the cache"):
            releases.lay_out([files], self.root / "out")

    def test_a_pinned_checksum_must_hold(self) -> None:
        with self.assertRaisesRegex(releases.Unusable, "not the pinned file"):
            self.fetch(expected="0" * 64)
        self.verified = False
        self.fetch(repo="cgraf78/tool", expected=hashlib.sha256(b"x").hexdigest())

    def test_the_newest_finished_release_counts(self) -> None:
        draft, early = listing(tag="v4"), listing(tag="v3")
        draft["draft"], early["prerelease"] = True, True
        rows = [draft, early, listing(tag="v2"), listing(tag="v1")]
        self.answers = {"repos/o/r/releases": json.dumps(rows).encode()}
        self.assertEqual(self.github.latest("o/r").tag, "v2")
        self.answers = {"repos/o/r/releases": b"[]"}
        with self.assertRaisesRegex(releases.Unusable, "no release"):
            self.github.latest("o/r")
        self.answers = {"repos/o/r/releases": b"<html>"}
        with self.assertRaisesRegex(releases.Unusable, "not readable"):
            self.github.latest("o/r")

    def test_the_folder_lists_every_file(self) -> None:
        release = releases._release("o/r", listing("t-linux-x64", "SHA256SUMS"))
        self.answers = {"assets/": b"x"}
        files = releases.collect(self.github, release, "x86_64")
        releases.lay_out([files], self.root / "out")
        sums = (self.root / "out/SHA256SUMS").read_text().splitlines()
        named = [line.split("  ", 1)[1] for line in sums]
        there = [
            p.relative_to(self.root / "out").as_posix()
            for p in (self.root / "out").rglob("*")
            if p.is_file()
        ]
        self.assertEqual(sorted(named + ["SHA256SUMS"]), sorted(there))
        for line in sums:
            checksum, name = line.split("  ", 1)
            self.assertEqual(releases.digest(self.root / "out" / name), checksum)

    def test_reads_a_file_from_an_archive(self) -> None:
        path = self.root / "t.tar.gz"
        with tarfile.open(path, "w:gz") as archive:
            entry = tarfile.TarInfo("./support/lock")
            entry.size = 3
            archive.addfile(entry, io.BytesIO(b"abc"))
        files = releases.Files(releases._release("o/r", listing()), (path,))
        self.assertEqual(releases.member(files, "support/lock"), b"abc")
        self.assertIsNone(releases.member(files, "lock"))


class Checkouts(unittest.TestCase):
    """Which repositories a host can get."""

    def survey(self, latest: Exception | None = None) -> proposal.Survey:
        github, mirrors = mock.Mock(), mock.Mock()
        github.latest.side_effect = latest
        mirrors.remote.return_value = git.Remote("main", COMMIT)
        mirrors.get.return_value = Path("/mirror")
        return proposal.Survey({}, github, mirrors)

    def programs(self, survey: proposal.Survey, config: str, found: look.Look) -> proposal.Proposal:
        asked, result = declared.Declared(), proposal.Proposal()
        asked._add_config(config)
        survey._programs(found, asked, result)
        return result

    def test_a_host_cannot_ask_for_a_repository_that_is_not_declared(self) -> None:
        url = "https://github.com/me/private"
        found = seen(
            deps={"me/private": look.Dependency("github:repo", "installed", "x")},
            checkouts={"me/private": look.Checkout("b" * 40, "main", "origin/main", url)},
        )
        survey = self.survey()
        result = self.programs(survey, "", found)
        self.assertEqual([step.mirror for step in result.checkouts], [None])
        survey.mirrors.remote.assert_not_called()  # type: ignore[attr-defined]

    def test_a_program_without_any_release_comes_as_a_checkout(self) -> None:
        found = seen(deps={"o/r": look.Dependency("github", "missing", "")})
        result = self.programs(self.survey(releases.NoRelease("none")), "o/r github\n", found)
        self.assertEqual([step.name for step in result.checkouts], ["o/r"])
        self.assertEqual(result.left_out, [])
        # No answer is not the same as no release.
        result = self.programs(self.survey(releases.Unusable("no answer")), "o/r github\n", found)
        self.assertEqual(result.left_out, ["o/r: is missing; no answer"])


class NamedVersions(unittest.TestCase):
    """What becomes of programs whose version the dotfiles name."""

    PIN = declared.Pinned("tmux", "me/builds", "v3-1", "tmux.tar.gz", "c" * 64, "3-1+me")

    def programs(self, status: str, details: str, *noted: Any) -> proposal.Proposal:
        asked = declared.Declared(pinned={"tmux": self.PIN})
        asked._add_config("tmux custom\n")
        found = seen(
            deps={"tmux": look.Dependency("custom", status, details)},
            noted={"tmux": look.Noted(*noted)} if noted else {},
            servers=[],
        )
        result = proposal.Proposal()
        with mock.patch.object(proposal, "collect_pinned"):
            proposal.Survey({}, mock.Mock(), mock.Mock())._programs(found, asked, result)
        return result

    def test_one_that_never_takes_is_not_sent_for_ever(self) -> None:
        result = self.programs("installed", "3-0+me", "v3-1", "3-0+me", "3-0+me", 2)
        self.assertEqual(result.releases, [])
        self.assertEqual(result.left_out, ["tmux: 3-1+me did not install there before"])

    def test_a_missing_one_is_sent_although_its_state_changed(self) -> None:
        for status, sent in (("missing", ["tmux"]), ("installed", [])):
            result = self.programs(status, "", "v3-1", "3-0+me", "-", 0)
            self.assertEqual([step.name for step in result.releases], sent, status)

    def propose(self, *waits: tuple[str, str, bool], sent: str = "") -> proposal.Proposal:
        rows = {
            "me/on": look.Dependency("custom", "missing", ""),
            "me/off": look.Dependency("custom", "skipped", ""),
        }

        def programs(_look: Any, _declared: Any, result: proposal.Proposal) -> None:
            if sent:
                result.releases.append(proposal.ReleaseStep(sent, "", mock.Mock()))

        survey = proposal.Survey({}, mock.Mock(), mock.Mock())
        nothing = mock.Mock()
        with (
            mock.patch.multiple(
                survey, _repos=nothing, _hooks=nothing, _own_tools=nothing, _programs=programs
            ),
            mock.patch.object(plan, "cannot_run", return_value=[]),
            mock.patch.object(plan, "judge_records", return_value=plan.Records()),
        ):
            found = seen(deps=rows, failures=[], next_versions=list(waits))
            return survey.propose(found)

    def test_an_installed_version_takes_over_when_the_old_one_has_ended(self) -> None:
        result = self.propose(("me/on", "v2", False))
        self.assertEqual((result.next_versions, result.left_out), ([("me/on", "v2")], []))
        self.assertTrue(result.pending)

    def test_it_waits_while_the_old_one_runs(self) -> None:
        result = self.propose(("me/on", "v2", True))
        self.assertEqual((result.next_versions, len(result.left_out)), ([], 1))
        self.assertFalse(result.pending)

    def test_it_does_not_matter_when_another_one_is_sent(self) -> None:
        for runs in (True, False):
            result = self.propose(("me/on", "v2", runs), sent="me/on")
            self.assertEqual((result.next_versions, result.left_out), ([], []))

    def test_what_the_host_no_longer_installs_is_no_reason_for_an_update(self) -> None:
        for name in ("me/off", "me/gone"):
            result = self.propose((name, "v2", False), (name, "v2", True))
            self.assertFalse(result.pending or result.left_out, name)

    def judge(
        self, status: str, details: str, after: proposal.Proposal, **planned: Any
    ) -> cli.Result:
        step = proposal.ReleaseStep("tmux", "3-0+me", mock.Mock(), "3-1+me")
        step.files.release.tag = "v3-1"
        found = seen(
            deps={"tmux": look.Dependency("custom", status, details)},
            noted={"tmux": look.Noted("v3-1", "3-0+me", details or "-", 0)},
            failures=[],
            result=[("run", "r"), ("status", "ok")],
        )
        update = cli.Update(hosts.Host("box"), mock.Mock(), mock.Mock())
        update.survey.propose.return_value = after  # type: ignore[attr-defined]
        with (
            mock.patch.object(look, "parse", return_value=found),
            mock.patch.object(cli, "listing"),
        ):
            return update._judge(mock.Mock(), proposal.Proposal(releases=[step], **planned), "r")

    def test_the_result_names_what_did_not_take(self) -> None:
        for status, details, outcome in (
            ("installed", "3-1+me", cli.Outcome.UPDATED),
            ("missing", "", cli.Outcome.FAILED),
            # The new configuration can leave a program out on this host.
            ("skipped", "(platform)", cli.Outcome.UPDATED),
        ):
            result = self.judge(status, details, proposal.Proposal())
            self.assertEqual(result.outcome, outcome, status)

    def test_an_editor_that_ends_during_the_checks_is_no_failure(self) -> None:
        after = proposal.Proposal(next_versions=[("me/on", "v2")], left_out=["me/on: stays"])
        result = self.judge("installed", "3-1+me", after)
        self.assertEqual((result.outcome, result.text), (cli.Outcome.UPDATED, "waiting: me/on"))

    def test_a_version_that_should_have_taken_over_and_did_not_is_a_failure(self) -> None:
        waits = [("me/on", "v2")]
        after = proposal.Proposal(next_versions=list(waits))
        result = self.judge("installed", "3-1+me", after, next_versions=waits)
        self.assertEqual(result.outcome, cli.Outcome.FAILED)
        self.assertIn("still to do: me/on: v2", result.text)


class Bundles(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.source = self.root / "source"
        self.git(self.root, "init", "-q", "-b", "trunk", "source")
        self.commits = [self.commit(str(n)) for n in range(3)]

    def git(self, where: Path, *arguments: str) -> str:
        identity = ["-c", "user.name=t", "-c", "user.email=t@example.invalid"]
        done = subprocess.run(
            ["git", "-C", str(where), *identity, *arguments],
            check=True,
            capture_output=True,
            text=True,
        )
        return done.stdout.strip()

    def commit(self, text: str) -> str:
        (self.source / "file").write_text(text)
        self.git(self.source, "add", "file")
        self.git(self.source, "commit", "-qm", text)
        return self.git(self.source, "rev-parse", "HEAD")

    def test_brings_a_shallow_copy_up_to_date_under_the_plain_branch_name(self) -> None:
        self.git(self.root, "clone", "-q", "--depth", "1", f"file://{self.source}", "copy")
        newest = self.commit("new")
        target = self.root / "b"
        git.bundle(self.source, "trunk", newest, self.commits[-1], target)
        self.git(self.root / "copy", "bundle", "verify", str(target))
        self.git(self.root / "copy", "fetch", "-q", str(target), "trunk")
        self.assertEqual(self.git(self.root / "copy", "rev-parse", "FETCH_HEAD"), newest)

    def test_a_whole_bundle_can_be_cloned_and_leaves_the_source_alone(self) -> None:
        self.git(self.source, "checkout", "-q", "--detach", self.commits[0])
        before = self.git(self.source, "for-each-ref")
        git.bundle(self.source, "trunk", self.commits[1], "", self.root / "b")
        self.git(self.root, "clone", "-q", "b", "copy")
        self.assertEqual(self.git(self.root / "copy", "rev-parse", "HEAD"), self.commits[1])
        self.assertEqual(self.git(self.source, "for-each-ref"), before)

    def test_works_from_a_linked_worktree(self) -> None:
        self.git(self.source, "worktree", "add", "-q", "--detach", str(self.root / "linked"))
        git.bundle(self.root / "linked", "trunk", self.commits[2], self.commits[0], self.root / "b")
        self.assertTrue((self.root / "b").stat().st_size)

    def test_knows_history(self) -> None:
        old, _, new = self.commits
        self.assertTrue(git.contains(self.source, old, new))
        self.assertFalse(git.contains(self.source, new, old))
        self.assertFalse(git.has(self.source, "0" * 40))

    def test_all_spellings_of_an_address_are_one(self) -> None:
        for url in (
            "https://github.com/o/r.git",
            "https://github.com/o/r/",
            "git@github.com:o/r",
            "ssh://git@github.com/o/r.git",
        ):
            self.assertTrue(git.same_origin(url, "https://github.com/o/r"), url)
        for url in (
            "https://github.com/o/r2",
            "https://example.invalid/o/r",
            "https://github.com/o",
        ):
            self.assertFalse(git.same_origin(url, "https://github.com/o/r"), url)


class Texts(unittest.TestCase):
    def test_a_host_cannot_steer_the_terminal(self) -> None:
        self.assertEqual(report.printable("a\x1b[2Jb\r\x07\tc\n"), "a?[2Jb??\tc\n")

    def test_shows_durations_in_their_largest_unit(self) -> None:
        texts = [report.ago(seconds) for seconds in (5, 60, 7200, 86400 * 18)]
        self.assertEqual(texts, ["less than a minute", "1 minute", "2 hours", "18 days"])

    def test_names_whose_job_it_is(self) -> None:
        self.assertEqual(
            report.jobs(seen()), ["tmux server 10:", "  make all (for 1 day as root, process 12)"]
        )

    def test_hook_names_follow_dot(self) -> None:
        for path, name in (("d/20-ssh.sh", "ssh"), ("zz_x.serial.sh", "zz_x"), ("cron.sh", "cron")):
            self.assertEqual(proposal.hook_identity(path), name)


class CommandLine(unittest.TestCase):
    def test_reads_options_and_hosts(self) -> None:
        with mock.patch("sys.stdin", io.StringIO()):
            parsed = cli.parse(["-n", "a", "--adopt", "b"], Path("/list"))
        self.assertEqual(parsed, (cli.Options(True, True, False, False), ["a", "b"]))

    def test_refuses_wrong_usage(self) -> None:
        for arguments in (["--what"], ["--", "-oProxyCommand=x"], ["a;b"]):
            with mock.patch("sys.stderr", io.StringIO()), mock.patch("sys.stdin", io.StringIO()):
                self.assertEqual(cli.parse(arguments, Path("/list")), 2, arguments)

    def test_no_mistake_costs_the_next_host_its_turn(self) -> None:
        options = cli.Options(False, False, False, False)
        for error in (ValueError("x"), subprocess.TimeoutExpired("ssh", 1)):
            with (
                mock.patch.object(cli.Update, "_run", side_effect=error),
                mock.patch.object(cli.Connection, "open"),
            ):
                result = cli.Update(hosts.Host("a"), options, mock.Mock()).run()
            self.assertEqual(result.outcome, cli.Outcome.FAILED)

    def test_a_login_that_takes_too_long_is_a_failed_host(self) -> None:
        late = subprocess.TimeoutExpired("ssh", 300)
        with (
            remote.Connection("a", False) as connection,
            mock.patch.object(remote.subprocess, "run", side_effect=late),
            self.assertRaisesRegex(remote.Unreachable, "within 5 minutes"),
        ):
            connection.open()

    def test_a_host_script_is_read_whole_before_it_runs(self) -> None:
        text = remote.script("look.sh")
        self.assertTrue(text.startswith("main() (\n") and text.endswith(')\nmain "$@"\n'))


if __name__ == "__main__":
    unittest.main()
