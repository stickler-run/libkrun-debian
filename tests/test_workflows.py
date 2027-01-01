"""Contract tests for GitHub Actions workflows and release tag resolution."""

from __future__ import annotations

import os
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
WORKFLOWS_DIR = REPO_ROOT / ".github" / "workflows"
SHA_PIN_RE = re.compile(r"uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)@([0-9a-f]{40})\b")
ANY_USES_RE = re.compile(r"uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+@\S+)")


def split_jobs(workflow_text: str) -> dict[str, str]:
    lines = workflow_text.splitlines()
    jobs_start = None
    for idx, line in enumerate(lines):
        if line.strip() == "jobs:":
            jobs_start = idx + 1
            break
    if jobs_start is None:
        raise AssertionError("workflow has no jobs: section")

    jobs: dict[str, list[str]] = {}
    current_job: str | None = None
    for line in lines[jobs_start:]:
        match = re.match(r"^  ([A-Za-z0-9_-]+):\s*$", line)
        if match:
            current_job = match.group(1)
            jobs[current_job] = [line]
        elif current_job is not None:
            jobs[current_job].append(line)
    return {name: "\n".join(body) for name, body in jobs.items()}


def extract_meta_script(release_text: str) -> str:
    jobs = split_jobs(release_text)
    meta = jobs["meta"]
    marker = "run: |\n"
    idx = meta.index(marker) + len(marker)
    block = meta[idx:].splitlines()
    indent = len(block[0]) - len(block[0].lstrip(" "))
    return "\n".join(line[indent:] if len(line) >= indent else "" for line in block)


class WorkflowContractTests(unittest.TestCase):
    def test_all_workflows_pin_actions_and_set_timeouts(self) -> None:
        workflows = sorted(WORKFLOWS_DIR.glob("*.yml"))
        self.assertGreaterEqual(len(workflows), 4)

        for wf_path in workflows:
            text = wf_path.read_text("utf-8")
            for match in ANY_USES_RE.finditer(text):
                ref = match.group(1)
                self.assertRegex(
                    f"uses: {ref}",
                    SHA_PIN_RE,
                    f"{wf_path.name} uses unpinned action {ref!r}",
                )

            jobs = split_jobs(text)
            for job_name, body in jobs.items():
                if re.search(r"^\s+uses:\s+\./\.github/workflows/", body, re.MULTILINE):
                    continue
                timeout_match = re.search(r"^\s+timeout-minutes:\s*(\d+)\s*$", body, re.MULTILINE)
                self.assertIsNotNone(timeout_match, f"{wf_path.name}:{job_name} missing timeout-minutes")
                timeout = int(timeout_match.group(1))
                self.assertTrue(1 <= timeout <= 60, f"{wf_path.name}:{job_name} timeout-minutes={timeout}")
                if "actions/checkout@" in body:
                    self.assertIn(
                        "persist-credentials: false",
                        body,
                        f"{wf_path.name}:{job_name} checkout must set persist-credentials: false",
                    )
                if "actions/upload-artifact@" in body:
                    self.assertIn(
                        "overwrite: true",
                        body,
                        f"{wf_path.name}:{job_name} upload-artifact must set overwrite: true",
                    )

    def test_build_packages_supports_amd64_and_arm64(self) -> None:
        text = (WORKFLOWS_DIR / "build-packages.yml").read_text("utf-8")
        self.assertIn("arch: amd64", text)
        self.assertIn("arch: arm64", text)
        self.assertIn("runner: ubuntu-26.04", text)
        self.assertIn("runner: ubuntu-26.04-arm", text)

    def test_ci_workflows_cancel_superseded_prs(self) -> None:
        for name in ("ci-debian.yml", "ci-ubuntu.yml"):
            text = (WORKFLOWS_DIR / name).read_text("utf-8")
            self.assertIn("concurrency:", text, f"{name} missing concurrency")
            self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", text)

    def test_release_apt_publish_contract(self) -> None:
        text = (WORKFLOWS_DIR / "release.yml").read_text("utf-8")
        jobs = split_jobs(text)
        apt_job = jobs["apt-publish"]
        self.assertIn("environment: apt-publish", apt_job)
        self.assertIn("secrets.APT_REPO_DISPATCH_TOKEN", apt_job)
        self.assertIn("repos/stickler-run/apt-repo/dispatches", apt_job)
        self.assertIn("gh release view", apt_job)
        self.assertNotIn("APT_SIGNING_KEY", text)

    def test_release_meta_tag_resolution(self) -> None:
        script = extract_meta_script((WORKFLOWS_DIR / "release.yml").read_text("utf-8"))
        valid_cases = [
            (
                "push",
                "tag",
                "trixie-crun-1.32-1",
                "",
                "",
                ["suite=trixie", "distro=debian-trixie", "packages=crun", "prerelease=false", "apt_component=main", "is_tag_push=true"],
            ),
            (
                "push",
                "tag",
                "resolute-libkrun-1.19.8-1",
                "",
                "",
                ["suite=resolute", "distro=ubuntu-26.04", "packages=libkrun", "prerelease=false", "apt_component=main", "is_tag_push=true"],
            ),
            (
                "push",
                "tag",
                "trixie-libkrunfw-5.6.5-1",
                "",
                "",
                ["suite=trixie", "distro=debian-trixie", "packages=libkrunfw", "prerelease=false", "apt_component=main", "is_tag_push=true"],
            ),
            (
                "push",
                "tag",
                "trixie-2026.12.31",
                "",
                "",
                ["suite=trixie", "distro=debian-trixie", "packages=all", "prerelease=false", "apt_component=main", "is_tag_push=true"],
            ),
            (
                "push",
                "tag",
                "trixie-crun-1.32-1-rc.1",
                "",
                "",
                ["suite=trixie", "distro=debian-trixie", "packages=crun", "prerelease=true", "apt_component=prerelease", "is_tag_push=true"],
            ),
            (
                "workflow_dispatch",
                "branch",
                "main",
                "ubuntu-26.04",
                "crun",
                ["suite=resolute", "distro=ubuntu-26.04", "packages=crun", "prerelease=false", "apt_component=main", "is_tag_push=false"],
            ),
        ]
        for event_name, ref_type, ref_name, input_distro, input_packages, want_lines in valid_cases:
            with tempfile.NamedTemporaryFile("r+", encoding="utf-8") as out_fh:
                env = os.environ.copy()
                env.update(
                    {
                        "GITHUB_EVENT_NAME": event_name,
                        "GITHUB_REF_TYPE": ref_type,
                        "GITHUB_REF_NAME": ref_name,
                        "INPUT_DISTRO": input_distro,
                        "INPUT_PACKAGES": input_packages,
                        "GITHUB_OUTPUT": out_fh.name,
                    }
                )
                subprocess.run(["bash", "-euo", "pipefail", "-c", script], env=env, check=True)
                output = Path(out_fh.name).read_text("utf-8")
                for line in want_lines:
                    self.assertIn(line + "\n", output, f"missing {line!r} for {ref_name!r}; got:\n{output}")

        for bad_tag in ("invalid-1.0", "trixie-", "trixie-foo;id", "trixie-a/b"):
            with tempfile.NamedTemporaryFile("r+", encoding="utf-8") as out_fh:
                env = os.environ.copy()
                env.update(
                    {
                        "GITHUB_EVENT_NAME": "push",
                        "GITHUB_REF_TYPE": "tag",
                        "GITHUB_REF_NAME": bad_tag,
                        "INPUT_DISTRO": "",
                        "INPUT_PACKAGES": "",
                        "GITHUB_OUTPUT": out_fh.name,
                    }
                )
                res = subprocess.run(
                    ["bash", "-euo", "pipefail", "-c", script],
                    env=env,
                    capture_output=True,
                    text=True,
                )
                self.assertNotEqual(res.returncode, 0, f"expected {bad_tag!r} to fail")


if __name__ == "__main__":
    unittest.main()
