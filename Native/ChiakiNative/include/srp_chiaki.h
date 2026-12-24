/* Squirtle Remote Play — C ABI seam over chiaki-ng (LAN-only).
 *
 * This is the iOS counterpart of the Squirtle Dashboard JNI bridge
 * (native/jni_chiaki.c): same vendored chiaki-ng pin, same contract shape,
 * plain C callbacks instead of JNI so Swift can call it through a bridging
 * header. Nothing here fakes a stream: when the native library is not
 * linked, the Swift side uses StubChiakiBridge and reports notImplemented.
 *
 * Threading: callbacks fire on chiaki's internal threads. The video
 * callback must return false when the sample could not be queued for
 * decode; chiaki then reports a corrupt frame and requests an IDR.
 * srp_stop() is idempotent and tears down on a worker thread, so it is
 * safe to call from inside a callback. srp_start() must NOT be called
 * from inside a callback (it would join its own thread); it detects that
 * and returns SRP_ERR_CALLBACK_CONTEXT instead of deadlocking.
 *
 * Keys: regist_key/morning are copied into ChiakiConnectInfo and wiped
 * from our local copy right after session init. They are never logged;
 * the log forwarder additionally scrubs key-like material (see
 * srp_scrub_log) and only INFO/WARNING/ERROR are enabled, because
 * chiaki's VERBOSE level hexdumps the session request.
 */
#ifndef SRP_CHIAKI_H
#define SRP_CHIAKI_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum srp_result {
	SRP_OK = 0,
	SRP_ERR_INVALID_ARG = -1,
	SRP_ERR_NOT_LINKED = -2,      /* reserved for the Swift stub path */
	SRP_ERR_CHIAKI = -3,          /* chiaki returned an error; see log */
	SRP_ERR_TIMEOUT = -4,
	SRP_ERR_CALLBACK_CONTEXT = -5,
	SRP_ERR_PAIR_FAILED = -6
} srp_result;

/* Event types delivered to srp_callbacks.on_event. */
enum {
	SRP_EV_LOG = 0,            /* msg = scrubbed log line */
	SRP_EV_CONNECTED = 1,
	SRP_EV_QUIT = 2,           /* msg = quit reason (scrubbed) */
	SRP_EV_LOGIN_PIN_REQUEST = 3, /* msg = "incorrect" on retry, else "" */
	SRP_EV_NICKNAME = 4        /* msg = console nickname */
};

/* Video codecs; values match ChiakiCodec. */
enum { SRP_CODEC_H264 = 0, SRP_CODEC_H265 = 1, SRP_CODEC_H265_HDR = 2 };

/* Controller button bits; values match ChiakiControllerButton.
 * L2/R2 analog bits (1<<16 / 1<<17) are added by srp_set_controller
 * whenever the analog value is > 0, same as jni_chiaki.c. */
enum {
	SRP_BTN_CROSS = (1 << 0),    SRP_BTN_CIRCLE = (1 << 1),
	SRP_BTN_SQUARE = (1 << 2),   SRP_BTN_TRIANGLE = (1 << 3),
	SRP_BTN_DPAD_LEFT = (1 << 4), SRP_BTN_DPAD_RIGHT = (1 << 5),
	SRP_BTN_DPAD_UP = (1 << 6),  SRP_BTN_DPAD_DOWN = (1 << 7),
	SRP_BTN_L1 = (1 << 8),       SRP_BTN_R1 = (1 << 9),
	SRP_BTN_L3 = (1 << 10),      SRP_BTN_R3 = (1 << 11),
	SRP_BTN_OPTIONS = (1 << 12), SRP_BTN_SHARE = (1 << 13),
	SRP_BTN_TOUCHPAD = (1 << 14), SRP_BTN_PS = (1 << 15)
};

typedef struct srp_host {
	char id[64];        /* discovery host_id (MAC-ish), may be "" */
	char name[64];      /* host_name */
	char addr[64];      /* host_addr (IP) */
	int is_ps5;
	int state;          /* 0 unknown, 1 ready, 2 standby */
	int request_port;
} srp_host;

typedef struct srp_callbacks {
	void (*on_event)(int type, const char *msg, void *user);
	/* Annex-B access unit. Return false if not queued for decode. */
	bool (*on_video)(const uint8_t *annexb, size_t len, int32_t frames_lost,
	                 int codec, void *user);
	void (*on_audio_header)(int channels, int sample_rate, int frame_size,
	                        void *user);
	/* Decoded PCM16LE, interleaved. Opus decode happens in chiaki. */
	void (*on_audio_pcm)(const uint8_t *pcm, size_t len, void *user);
	void (*on_rumble)(int left, int right, void *user); /* 0..255 */
	/* Adaptive triggers: chiaki trigger_effects + intensity
	 * (0 off, 1 strong, 2 medium, 3 weak). left/right are
	 * 10 positional strength bytes each. */
	void (*on_trigger_effects)(int type_left, int type_right,
	                           const uint8_t *left,
	                           const uint8_t *right,
	                           int intensity, void *user);
} srp_callbacks;

/* ---- discovery / wake -------------------------------------------------- */

/* Blocking LAN discovery: UDP broadcast SRCH to PS4 port 987 and PS5
 * port 9302 (chiaki discovery service), collecting hosts for timeout_ms.
 * Calls cb once per host found (deduped by addr), on the calling thread
 * after the wait. Returns host count, or a negative srp_result.
 * Call from a background queue. iOS: needs Local Network permission. */
int srp_discover(int timeout_ms, void (*cb)(const srp_host *host, void *user),
                 void *user);

/* Wake a console from standby. credential is the regist key parsed as a
 * hex integer (see srp_credential_from_hex). */
srp_result srp_wake(const char *host, uint64_t credential, bool ps5);

/* ---- pairing (registration) -------------------------------------------- */

typedef struct srp_pair_result {
	/* Console-issued keys. regist_key is the parsed key bytes in a
	 * 16-byte zero-padded buffer; regist_key_hex is the same key as the
	 * console's hex string (needed for the wake credential). morning is
	 * exactly 16 bytes. Store in Keychain only; never log. */
	uint8_t regist_key[16];
	char regist_key_hex[33];
	uint8_t morning[16];
	char nickname[32];
} srp_pair_result;

/* Blocking registration with the 8-digit Link Device PIN shown on the
 * console (Settings > System > Remote Play > Link Device; Remote Play
 * must be on). psn_account_id is the 8-byte PSN account ID (required on
 * PS5; pass NULL only for PS4 with psn_online_id set). The PIN is used
 * once and never stored. Call from a background queue. */
srp_result srp_pair(const char *host, bool ps5, uint32_t pin,
                    const uint8_t *psn_account_id, const char *psn_online_id,
                    int timeout_ms, srp_pair_result *out);

/* ---- stream session ----------------------------------------------------- */

typedef struct srp_stream_config {
	const char *host;
	bool ps5;
	uint8_t regist_key[16]; /* zero-padded parsed key bytes */
	uint8_t morning[16];
	int width, height, fps, bitrate_kbps, codec; /* codec = SRP_CODEC_* */
} srp_stream_config;

/* Start the one stream session (any previous session is torn down
 * first). Callbacks must outlive the session (until srp_stop teardown
 * completes / SRP_EV_QUIT). Not callable from inside a callback. */
srp_result srp_start(const srp_stream_config *cfg,
                     const srp_callbacks *callbacks, void *user);

/* Idempotent stop; teardown runs on a worker thread. */
void srp_stop(void);
bool srp_is_running(void);

/* Controller state in. Sticks -32768..32767, Y positive = down
 * (chiaki/SDL convention; GameController Y-up must be inverted by the
 * caller). l2/r2 0..255. Safe from any thread; no-op when not running. */
void srp_set_controller(uint32_t buttons, int l2, int r2,
                        int lx, int ly, int rx, int ry);

/* Same, plus a DualSense touchpad finger. touch_active false =
 * finger up. touch_x/touch_y normalized -1000...1000 (x right,
 * y down), mapped to chiaki touch coords 0...1920 / 0...1080. */
void srp_set_controller_touch(uint32_t buttons, int l2, int r2,
                              int lx, int ly, int rx, int ry,
                              bool touch_active, int touch_x, int touch_y);

/* Answer a SRP_EV_LOGIN_PIN_REQUEST. Only call in response to that
 * event: chiaki's session thread holds state_mutex through the session
 * request, so calling earlier blocks (same note as jni_chiaki.c). */
void srp_set_login_pin(const char *pin);

/* Ask the console for a fresh keyframe. */
srp_result srp_request_idr(void);

/* ---- pure helpers (no chiaki deps; unit-tested on Linux) ---------------- */

/* Redact key-like material from a log line: drops lines naming key
 * material, replaces runs of >=16 hex chars with "[hex]". */
void srp_scrub_log(const char *msg, char *out, size_t out_size);

/* Wake credential from the console's regist-key hex string:
 * strtoull(hex, 16), truncated to 16 hex chars. 0 on garbage. */
uint64_t srp_credential_from_hex(const char *hex);

/* Parse a UI quality string ("1080p60", "720p30", "540p60", "360p30")
 * into a stream profile. hdr only takes effect on PS5 (H.265 HDR);
 * PS5 without HDR uses H.265, PS4 always H.264. Returns false and
 * leaves outputs untouched on an unknown string. */
bool srp_parse_quality(const char *quality, bool ps5, bool hdr,
                       int *width, int *height, int *fps,
                       int *bitrate_kbps, int *codec);

/* Iterate Annex-B NAL units. Calls cb(nal_type, nal_ptr, nal_len) for
 * each NAL (header byte included, start code excluded). Handles 3- and
 * 4-byte start codes and trailing zero bytes. Returns NAL count. */
int srp_annexb_for_each(const uint8_t *buf, size_t len, int codec,
                        void (*cb)(int nal_type, const uint8_t *nal,
                                   size_t nal_len, void *user),
                        void *user);

/* NAL type of the first byte: H.264 = byte & 0x1f, H.265 = (byte>>1)&0x3f. */
int srp_nal_type(uint8_t first_byte, int codec);
bool srp_nal_is_keyframe_slice(int nal_type, int codec);
bool srp_nal_is_parameter_set(int nal_type, int codec);

#ifdef __cplusplus
}
#endif
#endif /* SRP_CHIAKI_H */
