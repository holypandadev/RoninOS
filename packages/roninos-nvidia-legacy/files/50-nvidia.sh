# RoninOS session variables for Nvidia's driver (read by roninos-session before Hyprland starts).
# Hardware video decoding in browsers through nvidia-vaapi-driver.
NVD_BACKEND=direct
# When only Nvidia drives the screens, VA-API and GLX go to it. On a laptop whose Intel or AMD GPU
# drives the screen, Mesa keeps GL and the Nvidia GPU renders the apps that ask for it. When no
# card says who made it (the Nvidia driver did not load: only the firmware's framebuffer), Mesa too.
if grep -qsx '0x10de' "${RONINOS_DRM:-/sys/class/drm}"/card*/device/vendor &&
   ! grep -qsv '^0x10de$' "${RONINOS_DRM:-/sys/class/drm}"/card*/device/vendor; then
    LIBVA_DRIVER_NAME=nvidia
    __GLX_VENDOR_LIBRARY_NAME=nvidia
fi
