/* Squirtle Remote Play chiaki seam implementation (LAN-only).
 *
 * Adapted from Squirtle Dashboard native/jni_chiaki.c (same chiaki-ng
 * pin, same threading/key-handling rules) with JNI replaced by the
 * plain C callbacks in srp_chiaki.h, plus discovery / pairing / wake
 * which the dashboard does in Java (PsWake) and this app needs native.
 * holepunch_session/rudp are always NULL, so the curl/json-c/
 * miniupnpc/libevent internet path is stubbed out (Native/remote_stubs.c).
 */
#define _POSIX_C_SOURCE 200809L
#define _DARWIN_C_SOURCE 1
#define _DEFAULT_SOURCE 1

#include "srp_chiaki.h"

#include <arpa/inet.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <time.h>

#include <chiaki/session.h>
#include <chiaki/discovery.h>
#include <chiaki/discoveryservice.h>
#include <chiaki/opusdecoder.h>
#include <chiaki/regist.h>

/* ---- shared state (one session at a time) ------------------------------- */

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_teardown_done = PTHREAD_COND_INITIALIZER;
/* Read-held by srp_set_controller/srp_set_login_pin while they touch the
 * session; teardown takes it for writing before fini/free, so the session
 * can never be freed under an in-flight call. (Holding g_lock across
 * those calls instead would deadlock: chiaki's session thread holds its
 * state_mutex through the session request and logs via our callback,
 * which needs g_lock; set_login_pin blocks on that same state_mutex.) */
static pthread_rwlock_t g_session_rw = PTHREAD_RWLOCK_INITIALIZER;
static ChiakiSession *g_session = NULL;
static ChiakiLog g_log;
static bool g_log_inited = false;
static ChiakiOpusDecoder g_opus;
static ChiakiAudioSink g_opus_sink;
static bool g_opus_inited = false;
/* PS5 DualSense haptics arrive as a separate stream, not the
 * classic rumble packet (that is PS4-era). CRITICAL: despite the
 * Takion AV header claiming Opus, haptics payloads are RAW PCM
 * (S16LE stereo @ 3 kHz, chiaki-ng HapticsFrameCb consumes them
 * directly) and chiaki never calls haptics_sink.header_cb (only
 * audio_sink gets the streaminfo header). The previous build fed
 * them to a second Opus decoder that therefore never initialized:
 * every haptics frame was dropped ("opus decoder is not
 * initialized") and game vibration never fired. Parse the PCM
 * directly -> per-channel level -> on_rumble(left, right). */
static atomic_int g_haptics_seen = 0; /* first-frame log once/session */
static bool g_tearing_down = false;
static bool g_lib_inited = false;
static atomic_int g_audio_channels = 0;
static atomic_ulong g_cb_thread = 0;
static srp_callbacks g_cb;
static void *g_cb_user = NULL;
static int g_codec = SRP_CODEC_H264;

static void note_cb_thread(void)
{
	atomic_store(&g_cb_thread, (unsigned long)pthread_self());
}

static bool ensure_lib_init(void)
{
	pthread_mutex_lock(&g_lock);
	if(!g_lib_inited && chiaki_lib_init() == CHIAKI_ERR_SUCCESS)
		g_lib_inited = true;
	bool ok = g_lib_inited;
	pthread_mutex_unlock(&g_lock);
	return ok;
}

/* Snapshot callbacks under lock so teardown clearing them can never race
 * a callback using them. */
static bool snapshot_cb(srp_callbacks *cb, void **user)
{
	pthread_mutex_lock(&g_lock);
	*cb = g_cb;
	*user = g_cb_user;
	pthread_mutex_unlock(&g_lock);
	return cb->on_event != NULL;
}

static void call_event(int type, const char *msg)
{
	srp_callbacks cb;
	void *user;
	if(snapshot_cb(&cb, &user))
		cb.on_event(type, msg ? msg : "", user);
}

/* ---- log forwarding: scrub key-like material, cap rate ------------------ */

static void log_cb(ChiakiLogLevel level, const char *msg, void *user)
{
	(void)level; (void)user;
	if(!msg || !msg[0])
		return;
	/* rate cap: 20 lines/sec, excess dropped silently */
	static atomic_long window_sec = 0;
	static atomic_int window_count = 0;
	long now = (long)time(NULL);
	long w = atomic_load(&window_sec);
	if(w != now && atomic_compare_exchange_strong(&window_sec, &w, now))
		atomic_store(&window_count, 0);
	if(atomic_fetch_add(&window_count, 1) >= 20)
		return;
	char buf[512];
	srp_scrub_log(msg, buf, sizeof(buf));
	if(buf[0])
		call_event(SRP_EV_LOG, buf);
}

static ChiakiLog *shared_log(void)
{
	pthread_mutex_lock(&g_lock);
	if(!g_log_inited) {
		/* INFO and up only: debug/verbose can hexdump protocol
		 * material (session request contains the regist key). */
		chiaki_log_init(&g_log,
			CHIAKI_LOG_INFO | CHIAKI_LOG_WARNING | CHIAKI_LOG_ERROR,
			log_cb, NULL);
		g_log_inited = true;
	}
	pthread_mutex_unlock(&g_lock);
	return &g_log;
}

/* ---- chiaki callbacks ---------------------------------------------------- */

static void event_cb(ChiakiEvent *event, void *user)
{
	(void)user;
	if(!event)
		return;
	note_cb_thread();
	switch(event->type) {
	case CHIAKI_EVENT_CONNECTED:
		call_event(SRP_EV_CONNECTED, "");
		break;
	case CHIAKI_EVENT_QUIT: {
		const char *reason = chiaki_quit_reason_string(event->quit.reason);
		char buf[512], clean[512];
		if(event->quit.reason_str && event->quit.reason_str[0])
			snprintf(buf, sizeof(buf), "%s: %s",
			         reason ? reason : "quit", event->quit.reason_str);
		else
			snprintf(buf, sizeof(buf), "%s", reason ? reason : "quit");
		srp_scrub_log(buf, clean, sizeof(clean));
		call_event(SRP_EV_QUIT, clean);
		break;
	}
	case CHIAKI_EVENT_LOGIN_PIN_REQUEST:
		call_event(SRP_EV_LOGIN_PIN_REQUEST,
		           event->login_pin_request.pin_incorrect ? "incorrect" : "");
		break;
	case CHIAKI_EVENT_NICKNAME_RECEIVED: {
		char nick[sizeof(event->server_nickname) + 1];
		memcpy(nick, event->server_nickname, sizeof(event->server_nickname));
		nick[sizeof(event->server_nickname)] = '\0';
		call_event(SRP_EV_NICKNAME, nick);
		break;
	}
	case CHIAKI_EVENT_RUMBLE: {
		srp_callbacks cb;
		void *u;
		if(snapshot_cb(&cb, &u) && cb.on_rumble)
			cb.on_rumble(event->rumble.left, event->rumble.right, u);
		break;
	}
	case CHIAKI_EVENT_TRIGGER_EFFECTS: {
		srp_callbacks cb;
		void *u;
		if(snapshot_cb(&cb, &u) && cb.on_trigger_effects)
			cb.on_trigger_effects(
				event->trigger_effects.type_left,
				event->trigger_effects.type_right,
				event->trigger_effects.left,
				event->trigger_effects.right,
				1, u);
		break;
	}
	case CHIAKI_EVENT_TRIGGER_INTENSITY: {
		srp_callbacks cb;
		void *u;
		static const uint8_t zero[10] = {0};
		if(snapshot_cb(&cb, &u) && cb.on_trigger_effects)
			cb.on_trigger_effects(0, 0, zero, zero,
				(int)event->intensity, u);
		break;
	}
	default:
		break; /* holepunch/regist/keyboard/LED/etc: not in the contract */
	}
}

static bool video_cb(uint8_t *buf, size_t buf_size, int32_t frames_lost,
                     bool frame_recovered, void *user)
{
	(void)frame_recovered; (void)user;
	note_cb_thread();
	if(!buf || buf_size == 0 || buf_size > 16 * 1024 * 1024)
		return false; /* sanity cap: corrupt AU never reaches decode */
	srp_callbacks cb;
	void *u;
	if(!snapshot_cb(&cb, &u) || !cb.on_video)
		return false;
	/* false -> chiaki reports corrupt frame / requests IDR */
	return cb.on_video(buf, buf_size, frames_lost, g_codec, u);
}

/* Audio: our sink wraps the opus decoder's sink so we can report the
 * real header (incl. frame_size, which the opus settings cb does not
 * carry); decoded PCM16LE comes back through opus_frame_cb. */
static void audio_header_cb(ChiakiAudioHeader *header, void *user)
{
	(void)user;
	if(!header)
		return;
	note_cb_thread();
	atomic_store(&g_audio_channels, (int)header->channels);
	srp_callbacks cb;
	void *u;
	if(snapshot_cb(&cb, &u) && cb.on_audio_header)
		cb.on_audio_header(header->channels, (int)header->rate,
		                   (int)header->frame_size, u);
	if(g_opus_sink.header_cb)
		g_opus_sink.header_cb(header, g_opus_sink.user);
}

static void audio_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
	(void)user;
	/* Encoded Opus frame -> decoder; PCM returns via opus_frame_cb.
	 * buf may be NULL/0 for a concealed lost frame: the opus decoder
	 * handles that as PLC input. */
	if(g_opus_sink.frame_cb)
		g_opus_sink.frame_cb(buf, buf_size, g_opus_sink.user);
}

static void opus_frame_cb(int16_t *buf, size_t samples_count, void *user)
{
	(void)user;
	note_cb_thread();
	int channels = atomic_load(&g_audio_channels);
	if(!buf || samples_count == 0 || channels <= 0 || channels > 8 ||
	   samples_count > 1024 * 1024)
		return; /* caps keep the byte math overflow-free */
	size_t bytes = samples_count * (size_t)channels * sizeof(int16_t);
	srp_callbacks cb;
	void *u;
	if(snapshot_cb(&cb, &u) && cb.on_audio_pcm)
		cb.on_audio_pcm((const uint8_t *)buf, bytes, u);
}

static void haptics_frame_cb(uint8_t *buf, size_t buf_size, void *user)
{
	(void)user;
	note_cb_thread();
	/* Raw S16LE stereo PCM @ 3 kHz (NOT Opus, see above). Silence
	 * is not transmitted, so a missing/empty frame means no
	 * vibration; Swift's rumble watchdog stops the motors. */
	if(!buf || buf_size < 4 || buf_size > 64 * 1024)
		return;
	if(atomic_exchange(&g_haptics_seen, 1) == 0) {
		char msg[96];
		snprintf(msg, sizeof(msg),
		         "haptics stream live: %zu bytes/frame raw PCM",
		         buf_size);
		call_event(SRP_EV_LOG, msg);
	}
	size_t frames = buf_size / 4; /* 2 channels x int16 */
	double sumsq[2] = { 0, 0 };
	double peak[2] = { 0, 0 };
	for(size_t i = 0; i < frames; i++) {
		for(int ch = 0; ch < 2; ch++) {
			/* byte-wise LE read: buf is not guaranteed aligned */
			const uint8_t *p = buf + i * 4 + (size_t)ch * 2;
			int16_t v = (int16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
			double x = v / 32768.0;
			sumsq[ch] += x * x;
			double a = x < 0 ? -x : x;
			if(a > peak[ch])
				peak[ch] = a;
		}
	}
	int motors[2];
	for(int ch = 0; ch < 2; ch++) {
		double rms = sqrt(sumsq[ch] / (double)frames);
		/* Waveform amplitude -> motor level: peak-weighted so
		 * short hits register, RMS so sustained buzz tracks. */
		double level = rms * 1.4 > peak[ch] * 0.85
			? rms * 1.4 : peak[ch] * 0.85;
		int value = (int)(level * 255.0 + 0.5);
		motors[ch] = value > 255 ? 255 : value;
	}
	/* Coalesce: frames arrive ~100/s; only forward meaningful
	 * changes (or a return to zero) to keep the main thread free. */
	static atomic_int last_l = -1, last_r = -1;
	int pl = atomic_load(&last_l), pr = atomic_load(&last_r);
	int dl = motors[0] - pl; if(dl < 0) dl = -dl;
	int dr = motors[1] - pr; if(dr < 0) dr = -dr;
	if(pl >= 0 && dl < 8 && dr < 8 &&
	   !(motors[0] == 0 && motors[1] == 0 && (pl || pr)))
		return;
	atomic_store(&last_l, motors[0]);
	atomic_store(&last_r, motors[1]);
	srp_callbacks cb;
	void *u;
	if(snapshot_cb(&cb, &u) && cb.on_rumble)
		cb.on_rumble(motors[0], motors[1], u);
}

/* ---- teardown ------------------------------------------------------------ */

/* Runs on a worker thread (or inline from srp_start for a previous
 * session). Caller must have claimed teardown. */
static void teardown_session(ChiakiSession *session)
{
	if(session) {
		chiaki_session_stop(session);
		chiaki_session_join(session);
		pthread_rwlock_wrlock(&g_session_rw);
		chiaki_session_fini(session);
		memset(session, 0, sizeof(*session)); /* wipe key copies */
		free(session);
		pthread_rwlock_unlock(&g_session_rw);
	}
	if(g_opus_inited) {
		chiaki_opus_decoder_fini(&g_opus);
		g_opus_inited = false;
	}
	atomic_store(&g_haptics_seen, 0);
	atomic_store(&g_audio_channels, 0);
	atomic_store(&g_cb_thread, 0);
	pthread_mutex_lock(&g_lock);
	memset(&g_cb, 0, sizeof(g_cb));
	g_cb_user = NULL;
	g_tearing_down = false;
	pthread_cond_broadcast(&g_teardown_done);
	pthread_mutex_unlock(&g_lock);
}

static void *teardown_thread(void *arg)
{
	teardown_session((ChiakiSession *)arg);
	return NULL;
}

static ChiakiSession *claim_teardown(bool *already)
{
	pthread_mutex_lock(&g_lock);
	*already = g_tearing_down;
	if(g_tearing_down || !g_session) {
		pthread_mutex_unlock(&g_lock);
		return NULL;
	}
	ChiakiSession *s = g_session;
	g_session = NULL;
	g_tearing_down = true;
	pthread_mutex_unlock(&g_lock);
	return s;
}

static void wait_teardown_done(void)
{
	pthread_mutex_lock(&g_lock);
	while(g_tearing_down)
		pthread_cond_wait(&g_teardown_done, &g_lock);
	pthread_mutex_unlock(&g_lock);
}

/* ---- stream session ------------------------------------------------------ */

srp_result srp_start(const srp_stream_config *cfg,
                     const srp_callbacks *callbacks, void *user)
{
	if(!cfg || !cfg->host || !callbacks || !callbacks->on_event ||
	   !callbacks->on_video)
		return SRP_ERR_INVALID_ARG;
	if(cfg->width < 320 || cfg->width > 1920 || cfg->height < 180 ||
	   cfg->height > 1080 || cfg->fps <= 0 || cfg->fps > 60 ||
	   cfg->bitrate_kbps <= 0 || cfg->bitrate_kbps > 30000)
		return SRP_ERR_INVALID_ARG;
	int codec = cfg->codec;
	if(codec < SRP_CODEC_H264 || codec > SRP_CODEC_H265_HDR)
		codec = SRP_CODEC_H264;
	if(codec != SRP_CODEC_H264 && !cfg->ps5)
		codec = SRP_CODEC_H264; /* H.265 Remote Play is PS5-only */
	if(atomic_load(&g_cb_thread) != 0 &&
	   (unsigned long)pthread_self() == atomic_load(&g_cb_thread))
		return SRP_ERR_CALLBACK_CONTEXT; /* would join own thread */
	if(!ensure_lib_init())
		return SRP_ERR_CHIAKI;

	/* Tear down any previous session / wait out an in-flight teardown. */
	bool already;
	ChiakiSession *old = claim_teardown(&already);
	if(old)
		teardown_session(old);
	else if(already)
		wait_teardown_done();

	ChiakiConnectInfo info;
	memset(&info, 0, sizeof(info));
	info.ps5 = cfg->ps5;
	info.host = cfg->host;
	memcpy(info.regist_key, cfg->regist_key, sizeof(info.regist_key));
	memcpy(info.morning, cfg->morning, sizeof(info.morning));
	info.video_profile.width = (unsigned int)cfg->width;
	info.video_profile.height = (unsigned int)cfg->height;
	info.video_profile.max_fps = (unsigned int)cfg->fps;
	info.video_profile.bitrate = (unsigned int)cfg->bitrate_kbps;
	info.video_profile.codec = (ChiakiCodec)codec;
	info.video_profile_auto_downgrade = true;
	info.enable_keyboard = false;
	info.enable_dualsense = cfg->ps5;
	info.audio_video_disabled = CHIAKI_NONE_DISABLED;
	info.auto_regist = false;
	info.holepunch_session = NULL; /* LAN only */
	info.rudp_sock = NULL;
	info.packet_loss_max = 0.0;
	info.enable_idr_on_fec_failure = true;

	ChiakiSession *session = calloc(1, sizeof(ChiakiSession));
	if(!session) {
		memset(&info, 0, sizeof(info));
		return SRP_ERR_CHIAKI;
	}

	ChiakiLog *log = shared_log();
	chiaki_opus_decoder_init(&g_opus, log);
	chiaki_opus_decoder_set_cb(&g_opus, NULL, opus_frame_cb, NULL);
	chiaki_opus_decoder_get_sink(&g_opus, &g_opus_sink);
	g_opus_inited = true;
	atomic_store(&g_haptics_seen, 0);

	pthread_mutex_lock(&g_lock);
	g_cb = *callbacks;
	g_cb_user = user;
	g_codec = codec;
	pthread_mutex_unlock(&g_lock);

	ChiakiErrorCode err = chiaki_session_init(session, &info, log);
	memset(&info, 0, sizeof(info)); /* wipe our key copies either way */
	if(err != CHIAKI_ERR_SUCCESS) {
		/* session_init fini'd partial state on its failure paths;
		 * join before start is unsafe, so free directly (same
		 * sequence as jni_chiaki.c). */
		memset(session, 0, sizeof(*session));
		free(session);
		if(g_opus_inited) {
			chiaki_opus_decoder_fini(&g_opus);
			g_opus_inited = false;
		}
		pthread_mutex_lock(&g_lock);
		memset(&g_cb, 0, sizeof(g_cb));
		g_cb_user = NULL;
		pthread_mutex_unlock(&g_lock);
		return SRP_ERR_CHIAKI;
	}

	chiaki_session_set_event_cb(session, event_cb, NULL);
	chiaki_session_set_video_sample_cb(session, video_cb, NULL);
	ChiakiAudioSink sink = { NULL, audio_header_cb, audio_frame_cb };
	chiaki_session_set_audio_sink(session, &sink);
	/* header_cb NULL on purpose: chiaki never calls it for haptics. */
	ChiakiAudioSink haptics_sink = { NULL, NULL, haptics_frame_cb };
	chiaki_session_set_haptics_sink(session, &haptics_sink);

	pthread_mutex_lock(&g_lock);
	g_session = session;
	pthread_mutex_unlock(&g_lock);

	err = chiaki_session_start(session);
	if(err != CHIAKI_ERR_SUCCESS) {
		bool a2;
		ChiakiSession *s = claim_teardown(&a2);
		if(s)
			teardown_session(s);
		return SRP_ERR_CHIAKI;
	}
	return SRP_OK;
}

void srp_stop(void)
{
	bool already;
	ChiakiSession *s = claim_teardown(&already);
	if(!s)
		return; /* idempotent */
	pthread_t t;
	if(pthread_create(&t, NULL, teardown_thread, s) == 0)
		pthread_detach(t);
	else
		teardown_session(s); /* spawn failure: inline beats leaking */
}

bool srp_is_running(void)
{
	pthread_mutex_lock(&g_lock);
	bool running = g_session != NULL;
	pthread_mutex_unlock(&g_lock);
	return running;
}

static int clampi(int v, int lo, int hi)
{
	return v < lo ? lo : (v > hi ? hi : v);
}

void srp_set_controller(uint32_t buttons, int l2, int r2,
                        int lx, int ly, int rx, int ry)
{
	srp_set_controller_touch(buttons, l2, r2, lx, ly, rx, ry,
	                         false, 0, 0);
}

void srp_set_controller_touch(uint32_t buttons, int l2, int r2,
                              int lx, int ly, int rx, int ry,
                              bool touch_active, int touch_x, int touch_y)
{
	pthread_rwlock_rdlock(&g_session_rw);
	pthread_mutex_lock(&g_lock);
	ChiakiSession *session = g_session;
	pthread_mutex_unlock(&g_lock);
	if(!session) {
		pthread_rwlock_unlock(&g_session_rw);
		return;
	}
	ChiakiControllerState state;
	chiaki_controller_state_set_idle(&state); /* touches up, motion idle */
	state.buttons = buttons;
	state.l2_state = (uint8_t)clampi(l2, 0, 255);
	state.r2_state = (uint8_t)clampi(r2, 0, 255);
	if(state.l2_state > 0)
		state.buttons |= CHIAKI_CONTROLLER_ANALOG_BUTTON_L2;
	if(state.r2_state > 0)
		state.buttons |= CHIAKI_CONTROLLER_ANALOG_BUTTON_R2;
	state.left_x = (int16_t)clampi(lx, -32768, 32767);
	state.left_y = (int16_t)clampi(ly, -32768, 32767);
	state.right_x = (int16_t)clampi(rx, -32768, 32767);
	state.right_y = (int16_t)clampi(ry, -32768, 32767);
	if(touch_active) {
		/* Stable touch id 0 while the finger is down; chiaki
		 * diffs prev/now state into touchpad down/move/up
		 * feedback events. Coords: DualSense pad 1920x1080. */
		int tx = clampi(touch_x, -1000, 1000);
		int ty = clampi(touch_y, -1000, 1000);
		state.touches[0].id = 0;
		state.touches[0].x = (uint16_t)((tx + 1000) * 1920 / 2000);
		state.touches[0].y = (uint16_t)((ty + 1000) * 1080 / 2000);
		state.touch_id_next = 1;
	}
	chiaki_session_set_controller_state(session, &state);
	pthread_rwlock_unlock(&g_session_rw);
}

void srp_set_login_pin(const char *pin)
{
	if(!pin)
		return;
	pthread_rwlock_rdlock(&g_session_rw);
	pthread_mutex_lock(&g_lock);
	ChiakiSession *session = g_session;
	pthread_mutex_unlock(&g_lock);
	if(session)
		chiaki_session_set_login_pin(session, (const uint8_t *)pin,
		                             strlen(pin));
	pthread_rwlock_unlock(&g_session_rw);
}

srp_result srp_request_idr(void)
{
	pthread_rwlock_rdlock(&g_session_rw);
	pthread_mutex_lock(&g_lock);
	ChiakiSession *session = g_session;
	pthread_mutex_unlock(&g_lock);
	srp_result r = SRP_ERR_CHIAKI;
	if(session && chiaki_session_request_idr(session) == CHIAKI_ERR_SUCCESS)
		r = SRP_OK;
	pthread_rwlock_unlock(&g_session_rw);
	return r;
}

/* ---- discovery ----------------------------------------------------------- */

#define SRP_DISCOVERY_MAX_HOSTS 16

typedef struct {
	pthread_mutex_t lock;
	srp_host hosts[SRP_DISCOVERY_MAX_HOSTS];
	int count;
} discovery_collect;

static void copy_str(char *dst, size_t dst_size, const char *src)
{
	if(!src)
		src = "";
	snprintf(dst, dst_size, "%s", src);
}

static void discovery_service_cb(ChiakiDiscoveryHost *hosts, size_t hosts_count,
                                 void *user)
{
	discovery_collect *collect = (discovery_collect *)user;
	pthread_mutex_lock(&collect->lock);
	for(size_t i = 0; i < hosts_count && collect->count < SRP_DISCOVERY_MAX_HOSTS; i++) {
		ChiakiDiscoveryHost *h = &hosts[i];
		if(!h->host_addr)
			continue;
		bool dup = false;
		for(int j = 0; j < collect->count; j++)
			if(strcmp(collect->hosts[j].addr, h->host_addr) == 0)
				dup = true;
		if(dup)
			continue;
		srp_host *out = &collect->hosts[collect->count++];
		memset(out, 0, sizeof(*out));
		copy_str(out->id, sizeof(out->id), h->host_id);
		copy_str(out->name, sizeof(out->name), h->host_name);
		copy_str(out->addr, sizeof(out->addr), h->host_addr);
		out->is_ps5 = chiaki_discovery_host_is_ps5(h) ? 1 : 0;
		out->state = (int)h->state;
		out->request_port = h->host_request_port;
	}
	pthread_mutex_unlock(&collect->lock);
}

/* One discovery service per send address, in parallel. Chiaki only
 * sends the PS5 SRCH to send_addr (extra broadcast_addrs are PS4-only),
 * and iOS/routers commonly drop the limited broadcast 255.255.255.255,
 * so each interface's directed broadcast (e.g. 192.168.1.255) must be
 * a send_addr of its own service or the PS5 never hears us. */
typedef struct {
	struct sockaddr_storage addr;
	int timeout_ms;
	discovery_collect *collect;
} discovery_job;

static void *discovery_thread(void *arg)
{
	discovery_job *job = (discovery_job *)arg;
	ChiakiDiscoveryServiceOptions options;
	memset(&options, 0, sizeof(options));
	options.hosts_max = SRP_DISCOVERY_MAX_HOSTS;
	options.host_drop_pings = 16;
	options.ping_ms = 400;
	options.ping_initial_ms = 50;
	options.send_addr = &job->addr;
	options.send_addr_size = sizeof(struct sockaddr_in);
	options.broadcast_addrs = NULL;
	options.broadcast_num = 0;
	options.send_host = NULL;
	options.cb = discovery_service_cb;
	options.cb_user = job->collect;
	ChiakiDiscoveryService service;
	if(chiaki_discovery_service_init(&service, &options, shared_log()) != CHIAKI_ERR_SUCCESS)
		return NULL;
	struct timespec ts = { job->timeout_ms / 1000,
	                       (long)(job->timeout_ms % 1000) * 1000000L };
	nanosleep(&ts, NULL);
	chiaki_discovery_service_fini(&service);
	return NULL;
}

int srp_discover(int timeout_ms, void (*cb)(const srp_host *, void *), void *user)
{
	if(!cb || timeout_ms <= 0)
		return SRP_ERR_INVALID_ARG;
	if(!ensure_lib_init())
		return SRP_ERR_CHIAKI;

	/* Collect send addresses: limited broadcast + every up, non-loopback
	 * IPv4 interface's directed broadcast. */
	struct sockaddr_storage addrs[8];
	int naddrs = 0;
	memset(addrs, 0, sizeof(addrs));
	struct sockaddr_in *sin = (struct sockaddr_in *)&addrs[naddrs++];
	sin->sin_family = AF_INET;
	sin->sin_addr.s_addr = htonl(INADDR_BROADCAST);
	struct ifaddrs *ifas = NULL;
	if(getifaddrs(&ifas) == 0) {
		for(struct ifaddrs *ifa = ifas; ifa && naddrs < 8; ifa = ifa->ifa_next) {
			if(!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_INET)
				continue;
			if(!(ifa->ifa_flags & IFF_UP) || (ifa->ifa_flags & IFF_LOOPBACK))
				continue;
			struct sockaddr_in *b = (struct sockaddr_in *)ifa->ifa_broadaddr;
			if(!b || b->sin_addr.s_addr == 0 ||
			   b->sin_addr.s_addr == htonl(INADDR_BROADCAST))
				continue;
			bool dup = false;
			for(int i = 0; i < naddrs; i++)
				if(((struct sockaddr_in *)&addrs[i])->sin_addr.s_addr == b->sin_addr.s_addr)
					dup = true;
			if(dup)
				continue;
			struct sockaddr_in *dst = (struct sockaddr_in *)&addrs[naddrs++];
			dst->sin_family = AF_INET;
			dst->sin_addr = b->sin_addr;
		}
		freeifaddrs(ifas);
	}

	discovery_collect collect;
	pthread_mutex_init(&collect.lock, NULL);
	collect.count = 0;
	discovery_job jobs[8];
	pthread_t threads[8];
	int spawned = 0;
	for(int i = 0; i < naddrs; i++) {
		jobs[i].addr = addrs[i];
		jobs[i].timeout_ms = timeout_ms;
		jobs[i].collect = &collect;
		if(pthread_create(&threads[spawned], NULL, discovery_thread, &jobs[i]) == 0)
			spawned++;
	}
	if(spawned == 0) {
		pthread_mutex_destroy(&collect.lock);
		return SRP_ERR_CHIAKI;
	}
	for(int i = 0; i < spawned; i++)
		pthread_join(threads[i], NULL);

	pthread_mutex_lock(&collect.lock);
	srp_host snapshot[SRP_DISCOVERY_MAX_HOSTS];
	int count = 0;
	/* Dedupe by addr (same console answers on several broadcasts). */
	for(int i = 0; i < collect.count; i++) {
		bool dup = false;
		for(int j = 0; j < count; j++)
			if(strcmp(snapshot[j].addr, collect.hosts[i].addr) == 0)
				dup = true;
		if(!dup)
			snapshot[count++] = collect.hosts[i];
	}
	pthread_mutex_unlock(&collect.lock);
	pthread_mutex_destroy(&collect.lock);
	for(int i = 0; i < count; i++)
		cb(&snapshot[i], user);
	return count;
}

srp_result srp_wake(const char *host, uint64_t credential, bool ps5)
{
	if(!host || credential == 0)
		return SRP_ERR_INVALID_ARG;
	if(!ensure_lib_init())
		return SRP_ERR_CHIAKI;
	ChiakiErrorCode err = chiaki_discovery_wakeup(shared_log(), NULL, host,
	                                              credential, ps5);
	return err == CHIAKI_ERR_SUCCESS ? SRP_OK : SRP_ERR_CHIAKI;
}

/* ---- pairing ------------------------------------------------------------- */

typedef struct {
	pthread_mutex_t lock;
	pthread_cond_t cond;
	bool done;
	bool success;
	srp_pair_result result;
} pair_wait;

static void regist_cb(ChiakiRegistEvent *event, void *user)
{
	pair_wait *wait = (pair_wait *)user;
	pthread_mutex_lock(&wait->lock);
	if(event->type == CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS &&
	   event->registered_host) {
		ChiakiRegisteredHost *h = event->registered_host;
		memcpy(wait->result.regist_key, h->rp_regist_key,
		       sizeof(wait->result.regist_key));
		memcpy(wait->result.morning, h->rp_key,
		       sizeof(wait->result.morning));
		copy_str(wait->result.nickname, sizeof(wait->result.nickname),
		         h->server_nickname);
		/* Hex form for the wake credential: parsed key bytes,
		 * trailing zero padding trimmed. A key whose last real byte
		 * is 0x00 would trim short; console keys are short hex
		 * strings, and wake is best-effort (documented). */
		int len = 16;
		while(len > 0 && wait->result.regist_key[len - 1] == 0)
			len--;
		for(int i = 0; i < len; i++)
			snprintf(wait->result.regist_key_hex + i * 2, 3, "%02x",
			         wait->result.regist_key[i]);
		wait->result.regist_key_hex[len * 2] = '\0';
		wait->success = true;
	}
	wait->done = true;
	pthread_cond_signal(&wait->cond);
	pthread_mutex_unlock(&wait->lock);
}

srp_result srp_pair(const char *host, bool ps5, uint32_t pin,
                    const uint8_t *psn_account_id, const char *psn_online_id,
                    int timeout_ms, srp_pair_result *out)
{
	if(!host || !out || pin > 99999999)
		return SRP_ERR_INVALID_ARG;
	if(ps5 && !psn_account_id)
		return SRP_ERR_INVALID_ARG; /* PS5 regist needs the account ID */
	if(!ensure_lib_init())
		return SRP_ERR_CHIAKI;
	memset(out, 0, sizeof(*out));

	ChiakiRegistInfo info;
	memset(&info, 0, sizeof(info));
	info.target = ps5 ? CHIAKI_TARGET_PS5_1 : CHIAKI_TARGET_PS4_10;
	info.host = host;
	info.broadcast = false;
	info.psn_online_id = psn_online_id;
	if(psn_account_id)
		memcpy(info.psn_account_id, psn_account_id,
		       CHIAKI_PSN_ACCOUNT_ID_SIZE);
	info.pin = pin;
	info.console_pin = 0;
	info.holepunch_info = NULL; /* LAN regist, not PSN holepunch */
	info.rudp = NULL;

	pair_wait wait;
	pthread_mutex_init(&wait.lock, NULL);
	pthread_cond_init(&wait.cond, NULL);
	wait.done = false;
	wait.success = false;
	memset(&wait.result, 0, sizeof(wait.result));

	ChiakiRegist regist;
	ChiakiErrorCode err = chiaki_regist_start(&regist, shared_log(), &info,
	                                          regist_cb, &wait);
	if(err != CHIAKI_ERR_SUCCESS) {
		pthread_mutex_destroy(&wait.lock);
		pthread_cond_destroy(&wait.cond);
		return SRP_ERR_CHIAKI;
	}

	struct timespec deadline;
	clock_gettime(CLOCK_REALTIME, &deadline);
	deadline.tv_sec += timeout_ms / 1000;
	deadline.tv_nsec += (long)(timeout_ms % 1000) * 1000000L;
	if(deadline.tv_nsec >= 1000000000L) {
		deadline.tv_sec++;
		deadline.tv_nsec -= 1000000000L;
	}

	pthread_mutex_lock(&wait.lock);
	int rc = 0;
	while(!wait.done && rc == 0)
		rc = pthread_cond_timedwait(&wait.cond, &wait.lock, &deadline);
	bool done = wait.done, success = wait.success;
	if(success)
		*out = wait.result;
	memset(&wait.result, 0, sizeof(wait.result));
	pthread_mutex_unlock(&wait.lock);

	if(!done)
		chiaki_regist_stop(&regist);
	chiaki_regist_fini(&regist);
	pthread_mutex_destroy(&wait.lock);
	pthread_cond_destroy(&wait.cond);

	if(!done)
		return SRP_ERR_TIMEOUT;
	return success ? SRP_OK : SRP_ERR_PAIR_FAILED;
}
