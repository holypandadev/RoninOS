# Fakes for the offline update and boot repair scripts: every command logs to $LOG.
setup_fakes() {
  T=$(mktemp -d)
  export LOG=$T/log BIN=$T/bin
  export RONINHUB_STATE_DIR=$T/state RONINHUB_SYSTEM_UPDATE=$T/system-update RONINHUB_POWER_DIR=$T/power
  export RONINHUB_MODULES_DIR=$T/modules RONINHUB_GRUB_CFG=$T/grub.cfg RONINHUB_APT_LISTS=$T/lists
  mkdir -p "$BIN" "$RONINHUB_STATE_DIR" "$RONINHUB_POWER_DIR" "$RONINHUB_MODULES_DIR/6.1.0-1/updates/dkms" "$RONINHUB_APT_LISTS"
  touch "$RONINHUB_MODULES_DIR/6.1.0-1/updates/dkms/nvidia.ko.xz"
  ln -s "$RONINHUB_STATE_DIR" "$RONINHUB_SYSTEM_UPDATE"
  printf 'linux-image-amd64 6.2\nbash 5.3\n' > "$RONINHUB_STATE_DIR/staged"
  echo 100000000 > "$RONINHUB_STATE_DIR/staged-size"
  printf -- '-o\nDir::State::Lists=%s/staged-lists\n' "$RONINHUB_STATE_DIR" > "$RONINHUB_STATE_DIR/staged-options"
  export FREE_KB=${FREE_KB:-50000000} APT_AUTO="" APT_RC=0 DPKG_AUDIT="" NEW_KERNEL="" DKMS_OK=1 NVIDIA=""
  for c in apt-get apt-mark dpkg dpkg-query dkms systemctl grub-set-default df; do
    cat > "$BIN/$c" <<EOS
#!/bin/bash
echo "$c \$*" >> "\$LOG"
case "$c \$1" in
  "df "*) printf 'Filesystem 1K-blocks Used Available Use%% Mounted\n/dev/x 1 1 %s 1%% /\n' "\$FREE_KB" ;;
  "dpkg --audit") printf '%s' "\$DPKG_AUDIT" ;;
  "apt-mark showauto") for p in \$APT_AUTO; do echo "\$p"; done ;;
  "dpkg-query "*) for p in \$NVIDIA; do echo "\$p \${NVIDIA_WANTED:-install} ok installed"; done ;;
  "apt-get "*) if [ -n "\$NEW_KERNEL" ]; then mkdir -p "\$RONINHUB_MODULES_DIR/\$NEW_KERNEL"; fi; exit "\$APT_RC" ;;
  "dkms "*) if [ "\$DKMS_OK" = 1 ]; then mkdir -p "\$RONINHUB_MODULES_DIR/\$NEW_KERNEL/updates/dkms"; touch "\$RONINHUB_MODULES_DIR/\$NEW_KERNEL/updates/dkms/nvidia.ko.xz"; else exit 10; fi ;;
esac
exit 0
EOS
    chmod +x "$BIN/$c"
  done
  export PATH=$BIN:$PATH
  cat > "$RONINHUB_GRUB_CFG" <<'EOG'
menuentry 'RoninOS' --class debian $menuentry_id_option 'gnulinux-simple-abc' {
submenu 'Advanced options for RoninOS' $menuentry_id_option 'gnulinux-advanced-abc' {
	menuentry 'RoninOS, with Linux 6.2.0-1' --class debian $menuentry_id_option 'gnulinux-6.2.0-1-advanced-abc' {
	menuentry 'RoninOS, with Linux 6.1.0-1' --class debian $menuentry_id_option 'gnulinux-6.1.0-1-advanced-abc' {
EOG
}
result() { cat "$RONINHUB_STATE_DIR/offline-result"; }
