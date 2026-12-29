// Requests that come while another is being answered, in the runtime's own agent (agentimpl.cpp, flow.cpp, session.cpp):
// polkit's sessions and its listener are played here, so nothing is asked. debian/rules builds and runs it.
#include <map>
#include <string>
#include <vector>

#include <qcoreapplication.h>

#include "../src/core/generation.hpp"
#include "../src/services/polkit/agentimpl.hpp"
#include "../src/services/polkit/qml.hpp"

using namespace qs::service::polkit;

// what the agent needs of the rest of the runtime
void qs::log::initLogCategoryLevel(const char* /*name*/, QtMsgType /*level*/) {}
static std::map<const QObject*, EngineGeneration*> shells; // each load of the shell is a generation of its own
EngineGeneration* EngineGeneration::findObjectGeneration(const QObject* object) { return shells[object]; }
QsPolkitAgent* qs_polkit_agent_new(ListenerCb* /*cb*/) { return reinterpret_cast<QsPolkitAgent*>(g_object_new(G_TYPE_OBJECT, nullptr)); }
void qs_polkit_agent_register(QsPolkitAgent* /*agent*/, const char* /*path*/) {}
void qs_polkit_agent_unregister(QsPolkitAgent* /*agent*/) {}

static std::map<std::string, std::string> answers; // by cookie
static int bad = 0;
void AuthRequest::complete() { answers[this->cookie.toStdString()] += "yes "; }
void AuthRequest::cancel(const QString& /*reason*/) { answers[this->cookie.toStdString()] += "no "; }

// polkit's sessions: a live one is a reader waiting for a finger
static std::map<std::string, GObject*> live;
static std::string cookieOf(void* s) { return static_cast<const char*>(g_object_get_data(G_OBJECT(s), "cookie")); }
static void end(void* s, bool ok) {
	if (live.erase(cookieOf(s)) != 0) g_signal_emit_by_name(s, "completed", gboolean(ok));
}
// each request ended can start another from the event loop
static void settle() { for (int i = 0; i < 10; ++i) QCoreApplication::processEvents(); }
// the finger, or the lack of one
static void finger(const char* cookie) {
	if (live.count(cookie) != 0) end(live.at(cookie), true);
	else printf("     no reader for %s\n", cookie);
	settle();
}
extern "C" {
typedef struct { GObject parent; } FakeSession;
typedef struct { GObjectClass parent; } FakeSessionClass;
G_DEFINE_TYPE(FakeSession, fake_session, G_TYPE_OBJECT)
static void fake_session_init(FakeSession* /*s*/) {}
static void fake_session_class_init(FakeSessionClass* k) {
	auto t = G_TYPE_FROM_CLASS(k);
	g_signal_new("completed", t, G_SIGNAL_RUN_LAST, 0, nullptr, nullptr, nullptr, G_TYPE_NONE, 1, G_TYPE_BOOLEAN);
	g_signal_new("request", t, G_SIGNAL_RUN_LAST, 0, nullptr, nullptr, nullptr, G_TYPE_NONE, 2, G_TYPE_STRING, G_TYPE_BOOLEAN);
	g_signal_new("show-error", t, G_SIGNAL_RUN_LAST, 0, nullptr, nullptr, nullptr, G_TYPE_NONE, 1, G_TYPE_STRING);
	g_signal_new("show-info", t, G_SIGNAL_RUN_LAST, 0, nullptr, nullptr, nullptr, G_TYPE_NONE, 1, G_TYPE_STRING);
}
PolkitAgentSession* polkit_agent_session_new(PolkitIdentity* /*who*/, const gchar* cookie) {
	auto* s = G_OBJECT(g_object_new(fake_session_get_type(), nullptr));
	g_object_set_data_full(s, "cookie", g_strdup(cookie), g_free);
	return reinterpret_cast<PolkitAgentSession*>(s);
}
void polkit_agent_session_initiate(PolkitAgentSession* s) { live[cookieOf(s)] = G_OBJECT(s); }
void polkit_agent_session_cancel(PolkitAgentSession* s) { end(s, false); }
void polkit_agent_session_response(PolkitAgentSession* /*s*/, const gchar* /*text*/) {}
}

static void is(const char* what, const std::string& got, const std::string& want) {
	bool ok = got == want;
	if (!ok) ++bad;
	printf("%s %s: [%s]%s\n", ok ? "ok  " : "FAIL", what, got.c_str(), ok ? "" : (" instead of [" + want + "]").c_str());
}
static std::string readers() { std::string r; for (auto& [c, s]: live) r += c + " "; return r; }
static std::string answered() { std::string r; for (auto& [c, a]: answers) r += c + "=" + a; answers.clear(); return r; }

int main(int argc, char** argv) {
	setvbuf(stdout, nullptr, _IOLBF, 0);
	QCoreApplication app(argc, argv);
	PolkitAgent agent;
	agent.componentComplete();
	auto* impl = PolkitAgentImpl::tryGet(&agent);
	std::string started;
	bool locked = false; // the shell refuses every request while the session is locked
	QObject::connect(&agent, &PolkitAgent::authenticationRequestStarted, [&] {
		auto* flow = agent.flow().value();
		started += flow->cookie().toStdString() + " ";
		if (locked) flow->cancelAuthenticationRequest();
	});
	std::map<std::string, AuthRequest*> requests;
	auto request = [&](const char* cookie, bool someone = true) {
		auto* r = new AuthRequest {.actionId = "test", .message = "", .iconName = "", .cookie = cookie, .identities = {}, .task = nullptr, .cancellable = nullptr, .handlerId = 0, .cb = impl};
		if (someone) r->identities.emplace_back(polkit_unix_user_new(0), G_OBJECT_NO_REF);
		requests[cookie] = r;
		impl->initiateAuthentication(r);
		settle();
	};
	auto take = [&] { auto r = started; started.clear(); return r; };

	request("a"); request("b"); request("c");
	is("three at once: only the first is asked for", take(), "a ");
	is("three at once: one reader waits", readers(), "a ");
	finger("a");
	is("the first is approved: it is the one answered", answered(), "a=yes ");
	is("the first is approved: the second is asked for", take() + "| " + readers(), "b | b ");
	impl->cancelAuthentication(requests.at("c"));
	settle();
	is("polkit withdraws one that waits", answered() + "| " + readers(), "c=no | b ");
	finger("b");
	is("the second is approved", answered() + "| " + readers(), "b=yes | ");

	request("d"); request("e"); request("f"); take();
	locked = true;
	agent.flow().value()->cancelAuthenticationRequest(); settle(); // what the shell does as the session locks
	is("locked: every one is refused", answered(), "d=no e=no f=no ");
	is("locked: no reader is left for a finger", readers(), "");
	request("g");
	is("locked: a new one is refused", answered() + "| " + readers(), "g=no | ");
	locked = false; take();

	request("k"); request("l"); take();
	impl->cancelAuthentication(requests.at("k")); // who asked went away
	is("polkit withdraws the one being asked for: on to the next", take() + "| " + (agent.flow().value() ? agent.flow().value()->cookie().toStdString() : "-"), "| -");
	settle();
	is("which starts once that one is over", answered() + "| " + take() + "| " + readers(), "k=no | l | l ");
	finger("l"); answered();

	request("h"); request("i", false); request("j");
	finger("h");
	is("after one nobody can answer, the next is asked for", answered() + "| " + take() + "| " + readers(), "h=yes i=no | h j | j ");
	finger("j");
	is("and answered", answered() + "| " + (agent.isActive().value() ? "active" : "idle"), "j=yes | idle");

	// the shell loaded again (its files changed: an update) with a request on the screen; the dialog went with the old one
	request("m"); take();
	PolkitAgent again;
	shells[&again] = reinterpret_cast<EngineGeneration*>(&again);
	QObject::connect(&again, &PolkitAgent::authenticationRequestStarted, [&] {
		started += "again:" + (again.flow().value() ? again.flow().value()->cookie().toStdString() : "-") + " ";
	});
	again.componentComplete();
	settle();
	is("the shell is loaded again: the new one is told of the request it finds", take() + "| " + readers(), "again:m | m ");
	request("n");
	is("and asks for one at a time too", take() + "| " + readers(), "| m ");
	if (auto* flow = again.flow().value()) flow->cancelAuthenticationRequest();
	settle();
	is("the next one is asked for by the new shell", answered() + "| " + take() + "| " + readers(), "m=no | again:n | n ");
	finger("n");
	is("and answered there", answered() + "| " + (again.isActive().value() ? "active" : "idle"), "n=yes | idle");
	return bad != 0;
}
