# The Snap Assistant's Hyprland plugin, built against the installed hyprland-dev (as hyprbars is).
CXX      ?= g++
CXXFLAGS ?= -O2 -g
CXXFLAGS += -shared -fPIC -std=c++23 -Wall -Wno-c++11-narrowing
# its own ABI name, not that of the first plugin loaded; and, as before, it stays in memory once unloaded
CXXFLAGS += -fno-gnu-unique
LDFLAGS  += -Wl,-z,nodelete
PKGS     := pixman-1 libdrm hyprland libinput libudev wayland-server xkbcommon

libroninos-snap.so: main.cpp
	$(CXX) $(CXXFLAGS) $(CPPFLAGS) $$(pkg-config --cflags $(PKGS)) main.cpp -o $@ $(LDFLAGS)
