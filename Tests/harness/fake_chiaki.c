/* Fake chiaki-ng for the Linux harness: implements exactly the symbols
 * srp_chiaki.c references, records calls, and lets tests fire callbacks.
 * Compiled against the real vendored headers from Squirtle Dashboard
 * (native/chiaki/lib/include) so signature drift breaks the build. */
#include "fake_chiaki.h"

#include <string.h>
#include <chiaki/discovery.h>
#include <chiaki/discoveryservice.h>
#include <chiaki/opusdecoder.h>
#include <chiaki/regist.h>

int fake_session_init_count, fake_session_start_count;
int fake_session_stop_count, fake_session_join_count;
int fake_session_fini_count, fake_idr_count;
ChiakiConnectInfo fake_last_connect_info;
ChiakiControllerState fake_last_controller;
int fake_controller_count;
char fake_last_login_pin[32];
int fake_regist_count;
uint32_t fake_regist_pin;
int fake_wake_count;
uint64_t fake_wake_credential;
bool fake_fail_session_init;
bool fake_regist_succeed = true;

static ChiakiSession *g_fake_session;
static ChiakiLog *g_fake_log;
static ChiakiOpusDecoderFrameCallback g_opus_frame_cb;
static ChiakiAudioSink g_session_audio_sink;

ChiakiErrorCode chiaki_lib_init(void) { return CHIAKI_ERR_SUCCESS; }
const char *chiaki_error_string(ChiakiErrorCode code) { (void)code; return "fake"; }
const char *chiaki_quit_reason_string(ChiakiQuitReason reason)
{ (void)reason; return "fake-quit"; }

void chiaki_log_init(ChiakiLog *log, uint32_t level_mask, ChiakiLogCb cb, void *user)
{
	log->level_mask = level_mask;
	log->cb = cb;
	log->user = user;
	g_fake_log = log;
}

void chiaki_controller_state_set_idle(ChiakiControllerState *state)
{
	memset(state, 0, sizeof(*state));
	state->touches[0].id = -1;
	state->touches[1].id = -1;
	state->accel_y = 1.0f;
	state->orient_w = 1.0f;
}

/* opus decoder fake: frame_cb receives "PCM" = input bytes doubled */
void chiaki_opus_decoder_init(ChiakiOpusDecoder *decoder, ChiakiLog *log)
{ memset(decoder, 0, sizeof(*decoder)); decoder->log = log; }
void chiaki_opus_decoder_fini(ChiakiOpusDecoder *decoder) { (void)decoder; }
static void fake_opus_header(ChiakiAudioHeader *header, void *user)
{ (void)header; (void)user; }
static void fake_opus_frame(uint8_t *buf, size_t buf_size, void *user)
{
	(void)user;
	if(g_opus_frame_cb && buf)
		g_opus_frame_cb((int16_t *)buf, buf_size / 2, NULL);
}
/* chiaki_opus_decoder_set_cb is static inline in the header; it writes
 * decoder->frame_cb, so capture it in get_sink. */
void chiaki_opus_decoder_get_sink(ChiakiOpusDecoder *decoder, ChiakiAudioSink *sink)
{
	g_opus_frame_cb = decoder->frame_cb;
	sink->user = decoder;
	sink->header_cb = fake_opus_header;
	sink->frame_cb = fake_opus_frame;
}

ChiakiErrorCode chiaki_session_init(ChiakiSession *session,
                                    ChiakiConnectInfo *info, ChiakiLog *log)
{
	(void)log;
	fake_session_init_count++;
	fake_last_connect_info = *info;
	if(fake_fail_session_init)
		return CHIAKI_ERR_NETWORK;
	memset(session, 0, sizeof(*session));
	g_fake_session = session;
	return CHIAKI_ERR_SUCCESS;
}
void chiaki_session_fini(ChiakiSession *session)
{ (void)session; fake_session_fini_count++; g_fake_session = NULL; }
ChiakiErrorCode chiaki_session_start(ChiakiSession *session)
{ (void)session; fake_session_start_count++; return CHIAKI_ERR_SUCCESS; }
ChiakiErrorCode chiaki_session_stop(ChiakiSession *session)
{ (void)session; fake_session_stop_count++; return CHIAKI_ERR_SUCCESS; }
ChiakiErrorCode chiaki_session_join(ChiakiSession *session)
{ (void)session; fake_session_join_count++; return CHIAKI_ERR_SUCCESS; }
ChiakiErrorCode chiaki_session_request_idr(ChiakiSession *session)
{ (void)session; fake_idr_count++; return CHIAKI_ERR_SUCCESS; }
ChiakiErrorCode chiaki_session_set_controller_state(ChiakiSession *session,
                                                    ChiakiControllerState *state)
{
	(void)session;
	fake_last_controller = *state;
	fake_controller_count++;
	return CHIAKI_ERR_SUCCESS;
}
ChiakiErrorCode chiaki_session_set_login_pin(ChiakiSession *session,
                                             const uint8_t *pin, size_t pin_size)
{
	(void)session;
	size_t n = pin_size < sizeof(fake_last_login_pin) - 1
		? pin_size : sizeof(fake_last_login_pin) - 1;
	memcpy(fake_last_login_pin, pin, n);
	fake_last_login_pin[n] = '\0';
	return CHIAKI_ERR_SUCCESS;
}

/* session setters are static inline writing struct fields; capture the
 * audio sink by reading it back off the session in emit helpers. */

bool chiaki_discovery_host_is_ps5(ChiakiDiscoveryHost *host)
{ return host->host_type && strcmp(host->host_type, "PS5") == 0; }

ChiakiErrorCode chiaki_discovery_service_init(ChiakiDiscoveryService *service,
                                              ChiakiDiscoveryServiceOptions *options,
                                              ChiakiLog *log)
{
	(void)log;
	memset(service, 0, sizeof(*service));
	/* Immediately report two hosts, like a LAN with a PS5 + PS4. */
	ChiakiDiscoveryHost hosts[2];
	memset(hosts, 0, sizeof(hosts));
	hosts[0].state = CHIAKI_DISCOVERY_HOST_STATE_READY;
	hosts[0].host_addr = "192.168.1.50";
	hosts[0].host_name = "PS5-LivingRoom";
	hosts[0].host_type = "PS5";
	hosts[0].host_id = "AABBCCDDEEFF";
	hosts[0].host_request_port = 9302;
	hosts[1].state = CHIAKI_DISCOVERY_HOST_STATE_STANDBY;
	hosts[1].host_addr = "192.168.1.51";
	hosts[1].host_name = "PS4-Bedroom";
	hosts[1].host_type = "PS4";
	hosts[1].host_id = "112233445566";
	hosts[1].host_request_port = 987;
	options->cb(hosts, 2, options->cb_user);
	return CHIAKI_ERR_SUCCESS;
}
void chiaki_discovery_service_fini(ChiakiDiscoveryService *service)
{ (void)service; }

ChiakiErrorCode chiaki_discovery_wakeup(ChiakiLog *log, ChiakiDiscovery *discovery,
                                        const char *host, uint64_t user_credential,
                                        bool ps5)
{
	(void)log; (void)discovery; (void)host; (void)ps5;
	fake_wake_count++;
	fake_wake_credential = user_credential;
	return CHIAKI_ERR_SUCCESS;
}

ChiakiErrorCode chiaki_regist_start(ChiakiRegist *regist, ChiakiLog *log,
                                    const ChiakiRegistInfo *info,
                                    ChiakiRegistCb cb, void *cb_user)
{
	(void)regist; (void)log;
	fake_regist_count++;
	fake_regist_pin = info->pin;
	ChiakiRegistEvent event;
	memset(&event, 0, sizeof(event));
	ChiakiRegisteredHost host;
	memset(&host, 0, sizeof(host));
	if(fake_regist_succeed) {
		event.type = CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS;
		/* regist key bytes for hex "aabbccdd", zero-padded */
		host.rp_regist_key[0] = (char)0xaa;
		host.rp_regist_key[1] = (char)0xbb;
		host.rp_regist_key[2] = (char)0xcc;
		host.rp_regist_key[3] = (char)0xdd;
		for(int i = 0; i < 16; i++)
			host.rp_key[i] = (uint8_t)(0x10 + i);
		memcpy(host.server_nickname, "PS5-LivingRoom", 15);
		event.registered_host = &host;
	} else {
		event.type = CHIAKI_REGIST_EVENT_TYPE_FINISHED_FAILED;
	}
	cb(&event, cb_user);
	return CHIAKI_ERR_SUCCESS;
}
void chiaki_regist_stop(ChiakiRegist *regist) { (void)regist; }
void chiaki_regist_fini(ChiakiRegist *regist) { (void)regist; }

/* ---- emit helpers -------------------------------------------------------- */

void fake_emit_connected(void)
{
	ChiakiEvent e; memset(&e, 0, sizeof(e));
	e.type = CHIAKI_EVENT_CONNECTED;
	g_fake_session->event_cb(&e, g_fake_session->event_cb_user);
}
void fake_emit_quit(void)
{
	ChiakiEvent e; memset(&e, 0, sizeof(e));
	e.type = CHIAKI_EVENT_QUIT;
	e.quit.reason = CHIAKI_QUIT_REASON_STREAM_CONNECTION_REMOTE_DISCONNECTED;
	e.quit.reason_str = "gone";
	g_fake_session->event_cb(&e, g_fake_session->event_cb_user);
}
void fake_emit_rumble(uint8_t left, uint8_t right)
{
	ChiakiEvent e; memset(&e, 0, sizeof(e));
	e.type = CHIAKI_EVENT_RUMBLE;
	e.rumble.left = left;
	e.rumble.right = right;
	g_fake_session->event_cb(&e, g_fake_session->event_cb_user);
}
bool fake_emit_video(uint8_t *buf, size_t len, int32_t frames_lost)
{
	return g_fake_session->video_sample_cb(buf, len, frames_lost, false,
	                                       g_fake_session->video_sample_cb_user);
}
void fake_emit_audio_header(uint8_t channels, uint32_t rate, uint32_t frame_size)
{
	ChiakiAudioHeader h;
	memset(&h, 0, sizeof(h));
	h.channels = channels; h.rate = rate; h.frame_size = frame_size;
	g_session_audio_sink = g_fake_session->audio_sink;
	g_session_audio_sink.header_cb(&h, g_session_audio_sink.user);
}
void fake_emit_audio_frame(uint8_t *buf, size_t len)
{
	g_session_audio_sink = g_fake_session->audio_sink;
	g_session_audio_sink.frame_cb(buf, len, g_session_audio_sink.user);
}
void fake_emit_log(const char *msg)
{
	if(g_fake_log && g_fake_log->cb)
		g_fake_log->cb(CHIAKI_LOG_INFO, msg, g_fake_log->user);
}

void fake_emit_haptics_frame(uint8_t *buf, size_t len)
{
	ChiakiAudioSink sink = g_fake_session->haptics_sink;
	sink.frame_cb(buf, len, sink.user);
}
