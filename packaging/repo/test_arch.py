#!/usr/bin/env python3
"""Exercise routing/migration and release provenance without touching system config or keys."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def executable(path, content):
    path.write_text('#!/bin/bash\nset -eu\n' + content)
    path.chmod(0o755)


class InstallerTests(unittest.TestCase):
    def run_installer(self, arch, old_installed=False, skill_refused=False, omarchy=True):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            binary = root / 'bin'
            binary.mkdir()
            etc = root / 'etc'
            (etc / 'pacman.d').mkdir(parents=True)
            (etc / 'pacman.conf').write_text('Include = /etc/pacman.d/cloud-contacts.conf\n[other]\n')
            (etc / 'pacman.d/cloud-contacts.conf').write_text('old x86 config')
            home = root / 'home'
            hook = home / '.config/omarchy/hooks/pre-refresh-pacman.d'
            hook.mkdir(parents=True)
            (hook / 'cloud-contacts').write_text('old hook')
            executable(binary / 'sudo', 'exec "$@"\n')
            executable(binary / 'chown', 'exit 0\n')
            executable(binary / 'install', 'while [[ $# -gt 0 ]]; do case "$1" in -d) shift;; -o|-g) shift 2;; *) mkdir -p "$1"; shift;; esac; done\n')
            executable(binary / 'uname', f'echo {arch}\n')
            executable(binary / 'curl', 'while [[ $1 != -o ]]; do shift; done; echo public-key > "$2"\n')
            executable(binary / 'gpg', "printf 'pub:u:4096:1:A89CA1A6A1E74251:1:::u:::scESC:\\nfpr:::::::::52130299581DAD685226900CA89CA1A6A1E74251:\\n'\n")
            executable(binary / 'getent', f"echo 'root:x:0:0::{home}:/bin/bash'\n")
            for command in ('pacman-key', 'omarchy-pkg-add'):
                executable(binary / command, 'echo "$0 $*" >> "$CALL_LOG"\n')
            if not omarchy:
                # Another Arch: bash runs no omarchy-pkg-add, wherever this machine keeps one.
                (binary / 'omarchy-pkg-add').unlink()
            # The app itself, asked for its skill; it may refuse (a skill it did not install).
            executable(binary / 'cloud-contacts', 'echo "$(basename "$0") $* HOME=$HOME" >> "$CALL_LOG"\n' + ('exit 1\n' if skill_refused else ''))
            # -Q answers for icloud-contacts only when it is installed
            executable(binary / 'pacman', 'echo "$0 $*" >> "$CALL_LOG"\n'
                       'if [[ $1 == -Qq ]]; then [[ -n ${OLD_INSTALLED:-} ]]; fi\n')
            source = (ROOT / 'packaging/repo/install.sh').read_text().replace('/etc/', f'{etc}/')
            # Existing include must use the same fixture path as the transformed installer.
            (etc / 'pacman.conf').write_text(f'Include = {etc}/pacman.d/cloud-contacts.conf\n[other]\n')
            script = root / 'install.sh'
            if not omarchy:
                line = 'if command -v omarchy-pkg-add >/dev/null; then\n'
                self.assertEqual(source.count(line), 1)
                source = source.replace(line, 'if false; then\n')
            script.write_text(source)
            log = root / 'calls'
            env = dict(os.environ, PATH=f'{binary}:{os.environ["PATH"]}', CALL_LOG=str(log), USER='root', SUDO_USER='root')
            if old_installed:
                env['OLD_INSTALLED'] = '1'
            result = subprocess.run(['bash', str(script)], env=env, capture_output=True, text=True)
            if arch not in ('x86_64', 'aarch64'):
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(log.exists())
                self.assertTrue((etc / 'pacman.d/cloud-contacts.conf').exists())
                return
            self.assertEqual(result.returncode, 0, result.stderr)
            repo = 'cloud-contacts-aarch64' if arch == 'aarch64' else 'cloud-contacts'
            self.assertIn(f'[{repo}]', (etc / f'pacman.d/{repo}.conf').read_text())
            calls = log.read_text().splitlines()
            self.assertIn('cloud-contacts', log.read_text())
            removals = [i for i, c in enumerate(calls) if c.endswith('pacman -R --noconfirm icloud-contacts')]
            installs = [i for i, c in enumerate(calls) if c.endswith(' cloud-contacts') and '-R' not in c]
            if old_installed:
                # pacman says no to a conflict nobody is asked about: the old app goes first
                self.assertEqual(len(removals), 1, calls)
                self.assertLess(removals[0], installs[0], calls)
            else:
                self.assertEqual(removals, [], calls)
            self.assertTrue((hook / repo).exists())
            text = log.read_text()
            if omarchy:
                # A package that was already installed is brought up to date, after a missing one is added.
                self.assertIn('omarchy-pkg-add cloud-contacts\n', text)
                self.assertIn('pacman -S --needed --noconfirm cloud-contacts\n', text)
                self.assertLess(text.index('omarchy-pkg-add cloud-contacts'), text.index('pacman -S --needed'))
                self.assertNotIn('-Syu', text)
            else:
                self.assertIn('pacman -Syu --needed --noconfirm cloud-contacts\n', text)
                self.assertNotIn('pacman -S --needed', text)
            # The agent skill is installed for the desktop user, in their home, once the package is there.
            self.assertEqual(text.count(f'cloud-contacts skill install HOME={home}\n'), 1)
            self.assertLess(text.index('--needed --noconfirm cloud-contacts'), text.index('cloud-contacts skill install'))
            self.assertEqual('Coding agents have the cloud-contacts skill (take it out with: cloud-contacts skill remove)\n' in result.stdout,
                             not skill_refused)
            self.assertEqual('The agent skill was not installed. To see why: cloud-contacts skill install\n' in result.stdout,
                             skill_refused)
            self.assertIn('omarchy update', result.stdout)
            if arch == 'aarch64':
                self.assertFalse((hook / 'cloud-contacts').exists())
                self.assertFalse((etc / 'pacman.d/cloud-contacts.conf').exists())
                self.assertNotIn(f'Include = {etc}/pacman.d/cloud-contacts.conf\n', (etc / 'pacman.conf').read_text())

    def test_x86(self): self.run_installer('x86_64')
    def test_arm_migration(self): self.run_installer('aarch64')
    def test_unsupported(self): self.run_installer('riscv64')
    def test_takes_over_icloud_contacts(self): self.run_installer('aarch64', old_installed=True)
    def test_another_arch_upgrades_in_the_one_transaction(self): self.run_installer('x86_64', omarchy=False)

    def test_a_skill_the_app_will_not_replace_is_said_and_stops_nothing(self):
        self.run_installer('x86_64', skill_refused=True)
        self.run_installer('aarch64', skill_refused=True, old_installed=True)

    def test_nothing_in_the_installer_pipes_a_download_into_a_shell(self):
        source = (ROOT / 'packaging/repo/install.sh').read_text()
        self.assertNotRegex(source, r'\|\s*(sudo\s+)?(ba|z)?sh(\s|$)')
        self.assertIn('#   sudo bash install.sh\n', source)


class VerificationTests(unittest.TestCase):
    def test_exact_release_and_native_architecture(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'bin').mkdir()
            (root / 'bin/verify-release').write_text((ROOT / 'bin/verify-release').read_text())
            (root / 'packaging/repo').mkdir(parents=True)
            installer = (ROOT / 'packaging/repo/install.sh').read_bytes()
            (root / 'packaging/repo/install.sh').write_bytes(installer)
            published = root / 'published'
            published.write_bytes(installer)
            executable(root / 'curl', 'printf "%s\\n" "$@" > "$CURL_LOG"\ncat "$PUBLISHED"\nexit "${CURL_STATUS:-0}"\n')
            executable(root / 'uname', 'echo aarch64\n')
            executable(root / 'bin/arch-run', 'printf "%s\\0" "$@" > "$CALL_LOG"\n')
            log = root / 'args'
            env = dict(os.environ, PATH=f'{root}:{os.environ["PATH"]}', CALL_LOG=str(log),
                       CURL_LOG=str(root / 'curl-args'), PUBLISHED=str(published))
            subprocess.run(['bash', str(root / 'bin/verify-release'), '0.4.2', 'aarch64'], env=env, check=True)
            self.assertIn('https://github.com/ferdousbhai/cloud-contacts/releases/download/v0.4.2/install.sh\n',
                          (root / 'curl-args').read_text())
            args = log.read_bytes().decode().split('\0')[:-1]
            self.assertIn('CLOUD_CONTACTS_RELEASES_URL=https://github.com/ferdousbhai/cloud-contacts/releases/download/v0.4.2', args)
            self.assertIn('EXPECTED_ARCH=aarch64', args)
            self.assertNotIn('releases/latest', '\n'.join(args))
            subprocess.run(['bash', '-n'], input=args[-1], text=True, check=True)
            # The installer that runs is the checkout's, mounted in the Arch root: nothing in there downloads one.
            self.assertIn('\n    bash /source/packaging/repo/install.sh\n', args[-1])
            self.assertNotRegex(args[-1], r'\b(curl|wget)\b')
            log.unlink()
            # A published installer that is not this checkout's, or one that did not arrive whole, and nothing runs.
            published.write_bytes(installer + b'\n')
            result = subprocess.run(['bash', str(root / 'bin/verify-release'), '0.4.2', 'aarch64'], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('packaging/repo/install.sh', result.stdout + result.stderr)
            self.assertFalse(log.exists())
            published.write_bytes(installer)
            result = subprocess.run(['bash', str(root / 'bin/verify-release'), '0.4.2', 'aarch64'], env=dict(env, CURL_STATUS='22'), capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(log.exists())
            result = subprocess.run(['bash', str(root / 'bin/verify-release'), '0.4.2', 'x86_64'], env=env, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(log.exists())


class PackageBuildTests(unittest.TestCase):
    def test_committed_source_cache_and_provenance(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'bin').mkdir()
            (root / 'packaging/aur/cloud-contacts').mkdir(parents=True)
            (root / 'bin/build-package').write_text((ROOT / 'bin/build-package').read_text())
            (root / 'Cargo.toml').write_text('version = "0.4.2"\n')
            recipe = root / 'packaging/aur/cloud-contacts/PKGBUILD'
            recipe.write_text('source=(original)\nsha256sums=(SKIP)\n')
            for args in (['init', '-q'], ['add', '.'], ['-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', 'fixture']):
                subprocess.run(['git', *args], cwd=root, check=True)
            commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
            recipe.write_text('uncommitted recipe must not be built\n')
            mocks = root / 'mocks'
            mocks.mkdir()
            executable(mocks / 'uname', 'echo aarch64\n')
            executable(mocks / 'cargo', 'exit 0\n')
            executable(mocks / 'makepkg', '''
grep -qx 'source=(source.tar.gz)' PKGBUILD
sum=$(sha256sum source.tar.gz | cut -d" " -f1)
grep -qx "sha256sums=('$sum')" PKGBUILD
tar -tzf source.tar.gz | grep -qx cloud-contacts-0.4.2/Cargo.toml
mkdir -p "$CARGO_TARGET_DIR/release"
printf '#!/bin/sh\\necho cloud-contacts 0.4.2\\n' > "$CARGO_TARGET_DIR/release/cloud-contacts"
chmod +x "$CARGO_TARGET_DIR/release/cloud-contacts"
printf 'pkgname = cloud-contacts\\npkgver = 0.4.2-1\\narch = aarch64\\n' > .PKGINFO
tar -czf "$PKGDEST/cloud-contacts-0.4.2-1-aarch64.pkg.tar.zst" .PKGINFO
''')
            executable(mocks / 'bsdtar', 'exec tar "$@"\n')
            cache = root / 'compiler cache'
            output = root / 'output'
            env = dict(os.environ, PATH=f'{mocks}:{os.environ["PATH"]}', CARGO_TARGET_DIR=str(cache))
            subprocess.run(['bash', str(root / 'bin/build-package'), 'aarch64', str(output)], env=env, check=True)
            self.assertEqual((output / 'source-commit.txt').read_text().strip(), commit)
            self.assertTrue((cache / 'release/cloud-contacts').is_file())
            result = subprocess.run(['bash', str(root / 'bin/build-package'), 'x86_64'], env=env, capture_output=True)
            self.assertNotEqual(result.returncode, 0)


class ReleaseTests(unittest.TestCase):
    def run_release(self, failure=''):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / 'bin').mkdir()
            (root / 'packaging/repo').mkdir(parents=True)
            (root / 'bin/release').write_text((ROOT / 'bin/release').read_text())
            (root / 'Cargo.toml').write_text('version = "0.4.2"\n')
            (root / 'packaging/repo/install.sh').write_text('installer fixture\n')
            # The README's and the agent skill's install command names the release whose install.sh it checks.
            (root / 'skills/cloud-contacts').mkdir(parents=True)
            pins = {'README.md': '0.4.2', 'skills/cloud-contacts/SKILL.md': '0.4.2'}
            if failure == 'readme-pin': pins['README.md'] = '0.4.1'
            if failure == 'skill-pin': pins['skills/cloud-contacts/SKILL.md'] = '0.4.1'
            if failure == 'no-pin': pins = dict.fromkeys(pins)
            if failure == 'earlier-pin':
                # An earlier release that published this same install.sh may stay the one named.
                pins = dict.fromkeys(pins, '0.4.1')
            else:
                (root / 'packaging/repo/install.sh').write_text('an earlier installer\n')
            for args in (['init', '-q'], ['add', '.'], ['-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', 'earlier'], ['tag', 'v0.4.1']):
                subprocess.run(['git', *args], cwd=root, check=True)
            (root / 'packaging/repo/install.sh').write_text('installer fixture\n')
            for page, pin in pins.items():
                (root / page).write_text(f'  curl -fsSLo "$f" https://github.com/ferdousbhai/cloud-contacts/releases/download/v{pin}/install.sh &&\n' if pin else 'no install command\n')
            for args in (['add', '.'], ['-c', 'user.name=Test', '-c', 'user.email=test@example.com', 'commit', '-qm', 'fixture'], ['tag', 'v0.4.2']):
                subprocess.run(['git', *args], cwd=root, check=True)
            commit = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=root, text=True).strip()
            binary = root / 'mocks'
            binary.mkdir()
            log = root / 'calls'
            executable(binary / 'gh', '''
echo "gh $*" >> "$CALL_LOG"
case "$1 $2" in
  'api '*) echo "$COMMIT" ;;
  'run list')
    # The tag's own run of Check, which is always everything, and the packages' run.
    if [[ "$*" == *'--workflow check.yml'* ]]; then
      [[ "$*" == *'--branch v0.4.2'* && $FAILURE != unchecked ]] && echo 456
    else echo 123; fi ;;
  'run watch')
    if [[ $3 == 456 ]]; then [[ $FAILURE != check ]]; else [[ $FAILURE != ci ]]; fi ;;
  'run view')
    if [[ $3 == 456 ]]; then
      branch=v0.4.2
      [[ $FAILURE != branch ]] || branch=main
      printf '%s\\t%s\\tpush\\tsuccess\\tCheck\\n' "$COMMIT" "$branch"
    else printf '%s\\tpush\\tsuccess\\tNative packages\\n' "$COMMIT"; fi ;;
  'run download')
    arch=x86_64
    [[ "$*" != *cloud-contacts-aarch64* ]] || arch=aarch64
    dest=${!#}; mkdir -p "$dest/meta"
    provenance=$COMMIT
    [[ $FAILURE != source || $arch != aarch64 ]] || provenance=wrong
    echo "$provenance" > "$dest/source-commit.txt"
    metadata_arch=$arch
    [[ $FAILURE != architecture || $arch != aarch64 ]] || metadata_arch=x86_64
    printf 'pkgname = cloud-contacts\\npkgver = 0.4.2-1\\narch = %s\\n' "$metadata_arch" > "$dest/meta/.PKGINFO"
    tar -C "$dest/meta" -czf "$dest/cloud-contacts-0.4.2-1-$arch.pkg.tar.zst" .PKGINFO ;;
  'release view') echo true ;;
esac
''')
            executable(binary / 'bsdtar', 'exec tar "$@"\n')
            executable(binary / 'sleep', 'exit 0\n')
            executable(binary / 'gpg', '''
echo "gpg $*" >> "$CALL_LOG"
if [[ "$*" == *--detach-sign* ]]; then
  [[ $FAILURE != signing ]] || exit 1
  touch "${!#}.sig"
elif [[ "$*" == *--export* ]]; then echo public-key; fi
''')
            executable(binary / 'repo-add', '''
repo=${@: -2:1}
repo=${repo%.db.tar.gz}
for suffix in db.tar.gz db.tar.gz.sig files.tar.gz files.tar.gz.sig; do echo database > "$repo.$suffix"; done
for suffix in db db.sig files files.sig; do
  target=${suffix/.sig/}.tar.gz
  [[ $suffix != *.sig ]] || target+=.sig
  ln -s "$repo.$target" "$repo.$suffix"
done
''')
            env = dict(os.environ, PATH=f'{binary}:{os.environ["PATH"]}', CALL_LOG=str(log), COMMIT=commit, FAILURE=failure)
            result = subprocess.run(['bash', 'bin/release', '0.4.2'], cwd=root, env=env, capture_output=True, text=True)
            if failure in ('readme-pin', 'skill-pin', 'no-pin'):
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('whose install.sh is not this release', result.stderr)
                self.assertFalse(log.exists())
                return
            calls = log.read_text()
            if failure and failure != 'earlier-pin':
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('gh release upload', calls)
                if failure in ('source', 'architecture', 'ci', 'unchecked', 'check', 'branch'):
                    self.assertNotIn('--detach-sign', calls)
                if failure in ('unchecked', 'check', 'branch'):
                    self.assertNotIn('gh run download', calls)
            else:
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                assets = next(root.glob('target/release-repo-*/assets'))
                for repo in ('cloud-contacts', 'cloud-contacts-aarch64'):
                    self.assertTrue((assets / f'{repo}.db').is_file())
                    self.assertFalse((assets / f'{repo}.db').is_symlink())
                    self.assertTrue((assets / f'{repo}-signing-key.asc').exists())
                self.assertIn('gh release edit v0.4.2', calls)
                self.assertEqual((assets / 'install.sh').read_text(), 'installer fixture\n')
                self.assertIn('cloud-contacts-0.4.2-1-aarch64.pkg.tar.zst', (assets / 'SHA256SUMS').read_text())

    def test_success(self): self.run_release()
    def test_wrong_source(self): self.run_release('source')
    def test_wrong_architecture(self): self.run_release('architecture')
    def test_ci_failure(self): self.run_release('ci')
    # A release needs the tag's own run of Check, which is always everything, to have passed.
    def test_no_full_check(self): self.run_release('unchecked')
    def test_full_check_failure(self): self.run_release('check')
    def test_a_branch_check_is_not_the_tags(self): self.run_release('branch')
    def test_signing_failure(self): self.run_release('signing')
    # The install command names a release whose install.sh is this release's own.
    def test_a_readme_installing_another_release_s_installer_is_refused(self): self.run_release('readme-pin')
    def test_a_skill_installing_another_release_s_installer_is_refused(self): self.run_release('skill-pin')
    def test_no_checked_install_command_is_refused(self): self.run_release('no-pin')
    def test_an_earlier_release_with_the_same_installer_may_stay_named(self): self.run_release('earlier-pin')


if __name__ == '__main__':
    unittest.main()
