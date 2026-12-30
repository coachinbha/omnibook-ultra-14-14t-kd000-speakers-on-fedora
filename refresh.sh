#!/usr/bin/bash
# Rebuild omnibook-8eb4-audio from source matching a kernel.
# Usage: refresh.sh [kver]   (default: newest installed kernel)
set -euo pipefail
KVER="${1:-$(rpm -q kernel-core --qf '%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort -V | tail -1)}"
NVR="${KVER%.x86_64}"
BASE="$HOME/omnibook-audio"; PKG=omnibook-8eb4-audio; VER=1.0
DEST="/usr/src/$PKG-$VER"
echo ">> target: $KVER"
git -C "$BASE/patches-repo" pull --ff-only || true
[ -d "/lib/modules/$KVER/build" ] || sudo dnf install -y "kernel-devel-$KVER"
rm -rf "$BASE/src"; mkdir -p "$BASE/src"; cd "$BASE"
koji download-build --arch=src "kernel-$NVR"
cd "$BASE/src"
rpm2cpio "$BASE"/kernel-*.src.rpm | cpio -i --to-stdout './linux-*.tar.xz' \
  | tar -xJ --wildcards '*/drivers/soundwire' '*/sound/soc/sdca' '*/sound/soc/codecs'
rm -f "$BASE"/kernel-*.src.rpm
cd "$BASE"/src/linux-*
for p in "$BASE"/patches-repo/upstream/000[1-9]*.patch "$BASE"/patches-repo/resume/*.patch; do
  patch -N -p1 < "$p"
done
find . -name '*.rej' | grep -q . && { echo "!! patch rejects — stopping"; exit 1; }
python3 - <<'PY'
p='sound/soc/codecs/tas2783-sdw.c'; s=open(p).read()
old='params_channels(params) == 2 && component->name_prefix) {'
new='params_channels(params) == 2 && component->name_prefix &&\n\t    snd_soc_substream_to_rtd(substream)->dai_link->num_codecs <= 2) {'
assert old in s, 'stereo fix target gone — upstream refactored tas_sdw_hw_params()'
open(p,'w').write(s.replace(old,new,1)); print('>> stereo fix applied')
PY
# Trim each Makefile to ONLY the module we patch (cs35l56 & co. can no longer break us)
python3 - <<'PY'
import re, pathlib
for d,mod in {'drivers/soundwire':'soundwire-intel','sound/soc/sdca':'snd-soc-sdca',
              'sound/soc/codecs':'snd-soc-tas2783-sdw'}.items():
    mk=pathlib.Path(d)/'Makefile'; txt=mk.read_text().replace('\\\n',' ')
    keep=re.compile(re.escape(mod)+r'(?:\.o|-y\b|-objs\b|-\$\()')
    out=[re.sub(r'obj-\$\(CONFIG_\w+\)','obj-m',l) for l in txt.splitlines()
         if l.lstrip().startswith(('ccflags','CFLAGS','subdir-ccflags')) or keep.search(l)]
    assert out, f'no rules for {mod} — upstream renamed it?'
    mk.rename(mk.with_name('Makefile.full')); mk.write_text('\n'.join(out)+'\n')
    print('>> trimmed', mk)
PY
sudo dkms remove -m "$PKG" -v "$VER" --all 2>/dev/null || true
sudo rm -rf "$DEST"; sudo mkdir -p "$DEST/drivers" "$DEST/sound/soc"
sudo cp -a drivers/soundwire "$DEST/drivers/"
sudo cp -a sound/soc/sdca sound/soc/codecs "$DEST/sound/soc/"
printf 'KDIR ?= /lib/modules/$(shell uname -r)/build\nPWD := $(shell pwd)\n\nall:\n\t$(MAKE) -C $(KDIR) M=$(PWD)/drivers/soundwire modules\n\t$(MAKE) -C $(KDIR) M=$(PWD)/sound/soc/sdca modules\n\t$(MAKE) -C $(KDIR) M=$(PWD)/sound/soc/codecs modules\n' | sudo tee "$DEST/Makefile" >/dev/null
printf 'PACKAGE_NAME="%s"\nPACKAGE_VERSION="%s"\nMAKE[0]="make KDIR=${kernel_source_dir}"\nBUILT_MODULE_NAME[0]="soundwire-intel"\nBUILT_MODULE_LOCATION[0]="drivers/soundwire"\nDEST_MODULE_LOCATION[0]="/updates/drivers/soundwire"\nBUILT_MODULE_NAME[1]="snd-soc-sdca"\nBUILT_MODULE_LOCATION[1]="sound/soc/sdca"\nDEST_MODULE_LOCATION[1]="/updates/sound/soc/sdca"\nBUILT_MODULE_NAME[2]="snd-soc-tas2783-sdw"\nBUILT_MODULE_LOCATION[2]="sound/soc/codecs"\nDEST_MODULE_LOCATION[2]="/updates/sound/soc/codecs"\nAUTOINSTALL="yes"\n' "$PKG" "$VER" | sudo tee "$DEST/dkms.conf" >/dev/null
sudo dkms add -m "$PKG" -v "$VER" && sudo dkms build -m "$PKG" -v "$VER" -k "$KVER" \
  && sudo dkms install -m "$PKG" -v "$VER" -k "$KVER"
dkms status; echo ">> done — reboot into $KVER"
