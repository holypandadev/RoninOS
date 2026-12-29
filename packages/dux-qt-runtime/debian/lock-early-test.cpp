// A lock screen that goes before the compositor has answered it, in the runtime as built: opened again at once, opened and
// locked once more, or on a screen that is unplugged just then. And one that has gone gives back the memory it used. The compositor is played here, so nothing is drawn. debian/rules builds and runs it.
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <map>
#include <string>

#include <dux-qt-runtime/dux_qt_runtime.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-server.h>

#include "ext-session-lock-v1-server-protocol.h"
#include "xdg-shell-server-protocol.h"

static wl_display* display;
static wl_global* screens[2];
static bool unplugs = false;                          // the first screen goes as its lock screen is asked for
static int locks = 0, asked = 0, wrong = 0;           // locks and lock screens asked for, and surfaces that went before theirs
static std::map<wl_resource*, wl_resource*> lockOf; // the surface of each lock screen there is

// glibc's, which the runtime calls to give memory back: once it has loaded, and once more after a lock screen
static std::atomic_int given = 0;
static std::atomic_int huge = 0; // times it was asked with the heap still open to huge pages, which take it all back
extern "C" int malloc_trim(size_t /*pad*/) {
	++given;
	std::ifstream maps("/proc/self/smaps");
	bool heap = false, small = false;
	for (std::string line; std::getline(maps, line);) {
		if (line.find("[heap]") != std::string::npos) heap = true;
		if (heap && line.rfind("VmFlags:", 0) == 0) { small = line.find(" nh") != std::string::npos; break; }
	}
	if (!small) ++huge;
	return 0;
}

template <typename... A> static void nothing(wl_client* /*c*/, wl_resource* /*r*/, A... /*args*/) {}
static void destroy(wl_client* /*c*/, wl_resource* r) { wl_resource_destroy(r); }
static wl_resource* make(wl_client* c, const wl_interface* i, int version, uint32_t id, const void* calls) {
	auto* r = wl_resource_create(c, i, version, id);
	wl_resource_set_implementation(r, calls, nullptr, nullptr);
	return r;
}

static const struct wl_region_interface region = {.destroy = destroy, .add = nothing, .subtract = nothing};
static void destroySurface(wl_client* /*c*/, wl_resource* r) {
	for (auto& [lock, of]: lockOf) wrong += of == r;
	wl_resource_destroy(r);
}
static const struct wl_surface_interface surface = {
    .destroy = destroySurface, .attach = nothing, .damage = nothing, .frame = [](wl_client* c, wl_resource* /*r*/, uint32_t id) { make(c, &wl_callback_interface, 1, id, nullptr); },
    .set_opaque_region = nothing, .set_input_region = nothing, .commit = nothing, .set_buffer_transform = nothing, .set_buffer_scale = nothing, .damage_buffer = nothing,
};
static const struct wl_compositor_interface compositor = {
    .create_surface = [](wl_client* c, wl_resource* /*r*/, uint32_t id) { make(c, &wl_surface_interface, 4, id, &surface); },
    .create_region = [](wl_client* c, wl_resource* /*r*/, uint32_t id) { make(c, &wl_region_interface, 1, id, &region); },
};

static const struct ext_session_lock_surface_v1_interface lockSurface = {.destroy = destroy, .ack_configure = nothing};
static const struct ext_session_lock_v1_interface lock = {
    .destroy = destroy,
    .get_lock_surface =
        [](wl_client* c, wl_resource* /*r*/, uint32_t id, wl_resource* of, wl_resource* /*screen*/) {
	        auto* made = make(c, &ext_session_lock_surface_v1_interface, 1, id, &lockSurface);
	        wl_resource_set_destructor(made, [](wl_resource* gone) { lockOf.erase(gone); });
	        lockOf[made] = of; // and no configure: the answer is still on its way
	        if (++asked == 2 && unplugs) wl_global_remove(screens[0]);
        },
    .unlock_and_destroy = destroy,
};
static const struct ext_session_lock_manager_v1_interface manager = {
    .destroy = destroy,
    // as Hyprland and sway do: while there is one, any other is refused
    .lock =
        [](wl_client* c, wl_resource* /*r*/, uint32_t id) {
	        auto* made = make(c, &ext_session_lock_v1_interface, 1, id, &lock);
	        if (++locks > 1) ext_session_lock_v1_send_finished(made);
        },
};

static void bindCompositor(wl_client* c, void* /*d*/, uint32_t v, uint32_t id) { make(c, &wl_compositor_interface, int(v), id, &compositor); }
static void bindManager(wl_client* c, void* /*d*/, uint32_t v, uint32_t id) { make(c, &ext_session_lock_manager_v1_interface, int(v), id, &manager); }
// Qt does not start without it
static void bindWindows(wl_client* c, void* /*d*/, uint32_t v, uint32_t id) { make(c, &xdg_wm_base_interface, int(v), id, nullptr); }
static void bindScreen(wl_client* c, void* n, uint32_t v, uint32_t id) {
	auto* r = make(c, &wl_output_interface, int(v), id, nullptr);
	wl_output_send_geometry(r, n ? 800 : 0, 0, 300, 200, WL_OUTPUT_SUBPIXEL_UNKNOWN, "test", n ? "two" : "one", WL_OUTPUT_TRANSFORM_NORMAL);
	wl_output_send_mode(r, WL_OUTPUT_MODE_CURRENT, 800, 600, 60000);
	wl_output_send_scale(r, 1);
	wl_output_send_done(r);
}

int main(int argc, char** argv) {
	if (argc < 3) return 64;
	unplugs = strcmp(argv[2], "unplugged") == 0;
	int ends[2];
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, ends) != 0) return 1;

	const auto shell = fork();
	if (shell == 0) {
		close(ends[0]);
		setenv("WAYLAND_SOCKET", std::to_string(ends[1]).c_str(), 1);
		setenv("TEST_CASE", argv[2], 1);
		// Memory waits for animations to end, and Qt's plain loop for drawing without a card cannot say that there are none.
		if (strcmp(argv[2], "memory") == 0) setenv("QSG_RENDER_LOOP", "threaded", 1);
		alarm(60);
		char* args[] = {argv[0], const_cast<char*>("-p"), argv[1], nullptr};
		const int code = dqr_main(3, args);
		if (strcmp(argv[2], "memory") != 0) _exit(code);
		printf("memory: given back %d times, 2 expected: once it had loaded and once after the lock screen\n", given.load());
		printf("memory: %d of them with the heap open to huge pages, 0 expected\n", huge.load());
		fflush(stdout);
		_exit(code != 0 ? code : given == 2 && huge == 0 ? 0 : 4);
	}

	close(ends[1]);
	display = wl_display_create();
	wl_display_init_shm(display);
	wl_global_create(display, &wl_compositor_interface, 4, nullptr, bindCompositor);
	wl_global_create(display, &ext_session_lock_manager_v1_interface, 1, nullptr, bindManager);
	wl_global_create(display, &xdg_wm_base_interface, 1, nullptr, bindWindows);
	for (long n = 0; n < 2; ++n) screens[n] = wl_global_create(display, &wl_output_interface, 2, reinterpret_cast<void*>(n), bindScreen);
	auto* client = wl_client_create(display, ends[0]);
	static wl_listener over = {.link = {}, .notify = [](wl_listener* /*l*/, void* /*d*/) { wl_display_terminate(display); }};
	wl_client_add_destroy_listener(client, &over);
	wl_display_run(display);

	int status = 0;
	waitpid(shell, &status, 0);
	const int wanted = strcmp(argv[2], "again") == 0 ? 4 : 2;
	printf("%s: %d lock, %d lock screens asked for, %d surfaces gone before theirs, the shell ended with %s %d\n", argv[2], locks, asked, wrong, WIFSIGNALED(status) ? "signal" : "code", WIFSIGNALED(status) ? WTERMSIG(status) : WEXITSTATUS(status));
	return locks == 1 && asked == wanted && wrong == 0 && WIFEXITED(status) && WEXITSTATUS(status) == 0 ? 0 : 1;
}
